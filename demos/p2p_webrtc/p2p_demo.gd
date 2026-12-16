extends Node

const CHARACTER_SCENE: PackedScene = preload("res://demos/shared/character.tscn")

const PALETTE: Array[Color] = [
	Color(0.22, 0.74, 0.97),
	Color(0.29, 0.87, 0.50),
	Color(0.98, 0.75, 0.14),
	Color(0.97, 0.44, 0.44),
	Color(0.75, 0.52, 0.99),
	Color(0.98, 0.57, 0.24),
]

@onready var _session: GMTP2PSession = $GMTP2PSession
@onready var _roster: GMTPlayerRoster = $GMTPlayerRoster
@onready var _players_root: Node3D = $World/Players
@onready var _lobby_backdrop: CenterContainer = $DemoUI/LobbyBackdrop
@onready var _signal_input: LineEdit = %SignalUrlInput
@onready var _invite_input: LineEdit = %InviteInput
@onready var _name_input: LineEdit = %PlayerNameInput
@onready var _room_code_input: LineEdit = %RoomCodeInput
@onready var _create_button: Button = %CreateRoomButton
@onready var _join_button: Button = %JoinRoomButton
@onready var _lobby_status: Label = %LobbyStatusLabel
@onready var _hud: PanelContainer = $DemoUI/HUD
@onready var _hud_room_label: Label = %HudRoomLabel
@onready var _hud_status_label: Label = %HudStatusLabel
@onready var _hud_peers_label: Label = %HudPeersLabel
@onready var _copy_code_button: Button = %CopyCodeButton
@onready var _leave_button: Button = %LeaveRoomButton
@onready var _back_button: Button = %BackButton


func _ready() -> void:
	if OS.has_feature("web"):
		_signal_input.text = ""
		_signal_input.placeholder_text = "Auto (same-origin /signal)"
	else:
		var env_url := OS.get_environment("GMT_SIGNAL_URL").strip_edges()
		_signal_input.text = env_url if not env_url.is_empty() else "ws://127.0.0.1:8080/signal"

	_session.status_changed.connect(_on_status_changed)
	_session.room_joined.connect(_on_room_joined)
	_session.peer_ready.connect(_on_peer_ready)
	_session.peer_left.connect(_on_peer_left)
	_session.room_error.connect(_on_room_error)
	_session.room_closed.connect(_on_room_closed)

	_roster.player_info_updated.connect(_on_player_info_updated)
	_roster.player_removed.connect(_on_roster_changed)

	_create_button.pressed.connect(_on_create_pressed)
	_join_button.pressed.connect(_on_join_pressed)
	_room_code_input.text_submitted.connect(func(_text: String) -> void: _on_join_pressed())
	_copy_code_button.pressed.connect(_on_copy_code_pressed)
	_leave_button.pressed.connect(_on_leave_pressed)
	_back_button.pressed.connect(_on_back_pressed)

	_hud.hide()
	_lobby_backdrop.show()


func _on_create_pressed() -> void:
	_set_controls_busy(true)
	_session.create_room(_signal_input.text.strip_edges(), _invite_input.text.strip_edges())


func _on_join_pressed() -> void:
	_set_controls_busy(true)
	_session.join_room(
		_room_code_input.text.strip_edges(),
		_signal_input.text.strip_edges(),
		_invite_input.text.strip_edges()
	)


func _on_copy_code_pressed() -> void:
	DisplayServer.clipboard_set(_session.get_room_code())
	_hud_status_label.text = "Copied code: " + _session.get_room_code()


func _on_leave_pressed() -> void:
	_session.leave_room("Left room.")


func _on_back_pressed() -> void:
	_session.leave_room("")
	get_tree().change_scene_to_file("res://demos/launcher.tscn")


func _on_status_changed(status_text: String) -> void:
	_lobby_status.text = status_text
	_hud_status_label.text = status_text


func _on_room_joined(room_code: String, peer_id: int, _existing_peers: PackedInt32Array) -> void:
	_lobby_backdrop.hide()
	_hud.show()
	_hud_room_label.text = "Room Code: %s  (You: Peer %d)" % [room_code, peer_id]

	_spawn_character(peer_id, true)
	var chosen_name := _name_input.text.strip_edges()
	if chosen_name.is_empty():
		chosen_name = "Peer %d" % peer_id
	var color := PALETTE[abs(peer_id) % PALETTE.size()]
	_roster.set_local_profile(chosen_name, color, true)
	_refresh_peers_hud()


func _on_peer_ready(remote_id: int) -> void:
	_spawn_character(remote_id, false)
	_roster.register_local_peer()
	_rpc_peer_sync_ready.rpc_id(remote_id)
	_refresh_peers_hud()


func _on_peer_left(remote_id: int) -> void:
	var local_node := _players_root.get_node_or_null("Player_%d" % _session.get_peer_id())
	if local_node != null and local_node.has_method("set_sync_visibility_for"):
		local_node.set_sync_visibility_for(remote_id, false)

	var remote_node := _players_root.get_node_or_null("Player_%d" % remote_id)
	if remote_node != null:
		remote_node.queue_free()
	_refresh_peers_hud()


func _on_room_error(_code: String, message: String) -> void:
	_set_controls_busy(false)
	_lobby_status.text = message
	if not _session.is_in_room():
		_hud.hide()
		_lobby_backdrop.show()


func _on_room_closed(reason: String) -> void:
	_set_controls_busy(false)
	_roster.clear_local_player()
	_roster.clear()
	for child in _players_root.get_children():
		child.queue_free()
	_hud.hide()
	_lobby_backdrop.show()
	if not reason.is_empty():
		_lobby_status.text = reason


func _on_player_info_updated(peer_id: int, info: Dictionary) -> void:
	_apply_profile_to_node(peer_id, info)
	_refresh_peers_hud()


func _on_roster_changed(_peer_id: int) -> void:
	_refresh_peers_hud()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_peer_sync_ready() -> void:
	var remote_id := multiplayer.get_remote_sender_id()
	if remote_id <= 0:
		return
	var local_node := _players_root.get_node_or_null("Player_%d" % _session.get_peer_id())
	if local_node != null and local_node.has_method("set_sync_visibility_for"):
		local_node.set_sync_visibility_for(remote_id, true)


func _spawn_character(peer_id: int, is_local: bool) -> void:
	var node_name := "Player_%d" % peer_id
	if _players_root.has_node(node_name):
		return
	var player := CHARACTER_SCENE.instantiate()
	player.name = node_name
	var slot := peer_id % 8
	var angle := slot * (PI / 4.0)
	player.position = Vector3(5.0 * cos(angle), 1.0, 5.0 * sin(angle))
	# Authority must be set before adding to the scene tree.
	player.set_multiplayer_authority(peer_id)
	_players_root.add_child(player)
	if is_local and player.has_method("set_sync_public_visibility"):
		player.set_sync_public_visibility(false)
	var info := _roster.get_player_info(peer_id)
	if not info.is_empty():
		_apply_profile_to_node(peer_id, info)


func _apply_profile_to_node(peer_id: int, info: Dictionary) -> void:
	var node := _players_root.get_node_or_null("Player_%d" % peer_id)
	if node != null and node.has_method("apply_profile"):
		node.apply_profile(
			str(info.get("display_name", "Peer %d" % peer_id)),
			info.get("color", Color.WHITE)
		)


func _refresh_peers_hud() -> void:
	var lines: Array[String] = []
	var local_id := _session.get_peer_id()
	if local_id != 0:
		lines.append("• %s (you, id %d)" % [_roster.get_display_name(local_id), local_id])
	for id in _session.get_ready_peers():
		var host_tag := " [host]" if id == _session.get_deterministic_host_id() else ""
		lines.append("• %s (id %d)%s" % [_roster.get_display_name(id), id, host_tag])
	_hud_peers_label.text = "Mesh Peers:\n" + ("\n".join(lines) if not lines.is_empty() else "(none)")


func _set_controls_busy(busy: bool) -> void:
	_create_button.disabled = busy
	_join_button.disabled = busy
