extends RefCounted
class_name GMTConfig
## Runtime configuration helpers for Godot Multiplayer Toolkit.
## Reads user CLI arguments (after `--`) and environment variables without
## mutating global state or polluting the Godot Node tree.

const DEFAULT_PORT: int = 9001
const DEFAULT_HOST: String = "127.0.0.1"
const DEFAULT_MAX_CLIENTS: int = 32


## Returns true when running as a dedicated server build or launched with `-- --server`.
static func is_dedicated_server(user_args: PackedStringArray = OS.get_cmdline_user_args()) -> bool:
	return OS.has_feature("dedicated_server") or ("--server" in user_args)


## Returns true when `-- --local-server-override` is passed on the command line.
static func is_local_server_override(user_args: PackedStringArray = OS.get_cmdline_user_args()) -> bool:
	return "--local-server-override" in user_args


## Resolves the listening or target port from `--port=<n>`, `GMT_PORT`, `PORT`, or default_port.
static func get_port(
	default_port: int = DEFAULT_PORT,
	user_args: PackedStringArray = OS.get_cmdline_user_args()
) -> int:
	var raw := get_flag_value("--port=", user_args)
	if raw.is_empty():
		raw = OS.get_environment("GMT_PORT").strip_edges()
	if raw.is_empty():
		raw = OS.get_environment("PORT").strip_edges()
	if raw.is_valid_int():
		var parsed := raw.to_int()
		if parsed >= 1 and parsed <= 65535:
			return parsed
	return clampi(default_port, 1, 65535)


## Resolves the target host from `--host=<addr>`, `GMT_HOST`, or default_host.
static func get_host(
	default_host: String = DEFAULT_HOST,
	user_args: PackedStringArray = OS.get_cmdline_user_args()
) -> String:
	var raw := get_flag_value("--host=", user_args)
	if raw.is_empty():
		raw = OS.get_environment("GMT_HOST").strip_edges()
	return default_host if raw.is_empty() else raw


## Resolves an explicit transport override ("enet" or "websocket") from `--transport=` or `GMT_TRANSPORT`.
static func get_transport_override(user_args: PackedStringArray = OS.get_cmdline_user_args()) -> String:
	var raw := get_flag_value("--transport=", user_args)
	if raw.is_empty():
		raw = OS.get_environment("GMT_TRANSPORT").strip_edges()
	return raw.to_lower()


## Extracts the value for `--flag=value` from user CLI arguments.
static func get_flag_value(prefix: String, user_args: PackedStringArray = OS.get_cmdline_user_args()) -> String:
	for arg in user_args:
		if arg.begins_with(prefix):
			return arg.substr(prefix.length()).strip_edges()
	return ""
