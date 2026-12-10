extends Control
## Type a line, the character answers. Set the project id (and run Steam) first:
##   UMICAT_PROJECT=<id> godot --path .    or edit PROJECT_ID below.

const PROJECT_ID := ""
const PLAYBOOK := "suspect"

var history: Array = []

@onready var log_label: RichTextLabel = $VBox/Log
@onready var input: LineEdit = $VBox/Row/Input
@onready var send: Button = $VBox/Row/Send


func _ready() -> void:
	var steam := Engine.get_singleton("Steam") if Engine.has_singleton("Steam") else null
	if steam != null:
		var init: Dictionary = steam.steamInitEx(0, false)  # 0: read steam_appid.txt
		if init.get("status", -1) != 0:
			_say("[color=orange]Steam did not start: %s[/color]" % init)
	var id := OS.get_environment("UMICAT_PROJECT") if PROJECT_ID == "" else PROJECT_ID
	UmicatAI.configure(id)
	send.pressed.connect(_on_send)
	input.text_submitted.connect(func(_t): _on_send())


func _on_send() -> void:
	var line := input.text.strip_edges()
	if line == "":
		return
	input.text = ""
	_say("[b]You:[/b] " + line)
	history.append({"from": "player", "text": line})
	send.disabled = true
	var r := await UmicatAI.act({"playbook": PLAYBOOK, "history": history})
	send.disabled = false
	if r.ok:
		history.append({"from": "npc", "text": r.say})
		_say("[b]%s:[/b] %s" % [PLAYBOOK, r.say])
	elif r.error.code in ["budget", "limited"]:
		_say("[i](The character is quiet for now.)[/i]")
	else:
		_say("[color=orange]%s: %s[/color]" % [r.error.code, r.error.message])


func _say(bbcode: String) -> void:
	log_label.append_text(bbcode + "\n")
