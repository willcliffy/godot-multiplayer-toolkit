extends Control

@onready var _dedicated_button: Button = %DedicatedButton
@onready var _p2p_button: Button = %P2PButton


func _ready() -> void:
	if GMTConfig.is_dedicated_server():
		get_tree().change_scene_to_file.call_deferred("res://demos/dedicated_server/dedicated_demo.tscn")
		return

	_dedicated_button.pressed.connect(
		func() -> void:
			get_tree().change_scene_to_file("res://demos/dedicated_server/dedicated_demo.tscn")
	)
	_p2p_button.pressed.connect(
		func() -> void:
			get_tree().change_scene_to_file("res://demos/p2p_webrtc/p2p_demo.tscn")
	)
