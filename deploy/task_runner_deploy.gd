@tool
extends RefCounted
## Optional GodotTaskRunner adapter around GMTDeployCore.
## Kept untyped on `r` so this file compiles cleanly even when GodotTaskRunner is not installed.

const DeployCore := preload("res://deploy/deploy_core.gd")


func run(r) -> String:
	var opts := DeployCore.load_options(PackedStringArray())
	return DeployCore.deploy(
		opts,
		func(msg: String) -> void: r.log(msg),
		func(msg: String) -> void: r.log_error(msg)
	)
