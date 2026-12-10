@tool
extends EditorPlugin
## Enabling the plugin registers the `UmicatAI` autoload; disabling removes it.

const AUTOLOAD := "UmicatAI"


func _enable_plugin() -> void:
	add_autoload_singleton(AUTOLOAD, "res://addons/umicat_ai/umicat_ai.gd")


func _disable_plugin() -> void:
	remove_autoload_singleton(AUTOLOAD)
