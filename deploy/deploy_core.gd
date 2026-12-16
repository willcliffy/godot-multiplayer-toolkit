extends RefCounted
class_name GMTDeployCore
## Platform- and hosting-agnostic deployment runner for Godot dedicated servers,
## Web exports, and WebRTC signaling + coturn TURN relays on any Ubuntu 22.04/24.04 VPS.

const DEFAULT_APP_NAME: String = "godot-mp"
const DEFAULT_MODE: String = "dedicated"
const DEFAULT_PORT: int = 9001
const DEFAULT_WEB_PRESET: String = "Web"
const DEFAULT_LINUX_PRESET: String = "Linux"
const DEFAULT_CONFIG_PATH: String = "res://deploy/deploy.cfg"

const SETUP_SCRIPT_PATH: String = "res://deploy/templates/setup.sh"
const SERVER_UNIT_PATH: String = "res://deploy/templates/gmt-dedicated-server.service"
const SIGNALING_UNIT_PATH: String = "res://deploy/templates/gmt-signaling.service"
const SIGNALING_BINARY: String = "gmt-signaling"


## Parses CLI user args (e.g. `--host=root@1.2.3.4`) merged on top of an optional ConfigFile.
static func load_options(
	user_args: PackedStringArray = OS.get_cmdline_user_args(),
	default_config_path: String = DEFAULT_CONFIG_PATH
) -> Dictionary:
	var opts := {
		"host": "",
		"domain": "",
		"mode": DEFAULT_MODE,
		"app_name": DEFAULT_APP_NAME,
		"dedicated_port": DEFAULT_PORT,
		"web_preset": DEFAULT_WEB_PRESET,
		"linux_preset": DEFAULT_LINUX_PRESET,
		"godot_bin": "",
		"sudo": false,
		"dry_run": false,
		"config_path": default_config_path,
		"help": false,
	}

	var cfg_arg := _flag_value("--config=", user_args)
	if not cfg_arg.is_empty():
		opts["config_path"] = cfg_arg

	var cfg_path: String = opts["config_path"]
	if not cfg_path.is_empty() and FileAccess.file_exists(cfg_path):
		var cfg := ConfigFile.new()
		if cfg.load(cfg_path) == OK and cfg.has_section("deploy"):
			for key in ["host", "domain", "mode", "app_name", "web_preset", "linux_preset", "godot_bin"]:
				if cfg.has_section_key("deploy", key):
					opts[key] = str(cfg.get_value("deploy", key, opts[key])).strip_edges()
			if cfg.has_section_key("deploy", "dedicated_port"):
				opts["dedicated_port"] = int(cfg.get_value("deploy", "dedicated_port", DEFAULT_PORT))
			if cfg.has_section_key("deploy", "sudo"):
				opts["sudo"] = bool(cfg.get_value("deploy", "sudo", false))

	for arg in user_args:
		if arg == "--help" or arg == "-h":
			opts["help"] = true
		elif arg == "--sudo":
			opts["sudo"] = true
		elif arg == "--dry-run":
			opts["dry_run"] = true
		elif arg.begins_with("--host="):
			opts["host"] = arg.substr(7).strip_edges()
		elif arg.begins_with("--domain="):
			opts["domain"] = arg.substr(9).strip_edges()
		elif arg.begins_with("--mode="):
			opts["mode"] = arg.substr(7).strip_edges().to_lower()
		elif arg.begins_with("--app-name="):
			opts["app_name"] = arg.substr(11).strip_edges()
		elif arg.begins_with("--port="):
			var raw_port := arg.substr(7).strip_edges()
			opts["dedicated_port"] = raw_port.to_int() if raw_port.is_valid_int() else -1
		elif arg.begins_with("--web-preset="):
			opts["web_preset"] = arg.substr(13).strip_edges()
		elif arg.begins_with("--linux-preset="):
			opts["linux_preset"] = arg.substr(15).strip_edges()
		elif arg.begins_with("--godot="):
			opts["godot_bin"] = arg.substr(8).strip_edges()

	return opts


## Validates options without mutating disk or executing commands. Returns error string or "".
static func validate_options(opts: Dictionary) -> String:
	var host := str(opts.get("host", "")).strip_edges()
	var domain := str(opts.get("domain", "")).strip_edges()
	var mode := str(opts.get("mode", "")).strip_edges().to_lower()
	var app_name := str(opts.get("app_name", "")).strip_edges()
	var port: int = int(opts.get("dedicated_port", 0))

	if host.is_empty():
		return "Missing --host=<user@host> (or `host` in deploy/deploy.cfg)."
	if not _matches(host, "^[a-zA-Z0-9._@-]+$"):
		return "Invalid SSH host format: " + host
	if domain.is_empty():
		return "Missing --domain=<your-domain> (required for HTTPS/WSS & Web exports)."
	if not _matches(domain, "^[a-zA-Z0-9][a-zA-Z0-9.-]+$"):
		return "Invalid domain name: " + domain
	if not (mode in ["dedicated", "p2p", "both", "web"]):
		return "Invalid --mode=%s (expected dedicated, p2p, both, or web)." % mode
	if not _matches(app_name, "^[a-z][a-z0-9-]{1,31}$"):
		return "Invalid --app-name=%s (use 2-32 lowercase letters, digits, or hyphens)." % app_name
	if port < 1 or port > 65535:
		return "Invalid --port=%d (must be 1..65535)." % port
	return ""


## Executes the deployment pipeline. Returns "done" on success or "error" on failure.
static func deploy(
	opts: Dictionary,
	log_fn: Callable = Callable(),
	err_fn: Callable = Callable()
) -> String:
	var log_cb := log_fn if log_fn.is_valid() else func(msg: String) -> void: print(msg)
	var err_cb := err_fn if err_fn.is_valid() else func(msg: String) -> void: push_error(msg); printerr("ERROR: " + msg)

	var validation_err := validate_options(opts)
	if not validation_err.is_empty():
		err_cb.call(validation_err)
		return "error"

	var mode: String = opts["mode"]
	var dedicated := mode == "dedicated" or mode == "both"
	var turn := mode == "p2p" or mode == "both"
	var host: String = opts["host"]
	var domain: String = opts["domain"]
	var app_name: String = opts["app_name"]
	var port: int = int(opts["dedicated_port"])
	var use_sudo: bool = bool(opts.get("sudo", false)) or not host.begins_with("root@")
	var dry_run: bool = bool(opts.get("dry_run", false))

	var godot_bin := str(opts.get("godot_bin", "")).strip_edges()
	if godot_bin.is_empty():
		godot_bin = OS.get_executable_path()

	var project := ProjectSettings.globalize_path("res://").trim_suffix("/")
	var release := Crypto.new().generate_random_bytes(12).hex_encode()
	var staging := OS.get_temp_dir().path_join("gmt-deploy-" + release)
	var remote_staging := "/tmp/gmt-deploy-" + release

	log_cb.call("Deploy target: %s (%s) | mode=%s | app=%s | port=%d" % [host, domain, mode, app_name, port])
	if dry_run:
		log_cb.call("[dry-run] Would export preset '%s' to %s" % [opts["web_preset"], staging.path_join("web/index.html")])
		if dedicated:
			log_cb.call("[dry-run] Would export preset '%s' to %s" % [opts["linux_preset"], staging.path_join("linux/gameserver.x86_64")])
		if turn:
			log_cb.call("[dry-run] Would cross-compile Linux amd64 signaling binary from %s" % project.path_join("signaling"))
		log_cb.call("[dry-run] Would upload to %s:%s and run setup.sh" % [host, remote_staging])
		return "done"

	var ready := _export(log_cb, err_cb, godot_bin, project, staging.path_join("web"), str(opts["web_preset"]), "index.html")
	if ready and dedicated:
		ready = _export(log_cb, err_cb, godot_bin, project, staging.path_join("linux"), str(opts["linux_preset"]), "gameserver.x86_64")
	if ready and turn:
		ready = _build_signaling(log_cb, err_cb, project.path_join("signaling"), staging.path_join(SIGNALING_BINARY))
	if ready:
		ready = _upload(log_cb, err_cb, host, domain, app_name, port, use_sudo, staging, remote_staging, dedicated, turn)

	_remove_staging(staging)
	if not ready:
		return "error"

	log_cb.call("")
	log_cb.call("Deployment complete!")
	log_cb.call("  Web client:  https://%s" % domain)
	if dedicated:
		log_cb.call("  Dedicated:   wss://%s/ws (and port %d)" % [domain, port])
	if turn:
		log_cb.call("  Signaling:   wss://%s/signal" % domain)
		log_cb.call("  TURN server: turn:%s:3478" % domain)
		log_cb.call("  Invite URL:  Retrieve /etc/%s/invite-token via SSH and open https://%s/#invite=<token>" % [app_name, domain])
	return "done"


static func _export(
	log_cb: Callable,
	err_cb: Callable,
	godot_bin: String,
	project: String,
	directory: String,
	preset: String,
	filename: String
) -> bool:
	if DirAccess.make_dir_recursive_absolute(directory) != OK:
		err_cb.call("Could not create export directory: " + directory)
		return false
	var target := directory.path_join(filename)
	if not _execute(log_cb, err_cb, "Exporting preset " + preset, godot_bin, PackedStringArray([
		"--headless", "--path", project, "--export-release", preset, target,
	])):
		return false
	if not FileAccess.file_exists(target):
		err_cb.call("Export did not produce " + target)
		return false
	return true


static func _build_signaling(
	log_cb: Callable,
	err_cb: Callable,
	module_dir: String,
	target: String
) -> bool:
	var prev_cgo := OS.get_environment("CGO_ENABLED")
	var prev_goos := OS.get_environment("GOOS")
	var prev_goarch := OS.get_environment("GOARCH")

	OS.set_environment("CGO_ENABLED", "0")
	OS.set_environment("GOOS", "linux")
	OS.set_environment("GOARCH", "amd64")

	var ok := _execute(log_cb, err_cb, "Building Linux amd64 signaling binary", "go", PackedStringArray([
		"-C", module_dir, "build", "-trimpath", "-o", target, ".",
	]))

	_restore_env("CGO_ENABLED", prev_cgo)
	_restore_env("GOOS", prev_goos)
	_restore_env("GOARCH", prev_goarch)

	if not ok:
		return false
	if not FileAccess.file_exists(target):
		err_cb.call("Go build did not produce " + target)
		return false
	return true


static func _upload(
	log_cb: Callable,
	err_cb: Callable,
	host: String,
	domain: String,
	app_name: String,
	port: int,
	use_sudo: bool,
	staging: String,
	remote_staging: String,
	dedicated: bool,
	turn: bool
) -> bool:
	var sources := PackedStringArray([
		"-B", "-r",
		staging.path_join("web"),
		ProjectSettings.globalize_path(SETUP_SCRIPT_PATH),
	])
	if dedicated:
		sources.append(staging.path_join("linux"))
		sources.append(ProjectSettings.globalize_path(SERVER_UNIT_PATH))
	if turn:
		sources.append(staging.path_join(SIGNALING_BINARY))
		sources.append(ProjectSettings.globalize_path(SIGNALING_UNIT_PATH))

	if not _execute(log_cb, err_cb, "Creating remote staging directory", "ssh", PackedStringArray([
		"-o", "BatchMode=yes", host, "umask 077; mkdir -p " + remote_staging,
	])):
		return false

	sources.append(host + ":" + remote_staging + "/")
	var deployed := _execute(log_cb, err_cb, "Uploading build artifacts via scp", "scp", sources)
	if deployed:
		var sudo_prefix := "sudo " if use_sudo else ""
		var command := "cd %s && tr -d '\\r' < setup.sh > setup.unix.sh && %sbash setup.unix.sh '%s' '%s' %s %s %d" % [
			remote_staging,
			sudo_prefix,
			domain,
			app_name,
			"yes" if dedicated else "no",
			"yes" if turn else "no",
			port,
		]
		deployed = _execute(log_cb, err_cb, "Provisioning server and publishing build", "ssh", PackedStringArray([
			"-o", "BatchMode=yes", host, command,
		]))

	var cleaned := _execute(log_cb, err_cb, "Cleaning remote staging directory", "ssh", PackedStringArray([
		"-o", "BatchMode=yes", host, "rm -rf -- " + remote_staging,
	]))
	return deployed and cleaned


static func _execute(
	log_cb: Callable,
	err_cb: Callable,
	description: String,
	program: String,
	arguments: PackedStringArray
) -> bool:
	log_cb.call(description)
	var output := []
	var status := OS.execute(program, arguments, output, true)
	for chunk in output:
		for line in str(chunk).strip_edges().split("\n", false):
			log_cb.call("  " + line)
	if status != 0:
		err_cb.call("%s failed (exit %d)" % [description, status])
		return false
	return true


static func _restore_env(key: String, value: String) -> void:
	if value.is_empty():
		OS.unset_environment(key)
	else:
		OS.set_environment(key, value)


static func _remove_staging(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	for directory in DirAccess.get_directories_at(path):
		_remove_staging(path.path_join(directory))
	DirAccess.remove_absolute(path)


static func _flag_value(prefix: String, args: PackedStringArray) -> String:
	for arg in args:
		if arg.begins_with(prefix):
			return arg.substr(prefix.length()).strip_edges()
	return ""


static func _matches(value: String, pattern_str: String) -> bool:
	var regex := RegEx.create_from_string(pattern_str)
	if regex == null:
		return false
	return regex.search(value) != null
