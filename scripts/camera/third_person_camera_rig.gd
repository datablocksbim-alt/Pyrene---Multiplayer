class_name ThirdPersonCameraRig
extends Node3D

## Over-the-shoulder camera rig with immediate mouse rotation, damped positional follow,
## smooth shoulder switching, ADS/sprint FOV transitions, and decaying camera impulses.

@export var default_fov: float = 68.0
@export var aim_fov: float = 58.0
@export var sprint_fov: float = 73.0
@export var first_person_fov: float = 75.0
@export var fov_speed: float = 9.0

@export var shoulder_distance: float = 1.75
@export var aim_distance: float = 1.42
@export var shoulder_offset: float = 0.58
@export var vertical_offset: float = 0.22
@export var follow_sharpness: float = 18.0
@export var shoulder_switch_sharpness: float = 14.0
@export var impulse_decay: float = 16.0

var aiming: bool = false
var sprinting: bool = false
var right_shoulder: bool = true
var first_person: bool = false

var _camera: Camera3D
var _spring_arm: SpringArm3D
var _camera_impulse: Vector2 = Vector2.ZERO
var _smoothed_target: Vector3 = Vector3.ZERO
var _current_side: float = 1.0
var _initialized: bool = false
var _tremor_intensity: float = 0.0
var _tremor_timer: float = 0.0
var _tremor_duration: float = 0.4
var _tremor_phase: float = 0.0
var last_shake_amplitude: float = 0.0

func setup(camera: Camera3D, spring_arm: SpringArm3D) -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_camera = camera
	_spring_arm = spring_arm
	if _spring_arm != null:
		_spring_arm.spring_length = shoulder_distance
	if _camera != null:
		_camera.fov = default_fov

func snap_to_target(target_position: Vector3) -> void:
	_smoothed_target = target_position
	_initialized = true
	if is_inside_tree():
		global_position = target_position

func add_camera_impulse(pitch: float, yaw: float) -> void:
	_camera_impulse += Vector2(pitch, yaw)

func add_ground_tremor(intensity: float, duration: float = 0.42) -> void:
	_tremor_intensity = maxf(_tremor_intensity, intensity)
	_tremor_duration = maxf(0.10, duration)
	_tremor_timer = maxf(_tremor_timer, _tremor_duration)
	last_shake_amplitude = _tremor_intensity

func switch_shoulder() -> void:
	right_shoulder = not right_shoulder

func update_camera(
	delta: float,
	target_position: Vector3,
	base_yaw: float,
	base_pitch: float,
	recoil_offset: Vector2 = Vector2.ZERO
) -> void:
	if not _initialized:
		_smoothed_target = target_position
		_initialized = true

	var follow_t: float = 1.0 - exp(-follow_sharpness * delta)
	_smoothed_target = _smoothed_target.lerp(target_position, follow_t)

	var shake_pitch: float = 0.0
	var shake_yaw: float = 0.0
	var shake_y: float = 0.0
	if _tremor_timer > 0.0:
		_tremor_timer = maxf(0.0, _tremor_timer - delta)
		_tremor_phase += delta * 44.0
		var env_t: float = clampf(_tremor_timer / maxf(_tremor_duration, 0.05), 0.0, 1.0)
		var cur_amp: float = _tremor_intensity * env_t * env_t
		last_shake_amplitude = cur_amp
		shake_pitch = sin(_tremor_phase * 1.15) * cur_amp
		shake_yaw = cos(_tremor_phase * 0.88) * cur_amp * 0.65
		shake_y = sin(_tremor_phase * 1.7) * cur_amp * 0.85
		if _tremor_timer <= 0.0:
			_tremor_intensity = 0.0
			last_shake_amplitude = 0.0

	if is_inside_tree():
		global_position = _smoothed_target + Vector3(0.0, shake_y, 0.0)
	else:
		position = _smoothed_target + Vector3(0.0, shake_y, 0.0)

	var want_side: float = 1.0 if right_shoulder else -1.0
	var side_t: float = 1.0 - exp(-shoulder_switch_sharpness * delta)
	_current_side = lerpf(_current_side, want_side, side_t)

	if _spring_arm != null:
		if first_person:
			_spring_arm.spring_length = 0.0
			_spring_arm.position = Vector3.ZERO
		else:
			var want_dist: float = aim_distance if aiming else shoulder_distance
			_spring_arm.spring_length = lerpf(_spring_arm.spring_length, want_dist, side_t)
			_spring_arm.position = Vector3(
				shoulder_offset * _current_side,
				vertical_offset,
				0.0
			)

	rotation.y = base_yaw + _camera_impulse.y + recoil_offset.y + shake_yaw
	rotation.x = clampf(
		base_pitch + _camera_impulse.x + recoil_offset.x + shake_pitch,
		deg_to_rad(-80.0),
		deg_to_rad(80.0)
	)

	if _camera != null:
		var target_fov: float = default_fov
		if first_person:
			target_fov = (aim_fov + 4.0) if aiming else first_person_fov
		elif aiming:
			target_fov = aim_fov
		elif sprinting:
			target_fov = sprint_fov

		_camera.fov = lerpf(
			_camera.fov,
			target_fov,
			1.0 - exp(-fov_speed * delta)
		)

	_camera_impulse = _camera_impulse.lerp(
		Vector2.ZERO,
		1.0 - exp(-impulse_decay * delta)
	)
