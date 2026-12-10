@tool
extends EditorPlugin
## Enabling the plugin registers the `UmicatAI` autoload; disabling removes it.
## It also adds Project → Tools → "umicat AI: Developer token…": paste a umicat
## access token once and games run from this editor sign in as you instead of
## through Steam. The token is kept in this machine's user:// for the project,
## never in the project folder, and an exported game never reads it.

const AUTOLOAD := "UmicatAI"
const MENU := "umicat AI: Developer token…"
const TOKEN_FILE := "user://umicat_dev_token"

var _dialog: ConfirmationDialog
var _field: LineEdit


func _enable_plugin() -> void:
	add_autoload_singleton(AUTOLOAD, "res://addons/umicat_ai/umicat_ai.gd")


func _disable_plugin() -> void:
	remove_autoload_singleton(AUTOLOAD)


func _enter_tree() -> void:
	add_tool_menu_item(MENU, _open)


func _exit_tree() -> void:
	remove_tool_menu_item(MENU)
	if _dialog:
		_dialog.queue_free()


func _open() -> void:
	if _dialog == null:
		_dialog = ConfirmationDialog.new()
		_dialog.title = "umicat AI — developer token"
		var box := VBoxContainer.new()
		var help := Label.new()
		help.text = "A umicat access token (umicat_pat_…). Games run from this editor\nsign in as you instead of through Steam. Leave empty to use Steam."
		box.add_child(help)
		_field = LineEdit.new()
		_field.secret = true
		_field.custom_minimum_size = Vector2(420, 0)
		box.add_child(_field)
		_dialog.add_child(box)
		_dialog.confirmed.connect(_save)
		EditorInterface.get_base_control().add_child(_dialog)
	_field.text = FileAccess.get_file_as_string(TOKEN_FILE).strip_edges() if FileAccess.file_exists(TOKEN_FILE) else ""
	_dialog.popup_centered()


func _save() -> void:
	var t := _field.text.strip_edges()
	if t == "":
		if FileAccess.file_exists(TOKEN_FILE):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(TOKEN_FILE))
		return
	var f := FileAccess.open(TOKEN_FILE, FileAccess.WRITE)
	f.store_string(t)
	f.close()
