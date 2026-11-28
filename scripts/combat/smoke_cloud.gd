class_name SmokeCloud
extends Node3D

## Realistic volumetric billowing tactical smoke cloud (ZERO geometric spheres!).
## Uses a procedural multi-octave FBM noise cloud texture + proximity fade + billowing scale/color curves
## across 4 particle layers, paired with an invisible authoritative current_radius for LOS checks.

@export var expand_seconds: float = 1.9
@export var hold_seconds: float = 14.0
@export var fade_seconds: float = 4.0
@export var max_radius: float = 5.5

var authoritative_start_msec: int = 0
var current_radius: float = 0.2
var last_wind_drift: Vector3 = Vector3.ZERO

var _use_local_elapsed: bool = false
var _elapsed_sec: float = 0.0
var _wind_vel: Vector3 = Vector3.ZERO

var _burst_particles: CPUParticles3D
var _core_particles: CPUParticles3D
var _outer_particles: CPUParticles3D
var _ground_particles: CPUParticles3D
var _cloud_mat: StandardMaterial3D

static var _realistic_smoke_tex: ImageTexture = null
static var _billow_curve: Curve = null
static var _smoke_color_ramp: Gradient = null

static func get_realistic_smoke_texture() -> Texture2D:
	if _realistic_smoke_tex != null:
		return _realistic_smoke_tex

	var noise := FastNoiseLite.new()
	noise.seed = 4091
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	noise.fractal_octaves = 4
	noise.frequency = 0.045

	var warp := FastNoiseLite.new()
	warp.seed = 8827
	warp.noise_type = FastNoiseLite.TYPE_PERLIN
	warp.frequency = 0.032

	var size: int = 96
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var half: float = float(size) * 0.5

	for y in range(size):
		for x in range(size):
			var dx: float = (float(x) - half) / half
			var dy: float = (float(y) - half) / half
			var dist: float = sqrt(dx * dx + dy * dy)

			# Warp coordinates slightly so puff silhouette has curly organic lobes instead of a circle
			var wx: float = float(x) + warp.get_noise_2d(float(x), float(y)) * 18.0
			var wy: float = float(y) + warp.get_noise_2d(float(x) + 71.0, float(y) + 37.0) * 18.0
			var n: float = noise.get_noise_2d(wx, wy) * 0.5 + 0.5 # 0..1

			var edge_warp: float = dist + (n - 0.5) * 0.34
			var radial_mask: float = 1.0 - smoothstep(0.18, 0.96, edge_warp)
			var alpha: float = clampf(radial_mask * lerpf(0.62, 1.0, n), 0.0, 1.0)

			# Subtle internal tonal variation for self-shadowed smoke depth
			var shade: float = lerpf(0.76, 0.98, clampf(n * 0.85 + (1.0 - dist) * 0.25, 0.0, 1.0))
			img.set_pixel(x, y, Color(shade, shade * 1.01, shade * 1.02, alpha))

	img.generate_mipmaps()
	_realistic_smoke_tex = ImageTexture.create_from_image(img)
	return _realistic_smoke_tex

static func _get_puff_texture() -> Texture2D:
	return get_realistic_smoke_texture()

static func _ensure_curves() -> void:
	if _billow_curve == null:
		_billow_curve = Curve.new()
		_billow_curve.add_point(Vector2(0.0, 0.42))
		_billow_curve.add_point(Vector2(0.30, 0.92))
		_billow_curve.add_point(Vector2(1.0, 1.38))

	if _smoke_color_ramp == null:
		_smoke_color_ramp = Gradient.new()
		_smoke_color_ramp.colors = PackedColorArray([
			Color(0.92, 0.93, 0.94, 0.0),
			Color(0.90, 0.91, 0.93, 0.88),
			Color(0.84, 0.86, 0.89, 0.76),
			Color(0.78, 0.80, 0.84, 0.0)
		])
		_smoke_color_ramp.offsets = PackedFloat32Array([0.0, 0.14, 0.68, 1.0])

func _ready() -> void:
	_build_visual_layers()

func start(server_start_msec: int) -> void:
	authoritative_start_msec = server_start_msec
	_use_local_elapsed = false
	_update_lifecycle(0.0)

func start_synced(already_elapsed_sec: float = 0.0) -> void:
	_elapsed_sec = maxf(0.0, already_elapsed_sec)
	authoritative_start_msec = Time.get_ticks_msec() - int(_elapsed_sec * 1000.0)
	_use_local_elapsed = true
	_update_lifecycle(0.0)

func apply_wind_gust(push_dir: Vector3, strength: float, delta: float) -> void:
	var flat_push := Vector3(push_dir.x, 0.0, push_dir.z)
	if flat_push.length_squared() < 0.001:
		flat_push = Vector3.FORWARD
	else:
		flat_push = flat_push.normalized()
	_wind_vel = _wind_vel.lerp(flat_push * clampf(strength, 0.0, 5.5), 1.0 - exp(-8.0 * maxf(delta, 0.016)))
	last_wind_drift = _wind_vel

func _process(delta: float) -> void:
	if _wind_vel.length_squared() > 0.002:
		global_position += _wind_vel * delta * 0.42
		_wind_vel = _wind_vel.lerp(Vector3.ZERO, 1.0 - exp(-4.5 * delta))
		if _outer_particles != null:
			_outer_particles.gravity = Vector3(_wind_vel.x * 1.4, 0.16, _wind_vel.z * 1.4)
		if _ground_particles != null:
			_ground_particles.gravity = Vector3(_wind_vel.x * 1.8, 0.04, _wind_vel.z * 1.8)
	_update_lifecycle(delta)

func _update_lifecycle(delta: float) -> void:
	var elapsed: float = 0.0
	if _use_local_elapsed:
		_elapsed_sec += delta
		elapsed = _elapsed_sec
	else:
		elapsed = float(Time.get_ticks_msec() - authoritative_start_msec) / 1000.0

	if elapsed < expand_seconds:
		var t: float = smoothstep(0.0, 1.0, clampf(elapsed / expand_seconds, 0.0, 1.0))
		current_radius = lerpf(0.35, max_radius, t)
		_set_visual_density(t, current_radius)
	elif elapsed < expand_seconds + hold_seconds:
		current_radius = max_radius
		_set_visual_density(1.0, current_radius)
	else:
		var fade_t: float = (elapsed - expand_seconds - hold_seconds) / fade_seconds
		var density: float = 1.0 - clampf(fade_t, 0.0, 1.0)
		current_radius = max_radius * lerpf(0.35, 1.0, density)
		_set_visual_density(density, current_radius)
		if fade_t >= 1.0:
			current_radius = 0.0
			queue_free()
			return

func _set_visual_density(density: float, radius: float) -> void:
	var clamped: float = clampf(density, 0.0, 1.0)
	if _cloud_mat != null:
		_cloud_mat.albedo_color.a = 0.90 * clamped
	if _core_particles != null:
		_core_particles.emission_sphere_radius = maxf(0.6, radius * 0.48)
		_core_particles.emitting = clamped > 0.14
	if _outer_particles != null:
		_outer_particles.emission_sphere_radius = maxf(0.8, radius * 0.72)
		_outer_particles.emitting = clamped > 0.16
	if _ground_particles != null:
		var g_ext: float = maxf(0.8, radius * 0.76)
		_ground_particles.emission_box_extents = Vector3(g_ext, 0.25, g_ext)
		_ground_particles.emitting = clamped > 0.12

func _build_visual_layers() -> void:
	_ensure_curves()

	# Soft shaded & proximity-faded volumetric puff material (NO SphereMesh volumes!)
	_cloud_mat = StandardMaterial3D.new()
	_cloud_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_cloud_mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
	_cloud_mat.vertex_color_use_as_albedo = true
	_cloud_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	_cloud_mat.billboard_keep_scale = true
	_cloud_mat.proximity_fade_enabled = true
	_cloud_mat.proximity_fade_distance = 0.85
	_cloud_mat.albedo_texture = get_realistic_smoke_texture()
	_cloud_mat.albedo_color = Color(0.92, 0.93, 0.95, 0.90)
	_cloud_mat.roughness = 1.0

	var core_quad := QuadMesh.new()
	core_quad.size = Vector2(4.2, 4.2)
	core_quad.material = _cloud_mat

	# Layer 1: Fast initial canister burst
	_burst_particles = CPUParticles3D.new()
	_burst_particles.mesh = core_quad
	_burst_particles.one_shot = true
	_burst_particles.explosiveness = 0.92
	_burst_particles.amount = 24
	_burst_particles.lifetime = 2.6
	_burst_particles.direction = Vector3.UP
	_burst_particles.spread = 88.0
	_burst_particles.gravity = Vector3(0.0, 0.15, 0.0)
	_burst_particles.initial_velocity_min = 2.0
	_burst_particles.initial_velocity_max = 5.0
	_burst_particles.damping_min = 2.0
	_burst_particles.damping_max = 3.2
	_burst_particles.angle_min = -180.0
	_burst_particles.angle_max = 180.0
	_burst_particles.angular_velocity_min = -22.0
	_burst_particles.angular_velocity_max = 22.0
	_burst_particles.scale_amount_curve = _billow_curve
	_burst_particles.color_ramp = _smoke_color_ramp
	_burst_particles.position = Vector3(0.0, 0.45, 0.0)
	add_child(_burst_particles)
	_burst_particles.emitting = true

	# Layer 2: Dense billowing interior core (overlapping organic puffs, zero hard sphere!)
	_core_particles = CPUParticles3D.new()
	_core_particles.mesh = core_quad
	_core_particles.amount = 44
	_core_particles.lifetime = 3.6
	_core_particles.preprocess = 0.25
	_core_particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	_core_particles.emission_sphere_radius = 2.2
	_core_particles.direction = Vector3.UP
	_core_particles.spread = 105.0
	_core_particles.gravity = Vector3(0.0, 0.28, 0.0)
	_core_particles.initial_velocity_min = 0.35
	_core_particles.initial_velocity_max = 1.10
	_core_particles.damping_min = 0.6
	_core_particles.damping_max = 1.2
	_core_particles.angle_min = -180.0
	_core_particles.angle_max = 180.0
	_core_particles.angular_velocity_min = -16.0
	_core_particles.angular_velocity_max = 16.0
	_core_particles.scale_amount_curve = _billow_curve
	_core_particles.color_ramp = _smoke_color_ramp
	_core_particles.position = Vector3(0.0, 1.75, 0.0)
	add_child(_core_particles)

	# Layer 3: Slow curling outer plumes
	var outer_quad := QuadMesh.new()
	outer_quad.size = Vector2(5.2, 5.2)
	outer_quad.material = _cloud_mat
	_outer_particles = CPUParticles3D.new()
	_outer_particles.mesh = outer_quad
	_outer_particles.amount = 28
	_outer_particles.lifetime = 4.4
	_outer_particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	_outer_particles.emission_sphere_radius = 3.5
	_outer_particles.direction = Vector3(0.22, 0.90, 0.14).normalized()
	_outer_particles.spread = 115.0
	_outer_particles.gravity = Vector3(0.06, 0.16, -0.04)
	_outer_particles.initial_velocity_min = 0.25
	_outer_particles.initial_velocity_max = 0.85
	_outer_particles.angle_min = -180.0
	_outer_particles.angle_max = 180.0
	_outer_particles.angular_velocity_min = -14.0
	_outer_particles.angular_velocity_max = 14.0
	_outer_particles.scale_amount_curve = _billow_curve
	_outer_particles.color_ramp = _smoke_color_ramp
	_outer_particles.position = Vector3(0.0, 2.1, 0.0)
	add_child(_outer_particles)

	# Layer 4: Low ground-hugging smoke blanket
	var ground_quad := QuadMesh.new()
	ground_quad.size = Vector2(5.4, 3.4)
	ground_quad.material = _cloud_mat
	_ground_particles = CPUParticles3D.new()
	_ground_particles.mesh = ground_quad
	_ground_particles.amount = 24
	_ground_particles.lifetime = 4.0
	_ground_particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	_ground_particles.emission_box_extents = Vector3(3.6, 0.25, 3.6)
	_ground_particles.direction = Vector3.UP
	_ground_particles.spread = 98.0
	_ground_particles.gravity = Vector3(0.0, 0.04, 0.0)
	_ground_particles.initial_velocity_min = 0.15
	_ground_particles.initial_velocity_max = 0.50
	_ground_particles.angle_min = -180.0
	_ground_particles.angle_max = 180.0
	_ground_particles.angular_velocity_min = -10.0
	_ground_particles.angular_velocity_max = 10.0
	_ground_particles.scale_amount_curve = _billow_curve
	_ground_particles.color_ramp = _smoke_color_ramp
	_ground_particles.position = Vector3(0.0, 0.72, 0.0)
	add_child(_ground_particles)
