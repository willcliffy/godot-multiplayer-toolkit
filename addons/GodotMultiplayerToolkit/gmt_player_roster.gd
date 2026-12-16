@icon("res://addons/GodotMultiplayerToolkit/icons/gmt_icon.svg")
extends Node
class_name GMTPlayerRoster
## Lightweight synced player metadata registry (display name, color, ready state, custom dict).
## Works in both client-server (dedicated/listen) and WebRTC P2P mesh topologies.

signal player_info_updated(peer_id: int, info: Dictionary)
signal player_removed(peer_id: int)
signal all_players_ready_changed(all_ready: bool)

@export_range(1, 64) var max_name_length: int = 32
@export var default_name_prefix: String = "Player"

var _players: Dictionary = {}
var _local_info: Dictionary = {
	"display_name": "",
	"color": Color.WHITE,
	"ready": false,
	"custom": {},
}
var _has_local_player: bool = false
var _last_all_ready: bool = false
var _signals_connected: bool = false


func _ready() -> void:
	_connect_signals()


func _exit_tree() -> void:
	_disconnect_signals()


## Updates the local player's metadata and broadcasts it if connected.
func set_local_profile(
	display_name: String,
	color: Color = Color.WHITE,
	ready: bool = false,
	custom: Dictionary = {}
) -> void:
	_local_info = _sanitize_info({
		"display_name": display_name,
		"color": color,
		"ready": ready,
		"custom": custom,
	})
	_has_local_player = true
	if _is_network_connected():
		register_local_peer()


## Updates only the local player's ready state and broadcasts if connected.
func set_local_ready(ready: bool) -> void:
	_local_info["ready"] = ready
	_has_local_player = true
	if _is_network_connected():
		register_local_peer()


## Registers and broadcasts `_local_info` under the local multiplayer unique ID.
## Skips dedicated server instances (peer 1 has no human player).
func register_local_peer() -> void:
	if GMTConfig.is_dedicated_server():
		return
	var peer := multiplayer.multiplayer_peer
	if peer == null or peer is OfflineMultiplayerPeer:
		return
	var local_id := multiplayer.get_unique_id()
	if local_id <= 0:
		return

	_has_local_player = true
	var info := _local_info.duplicate(true)
	if str(info.get("display_name", "")).is_empty():
		info["display_name"] = "%s %d" % [default_name_prefix, local_id]
	_players[local_id] = info
	player_info_updated.emit(local_id, info.duplicate(true))
	_refresh_all_ready()

	if not multiplayer.get_peers().is_empty():
		_rpc_receive_player_info.rpc(_local_info)


## Removes local registration (for example when disconnecting).
func clear_local_player() -> void:
	_has_local_player = false


## Clears all tracked peer entries.
func clear() -> void:
	var existing_ids := _players.keys()
	_players.clear()
	for id in existing_ids:
		player_removed.emit(int(id))
	_refresh_all_ready()


func get_player_info(peer_id: int) -> Dictionary:
	if _players.has(peer_id):
		return (_players[peer_id] as Dictionary).duplicate(true)
	return {}


func get_display_name(peer_id: int) -> String:
	var info: Dictionary = _players.get(peer_id, {})
	var name_str := str(info.get("display_name", "")).strip_edges()
	if not name_str.is_empty():
		return name_str
	return "%s %d" % [default_name_prefix, peer_id]


func get_all_players() -> Dictionary:
	var copy: Dictionary = {}
	for peer_id in _players.keys():
		copy[peer_id] = (_players[peer_id] as Dictionary).duplicate(true)
	return copy


func is_all_ready() -> bool:
	if _players.is_empty():
		return false
	for peer_id in _players.keys():
		var info: Dictionary = _players[peer_id]
		if not bool(info.get("ready", false)):
			return false
	return true


@rpc("any_peer", "call_remote", "reliable")
func _rpc_receive_player_info(raw_info: Dictionary) -> void:
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var sanitized := _sanitize_info(raw_info)
	if str(sanitized["display_name"]).is_empty():
		sanitized["display_name"] = "%s %d" % [default_name_prefix, sender_id]
	_players[sender_id] = sanitized
	player_info_updated.emit(sender_id, sanitized.duplicate(true))
	_refresh_all_ready()


func _sanitize_info(raw: Dictionary) -> Dictionary:
	var raw_name := str(raw.get("display_name", "")).strip_edges()
	if raw_name.length() > max_name_length:
		raw_name = raw_name.substr(0, max_name_length)

	var raw_color: Variant = raw.get("color", Color.WHITE)
	var color: Color = raw_color if raw_color is Color else Color.WHITE

	var ready: bool = bool(raw.get("ready", false))

	var raw_custom: Variant = raw.get("custom", {})
	var custom: Dictionary = {}
	if raw_custom is Dictionary and raw_custom.size() <= 16:
		custom = raw_custom.duplicate(true)

	return {
		"display_name": raw_name,
		"color": color,
		"ready": ready,
		"custom": custom,
	}


func _is_network_connected() -> bool:
	var peer := multiplayer.multiplayer_peer
	if peer == null or peer is OfflineMultiplayerPeer:
		return false
	return peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED


func _connect_signals() -> void:
	if _signals_connected:
		return
	if not multiplayer.peer_connected.is_connected(_on_peer_connected):
		multiplayer.peer_connected.connect(_on_peer_connected)
	if not multiplayer.peer_disconnected.is_connected(_on_peer_disconnected):
		multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	if not multiplayer.connected_to_server.is_connected(_on_connected_to_server):
		multiplayer.connected_to_server.connect(_on_connected_to_server)
	if not multiplayer.server_disconnected.is_connected(_on_server_disconnected):
		multiplayer.server_disconnected.connect(_on_server_disconnected)
	_signals_connected = true


func _disconnect_signals() -> void:
	if not _signals_connected:
		return
	if multiplayer.peer_connected.is_connected(_on_peer_connected):
		multiplayer.peer_connected.disconnect(_on_peer_connected)
	if multiplayer.peer_disconnected.is_connected(_on_peer_disconnected):
		multiplayer.peer_disconnected.disconnect(_on_peer_disconnected)
	if multiplayer.connected_to_server.is_connected(_on_connected_to_server):
		multiplayer.connected_to_server.disconnect(_on_connected_to_server)
	if multiplayer.server_disconnected.is_connected(_on_server_disconnected):
		multiplayer.server_disconnected.disconnect(_on_server_disconnected)
	_signals_connected = false


func _on_peer_connected(remote_id: int) -> void:
	if _has_local_player and _is_network_connected():
		_rpc_receive_player_info.rpc_id(remote_id, _local_info)


func _on_peer_disconnected(remote_id: int) -> void:
	if _players.has(remote_id):
		_players.erase(remote_id)
		player_removed.emit(remote_id)
		_refresh_all_ready()


func _on_connected_to_server() -> void:
	if _has_local_player:
		register_local_peer()


func _on_server_disconnected() -> void:
	clear()


func _refresh_all_ready() -> void:
	var now_ready := is_all_ready()
	if now_ready != _last_all_ready:
		_last_all_ready = now_ready
		all_players_ready_changed.emit(now_ready)
