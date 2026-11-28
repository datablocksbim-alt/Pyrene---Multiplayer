class_name RecoilController
extends Node

## Combines predictable upward/alternating horizontal camera recoil with stronger visual weapon kick.

@export var vertical_recoil: float = 0.018
@export var horizontal_recoil: float = 0.006
@export var recovery_sharpness: float = 13.0
@export var weapon_kick_distance: float = 0.055
@export var weapon_kick_rotation: float = 3.2

var camera_recoil: Vector2 = Vector2.ZERO
var weapon_kick: float = 0.0
var weapon_pitch_deg: float = 0.0
var weapon_yaw_deg: float = 0.0
var crosshair_recoil: float = 0.0

var _rng := RandomNumberGenerator.new()

func _ready() -> void:
	_rng.randomize()

func fire(shot_index: int, is_aiming: bool = false) -> void:
	var aim_scale: float = 0.68 if is_aiming else 1.0
	var horizontal_sign: float = -1.0 if shot_index % 2 == 0 else 1.0

	# In Godot (-Z forward), positive X rotation pitches upward.
	camera_recoil.x = clampf(camera_recoil.x + vertical_recoil * aim_scale, 0.0, 0.24)
	camera_recoil.y = clampf(
		camera_recoil.y + horizontal_recoil * horizontal_sign * aim_scale,
		-0.12,
		0.12
	)
	weapon_kick = minf(weapon_kick + weapon_kick_distance, 0.12)
	weapon_pitch_deg = minf(weapon_pitch_deg + weapon_kick_rotation + _rng.randf_range(0.0, 1.1), 9.5)
	weapon_yaw_deg = _rng.randf_range(-1.6, 1.6)
	crosshair_recoil = minf(crosshair_recoil + 0.34 * aim_scale, 1.25)

func update(delta: float) -> void:
	var t: float = 1.0 - exp(-recovery_sharpness * delta)
	camera_recoil = camera_recoil.lerp(Vector2.ZERO, t)
	weapon_kick = lerpf(weapon_kick, 0.0, t)
	weapon_pitch_deg = lerpf(weapon_pitch_deg, 0.0, t)
	weapon_yaw_deg = lerpf(weapon_yaw_deg, 0.0, t)
	crosshair_recoil = lerpf(crosshair_recoil, 0.0, 1.0 - exp(-9.5 * delta))
