class_name TrajectoryPreview
extends Node3D

## Predicts parabolic throwable flight and renders a dotted arc + high-contrast ground landing beacon.

const MAX_DOTS: int = 28

var _dots: Array[MeshInstance3D] = []
var _landing_ring: MeshInstance3D
var _landing_spike: MeshInstance3D
var _dot_material: StandardMaterial3D
var _beacon_material: StandardMaterial3D

func _ready() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_dot_material = StandardMaterial3D.new()
	_dot_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_dot_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_dot_material.albedo_color = Color(1.0, 0.52, 0.18, 0.88)
	_dot_material.emission_enabled = true
	_dot_material.emission = Color(1.0, 0.45, 0.12)
	_dot_material.emission_energy_multiplier = 2.6

	_beacon_material = StandardMaterial3D.new()
	_beacon_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_beacon_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_beacon_material.albedo_color = Color(1.0, 0.34, 0.16, 0.85)
	_beacon_material.emission_enabled = true
	_beacon_material.emission = Color(1.0, 0.30, 0.12)
	_beacon_material.emission_energy_multiplier = 3.2

	var sphere := SphereMesh.new()
	sphere.radius = 0.045
	sphere.height = 0.09
	sphere.material = _dot_material

	for _i in range(MAX_DOTS):
		var dot := MeshInstance3D.new()
		dot.mesh = sphere
		dot.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		dot.visible = false
		add_child(dot)
		_dots.append(dot)

	_landing_ring = MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 0.36
	torus.outer_radius = 0.46
	torus.material = _beacon_material
	_landing_ring.mesh = torus
	_landing_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_landing_ring.visible = false
	add_child(_landing_ring)

	_landing_spike = MeshInstance3D.new()
	var spike := CylinderMesh.new()
	spike.top_radius = 0.015
	spike.bottom_radius = 0.04
	spike.height = 1.35
	spike.material = _beacon_material
	_landing_spike.mesh = spike
	_landing_spike.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_landing_spike.visible = false
	add_child(_landing_spike)

static func calculate_trajectory(
	space: PhysicsDirectSpaceState3D,
	start: Vector3,
	initial_velocity: Vector3,
	gravity: Vector3,
	exclude: Array[RID] = [],
	step_seconds: float = 0.08,
	point_count: int = 28
) -> PackedVector3Array:
	var points := PackedVector3Array()
	var pos: Vector3 = start
	var vel: Vector3 = initial_velocity
	points.append(pos)

	for _index in range(point_count):
		var next_velocity: Vector3 = vel + gravity * step_seconds
		var next_position: Vector3 = pos + (vel + next_velocity) * 0.5 * step_seconds

		if space != null:
			var query := PhysicsRayQueryParameters3D.create(pos, next_position, 7, exclude)
			var hit: Dictionary = space.intersect_ray(query)
			if not hit.is_empty():
				points.append(hit["position"] as Vector3)
				break

		points.append(next_position)
		pos = next_position
		vel = next_velocity

	return points

func update_preview(
	space: PhysicsDirectSpaceState3D,
	start: Vector3,
	initial_velocity: Vector3,
	gravity: Vector3,
	exclude: Array[RID] = []
) -> void:
	var points: PackedVector3Array = calculate_trajectory(
		space,
		start,
		initial_velocity,
		gravity,
		exclude,
		0.075,
		MAX_DOTS
	)
	visible = true

	var count: int = points.size()
	for i in range(MAX_DOTS):
		if i < count:
			_dots[i].visible = true
			_dots[i].global_position = points[i]
		else:
			_dots[i].visible = false

	if count >= 2:
		var landing: Vector3 = points[count - 1]
		_landing_ring.visible = true
		_landing_ring.global_position = landing + Vector3(0.0, 0.04, 0.0)
		_landing_spike.visible = true
		_landing_spike.global_position = landing + Vector3(0.0, 0.68, 0.0)
	else:
		_landing_ring.visible = false
		_landing_spike.visible = false

func hide_preview() -> void:
	visible = false
	for dot in _dots:
		dot.visible = false
	if _landing_ring != null:
		_landing_ring.visible = false
	if _landing_spike != null:
		_landing_spike.visible = false
