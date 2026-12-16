extends SceneTree
## Standalone headless GDScript deploy CLI.
## Usage:
##   godot --headless --script res://deploy/deploy.gd -- --host=root@1.2.3.4 --domain=game.example.com --mode=dedicated

const DeployCore := preload("res://deploy/deploy_core.gd")


func _init() -> void:
	var opts := DeployCore.load_options(OS.get_cmdline_user_args())
	if bool(opts.get("help", false)):
		_print_usage()
		quit(0)
		return

	var result := DeployCore.deploy(opts)
	quit(0 if result == "done" else 1)


func _print_usage() -> void:
	print("""Godot Multiplayer Toolkit - Deploy CLI

Usage:
  godot --headless --script res://deploy/deploy.gd -- [options]

Options:
  --host=<user@host>        SSH target (e.g. root@203.0.113.10 or ubuntu@game.example.com)
  --domain=<domain>         Domain with A record pointing to the server (required for Caddy HTTPS)
  --mode=<mode>             dedicated | p2p | both | web (default: dedicated)
  --app-name=<name>         Remote app slug for /opt/<name> & /var/www/<name> (default: godot-mp)
  --port=<port>             Dedicated server port (default: 9001)
  --web-preset=<name>       Godot Web export preset name (default: Web)
  --linux-preset=<name>     Godot Linux dedicated server preset name (default: Linux)
  --godot=<path>            Override Godot binary path (default: current Godot executable)
  --config=<res://...>      Optional INI config file (default: res://deploy/deploy.cfg)
  --sudo                    Run setup.sh via sudo (auto-enabled when host is not root@)
  --dry-run                 Validate options and print planned steps without running
  --help, -h                Show this help
""")
