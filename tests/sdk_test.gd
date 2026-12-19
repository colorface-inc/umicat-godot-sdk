extends Node
## ADR-069 phase 2, verification layer 3, scripted: the SDK against prod with a
## real Steam client. Driven by umicat-infra/playwright/ai-service-godot-sdk-e2e.mjs,
## which creates the AI service, releases a playbook whose character ends every
## reply with "meow", turns on Steam access for AppID 480, and runs this twice:
##
##   UMICAT_PROJECT=<id> UMICAT_PHASE=a  godot --headless --path . res://tests/sdk_test.tscn
##   UMICAT_PROJECT=<id> UMICAT_PHASE=b  ...   (after the driver lowers the per-player cap)
##
## One line per claim, `PASS name` / `FAIL name — detail`, then `DONE <failures>`.

var failures := 0
var sign_ins := 0


func check(cond: bool, name: String, detail = null) -> void:
	if cond:
		print("PASS ", name)
	else:
		failures += 1
		print("FAIL ", name, " — ", detail)


func _ready() -> void:
	var phase := OS.get_environment("UMICAT_PHASE")
	if phase != "dev" and phase != "dev_bad":
		var steam: Object = Engine.get_singleton("Steam")
		var init: Dictionary = steam.steamInitEx(480, false)
		check(init.get("status", -1) == 0, "Steam initialised", init)
	UmicatAI.configure(OS.get_environment("UMICAT_PROJECT"),
		{"base_url": OS.get_environment("UMICAT_BASE") if OS.get_environment("UMICAT_BASE") != "" else "https://api.umicat.ai"})
	UmicatAI.signed_in.connect(func(_id): sign_ins += 1)
	if phase == "dev":
		await phase_dev()
	elif phase == "dev_bad":
		await phase_dev_bad()
	elif phase == "b":
		await phase_b()
	else:
		await phase_a()
	print("DONE ", failures)
	get_tree().quit(1 if failures > 0 else 0)


func phase_a() -> void:
	# Two calls before anyone has signed in share ONE ticket and ONE exchange.
	var first := [{}, {}]
	var go := func(i: int) -> void:
		first[i] = await UmicatAI.act({"playbook": "suspect", "history": [{"from": "player", "text": "Where were you at midnight?"}]})
	go.call(0)
	go.call(1)
	var waited := 0
	while (first[0].is_empty() or first[1].is_empty()) and waited < 900:
		await get_tree().create_timer(0.1).timeout
		waited += 1
	check(first[0].get("ok", false) and first[1].get("ok", false), "two concurrent first calls both answer", first)
	check(sign_ins == 1, "and share one sign-in", sign_ins)
	var say := String(first[0].get("say", ""))
	check(say.to_lower().contains("meow"), "the reply follows the released playbook", say)
	check(first[0].get("usage", {}).get("balanceCredits", 0) == -1, "the developer's balance is not in the reply", first[0].get("usage"))
	check(UmicatAI.steam_id().length() == 17, "the SDK knows the player's SteamID", UmicatAI.steam_id())

	# A task: the prompt is in the AI service project, the game sends a name and values.
	var t := await UmicatAI.task("mood", {"said": "Give me your gold or else.", "loud": "shouting"})
	check(t.ok and String(t.get("text", "")) in ["friendly", "hostile"], "a released task answers with one of its choices", t)
	t = await UmicatAI.task("mood", {"said": "hi", "loud": "whispering"})
	check(not t.ok and t.error.status == 400 and String(t.error.message).contains("\"loud\" must be one of"), "a value that does not fit is refused, naming the variable", t)
	t = await UmicatAI.task("no_such_task", {})
	check(not t.ok and t.error.status == 404, "a task that is not in the release is a 404", t)

	# A prompt written in the game: a released game is refused unless the owner allowed it.
	var c := await UmicatAI.complete({"prompt": "Reply with the single word: ready"})
	check(not c.ok and c.error.status == 403 and String(c.error.message).contains("does not accept prompts written in the game"), "complete from a released game is refused by default", c)

	# A token the server no longer accepts: one fresh ticket, one retry, and the caller never sees it.
	UmicatAI._token = "not-a-token"
	var r := await UmicatAI.act({"playbook": "suspect"})
	check(r.ok, "a refused token is replaced and the call retried", r)
	check(sign_ins == 2, "with exactly one new sign-in", sign_ins)

	r = await UmicatAI.act({"playbook": "ghost"})
	check(not r.ok and r.error.code == "not_found" and String(r.error.message).contains("ghost"), "a playbook not in the release is not_found, naming it", r)

	var saved_timeout := UmicatAI.timeout_sec
	UmicatAI.timeout_sec = 0.01
	r = await UmicatAI.act({"playbook": "suspect"})
	check(not r.ok and r.error.code == "timeout", "a slow answer is a timeout", r)
	UmicatAI.timeout_sec = saved_timeout

	var saved_base := UmicatAI.base_url
	UmicatAI.base_url = "http://127.0.0.1:9"
	r = await UmicatAI.act({"playbook": "suspect"})
	check(not r.ok and r.error.code == "network", "an unreachable server is a network error", r)
	UmicatAI.base_url = saved_base

	var saved_id := UmicatAI.project_id
	UmicatAI.configure("")
	r = await UmicatAI.act({"playbook": "suspect"})
	check(not r.ok and r.error.code == "not_configured", "no project id is not_configured", r)
	UmicatAI.configure(saved_id)


func phase_fake_as_player() -> void:
	UmicatAI.fake_replies = true
	var r := await UmicatAI.act({"playbook": "suspect"})
	check(not r.ok and r.error.code == "bad_request" and String(r.error.message).contains("developer session"), "a Steam session cannot ask for fake replies", r)


func phase_b() -> void:
	await phase_fake_as_player()
	UmicatAI.fake_replies = false
	# The driver set this player's daily cap below what phase a already spent.
	var r := await UmicatAI.act({"playbook": "suspect"})
	check(not r.ok and r.error.code == "limited" and String(r.error.message).contains("daily"), "the per-player daily cap is `limited`", r)


func phase_dev() -> void:
	# UMICAT_DEV_TOKEN is set and Steam is never initialised: the developer path.
	# The driver has written a DRAFT of "suspect" that says "woof"; the release says "meow".
	check(OS.has_feature("editor"), "running on an editor build (the only place a dev token is read)")
	var ask := {"playbook": "suspect", "history": [{"from": "player", "text": "Who are you?"}]}
	var r := await UmicatAI.act(ask)
	check(r.ok and String(r.get("say", "")).to_lower().contains("woof"), "a dev session calls the DRAFT by default, without Steam", r)
	check(UmicatAI.is_dev_session() and UmicatAI.steam_id().begins_with("dev:"), "and is marked as the developer", UmicatAI.steam_id())

	UmicatAI.use_drafts = false
	r = await UmicatAI.act(ask)
	check(r.ok and String(r.get("say", "")).to_lower().contains("meow"), "use_drafts = false calls the release", r)
	UmicatAI.use_drafts = true

	UmicatAI.fake_replies = true
	var with_action := ask.duplicate()
	with_action["actions"] = [{"name": "accuse", "args": {"who": "string", "certainty": "number"}},
		{"name": "set_mood", "required": true, "args": {"trust": {"type": "integer", "min": 0, "max": 100}, "emotion": {"enum": ["CALM", "ANGRY"]}}}]
	r = await UmicatAI.act(with_action)
	check(r.ok and String(r.get("say", "")).begins_with("[fake reply · suspect (draft)]"), "fake_replies answers without a model", r)
	check(r.ok and r.get("usage", {}).get("model") == "fake", "and says it was fake", r.get("usage"))
	var acts: Array = r.get("do", [])
	check(acts.size() == 1 and acts[0].name == "accuse" and acts[0].args.certainty == 1, "with the declared action and example arguments", acts)
	check(r.get("missing", []) == ["set_mood"] and not r.has("rejected"), "a required action it did not call comes back under missing", r)
	# Memory (0.5.0): a fact written by the game, then a turn that reads and stores.
	var mw := await UmicatAI.memory_write("npc:mira", "The player saved the cat.")
	check(mw.ok, "memory_write stores a fact", mw)
	var mem_ask := ask.duplicate()
	mem_ask["memory"] = {"key": "npc:mira", "read": {"maxChars": 4000}, "write": true}
	r = await UmicatAI.act(mem_ask)
	check(r.ok and int(r.get("memory", {}).get("attachedChars", 0)) > 0 and r.memory.stored == true,
		"act reads the memory and stores the turn", r.get("memory"))
	var ml := await UmicatAI.memory_list()
	check(ml.ok and ml.memories.size() == 1 and ml.memories[0].key == "npc:mira" and int(ml.memories[0].entries) == 2,
		"memory_list names it, with the fact and the turn", ml)
	var mr := await UmicatAI.memory_read("npc:mira")
	check(mr.ok and mr.entries.size() == 2 and mr.entries[0].kind == "fact", "memory_read returns them oldest first", mr)
	var mc := await UmicatAI.memory_clear("npc:mira")
	check(mc.ok and (await UmicatAI.memory_list()).memories.is_empty(), "memory_clear forgets it", mc)
	var bad := await UmicatAI.memory_write("has space", "x")
	check(not bad.ok and bad.error.status == 400, "a bad key is a 400", bad)
	var c := await UmicatAI.complete({"prompt": "Name three suspects"})
	check(c.ok and String(c.get("text", "")).begins_with("[fake completion]"), "fake completions too — a developer may always send a prompt", c)
	# The DRAFT task (unreleased): use_drafts covers tasks as it covers playbooks.
	var t := await UmicatAI.task("draft_only", {"word": "x"})
	check(t.ok and String(t.get("text", "")) == "[fake reply for task draft_only]", "a draft task is callable from the editor", t)
	t = await UmicatAI.task("draft_only", {"word": "this is far too long"})
	check(not t.ok and t.error.status == 400 and String(t.error.message).contains("at most 5 characters"), "and checks its variables like a released one", t)
	UmicatAI.fake_replies = false


func phase_dev_bad() -> void:
	var r := await UmicatAI.act({"playbook": "suspect"})
	check(not r.ok and r.error.code == "unauthorized", "a bad developer token is unauthorized, not a Steam fallback", r)
