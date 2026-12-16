@icon("res://addons/GodotMultiplayerToolkit/icons/gmt_icon.svg")
extends Node
class_name GMTP2PSession
## WebRTC P2P mesh session using WebSocket signaling and optional STUN/TURN relays.
## Wires directly into Godot's `WebRTCMultiplayerPeer` so `@rpc`, `MultiplayerSpawner`,
## and `MultiplayerSynchronizer` work across peers without a dedicated game server.

signal status_changed(status_text: String)
signal room_joined(room_code: String, peer_id: int, existing_peers: PackedInt32Array)
signal peer_joined(peer_id: int)
signal peer_ready(peer_id: int)
signal peer_left(peer_id: int)
signal room_error(code: String, message: String)
signal room_closed(reason: String)

const CONNECT_TIMEOUT_MS: int = 15000
const PEER_TIMEOUT_MS: int = 30000
const MAX_PENDING_CANDIDATES: int = 128
const MAX_INBOUND_SIZE: int = 65536
const MAX_PEER_ID: int = 2147483647
const ROOM_CODE_LENGTH: int = 8
const ROOM_ALPHABET: String = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
const TURN_URL_PATTERN: String = "^turns?:(?://)?[a-zA-Z0-9.-]+(?::([0-9]{1,5}))?(?:\\?transport=(?:udp|tcp|tls))?$"

class Negotiation:
	var connection: WebRTCPeerConnection
	var deadline: int = 0
	var attempt: int = 0
	var remote_description: bool = false
	var pending_candidates: Array[Dictionary] = []
	var ready: bool = false

## Fallback signaling WebSocket URL when `GMT_SIGNAL_URL` is unset (native builds).
## Web builds automatically derive `wss://<page-host>/signal` unless overridden.
@export var signaling_url: String = ""
## Optional invite token (overridden on Web by `#invite=<token>` or `GMT_INVITE_TOKEN`).
@export var invite_token: String = ""
## Optional STUN server URLs (e.g. `stun:stun.l.google.com:19302`) merged with TURN config.
@export var stun_servers: PackedStringArray = PackedStringArray()
@export_range(2, 32) var max_peers: int = 6
@export_range(1000, 60000) var connect_timeout_ms: int = CONNECT_TIMEOUT_MS
@export_range(1000, 120000) var peer_timeout_ms: int = PEER_TIMEOUT_MS
## When true, assigns `multiplayer.multiplayer_peer = mesh` on join and restores OfflineMultiplayerPeer on leave.
@export var assign_multiplayer_peer: bool = true

var mesh: WebRTCMultiplayerPeer

var _status: String = "Offline"
var _room_code: String = ""
var _peer_id: int = 0
var _socket: WebSocketPeer
var _closing_socket: WebSocketPeer
var _close_deadline: int = 0
var _request: Dictionary = {}
var _admission_deadline: int = 0
var _ice_config: Dictionary = {}
var _peers: Dictionary = {} # int -> Negotiation
var _next_attempt: int = 1
var _joining_mesh: bool = false
var _failed_members: Dictionary = {} # int -> bool


func _ready() -> void:
	set_process(false)


func _exit_tree() -> void:
	_finish("")


## Creates a new room on the signaling server and starts a WebRTC mesh.
func create_room(url_override: String = "", invite_override: String = "") -> void:
	_start(true, "", url_override, invite_override)


## Joins an existing 8-character room code (`A-Z`, `2-7`).
func join_room(code: String, url_override: String = "", invite_override: String = "") -> void:
	_start(false, code, url_override, invite_override)


## Leaves the active room and tears down WebRTC peers cleanly.
func leave_room(reason: String = "Left room.") -> void:
	if is_active():
		_finish(reason if _peer_id != 0 else "Room entry cancelled.")


func is_active() -> bool:
	return _socket != null


func is_in_room() -> bool:
	return _peer_id != 0 and mesh != null


func get_peer_id() -> int:
	return _peer_id


func get_room_code() -> String:
	return _room_code


func get_status() -> String:
	return _status


func is_peer_ready(id: int) -> bool:
	var negotiation := _peers.get(id) as Negotiation
	return negotiation != null and negotiation.ready and mesh != null and mesh.has_peer(id)


func get_ready_peers() -> PackedInt32Array:
	var ids := PackedInt32Array()
	for id in _peers.keys():
		if is_peer_ready(int(id)):
			ids.append(int(id))
	return ids


func get_peer_count() -> int:
	var count := 1 if _peer_id != 0 else 0
	for id in _peers.keys():
		if (_peers[id] as Negotiation).ready:
			count += 1
	return count


## Returns the lowest connected peer ID (including self), useful as a deterministic
## host election rule for peer-to-peer game state without a dedicated server.
func get_deterministic_host_id() -> int:
	if _peer_id == 0:
		return 0
	var lowest := _peer_id
	for id in get_ready_peers():
		if id < lowest:
			lowest = id
	return lowest


func is_deterministic_host() -> bool:
	return _peer_id != 0 and get_deterministic_host_id() == _peer_id


static func is_valid_room_code(code: String) -> bool:
	var normalized := code.strip_edges().to_upper()
	if normalized.length() != ROOM_CODE_LENGTH:
		return false
	for ch in normalized:
		if not (ch in ROOM_ALPHABET):
			return false
	return true


static func is_valid_turn_url(url: String) -> bool:
	var pattern := RegEx.create_from_string(TURN_URL_PATTERN)
	if pattern == null:
		return false
	var matched := pattern.search(url)
	if matched == null:
		return false
	var port := matched.get_string(1)
	return port.is_empty() or (port.to_int() > 0 and port.to_int() <= 65535)


func _start(create: bool, code: String, url_override: String, invite_override: String) -> void:
	var normalized_code := code.strip_edges().to_upper()
	if not create and not is_valid_room_code(normalized_code):
		var msg := "Enter an %d-character room code (A-Z, 2-7)." % ROOM_CODE_LENGTH
		_set_status(msg)
		room_error.emit("invalid_room_code", msg)
		return

	if is_active():
		if create or normalized_code == _room_code:
			return
		_finish("")

	var web := OS.has_feature("web")
	if not web and not ClassDB.class_exists("WebRTCLibPeerConnection"):
		var msg := "Native WebRTC extension is missing. Install godotengine/webrtc-native into addons/webrtc_native/."
		_set_status(msg)
		room_error.emit("webrtc_unavailable", msg)
		return

	var resolved := _resolve_signaling_and_invite(web, url_override, invite_override)
	var url: String = resolved.url
	var invite: String = resolved.invite

	if url.is_empty():
		var msg := "Signaling URL is not configured. Set signaling_url or GMT_SIGNAL_URL."
		_set_status(msg)
		room_error.emit("missing_signal_url", msg)
		return
	if not (url.begins_with("wss://") or url.begins_with("ws://")):
		var msg := "Signaling URL must start with ws:// or wss://."
		_set_status(msg)
		room_error.emit("invalid_signal_url", msg)
		return

	_ice_config = _build_base_ice_config()
	if not web:
		var turn_url := OS.get_environment("GMT_TURN_URL").strip_edges()
		var turn_user := OS.get_environment("GMT_TURN_USERNAME")
		var turn_password := OS.get_environment("GMT_TURN_PASSWORD")
		if not turn_url.is_empty() or not turn_user.is_empty() or not turn_password.is_empty():
			if not _apply_turn_credentials({"url": turn_url, "username": turn_user, "password": turn_password}):
				var msg := "Invalid GMT_TURN_URL / GMT_TURN_USERNAME / GMT_TURN_PASSWORD."
				_set_status(msg)
				room_error.emit("invalid_turn_config", msg)
				return

	_request = {"type": "create"} if create else {"type": "join", "room_code": normalized_code}
	if not invite.is_empty() and url.begins_with("wss://"):
		_request["invite"] = invite

	_socket = WebSocketPeer.new()
	if _socket.connect_to_url(url) != OK:
		_finish("Could not open signaling connection.")
		room_error.emit("connect_failed", "Could not open signaling connection.")
		return

	_admission_deadline = Time.get_ticks_msec() + connect_timeout_ms
	set_process(true)
	_set_status("Connecting to signaling…")


func _resolve_signaling_and_invite(web: bool, url_override: String, invite_override: String) -> Dictionary:
	var url := url_override.strip_edges()
	var invite := invite_override.strip_edges()

	if web:
		var location: Variant = JavaScriptBridge.get_interface("location")
		if location != null:
			var protocol := str(location.protocol)
			var host := str(location.host)
			if url.is_empty() and not host.is_empty() and (protocol == "http:" or protocol == "https:"):
				url = ("wss://" if protocol == "https:" else "ws://") + host + "/signal"
			if invite.is_empty():
				var fragment := str(location.hash)
				if fragment.begins_with("#invite="):
					invite = fragment.trim_prefix("#invite=")
	else:
		if url.is_empty():
			url = OS.get_environment("GMT_SIGNAL_URL").strip_edges()
		if invite.is_empty():
			invite = OS.get_environment("GMT_INVITE_TOKEN").strip_edges()

	if url.is_empty():
		url = signaling_url.strip_edges()
	if invite.is_empty():
		invite = invite_token.strip_edges()

	return {"url": url, "invite": invite}


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	if _closing_socket != null:
		_closing_socket.poll()
		if _closing_socket.get_ready_state() == WebSocketPeer.STATE_CLOSED or now >= _close_deadline:
			_closing_socket = null

	if _socket == null:
		set_process(_closing_socket != null)
		return

	_socket.poll()
	match _socket.get_ready_state():
		WebSocketPeer.STATE_CLOSED, WebSocketPeer.STATE_CLOSING:
			_finish("Signaling disconnected.")
			return
		WebSocketPeer.STATE_OPEN:
			if not _request.is_empty():
				if not _send(_request):
					_finish("Could not send room request.")
					room_error.emit("send_failed", "Could not send room request.")
					return
				_request.clear()
				_set_status("Waiting for room…")

			while _socket != null and _socket.get_available_packet_count() > 0:
				var packet := _socket.get_packet()
				if _socket.was_string_packet() and packet.size() <= MAX_INBOUND_SIZE:
					var value: Variant = JSON.parse_string(packet.get_string_from_utf8())
					if value is Dictionary:
						_receive(value)

	if _socket == null:
		return

	if _peer_id == 0 and now >= _admission_deadline:
		_finish("Room entry timed out.")
		room_error.emit("timeout", "Room entry timed out.")
		return

	_check_peers(now)


func _receive(message: Dictionary) -> void:
	var msg_type: Variant = message.get("type")
	if msg_type == "error":
		var code := str(message.get("code", "unknown_error"))
		if _peer_id == 0:
			var friendly := _friendly_error(code)
			_finish(friendly)
			room_error.emit(code, friendly)
		return

	if msg_type == "joined" and _peer_id == 0:
		_handle_joined(message)
		return

	if _peer_id == 0:
		return

	if msg_type == "peer_joined" or msg_type == "peer_left":
		var member := _bounded_int(message.get("peer_id"), 2)
		if member == -1 or member == _peer_id:
			return
		if msg_type == "peer_joined" and _peers.size() < (max_peers - 1) \
				and not _peers.has(member) and not _failed_members.has(member):
			_add_peer(member)
			peer_joined.emit(member)
			_update_room_status()
		elif msg_type == "peer_left" and (_peers.has(member) or _failed_members.has(member)):
			_remove_peer(member)
			_failed_members.erase(member)
			_update_room_status()
		return

	if msg_type == "offer" or msg_type == "answer" or msg_type == "candidate":
		_receive_negotiation(message, str(msg_type))


func _handle_joined(message: Dictionary) -> void:
	var id := _bounded_int(message.get("peer_id"), 2)
	var code: Variant = message.get("room_code")
	var roster: Variant = message.get("peers")
	if id == -1 or not (code is String) or not is_valid_room_code(code) \
			or not (roster is Array) or roster.size() >= max_peers:
		_finish("Signaling returned an invalid room payload.")
		room_error.emit("invalid_joined", "Signaling returned an invalid room payload.")
		return

	var members := PackedInt32Array()
	for entry: Variant in roster:
		var member := _bounded_int(entry, 2)
		if member == -1 or member == id or (member in members):
			_finish("Signaling returned an invalid peer roster.")
			room_error.emit("invalid_roster", "Signaling returned an invalid peer roster.")
			return
		members.append(member)

	if message.has("turn") and not _apply_turn_credentials(message["turn"]):
		_finish("Signaling returned invalid TURN credentials.")
		room_error.emit("invalid_turn", "Signaling returned invalid TURN credentials.")
		return

	mesh = WebRTCMultiplayerPeer.new()
	if mesh.create_mesh(id) != OK:
		_finish("Could not initialize WebRTC mesh.")
		room_error.emit("mesh_failed", "Could not initialize WebRTC mesh.")
		return

	_peer_id = id
	_room_code = code
	if assign_multiplayer_peer:
		multiplayer.multiplayer_peer = mesh

	room_joined.emit(_room_code, _peer_id, members)
	_joining_mesh = not members.is_empty()
	for member in members:
		_add_peer(member)
		peer_joined.emit(member)
	_update_room_status()


func _build_base_ice_config() -> Dictionary:
	var servers: Array[Dictionary] = []
	if not stun_servers.is_empty():
		var urls: Array[String] = []
		for s in stun_servers:
			var cleaned := s.strip_edges()
			if not cleaned.is_empty():
				urls.append(cleaned)
		if not urls.is_empty():
			servers.append({"urls": urls})
	return {"iceServers": servers}


func _apply_turn_credentials(settings: Variant) -> bool:
	if not (settings is Dictionary):
		return false
	var url: Variant = settings.get("url")
	var username: Variant = settings.get("username")
	var password: Variant = settings.get("password")
	if not (url is String) or not is_valid_turn_url(url) or not (username is String) \
			or username.is_empty() or not (password is String) or password.is_empty():
		return false

	var base := _build_base_ice_config()
	var servers: Array = base.get("iceServers", [])
	servers.append({"urls": [url], "username": username, "credential": password})
	_ice_config = {"iceServers": servers}
	return true


func _add_peer(id: int) -> void:
	var negotiation := Negotiation.new()
	var connection := WebRTCPeerConnection.new()
	if connection.initialize(_ice_config) != OK or mesh.add_peer(connection, id) != OK:
		connection.close()
		_peer_failed(id)
		return

	negotiation.connection = connection
	negotiation.deadline = Time.get_ticks_msec() + peer_timeout_ms
	_peers[id] = negotiation
	connection.session_description_created.connect(_local_description.bind(id))
	connection.ice_candidate_created.connect(_local_candidate.bind(id))

	if _peer_id < id:
		negotiation.attempt = _next_attempt
		_next_attempt += 1
		if connection.create_offer() != OK:
			_peer_failed(id)


func _receive_negotiation(message: Dictionary, msg_type: String) -> void:
	var id := _bounded_int(message.get("from"), 2)
	var attempt := _bounded_int(message.get("attempt"), 1)
	var payload: Variant = message.get("payload")
	if not _peers.has(id) or attempt == -1 or not (payload is Dictionary):
		return

	var negotiation := _peers[id] as Negotiation
	if negotiation.attempt != 0 and negotiation.attempt != attempt:
		return

	if msg_type == "candidate":
		var candidate: Variant = payload.get("candidate")
		var mid: Variant = payload.get("mid")
		var index := _bounded_int(payload.get("mline_index"), 0)
		if not (candidate is String) or candidate.is_empty() or not (mid is String) or index == -1:
			return
		if negotiation.remote_description:
			negotiation.connection.add_ice_candidate(mid, index, candidate)
		elif negotiation.pending_candidates.size() < MAX_PENDING_CANDIDATES:
			negotiation.pending_candidates.append({
				"attempt": attempt, "mid": mid, "index": index, "candidate": candidate
			})
		return

	var sdp: Variant = payload.get("sdp")
	if negotiation.remote_description or not (sdp is String) or sdp.is_empty():
		return
	if msg_type == "offer" and (_peer_id < id or negotiation.attempt != 0):
		return
	if msg_type == "answer" and (_peer_id > id or negotiation.attempt == 0):
		return

	negotiation.attempt = attempt
	if negotiation.connection.set_remote_description(msg_type, sdp) != OK:
		_peer_failed(id)
		_update_room_status()
		return

	negotiation.remote_description = true
	for entry in negotiation.pending_candidates:
		if entry.attempt == attempt:
			negotiation.connection.add_ice_candidate(entry.mid, entry.index, entry.candidate)
	negotiation.pending_candidates.clear()


func _local_description(msg_type: String, sdp: String, id: int) -> void:
	var negotiation := _peers.get(id) as Negotiation
	if negotiation == null:
		return
	if negotiation.connection.set_local_description(msg_type, sdp) != OK \
			or not _send_negotiation(msg_type, id, negotiation.attempt, {"sdp": sdp}):
		negotiation.deadline = 0


func _local_candidate(mid: String, index: int, candidate: String, id: int) -> void:
	var negotiation := _peers.get(id) as Negotiation
	if negotiation != null and negotiation.attempt != 0 and not candidate.is_empty():
		_send_negotiation("candidate", id, negotiation.attempt, {
			"mid": mid, "mline_index": index, "candidate": candidate
		})


func _send_negotiation(msg_type: String, id: int, attempt: int, payload: Dictionary) -> bool:
	return _send({"type": msg_type, "to": id, "attempt": attempt, "payload": payload})


func _send(message: Dictionary) -> bool:
	return _socket != null and _socket.get_ready_state() == WebSocketPeer.STATE_OPEN \
		and _socket.send_text(JSON.stringify(message)) == OK


func _check_peers(now: int) -> void:
	var updated := false
	for raw_id in _peers.keys():
		var id := int(raw_id)
		var negotiation := _peers[id] as Negotiation
		var ready: bool = mesh != null and mesh.has_peer(id) \
			and bool(mesh.get_peer(id).get("connected", false))
		if mesh == null or not mesh.has_peer(id) or (not ready and (negotiation.ready or now >= negotiation.deadline)):
			_peer_failed(id)
			updated = true
		elif ready != negotiation.ready:
			negotiation.ready = ready
			peer_ready.emit(id)
			updated = true
	if updated:
		_update_room_status()


func _peer_failed(id: int) -> void:
	_remove_peer(id)
	_failed_members[id] = true


func _remove_peer(id: int) -> void:
	var negotiation := _peers.get(id) as Negotiation
	_peers.erase(id)
	if mesh != null and mesh.has_peer(id):
		mesh.remove_peer(id)
	if negotiation != null:
		negotiation.connection.close()
		peer_left.emit(id)


func _update_room_status() -> void:
	var connected := get_peer_count()
	var pending := _peers.size() + 1 - connected
	if _joining_mesh and pending == 0:
		_joining_mesh = false
		if connected == 1 and not _failed_members.is_empty():
			_finish("WebRTC peer connection failed.")
			room_error.emit("webrtc_failed", "WebRTC peer connection failed.")
			return
	var summary := "%d connected" % connected
	if pending > 0:
		summary += " · %d connecting" % pending
	if not _failed_members.is_empty():
		summary += " · %d failed" % _failed_members.size()
	_set_status(summary)


func _finish(reason: String) -> void:
	var was_joined := mesh != null
	if _socket != null:
		if _socket.get_ready_state() != WebSocketPeer.STATE_CLOSED:
			_socket.close()
			_closing_socket = _socket
			_close_deadline = Time.get_ticks_msec() + 1000
		_socket = null

	if mesh != null:
		for id in _peers.keys():
			_remove_peer(int(id))
		if assign_multiplayer_peer and multiplayer.multiplayer_peer == mesh:
			multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
		mesh.close()
		mesh = null

	_request.clear()
	_ice_config.clear()
	_room_code = ""
	_peer_id = 0
	_joining_mesh = false
	_failed_members.clear()
	set_process(_closing_socket != null)

	if was_joined:
		room_closed.emit(reason)
	if not reason.is_empty():
		_set_status(reason)


func _set_status(message: String) -> void:
	_status = message
	status_changed.emit(message)


static func _friendly_error(code: String) -> String:
	match code:
		"room_not_found":
			return "Room not found."
		"room_full":
			return "Room is full."
		"invite_required":
			return "A valid invite token is required to join."
		"rate_limited":
			return "Too many room requests. Try again shortly."
		_:
			return "Signaling rejected the request (%s)." % code


static func _bounded_int(value: Variant, minimum: int) -> int:
	if (value is int or value is float) and value >= minimum \
			and value <= MAX_PEER_ID and value == floor(value):
		return int(value)
	return -1
