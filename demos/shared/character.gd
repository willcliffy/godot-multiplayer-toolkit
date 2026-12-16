extends CharacterBody3D

const SPEED: float = 5.5
const JUMP_VELOCITY: float = 4.8

@onready var _camera: Camera3D = $CameraBase/Camera
@onready var _name_label: Label3D = $NameLabel
@onready var _mesh: MeshInstance3D = $MeshInstance3D
@onready var _sync: MultiplayerSynchronizer = $MultiplayerSynchronizer


func _ready() -> void:
	_camera.current = is_multiplayer_authority()
	if _mesh.mesh != null:
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color.WHITE
		_mesh.material_override = mat


func _physics_process(delta: float) -> void:
	if not is_multiplayer_authority():
		return

	if not is_on_floor():
		velocity += get_gravity() * delta

	if (Input.is_action_just_pressed("ui_accept") or Input.is_key_pressed(KEY_SPACE)) and is_on_floor():
		velocity.y = JUMP_VELOCITY

	var input_dir := _read_move_input()
	var direction := (transform.basis * Vector3(input_dir.x, 0.0, input_dir.y)).normalized()
	if direction != Vector3.ZERO:
		velocity.x = direction.x * SPEED
		velocity.z = direction.z * SPEED
	else:
		velocity.x = move_toward(velocity.x, 0.0, SPEED)
		velocity.z = move_toward(velocity.z, 0.0, SPEED)

	move_and_slide()


func apply_profile(display_name: String, color: Color) -> void:
	if _name_label != null:
		_name_label.text = display_name
	if _mesh != null and _mesh.material_override is StandardMaterial3D:
		(_mesh.material_override as StandardMaterial3D).albedo_color = color


func set_sync_public_visibility(enabled: bool) -> void:
	if _sync != null:
		_sync.public_visibility = enabled


func set_sync_visibility_for(peer_id: int, enabled: bool) -> void:
	if _sync != null:
		_sync.set_visibility_for(peer_id, enabled)


func _read_move_input() -> Vector2:
	var x := 0.0
	var y := 0.0
	if Input.is_action_pressed("ui_left") or Input.is_key_pressed(KEY_A):
		x -= 1.0
	if Input.is_action_pressed("ui_right") or Input.is_key_pressed(KEY_D):
		x += 1.0
	if Input.is_action_pressed("ui_up") or Input.is_key_pressed(KEY_W):
		y -= 1.0
	if Input.is_action_pressed("ui_down") or Input.is_key_pressed(KEY_S):
		y += 1.0
	return Vector2(x, y).limit_length(1.0)
