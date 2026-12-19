extends Node
## umicat AI for games on Steam. Registered as the autoload `UmicatAI` by the plugin.
##
##     UmicatAI.configure("<your AI service project id>")
##     var r := await UmicatAI.act({"playbook": "suspect", "history": [{"from": "player", "text": "Where were you?"}]})
##     if r.ok: $Label.text = r.say
##     else: print(r.error.code, ": ", r.error.message)
##
## It signs the player in by itself: it asks Steam (GodotSteam) for a Web API
## ticket for the identity "umicat", exchanges it once for a short-lived token,
## and keeps the token until it is about to expire or the server refuses it —
## then it gets a fresh ticket and retries the call once. Every call returns a
## Dictionary and never throws: `ok` plus the server's fields, or `ok == false`
## with `error = {code, status, message}`.
##
## Error codes, and whose problem each is:
##   steam_unavailable  GodotSteam missing, Steam not running or not signed in
##   not_configured     configure() was not called
##   unauthorized  401  the ticket or token was refused even after a fresh one
##   forbidden     403  Steam access is off, or this player does not own the game
##                      (error.reason names the service's reason when it gives one,
##                      e.g. "feature_not_enabled", "memory_needs_player")
##   not_found     404  no such AI service, or the playbook is not in the release
##   conflict      409  nothing has been released yet
##   budget        402  the developer's monthly budget or credits are spent
##   limited       429  rate limit, or this player's daily limit
##   bad_request   400  the request itself is wrong
##   steam_key     502  Steam refused the developer's Web API key
##   timeout / network / server
## A game should treat budget and limited as "the character is quiet for now".
##
## DEVELOPING WITHOUT STEAM. Run from the Godot editor with a umicat access
## token set — the environment variable UMICAT_DEV_TOKEN, or Project → Tools →
## "umicat AI: Developer token…", which keeps it in this machine's user:// —
## and the SDK signs in as YOU instead of asking Steam. Only an editor build
## does this (`OS.has_feature("editor")`): an exported game ignores the token
## and always uses Steam, so a token left on a machine never ships. The token
## is never read from the project's files.
##
## In a developer session:
##   use_drafts   (default true)  playbooks come from the workspace as they are
##                now — no release needed to try an edit. false = the release.
##   fake_replies (default false) the server checks everything (token, playbook
##                name, request) and answers with a made-up reply instead of
##                calling a model: free, and never stopped by the budget. The
##                first declared action comes back with example arguments.
## A Steam player's session always gets the release and a real answer.

signal signed_in(steam_id: String)
signal _sign_in_finished

const IDENTITY := "umicat"
const DEFAULT_BASE_URL := "https://api.umicat.ai"
const VERSION := "0.5.0"
## Renew this long before the token's expiry, so a call never leaves with a token that dies in flight.
const RENEW_MARGIN_MS := 60_000
## Where the editor menu keeps the developer token: this machine's per-project
## user data, never the project folder (not in git, not in an export).
const DEV_TOKEN_FILE := "user://umicat_dev_token"

var project_id := ""
var base_url := DEFAULT_BASE_URL
## Seconds before an HTTP call gives up with `timeout`.
var timeout_sec := 30.0
## Seconds to wait for Steam to hand over a ticket.
var ticket_timeout_sec := 10.0
## Call Steam.run_callbacks() every frame. Ticket callbacks never arrive without
## it (measured: steamInitEx's embed_callbacks was not enough). Harmless if the
## game calls it too; turn it off only if the game drives callbacks itself.
var drive_steam_callbacks := true
## Developer sessions only: call the playbooks in the workspace, not the release.
var use_drafts := true
## Developer sessions only: made-up replies, no model call, no cost.
var fake_replies := false

var _token := ""
var _token_expires_ms := 0
var _steam_id := ""
var _signing_in := false
var _last_sign_in := {}


func configure(p_project_id: String, options: Dictionary = {}) -> void:
	project_id = p_project_id.strip_edges()
	base_url = String(options.get("base_url", base_url)).rstrip("/")
	timeout_sec = float(options.get("timeout_sec", timeout_sec))
	drive_steam_callbacks = bool(options.get("drive_steam_callbacks", drive_steam_callbacks))
	use_drafts = bool(options.get("use_drafts", use_drafts))
	fake_replies = bool(options.get("fake_replies", fake_replies))
	sign_out()


## Ask a playbook's character what it says and does. `request` is the server's
## AiActRequest: playbook, observation, history, actions, options.
## Success: {ok: true, say: String, do: Array, usage: Dictionary}, plus
## truncated: true when the reply stopped at maxTokens (the line may be cut off
## or missing, and was still charged — raise maxTokens or leave it unset).
##
## An arg may be declared with limits — {"type": "integer", "min": 0, "max": 100}
## or {"enum": ["CALM", "ANGRY"]} — and an action with "required": true is asked
## for on every turn. The reply then may carry rejected: [{name, args, reason}]
## (calls that broke a limit; not in `do`) and missing: [names] (required actions
## with no accepted call). Both absent when there is nothing to report.
##
## Memory (0.5.0): add "memory": {"key": "npc:mira", "read": {"maxChars": 4000},
## "write": true, "expiresInDays": 30} and the service puts this player's stored
## conversation with that key in front of `history`, and stores this turn.
## Send only the NEW lines in `history` then. The reply carries
## memory: {attachedChars, stored}. A player who did not sign in has no memory
## (forbidden, reason "memory_needs_player"); a released game reads only once
## the developer set "Memory per call" in the Dashboard.
func act(request: Dictionary) -> Dictionary:
	return await _call("/act", request)


## Run a task: a prompt you wrote in the AI service project
## (public/tasks/<name>.md), by name, with the values it declares. The game
## never sends the prompt. Success: {ok: true, text: String}, plus truncated: true
## when the reply stopped at the task's maxOutputTokens.
##
## A value that does not fit what the task declares is {ok: false, error:
## {status: 400, message}} naming the variable, and no model is called. A task whose
## output is `one-of` answers with one of its choices, or {ok: false} with no
## text when the model's answer was none of them — check `ok`.
##
## In the editor with `use_drafts`, this runs the task file as it is now in the
## workspace, unreleased.
func task(task_name: String, variables: Dictionary = {}) -> Dictionary:
	return await _call("/task", {"task": task_name, "variables": variables})


## A completion whose PROMPT the game supplies: {prompt, system?, maxTokens?, ...}.
## Success: {ok: true, text: String}.
##
## A released game gets 403 from this unless the project's owner turned on
## "Accept prompts written in the game" — use `task` instead. It always works
## in a developer session, which is how a prompt is tried before it becomes a task.
func complete(request: Dictionary) -> Dictionary:
	return await _call("/complete", request)


## This player's memories: {ok, memories: [{key, chars, entries, expiresAt, updatedAt}]}.
func memory_list() -> Dictionary:
	return await _call("/memory/list", {})


## What one memory holds, oldest first: {ok, key, entries: [{kind, content, at}]}.
func memory_read(key: String) -> Dictionary:
	return await _call("/memory/read", {"key": key})


## Forget one memory of this player. {ok, cleared, entries}.
func memory_clear(key: String) -> Dictionary:
	return await _call("/memory/clear", {"key": key})


## Write a fact into a memory ("The player saved the cat."); the character hears
## it as the game speaking. expires_in_days: -1 keeps the memory's expiry, 0 = never.
func memory_write(key: String, fact: String, expires_in_days: int = -1) -> Dictionary:
	var body := {"key": key, "fact": fact}
	if expires_in_days >= 0:
		body["expiresInDays"] = expires_in_days
	return await _call("/memory/write", body)


func is_signed_in() -> bool:
	return _token != "" and _now_ms() < _token_expires_ms - RENEW_MARGIN_MS


func steam_id() -> String:
	return _steam_id


## True when signed in as the developer (editor + dev token), not through Steam.
func is_dev_session() -> bool:
	return _steam_id.begins_with("dev:")


## The developer token, but only in an editor build. Exported games get "".
static func dev_token() -> String:
	if not OS.has_feature("editor"):
		return ""
	var t := OS.get_environment("UMICAT_DEV_TOKEN").strip_edges()
	if t == "" and FileAccess.file_exists(DEV_TOKEN_FILE):
		t = FileAccess.get_file_as_string(DEV_TOKEN_FILE).strip_edges()
	return t


func sign_out() -> void:
	_token = ""
	_token_expires_ms = 0


## Sign in now rather than on the first call (for example behind a loading
## screen). Concurrent callers share one sign-in: one ticket, one exchange.
func sign_in() -> Dictionary:
	if is_signed_in():
		return {"ok": true, "steam_id": _steam_id}
	if _signing_in:
		await _sign_in_finished
		return _last_sign_in
	_signing_in = true
	var dev := dev_token()
	if dev != "":
		_last_sign_in = await _dev_session(dev)
	else:
		_last_sign_in = await _exchange_fresh_ticket()
	_signing_in = false
	_sign_in_finished.emit()
	return _last_sign_in


func _process(_delta: float) -> void:
	if drive_steam_callbacks:
		var steam := _steam()
		if steam != null:
			steam.run_callbacks()


func _call(path: String, request: Dictionary) -> Dictionary:
	var s := await sign_in()
	if not s.ok:
		return s
	if fake_replies and not is_dev_session():
		# Said here rather than left to the server's 403, so the fix is in the message.
		return _fail("bad_request", 0, "fake replies need a developer session: run from the editor with a developer token")
	var res := await _post(path + _dev_query(path), request, true)
	if not res.ok and res.error.status == 401:
		# The token died early (the developer changed the AppID, the server was
		# redeployed with a new key...). One fresh ticket, one retry.
		sign_out()
		s = await sign_in()
		if not s.ok:
			return s
		res = await _post(path + _dev_query(path), request, true)
	if not res.ok:
		return res
	var out: Dictionary = res.body
	out["ok"] = true
	return out


func _dev_session(access_token: String) -> Dictionary:
	if project_id == "":
		return _fail("not_configured", 0, "call UmicatAI.configure(project_id) first")
	var res := await _post("/dev/session", {}, false, access_token)
	if not res.ok:
		return res
	return _adopt_session(res.body)


func _dev_query(path: String) -> String:
	if not is_dev_session():
		return ""
	var q := PackedStringArray()
	if use_drafts and path == "/act":
		q.append("playbooks=draft")
	if use_drafts and path == "/task":
		q.append("tasks=draft")
	if fake_replies:
		q.append("fake=1")
	return "" if q.is_empty() else "?" + "&".join(q)


func _exchange_fresh_ticket() -> Dictionary:
	if project_id == "":
		return _fail("not_configured", 0, "call UmicatAI.configure(project_id) first")
	var steam := _steam()
	if steam == null:
		return _fail("steam_unavailable", 0, "GodotSteam is not installed or not enabled")
	if not steam.loggedOn():
		return _fail("steam_unavailable", 0, "Steam is not running, not signed in, or steamInit was not called")
	var ticket := await _web_api_ticket(steam)
	if ticket.is_empty():
		return _fail("steam_unavailable", 0, "Steam did not issue a Web API ticket")
	var res := await _post("/steam/session", {"ticket": ticket.hex}, false)
	# The server has verified it (or refused it); nothing else may use it.
	steam.cancelAuthTicket(ticket.handle)
	if not res.ok:
		return res
	return _adopt_session(res.body)


func _adopt_session(body: Dictionary) -> Dictionary:
	_token = String(body.get("token", ""))
	_token_expires_ms = int(body.get("expiresAt", 0))
	_steam_id = str(body.get("steamId", ""))
	if _token == "":
		return _fail("server", 200, "the server answered the sign-in without a token")
	signed_in.emit(_steam_id)
	return {"ok": true, "steam_id": _steam_id}


func _web_api_ticket(steam: Object) -> Dictionary:
	var handle: int = steam.getAuthTicketForWebApi(IDENTITY)
	if handle == 0:
		return {}
	# A Dictionary, because a lambda can change what is inside a captured value
	# but cannot reassign a captured local.
	var got := {"done": false, "hex": ""}
	var on_ticket := func(h: int, result: int, size: int, buffer: Array) -> void:
		if h != handle:
			return
		got.done = true
		if result == 1:  # k_EResultOK
			got.hex = PackedByteArray(buffer).slice(0, size).hex_encode()
	steam.get_ticket_for_web_api.connect(on_ticket)
	var deadline := Time.get_ticks_msec() + int(ticket_timeout_sec * 1000.0)
	while not got.done and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	steam.get_ticket_for_web_api.disconnect(on_ticket)
	if got.hex == "":
		steam.cancelAuthTicket(handle)
		return {}
	return {"handle": handle, "hex": got.hex}


func _post(path: String, body: Dictionary, with_token: bool, bearer_override := "") -> Dictionary:
	var http := HTTPRequest.new()
	http.timeout = timeout_sec
	add_child(http)
	var headers := PackedStringArray(["Content-Type: application/json", "User-Agent: umicat-godot-sdk/" + VERSION])
	if bearer_override != "":
		headers.append("Authorization: Bearer " + bearer_override)
	elif with_token:
		headers.append("Authorization: Bearer " + _token)
	var url := "%s/ext/v1/ai-services/%s%s" % [base_url, project_id.uri_encode(), path]
	var err := http.request(url, headers, HTTPClient.METHOD_POST, JSON.stringify(body))
	if err != OK:
		http.queue_free()
		return _fail("network", 0, "could not start the request (error %d)" % err)
	var r: Array = await http.request_completed
	http.queue_free()
	var result: int = r[0]
	var status: int = r[1]
	var text: String = (r[3] as PackedByteArray).get_string_from_utf8()
	if result == HTTPRequest.RESULT_TIMEOUT:
		return _fail("timeout", 0, "no answer within %s s" % timeout_sec)
	if result != HTTPRequest.RESULT_SUCCESS:
		return _fail("network", 0, "the request failed (HTTPRequest result %d)" % result)
	var parsed = JSON.parse_string(text)
	if status >= 200 and status < 300 and parsed is Dictionary:
		return {"ok": true, "status": status, "body": parsed}
	var message := text
	if parsed is Dictionary and parsed.has("message"):
		message = String(parsed.message)
	var out := _fail(_code_for(status), status, message)
	# The service's own reason, when it gives one (feature_not_enabled, memory_needs_player, ...).
	if parsed is Dictionary and parsed.has("code"):
		out.error["reason"] = String(parsed.code)
	return out


static func _code_for(status: int) -> String:
	match status:
		400: return "bad_request"
		401: return "unauthorized"
		402: return "budget"
		403: return "forbidden"
		404: return "not_found"
		409: return "conflict"
		429: return "limited"
		502: return "steam_key"
	return "server"


static func _fail(code: String, status: int, message: String) -> Dictionary:
	return {"ok": false, "error": {"code": code, "status": status, "message": message}}


static func _now_ms() -> int:
	return int(Time.get_unix_time_from_system() * 1000.0)


static func _steam() -> Object:
	return Engine.get_singleton("Steam") if Engine.has_singleton("Steam") else null
