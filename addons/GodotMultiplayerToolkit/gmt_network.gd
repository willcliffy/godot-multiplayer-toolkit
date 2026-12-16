@icon("res://addons/GodotMultiplayerToolkit/icons/gmt_icon.svg")
extends Node
class_name GMTNetwork
## Unified client, listen-server ("Host"), and dedicated-server network manager.
## Supports ENet (native UDP) and WebSocket (Web exports & HTTPS reverse proxies).

enum Transport { ENET, WEBSOCKET }
enum Role { OFFLINE, CLIENT, LISTEN_SERVER, DEDICATED_SERVER }
enum ConnectionState { DISCONNECTED, CONNECTING, CONNECTED, HOSTING }

signal server_started(port: int)
signal server_stopped()
signal player_joined(peer_id: int)
signal player_left(peer_id: int)
signal connected_to_server(peer_id: int)
signal connection_failed(error: Error, reason: String)
signal disconnected_from_server(reason: String)
signal state_changed(new_state: ConnectionState)

## Transport protocol used when starting a server or connecting as a client.
@export var transport: Transport = Transport.WEBSOCKET
## Default server host or URL used by `start_client()` when no address is passed.
@export var default_host: String = GMTConfig.DEFAULT_HOST
## Default TCP/UDP port used when no port or CLI/env override is supplied.
@export_range(1, 65535) var default_port: int = GMTConfig.DEFAULT_PORT
## Maximum simultaneous remote clients accepted by a server.
@export_range(1, 4095) var max_clients: int = GMTConfig.DEFAULT_MAX_CLIENTS
## Automatically starts as a dedicated server when `GMTConfig.is_dedicated_server()` is true.
@export var auto_start_dedicated_server: bool = true
## Optional path appended when constructing `ws://host:port<path>` URLs (e.g. "/ws").
@export var websocket_path: String = ""

var role: Role = Role.OFFLINE
var state: ConnectionState = ConnectionState.DISCONNECTED
var active_port: int = 0
var active_address: String = ""

var _signals_connected: bool = false


func _ready() -> void:
	var override_transport := GMTConfig.get_transport_override()
	if override_transport == "enet":
		transport = Transport.ENET
	elif override_transport == "websocket":
		transport = Transport.WEBSOCKET

	if auto_start_dedicated_server and GMTConfig.is_dedicated_server():
		start_dedicated_server()


func _exit_tree() -> void:
	shutdown()


## Starts a headless/dedicated server (no local player peer 1).
func start_dedicated_server(port: int = -1, transport_override: int = -1) -> Error:
	return _start_server(Role.DEDICATED_SERVER, port, transport_override)


## Starts a listen server ("Host + Play"), emitting `player_joined(1)` for the local host.
func start_host(port: int = -1, transport_override: int = -1) -> Error:
	return _start_server(Role.LISTEN_SERVER, port, transport_override)


## Connects to a server as a client. Cleans up any active session first.
func start_client(address: String = "", port: int = -1, transport_override: int = -1) -> Error:
	shutdown()

	var chosen_transport := _resolve_transport(transport_override)
	var resolved_port := GMTConfig.get_port(default_port) if port <= 0 else clampi(port, 1, 65535)
	var target := address.strip_edges()

	if GMTConfig.is_local_server_override():
		target = "127.0.0.1"
		resolved_port = GMTConfig.get_port(default_port)
	elif target.is_empty():
		target = GMTConfig.get_host(default_host)

	var peer: MultiplayerPeer
	var resolved_address := ""
	var err: Error = OK

	if chosen_transport == Transport.ENET:
		if OS.has_feature("web"):
			var reason := "ENet UDP is unavailable in Web exports; use WebSocket."
			push_error("[GMTNetwork] " + reason)
			connection_failed.emit(ERR_UNAVAILABLE, reason)
			return ERR_UNAVAILABLE

		var parsed := _parse_host_port(target, resolved_port)
		var host: String = parsed.host
		var target_port: int = parsed.port
		if host.is_empty():
			var reason := "Invalid host address for ENet client."
			push_error("[GMTNetwork] " + reason)
			connection_failed.emit(ERR_INVALID_PARAMETER, reason)
			return ERR_INVALID_PARAMETER

		var enet := ENetMultiplayerPeer.new()
		err = enet.create_client(host, target_port)
		if err != OK:
			var reason := "ENet create_client failed (%s)." % error_string(err)
			push_error("[GMTNetwork] " + reason)
			connection_failed.emit(err, reason)
			return err
		peer = enet
		resolved_address = "%s:%d" % [host, target_port]
	else:
		var url := _build_websocket_url(target, resolved_port)
		if url.is_empty():
			var reason := "Invalid WebSocket server URL."
			push_error("[GMTNetwork] " + reason)
			connection_failed.emit(ERR_INVALID_PARAMETER, reason)
			return ERR_INVALID_PARAMETER

		var ws := WebSocketMultiplayerPeer.new()
		err = ws.create_client(url)
		if err != OK:
			var reason := "WebSocket create_client failed (%s)." % error_string(err)
			push_error("[GMTNetwork] " + reason)
			connection_failed.emit(err, reason)
			return err
		peer = ws
		resolved_address = url

	_connect_multiplayer_signals()
	role = Role.CLIENT
	active_port = resolved_port
	active_address = resolved_address
	multiplayer.multiplayer_peer = peer
	_set_state(ConnectionState.CONNECTING)
	return OK


## Idempotently shuts down any active peer, disconnects signals, and restores OfflineMultiplayerPeer.
func shutdown() -> void:
	var was_hosting := is_server() and state == ConnectionState.HOSTING
	_disconnect_multiplayer_signals()

	var current_peer := multiplayer.multiplayer_peer
	if current_peer != null and not (current_peer is OfflineMultiplayerPeer):
		current_peer.close()
	if not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer):
		multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()

	role = Role.OFFLINE
	active_port = 0
	active_address = ""
	if state != ConnectionState.DISCONNECTED:
		_set_state(ConnectionState.DISCONNECTED)
	if was_hosting:
		server_stopped.emit()


func is_server() -> bool:
	return role == Role.LISTEN_SERVER or role == Role.DEDICATED_SERVER


func is_dedicated_server() -> bool:
	return role == Role.DEDICATED_SERVER


func is_host() -> bool:
	return role == Role.LISTEN_SERVER


func is_client() -> bool:
	return role == Role.CLIENT


func is_online() -> bool:
	return state == ConnectionState.CONNECTED or state == ConnectionState.HOSTING


func get_peer_id() -> int:
	if multiplayer.multiplayer_peer == null:
		return 0
	return multiplayer.get_unique_id()


func get_connected_peers() -> PackedInt32Array:
	if not is_online():
		return PackedInt32Array()
	return multiplayer.get_peers()


func _start_server(server_role: Role, port: int, transport_override: int) -> Error:
	shutdown()

	var chosen_transport := _resolve_transport(transport_override)
	if chosen_transport == Transport.ENET and OS.has_feature("web"):
		var reason := "ENet server cannot run inside Web exports; use WebSocket."
		push_error("[GMTNetwork] " + reason)
		connection_failed.emit(ERR_UNAVAILABLE, reason)
		return ERR_UNAVAILABLE

	var resolved_port := GMTConfig.get_port(default_port) if port <= 0 else clampi(port, 1, 65535)
	var peer: MultiplayerPeer
	var err: Error = OK

	if chosen_transport == Transport.ENET:
		var enet := ENetMultiplayerPeer.new()
		err = enet.create_server(resolved_port, max_clients)
		if err != OK:
			push_error("[GMTNetwork] ENet create_server failed on port %d: %s" % [resolved_port, error_string(err)])
			connection_failed.emit(err, "Failed to bind ENet server on port %d." % resolved_port)
			return err
		peer = enet
	else:
		var ws := WebSocketMultiplayerPeer.new()
		err = ws.create_server(resolved_port)
		if err != OK:
			push_error("[GMTNetwork] WebSocket create_server failed on port %d: %s" % [resolved_port, error_string(err)])
			connection_failed.emit(err, "Failed to bind WebSocket server on port %d." % resolved_port)
			return err
		peer = ws

	_connect_multiplayer_signals()
	role = server_role
	active_port = resolved_port
	active_address = "0.0.0.0:%d" % resolved_port
	multiplayer.multiplayer_peer = peer
	_set_state(ConnectionState.HOSTING)
	server_started.emit(resolved_port)

	if server_role == Role.LISTEN_SERVER:
		# Godot does not emit peer_connected for the host's own peer ID (1).
		player_joined.emit(1)

	return OK


func _resolve_transport(transport_override: int) -> Transport:
	if transport_override == Transport.ENET or transport_override == Transport.WEBSOCKET:
		return transport_override as Transport
	return transport


func _parse_host_port(raw: String, fallback_port: int) -> Dictionary:
	var cleaned := raw.strip_edges()
	for scheme in ["ws://", "wss://", "http://", "https://"]:
		if cleaned.begins_with(scheme):
			cleaned = cleaned.substr(scheme.length())
			break
	var slash_idx := cleaned.find("/")
	if slash_idx != -1:
		cleaned = cleaned.substr(0, slash_idx)

	var colon_idx := cleaned.rfind(":")
	if colon_idx > 0 and cleaned.find("]") == -1:
		var host_part := cleaned.substr(0, colon_idx)
		var port_part := cleaned.substr(colon_idx + 1)
		if port_part.is_valid_int():
			var parsed_port := port_part.to_int()
			if parsed_port >= 1 and parsed_port <= 65535:
				return {"host": host_part, "port": parsed_port}
	return {"host": cleaned, "port": fallback_port}


func _build_websocket_url(raw: String, fallback_port: int) -> String:
	var trimmed := raw.strip_edges()
	if trimmed.is_empty():
		return ""
	if trimmed.begins_with("ws://") or trimmed.begins_with("wss://"):
		return trimmed
	var parsed := _parse_host_port(trimmed, fallback_port)
	var host: String = parsed.host
	if host.is_empty():
		return ""
	var path := websocket_path.strip_edges()
	if not path.is_empty() and not path.begins_with("/"):
		path = "/" + path
	return "ws://%s:%d%s" % [host, parsed.port, path]


func _connect_multiplayer_signals() -> void:
	if _signals_connected:
		return
	if not multiplayer.peer_connected.is_connected(_on_peer_connected):
		multiplayer.peer_connected.connect(_on_peer_connected)
	if not multiplayer.peer_disconnected.is_connected(_on_peer_disconnected):
		multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	if not multiplayer.connected_to_server.is_connected(_on_connected_to_server):
		multiplayer.connected_to_server.connect(_on_connected_to_server)
	if not multiplayer.connection_failed.is_connected(_on_connection_failed):
		multiplayer.connection_failed.connect(_on_connection_failed)
	if not multiplayer.server_disconnected.is_connected(_on_server_disconnected):
		multiplayer.server_disconnected.connect(_on_server_disconnected)
	_signals_connected = true


func _disconnect_multiplayer_signals() -> void:
	if not _signals_connected:
		return
	if multiplayer.peer_connected.is_connected(_on_peer_connected):
		multiplayer.peer_connected.disconnect(_on_peer_connected)
	if multiplayer.peer_disconnected.is_connected(_on_peer_disconnected):
		multiplayer.peer_disconnected.disconnect(_on_peer_disconnected)
	if multiplayer.connected_to_server.is_connected(_on_connected_to_server):
		multiplayer.connected_to_server.disconnect(_on_connected_to_server)
	if multiplayer.connection_failed.is_connected(_on_connection_failed):
		multiplayer.connection_failed.disconnect(_on_connection_failed)
	if multiplayer.server_disconnected.is_connected(_on_server_disconnected):
		multiplayer.server_disconnected.disconnect(_on_server_disconnected)
	_signals_connected = false


func _on_peer_connected(peer_id: int) -> void:
	if is_server():
		player_joined.emit(peer_id)


func _on_peer_disconnected(peer_id: int) -> void:
	if is_server():
		player_left.emit(peer_id)


func _on_connected_to_server() -> void:
	_set_state(ConnectionState.CONNECTED)
	connected_to_server.emit(get_peer_id())


func _on_connection_failed() -> void:
	shutdown()
	connection_failed.emit(ERR_CANT_CONNECT, "Could not connect to server.")


func _on_server_disconnected() -> void:
	shutdown()
	disconnected_from_server.emit("Server closed the connection.")


func _set_state(new_state: ConnectionState) -> void:
	if state != new_state:
		state = new_state
		state_changed.emit(new_state)
