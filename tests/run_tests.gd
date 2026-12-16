extends SceneTree
## Automated headless test suite for Godot Multiplayer Toolkit & Deploy CLI.
## Run with:
##   godot --headless --path . --script res://tests/run_tests.gd

const DeployCore := preload("res://deploy/deploy_core.gd")
const CHARACTER_SCENE := preload("res://demos/shared/character.tscn")

var _passed: int = 0
var _failed: int = 0


func _init() -> void:
	call_deferred("_run_all")


func _run_all() -> void:
	print("=== Godot Multiplayer Toolkit Test Suite ===")
	_test_gmt_config()
	await _test_gmt_network_listen_and_restart()
	await _test_gmt_network_websocket_loopback_and_roster()
	await _test_gmt_network_enet_loopback_and_spawner()
	_test_gmt_p2p_session_validation()
	_test_gmt_deploy_core()

	print("")
	print("Results: %d passed, %d failed" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)


func _assert(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL: " + msg)


func _assert_eq(actual: Variant, expected: Variant, msg: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL: %s (expected=%s, actual=%s)" % [msg, str(expected), str(actual)])


func _wait_until(predicate: Callable, timeout_sec: float = 3.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if predicate.call():
			return true
		await process_frame
	return predicate.call()


func _make_isolated_branch(branch_name: String) -> Node:
	var branch := Node.new()
	branch.name = branch_name
	root.add_child(branch)
	var mp := SceneMultiplayer.new()
	set_multiplayer(mp, branch.get_path())
	return branch


func _test_gmt_config() -> void:
	print("-- Testing GMTConfig")
	var args := PackedStringArray([
		"--server",
		"--local-server-override",
		"--port=12345",
		"--host=10.0.0.5",
		"--transport=ENET",
	])
	_assert(GMTConfig.is_dedicated_server(args), "is_dedicated_server detects --server")
	_assert(GMTConfig.is_local_server_override(args), "is_local_server_override detects flag")
	_assert_eq(GMTConfig.get_port(9001, args), 12345, "get_port reads --port=12345")
	_assert_eq(GMTConfig.get_host("127.0.0.1", args), "10.0.0.5", "get_host reads --host")
	_assert_eq(GMTConfig.get_transport_override(args), "enet", "get_transport_override lowercases value")

	var bad_args := PackedStringArray(["--port=99999"])
	_assert_eq(GMTConfig.get_port(9001, bad_args), 9001, "invalid high port falls back to default")
	_assert(not GMTConfig.is_dedicated_server(PackedStringArray()), "empty args not dedicated server")


func _test_gmt_network_listen_and_restart() -> void:
	print("-- Testing GMTNetwork listen server + clean restart")
	var branch := _make_isolated_branch("ListenBranch")
	var net := GMTNetwork.new()
	net.auto_start_dedicated_server = false
	net.transport = GMTNetwork.Transport.ENET
	branch.add_child(net)

	var joined_ids: Array[int] = []
	var stopped_count := [0]
	net.player_joined.connect(func(id: int) -> void: joined_ids.append(id))
	net.server_stopped.connect(func() -> void: stopped_count[0] += 1)

	var err1 := net.start_host(19101)
	_assert_eq(err1, OK, "first start_host succeeds")
	_assert(net.is_host(), "role is LISTEN_SERVER")
	_assert_eq(joined_ids.size(), 1, "listen host emits player_joined once")
	_assert_eq(joined_ids[0], 1, "listen host peer_id is 1")

	net.shutdown()
	_assert_eq(net.state, GMTNetwork.ConnectionState.DISCONNECTED, "shutdown resets state")
	_assert(net.multiplayer.multiplayer_peer is OfflineMultiplayerPeer, "shutdown restores OfflineMultiplayerPeer")
	_assert_eq(stopped_count[0], 1, "server_stopped emitted once")

	# Restart to verify zero duplicate signal handlers or port leaks.
	joined_ids.clear()
	var err2 := net.start_host(19101)
	_assert_eq(err2, OK, "second start_host on same port succeeds after shutdown")
	_assert_eq(joined_ids.size(), 1, "no duplicate player_joined after restart")

	net.shutdown()
	branch.queue_free()
	await process_frame


func _test_gmt_network_websocket_loopback_and_roster() -> void:
	print("-- Testing GMTNetwork WebSocket loopback + reconnect + GMTPlayerRoster")
	var srv_branch := _make_isolated_branch("WsServerBranch")
	var cli_branch := _make_isolated_branch("WsClientBranch")

	var srv_net := GMTNetwork.new()
	srv_net.name = "Network"
	srv_net.auto_start_dedicated_server = false
	srv_net.transport = GMTNetwork.Transport.WEBSOCKET
	srv_branch.add_child(srv_net)

	var cli_net := GMTNetwork.new()
	cli_net.name = "Network"
	cli_net.auto_start_dedicated_server = false
	cli_net.transport = GMTNetwork.Transport.WEBSOCKET
	cli_branch.add_child(cli_net)

	var srv_roster := GMTPlayerRoster.new()
	srv_roster.name = "Roster"
	srv_branch.add_child(srv_roster)
	var cli_roster := GMTPlayerRoster.new()
	cli_roster.name = "Roster"
	cli_branch.add_child(cli_roster)

	var srv_joined: Array[int] = []
	var srv_left: Array[int] = []
	var cli_connected_id := [0]
	srv_net.player_joined.connect(func(id: int) -> void: srv_joined.append(id))
	srv_net.player_left.connect(func(id: int) -> void: srv_left.append(id))
	cli_net.connected_to_server.connect(func(id: int) -> void: cli_connected_id[0] = id)

	_assert_eq(srv_net.start_dedicated_server(19102), OK, "WS dedicated server starts")
	_assert_eq(cli_net.start_client("127.0.0.1", 19102), OK, "WS client starts")

	var connected := await _wait_until(
		func() -> bool: return cli_connected_id[0] > 0 and srv_joined.size() == 1
	)
	_assert(connected, "WS client connects and server receives player_joined")

	cli_roster.set_local_profile("   AliceWithAVeryLongNameExceedingThirtyTwoChars   ", Color.CORNFLOWER_BLUE, true)
	var synced := await _wait_until(
		func() -> bool: return srv_roster.get_all_players().has(cli_connected_id[0])
	)
	_assert(synced, "GMTPlayerRoster syncs client profile to server")
	var synced_name := srv_roster.get_display_name(cli_connected_id[0])
	_assert_eq(synced_name.length(), 32, "GMTPlayerRoster clamps name to max_name_length=32")
	_assert(srv_roster.is_all_ready(), "GMTPlayerRoster is_all_ready true when synced player is ready")

	# Disconnect and verify cleanup + reconnect.
	cli_net.shutdown()
	var left_ok := await _wait_until(
		func() -> bool: return srv_left.size() == 1 and not srv_roster.get_all_players().has(cli_connected_id[0])
	)
	_assert(left_ok, "server emits player_left and roster removes disconnected peer")

	cli_connected_id[0] = 0
	_assert_eq(cli_net.start_client("ws://127.0.0.1:19102"), OK, "WS client reconnects cleanly")
	var reconnected := await _wait_until(
		func() -> bool: return cli_connected_id[0] > 0 and srv_joined.size() == 2
	)
	_assert(reconnected, "WS client reconnect succeeds without duplicate handlers")

	cli_net.shutdown()
	srv_net.shutdown()
	cli_branch.queue_free()
	srv_branch.queue_free()
	await process_frame


func _test_gmt_network_enet_loopback_and_spawner() -> void:
	print("-- Testing GMTNetwork ENet loopback + GMTPlayerSpawner")
	var srv_branch := _make_isolated_branch("EnetServerBranch")
	var cli_branch := _make_isolated_branch("EnetClientBranch")

	var srv_net := GMTNetwork.new()
	srv_net.name = "Network"
	srv_net.auto_start_dedicated_server = false
	srv_net.transport = GMTNetwork.Transport.ENET
	srv_branch.add_child(srv_net)

	var cli_net := GMTNetwork.new()
	cli_net.name = "Network"
	cli_net.auto_start_dedicated_server = false
	cli_net.transport = GMTNetwork.Transport.ENET
	cli_branch.add_child(cli_net)

	var srv_players := Node3D.new()
	srv_players.name = "Players"
	srv_branch.add_child(srv_players)

	var m1 := Marker3D.new()
	m1.name = "M1"
	m1.position = Vector3(3.0, 1.0, 0.0)
	srv_branch.add_child(m1)
	var m2 := Marker3D.new()
	m2.name = "M2"
	m2.position = Vector3(-3.0, 1.0, 0.0)
	srv_branch.add_child(m2)

	var srv_spawner := GMTPlayerSpawner.new()
	srv_spawner.name = "Spawner"
	srv_spawner.player_scene = CHARACTER_SCENE
	srv_spawner.authority_mode = GMTPlayerSpawner.AuthorityMode.CLIENT
	var spawn_paths: Array[NodePath] = [NodePath("../" + m1.name), NodePath("../" + m2.name)]
	srv_spawner.spawn_points = spawn_paths
	srv_branch.add_child(srv_spawner)
	srv_spawner.spawn_path = NodePath("../Players")
	srv_spawner.connect_to_network(srv_net)

	var cli_players := Node3D.new()
	cli_players.name = "Players"
	cli_branch.add_child(cli_players)

	var cli_spawner := GMTPlayerSpawner.new()
	cli_spawner.name = "Spawner"
	cli_spawner.player_scene = CHARACTER_SCENE
	cli_branch.add_child(cli_spawner)
	cli_spawner.spawn_path = NodePath("../Players")

	_assert_eq(srv_net.start_host(19103), OK, "ENet host starts")
	_assert_eq(srv_players.get_child_count(), 1, "host player spawned automatically")
	var host_node := srv_spawner.get_player(1)
	_assert(host_node != null, "get_player(1) returns host node")
	_assert_eq(host_node.position, Vector3(3.0, 1.0, 0.0), "first spawn uses Marker3D m1")
	_assert_eq(host_node.get_multiplayer_authority(), 1, "host node has authority 1")

	_assert_eq(cli_net.start_client("127.0.0.1", 19103), OK, "ENet client starts")
	var spawned_both := await _wait_until(
		func() -> bool: return srv_players.get_child_count() == 2 and cli_players.get_child_count() == 2
	)
	_assert(spawned_both, "ENet client joins and replicates both players")

	var remote_peer_id := int(cli_net.get_peer_id())
	var srv_client_node := srv_spawner.get_player(remote_peer_id)
	_assert(srv_client_node != null, "server spawner tracks remote client node")
	_assert_eq(srv_client_node.position, Vector3(-3.0, 1.0, 0.0), "second spawn uses Marker3D m2")
	_assert_eq(srv_client_node.get_multiplayer_authority(), remote_peer_id, "client authority set pre-tree")

	# Disconnect client and confirm automatic despawn on both server and client.
	cli_net.shutdown()
	var despawned := await _wait_until(
		func() -> bool: return srv_players.get_child_count() == 1 and srv_spawner.get_player(remote_peer_id) == null
	)
	_assert(despawned, "disconnected player is despawned automatically")

	srv_net.shutdown()
	await process_frame
	_assert_eq(srv_spawner.get_players().size(), 0, "server_stopped clears all spawned players")

	cli_branch.queue_free()
	srv_branch.queue_free()
	await process_frame


func _test_gmt_p2p_session_validation() -> void:
	print("-- Testing GMTP2PSession validation & error handling")
	_assert(GMTP2PSession.is_valid_room_code("ABCDEF27"), "valid 8-char base32 room code accepted")
	_assert(not GMTP2PSession.is_valid_room_code("ABC"), "short room code rejected")
	_assert(not GMTP2PSession.is_valid_room_code("ABCDEF18"), "invalid chars 1/8 rejected")

	_assert(GMTP2PSession.is_valid_turn_url("turn:relay.example.com:3478"), "valid turn URL accepted")
	_assert(GMTP2PSession.is_valid_turn_url("turns:relay.example.com:5349?transport=tcp"), "valid turns URL accepted")
	_assert(not GMTP2PSession.is_valid_turn_url("http://relay.example.com"), "non-turn scheme rejected")
	_assert(not GMTP2PSession.is_valid_turn_url("turn:relay.example.com:99999"), "out-of-range port rejected")

	var branch := _make_isolated_branch("P2PBranch")
	var session := GMTP2PSession.new()
	branch.add_child(session)

	var errors: Array[String] = []
	session.room_error.connect(func(code: String, _msg: String) -> void: errors.append(code))
	session.join_room("bad")
	_assert_eq(errors.size(), 1, "invalid room code emits room_error")
	_assert_eq(errors[0], "invalid_room_code", "error code is invalid_room_code")
	_assert(session.multiplayer.multiplayer_peer is OfflineMultiplayerPeer, "OfflineMultiplayerPeer intact")

	branch.queue_free()


func _test_gmt_deploy_core() -> void:
	print("-- Testing GMTDeployCore option parsing, validation & dry-run")
	var bad_opts := DeployCore.load_options(PackedStringArray(["--host=root@1.2.3.4", "--domain=bad_domain!"]))
	_assert(not DeployCore.validate_options(bad_opts).is_empty(), "invalid domain fails validation")

	var bad_mode := DeployCore.load_options(PackedStringArray([
		"--host=root@1.2.3.4", "--domain=game.example.com", "--mode=invalid",
	]))
	_assert(not DeployCore.validate_options(bad_mode).is_empty(), "invalid mode fails validation")

	for mode in ["dedicated", "p2p", "both", "web"]:
		var logs: Array[String] = []
		var errs: Array[String] = []
		var opts := DeployCore.load_options(PackedStringArray([
			"--host=ubuntu@203.0.113.10",
			"--domain=game.example.com",
			"--mode=" + mode,
			"--port=9005",
			"--dry-run",
		]))
		var res := DeployCore.deploy(
			opts,
			func(m: String) -> void: logs.append(m),
			func(m: String) -> void: errs.append(m)
		)
		_assert_eq(res, "done", "dry-run succeeds for mode=" + mode)
		_assert(errs.is_empty(), "dry-run emits zero errors for mode=" + mode)
		_assert(logs.size() >= 2, "dry-run logs planned steps for mode=" + mode)
