class_name BulletTracer
extends Node3D

## Crisp high-velocity projectile bolt + pre-cached muzzle smoke wisp (zero per-shot material allocations).

@export var projectile_speed: float = 220.0
@export var max_bolt_length: float = 2.1

static var _core_mesh: BoxMesh = null
static var _glow_mesh: BoxMesh = null
static var _muzzle_flash_mesh: QuadMesh = null
static var _muzzle_puff_mesh: QuadMesh = null
static var _puff_scale_curve: Curve = null
static var _puff_color_ramp: Gradient = null

var _start: Vector3 = Vector3.ZERO
var _finish: Vector3 = Vector3.ZERO
var _dir: Vector3 = Vector3.FORWARD
var _total_dist: float = 0.0
var _travel_dist: float = 0.0
var _bolt_root: Node3D

static func _ensure_shared_resources() -> void:
	if _core_mesh != null:
		return

	var core_mat := StandardMaterial3D.new()
	core_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	core_mat.albedo_color = Color(0.96, 0.99, 1.0, 1.0)
	core_mat.emission_enabled = true
	core_mat.emission = Color(0.85, 0.96, 1.0)
	core_mat.emission_energy_multiplier = 6.5

	_core_mesh = BoxMesh.new()
	_core_mesh.size = Vector3(0.011, 0.011, 1.0)
	_core_mesh.material = core_mat

	var glow_mat := StandardMaterial3D.new()
	glow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	glow_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	glow_mat.albedo_color = Color(0.38, 0.84, 1.0, 0.48)
	glow_mat.emission_enabled = true
	glow_mat.emission = Color(0.32, 0.78, 1.0)
	glow_mat.emission_energy_multiplier = 3.2

	_glow_mesh = BoxMesh.new()
	_glow_mesh.size = Vector3(0.028, 0.028, 1.0)
	_glow_mesh.material = glow_mat

	var flash_mat := StandardMaterial3D.new()
	flash_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	flash_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	flash_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	flash_mat.albedo_texture = SmokeCloud.get_realistic_smoke_texture()
	flash_mat.albedo_color = Color(0.65, 0.92, 1.0, 0.92)
	flash_mat.emission_enabled = true
	flash_mat.emission = Color(0.45, 0.86, 1.0)
	flash_mat.emission_energy_multiplier = 4.5

	_muzzle_flash_mesh = QuadMesh.new()
	_muzzle_flash_mesh.size = Vector2(0.24, 0.24)
	_muzzle_flash_mesh.material = flash_mat

	var puff_mat := StandardMaterial3D.new()
	puff_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	puff_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	puff_mat.vertex_color_use_as_albedo = true
	puff_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	puff_mat.billboard_keep_scale = true
	puff_mat.albedo_texture = SmokeCloud.get_realistic_smoke_texture()
	puff_mat.albedo_color = Color(0.88, 0.91, 0.94, 0.45)

	_muzzle_puff_mesh = QuadMesh.new()
	_muzzle_puff_mesh.size = Vector2(0.26, 0.26)
	_muzzle_puff_mesh.material = puff_mat

	_puff_scale_curve = Curve.new()
	_puff_scale_curve.add_point(Vector2(0.0, 0.45))
	_puff_scale_curve.add_point(Vector2(1.0, 1.65))

	_puff_color_ramp = Gradient.new()
	_puff_color_ramp.colors = PackedColorArray([
		Color(0.92, 0.94, 0.96, 0.55),
		Color(0.80, 0.84, 0.88, 0.0)
	])
	_puff_color_ramp.offsets = PackedFloat32Array([0.0, 1.0])

func show_tracer(start: Vector3, finish: Vector3) -> void:
	_ensure_shared_resources()
	var delta_vec: Vector3 = finish - start
	_total_dist = delta_vec.length()
	if _total_dist <= 0.08:
		queue_free()
		return

	_start = start
	_finish = finish
	_dir = delta_vec / _total_dist
	_travel_dist = 0.0

	_bolt_root = Node3D.new()
	add_child(_bolt_root)

	var core_inst := MeshInstance3D.new()
	core_inst.mesh = _core_mesh
	core_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_bolt_root.add_child(core_inst)

	var glow_inst := MeshInstance3D.new()
	glow_inst.mesh = _glow_mesh
	glow_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_bolt_root.add_child(glow_inst)

	var up_vec: Vector3 = Vector3.FORWARD if absf(_dir.dot(Vector3.UP)) > 0.98 else Vector3.UP
	if is_inside_tree():
		global_position = _start
		look_at(_finish, up_vec)
	else:
		position = _start

	_update_bolt_geometry()

func _process(delta: float) -> void:
	_travel_dist += projectile_speed * delta
	if _travel_dist >= _total_dist:
		queue_free()
		return
	_update_bolt_geometry()

func _update_bolt_geometry() -> void:
	if _bolt_root == null:
		return
	var head_d: float = minf(_travel_dist + max_bolt_length, _total_dist)
	var tail_d: float = maxf(0.0, _travel_dist)
	var seg_len: float = maxf(0.06, head_d - tail_d)
	var mid_d: float = (head_d + tail_d) * 0.5
	# Local -Z points toward _finish after look_at(_finish)
	_bolt_root.position = Vector3(0.0, 0.0, -mid_d)
	_bolt_root.scale = Vector3(1.0, 1.0, seg_len)

static func spawn_tracer_in_scene(scene_root: Node, start: Vector3, finish: Vector3) -> BulletTracer:
	if scene_root == null:
		return null
	var tracer := BulletTracer.new()
	scene_root.add_child(tracer)
	tracer.show_tracer(start, finish)
	return tracer

static func spawn_muzzle_puff(scene_root: Node, origin: Vector3, direction: Vector3) -> void:
	if scene_root == null:
		return
	_ensure_shared_resources()

	# Zero-light crisp unshaded muzzle flash sprite (avoids Vulkan OmniLight3D hitching)
	var flash_sprite := MeshInstance3D.new()
	flash_sprite.mesh = _muzzle_flash_mesh
	flash_sprite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	scene_root.add_child(flash_sprite)
	flash_sprite.global_position = origin
	var ft := scene_root.get_tree().create_timer(0.038)
	ft.timeout.connect(func() -> void:
		if is_instance_valid(flash_sprite):
			flash_sprite.queue_free()
	)

	var puff := CPUParticles3D.new()
	puff.mesh = _muzzle_puff_mesh
	puff.one_shot = true
	puff.explosiveness = 0.94
	puff.amount = 4
	puff.lifetime = 0.28
	puff.direction = direction.normalized() if direction.length_squared() > 0.001 else Vector3.FORWARD
	puff.spread = 20.0
	puff.gravity = Vector3(0.0, 1.1, 0.0)
	puff.initial_velocity_min = 1.2
	puff.initial_velocity_max = 2.8
	puff.damping_min = 3.0
	puff.damping_max = 4.5
	puff.scale_amount_curve = _puff_scale_curve
	puff.color_ramp = _puff_color_ramp

	scene_root.add_child(puff)
	puff.global_position = origin
	puff.emitting = true
	puff.finished.connect(puff.queue_free)
