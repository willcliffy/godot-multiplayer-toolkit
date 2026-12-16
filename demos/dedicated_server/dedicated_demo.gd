extends Node

const PALETTE: Array[Color] = [
	Color(0.22, 0.74, 0.97),
	Color(0.29, 0.87, 0.50),
	Color(0.98, 0.75, 0.14),
	Color(0.97, 0.44, 0.44),
	Color(0.75, 0.52, 0.99),
	Color(0.98, 0.57, 0.24),
]

@onready var _network: GMTNetwork = $GMTNetwork
@onready var _roster: GMTPlayerRoster = $GMTPlayerRoster
@onready var _spawner: GMTPlayerSpawner = $World/GMTSpawner
@onready var _players_root: Node3D = $World/Players
@onready var _ui_backdrop: CenterContainer = $DemoUI/Backdrop
@onready var _connection_panel: GMTConnectionPanel = $DemoUI/Backdrop/GMTConnectionPanel
@onready var _hud: PanelContainer = $DemoUI/HUD
@onready var _hud_status: Label = %HudStatusLabel
@onready var _peers_label: Label = %PeersLabel
@onready var _disconnect_button: Button = %HudDisconnectButton
@onready var _back_button: Button = %BackButton


func _ready() -> void:
	_spawner.connect_to_network(_network)
	_connection_panel.bind_network(_network)

	_network.server_started.connect(_on_server_started)
	_network.server_stopped.connect(_on_session_ended)
	_network.connected_to_server.connect(_on_connected_to_server)
	_network.connection_failed.connect(_on_connection_failed)
	_network.disconnected_from_server.connect(_on_disconnected_from_server)

	_roster.player_info_updated.connect(_on_player_info_updated)
	_roster.player_removed.connect(_on_roster_changed)
	_players_root.child_entered_tree.connect(_on_player_node_added)

	_disconnect_button.pressed.connect(_on_disconnect_pressed)
	_back_button.pressed.connect(_on_back_pressed)

	if GMTConfig.is_dedicated_server() or _network.is_dedicated_server():
		$DemoUI.hide()
	else:
		_hud.hide()
		_ui_backdrop.show()
		_refresh_hud()


func _apply_local_profile(peer_id: int) -> void:
	var chosen_name := _connection_panel.get_player_name()
	if chosen_name.is_empty():
		chosen_name = "Host" if peer_id == 1 else "Player %d" % peer_id
	var color := PALETTE[abs(peer_id) % PALETTE.size()]
	_roster.set_local_profile(chosen_name, color, true)


func _on_server_started(port: int) -> void:
	if _network.is_dedicated_server():
		$DemoUI.hide()
		return
	_apply_local_profile(1)
	_ui_backdrop.hide()
	_hud.show()
	_hud_status.text = "Hosting on port %d (%s)" % [
		port,
		"ENet" if _network.transport == GMTNetwork.Transport.ENET else "WebSocket",
	]
	_refresh_hud()


func _on_connected_to_server(peer_id: int) -> void:
	_apply_local_profile(peer_id)
	_ui_backdrop.hide()
	_hud.show()
	_hud_status.text = "Connected as Peer %d" % peer_id
	_refresh_hud()


func _on_connection_failed(_error: Error, _reason: String) -> void:
	_hud.hide()
	_ui_backdrop.show()


func _on_disconnected_from_server(_reason: String) -> void:
	_roster.clear_local_player()
	_hud.hide()
	_ui_backdrop.show()
	_refresh_hud()


func _on_session_ended() -> void:
	_roster.clear_local_player()
	_roster.clear()
	_hud.hide()
	if not GMTConfig.is_dedicated_server():
		_ui_backdrop.show()
	_refresh_hud()


func _on_player_info_updated(peer_id: int, info: Dictionary) -> void:
	_apply_profile_to_node(peer_id, info)
	_refresh_hud()


func _on_roster_changed(_peer_id: int) -> void:
	_refresh_hud()


func _on_player_node_added(node: Node) -> void:
	if not node.name.begins_with("Player_"):
		return
	var raw_id := node.name.trim_prefix("Player_")
	if raw_id.is_valid_int():
		var peer_id := raw_id.to_int()
		var info := _roster.get_player_info(peer_id)
		if not info.is_empty():
			_apply_profile_to_node.call_deferred(peer_id, info)


func _apply_profile_to_node(peer_id: int, info: Dictionary) -> void:
	var node := _players_root.get_node_or_null("Player_%d" % peer_id)
	if node != null and node.has_method("apply_profile"):
		node.apply_profile(
			str(info.get("display_name", "Player %d" % peer_id)),
			info.get("color", Color.WHITE)
		)


func _refresh_hud() -> void:
	var lines: Array[String] = []
	var all_players := _roster.get_all_players()
	for id in all_players.keys():
		lines.append("• %s (id %d)" % [_roster.get_display_name(int(id)), int(id)])
	_peers_label.text = "Players:\n" + ("\n".join(lines) if not lines.is_empty() else "(none)")


func _on_disconnect_pressed() -> void:
	_network.shutdown()
	_on_session_ended()


func _on_back_pressed() -> void:
	_network.shutdown()
	get_tree().change_scene_to_file("res://demos/launcher.tscn")
