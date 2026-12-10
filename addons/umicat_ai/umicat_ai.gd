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
##   not_found     404  no such AI service, or the playbook is not in the release
##   conflict      409  nothing has been released yet
##   budget        402  the developer's monthly budget or credits are spent
##   limited       429  rate limit, or this player's daily limit
##   bad_request   400  the request itself is wrong
##   steam_key     502  Steam refused the developer's Web API key
##   timeout / network / server
## A game should treat budget and limited as "the character is quiet for now".

signal signed_in(steam_id: String)
signal _sign_in_finished

const IDENTITY := "umicat"
const DEFAULT_BASE_URL := "https://api.umicat.ai"
const VERSION := "0.1.0"
## Renew this long before the token's expiry, so a call never leaves with a token that dies in flight.
const RENEW_MARGIN_MS := 60_000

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
	sign_out()


## Ask a playbook's character what it says and does. `request` is the server's
## AiActRequest: playbook, observation, history, actions, options.
## Success: {ok: true, say: String, do: Array, usage: Dictionary}.
func act(request: Dictionary) -> Dictionary:
	return await _call("/act", request)


## A one-shot completion with no playbook: {prompt, system?, maxTokens?, ...}.
## Success: {ok: true, text: String}.
func complete(request: Dictionary) -> Dictionary:
	return await _call("/complete", request)


func is_signed_in() -> bool:
	return _token != "" and _now_ms() < _token_expires_ms - RENEW_MARGIN_MS


func steam_id() -> String:
	return _steam_id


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
	var res := await _post(path, request, true)
	if not res.ok and res.error.status == 401:
		# The token died early (the developer changed the AppID, the server was
		# redeployed with a new key...). One fresh ticket, one retry.
		sign_out()
		s = await sign_in()
		if not s.ok:
			return s
		res = await _post(path, request, true)
	if not res.ok:
		return res
	var out: Dictionary = res.body
	out["ok"] = true
	return out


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
	_token = String(res.body.get("token", ""))
	_token_expires_ms = int(res.body.get("expiresAt", 0))
	_steam_id = str(res.body.get("steamId", ""))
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


func _post(path: String, body: Dictionary, with_token: bool) -> Dictionary:
	var http := HTTPRequest.new()
	http.timeout = timeout_sec
	add_child(http)
	var headers := PackedStringArray(["Content-Type: application/json", "User-Agent: umicat-godot-sdk/" + VERSION])
	if with_token:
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
	return _fail(_code_for(status), status, message)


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
