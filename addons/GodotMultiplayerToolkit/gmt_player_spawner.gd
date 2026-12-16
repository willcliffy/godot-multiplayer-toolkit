@tool
@icon("res://addons/GodotMultiplayerToolkit/icons/gmt_icon.svg")
extends MultiplayerSpawner
class_name GMTPlayerSpawner
## Managed MultiplayerSpawner for player entities with automatic authority setup,
## spawn-point rotation, and clean despawning on disconnect.

enum AuthorityMode { CLIENT, SERVER }

signal player_spawned(peer_id: int, player: Node)
signal player_despawned(peer_id: int)

## PackedScene instantiated for each spawned player.
@export var player_scene: PackedScene:
	set(value):
		player_scene = value
		update_configuration_warnings()

## Controls whether spawned players are owned by their owning client or the server.
@export var authority_mode: AuthorityMode = AuthorityMode.CLIENT
## Optional Marker3D / Node3D / Node2D spawn points cycled in order.
@export var spawn_points: Array[NodePath] = []
## Radius used for circular fallback spawning when no spawn_points are configured.
@export var default_spawn_radius: float = 5.0
## Height (Y) used for 3D circular fallback spawning.
@export var default_spawn_height: float = 1.0

var _players: Dictionary = {}
var _spawn_index: int = 0


func _init() -> void:
	spawn_function = _spawn_player_internal


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if player_scene == null:
		warnings.append("Assign a player_scene PackedScene so GMTPlayerSpawner can spawn players.")
	if spawn_path.is_empty():
		warnings.append("Set spawn_path (e.g. a dedicated Players container node).")
	return warnings


## Convenience helper that wires GMTNetwork join/leave/stop signals to this spawner.
func connect_to_network(network: GMTNetwork) -> void:
	if network == null:
		push_error("[GMTPlayerSpawner] connect_to_network called with null network.")
		return
	if not network.player_joined.is_connected(_on_network_player_joined):
		network.player_joined.connect(_on_network_player_joined)
	if not network.player_left.is_connected(_on_network_player_left):
		network.player_left.connect(_on_network_player_left)
	if not network.server_stopped.is_connected(despawn_all):
		network.server_stopped.connect(despawn_all)


## Spawns a player for `peer_id` on the authority peer. Replicated to all peers via MultiplayerSpawner.
func spawn_player(
	peer_id: int,
	spawn_position: Variant = null,
	custom_data: Dictionary = {}
) -> Node:
	if not is_multiplayer_authority():
		push_warning("[GMTPlayerSpawner] spawn_player called on non-authority peer.")
		return null
	if player_scene == null:
		push_error("[GMTPlayerSpawner] Cannot spawn player: player_scene is null.")
		return null
	if _players.has(peer_id) and is_instance_valid(_players[peer_id]):
		return _players[peer_id]

	var resolved_position: Variant = spawn_position if spawn_position != null else _next_spawn_position()
	return spawn({
		"peer_id": peer_id,
		"position": resolved_position,
		"custom": custom_data,
	})


## Despawns the player associated with `peer_id`. Returns true if a player existed.
func despawn_player(peer_id: int) -> bool:
	if not is_multiplayer_authority():
		return false
	var player: Node = _players.get(peer_id)
	_players.erase(peer_id)
	if player != null and is_instance_valid(player):
		player.queue_free()
		return true
	return false


## Despawns all tracked player nodes (e.g., on server shutdown).
func despawn_all() -> void:
	for peer_id in _players.keys():
		var player: Node = _players[peer_id]
		if player != null and is_instance_valid(player):
			player.queue_free()
	_players.clear()
	_spawn_index = 0


func get_player(peer_id: int) -> Node:
	var player: Node = _players.get(peer_id)
	if player != null and is_instance_valid(player):
		return player
	return null


## Returns a shallow copy mapping peer_id -> spawned player Node.
func get_players() -> Dictionary:
	var active: Dictionary = {}
	for peer_id in _players.keys():
		var player: Node = _players[peer_id]
		if player != null and is_instance_valid(player):
			active[peer_id] = player
	return active


## Override in subclasses to apply custom spawn data before the node enters the tree.
func _on_configure_player(_player: Node, _peer_id: int, _custom_data: Dictionary) -> void:
	pass


func _on_network_player_joined(peer_id: int) -> void:
	spawn_player(peer_id)


func _on_network_player_left(peer_id: int) -> void:
	despawn_player(peer_id)


func _spawn_player_internal(data: Variant) -> Node:
	if player_scene == null:
		push_error("[GMTPlayerSpawner] player_scene is not assigned.")
		return null
	if not (data is Dictionary) or not data.has("peer_id"):
		push_error("[GMTPlayerSpawner] Invalid spawn payload.")
		return null

	var peer_id: int = int(data["peer_id"])
	var player: Node = player_scene.instantiate()
	player.name = "Player_%d" % peer_id

	var spawn_pos: Variant = data.get("position")
	if player is Node3D and spawn_pos is Vector3:
		player.position = spawn_pos
	elif player is Node2D and spawn_pos is Vector2:
		player.position = spawn_pos

	# Authority MUST be set before MultiplayerSpawner inserts the node into the tree
	# so child MultiplayerSynchronizer nodes bind to the right owner immediately.
	var target_authority := peer_id if authority_mode == AuthorityMode.CLIENT else get_multiplayer_authority()
	player.set_multiplayer_authority(target_authority)

	var custom_data: Dictionary = data.get("custom", {})
	_on_configure_player(player, peer_id, custom_data)

	_players[peer_id] = player
	player.tree_exiting.connect(_on_player_tree_exiting.bind(peer_id, player), CONNECT_ONE_SHOT)
	player_spawned.emit.call_deferred(peer_id, player)
	return player


func _on_player_tree_exiting(peer_id: int, player: Node) -> void:
	if _players.get(peer_id) == player:
		_players.erase(peer_id)
	player_despawned.emit(peer_id)


func _next_spawn_position() -> Vector3:
	if not spawn_points.is_empty():
		var count := spawn_points.size()
		for offset in count:
			var idx := (_spawn_index + offset) % count
			var marker := get_node_or_null(spawn_points[idx])
			if marker is Node3D:
				_spawn_index = idx + 1
				return marker.global_position
			elif marker is Node2D:
				_spawn_index = idx + 1
				var p2: Vector2 = marker.global_position
				return Vector3(p2.x, p2.y, 0.0)

	var angle := (_spawn_index % 8) * (PI / 4.0)
	_spawn_index += 1
	return Vector3(default_spawn_radius * cos(angle), default_spawn_height, default_spawn_radius * sin(angle))
