class_name ImpactEffect
extends Node3D

## Zero-lag pre-cached layered surface & target impact FX:
## - Crisp unshaded contact spark flash (zero dynamic OmniLight3D shader/cluster hitches)
## - Directional chips + bright metallic/stone sparks
## - Realistic rising smoke plume on target & surface hits
## - Pooled 2D/3D procedural audio players

static var _audio_cache: Dictionary = {}
static var _pool_3d: Array[AudioStreamPlayer3D] = []
static var _pool_3d_idx: int = 0
static var _pool_2d: Array[AudioStreamPlayer] = []
static var _pool_2d_idx: int = 0

static var _shared_ready: bool = false
static var _flash_mesh: QuadMesh = null
static var _mark_mesh: QuadMesh = null
static var _spark_mesh: BoxMesh = null
static var _chip_meshes: Dictionary = {}
static var _smoke_meshes: Dictionary = {}
static var _smoke_curve: Curve = null
static var _smoke_ramp: Gradient = null

var _flash_quad: MeshInstance3D
var _age: float = 0.0
var _max_lifetime: float = 2.6

static func _ensure_shared_fx_resources() -> void:
	if _shared_ready:
		return
	_shared_ready = true

	var fmat := StandardMaterial3D.new()
	fmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	fmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	fmat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	fmat.albedo_texture = SmokeCloud.get_realistic_smoke_texture()
	fmat.albedo_color = Color(1.0, 0.88, 0.58, 0.95)
	fmat.emission_enabled = true
	fmat.emission = Color(1.0, 0.72, 0.30)
	fmat.emission_energy_multiplier = 4.2
	_flash_mesh = QuadMesh.new()
	_flash_mesh.size = Vector2(0.22, 0.22)
	_flash_mesh.material = fmat

	var mmat := StandardMaterial3D.new()
	mmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mmat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mmat.albedo_color = Color(0.06, 0.06, 0.07, 0.68)
	mmat.roughness = 0.95
	_mark_mesh = QuadMesh.new()
	_mark_mesh.size = Vector2(0.10, 0.10)
	_mark_mesh.material = mmat

	var smat := StandardMaterial3D.new()
	smat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	smat.albedo_color = Color(1.0, 0.80, 0.36)
	smat.emission_enabled = true
	smat.emission = Color(1.0, 0.60, 0.16)
	smat.emission_energy_multiplier = 5.0
	_spark_mesh = BoxMesh.new()
	_spark_mesh.size = Vector3(0.012, 0.012, 0.07)
	_spark_mesh.material = smat

	var palette: Dictionary = {
		&"stone": Color(0.65, 0.62, 0.56),
		&"earth": Color(0.38, 0.27, 0.17),
		&"metal": Color(0.95, 0.62, 0.25),
		&"character": Color(0.45, 0.86, 1.0),
	}
	var smoke_tint: Dictionary = {
		&"stone": Color(0.84, 0.83, 0.80, 0.62),
		&"earth": Color(0.66, 0.58, 0.48, 0.62),
		&"metal": Color(0.82, 0.85, 0.88, 0.66),
		&"character": Color(0.88, 0.92, 0.96, 0.72),
	}

	for key: StringName in palette:
		var cmat := StandardMaterial3D.new()
		cmat.albedo_color = palette[key] as Color
		cmat.roughness = 0.86
		var cmesh := BoxMesh.new()
		cmesh.size = Vector3(0.025, 0.025, 0.025)
		cmesh.material = cmat
		_chip_meshes[key] = cmesh

		var smk_mat := StandardMaterial3D.new()
		smk_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		smk_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		smk_mat.vertex_color_use_as_albedo = true
		smk_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		smk_mat.billboard_keep_scale = true
		smk_mat.proximity_fade_enabled = true
		smk_mat.proximity_fade_distance = 0.20
		smk_mat.albedo_texture = SmokeCloud.get_realistic_smoke_texture()
		smk_mat.albedo_color = smoke_tint[key] as Color
		var smk_quad := QuadMesh.new()
		smk_quad.size = Vector2(0.46, 0.46)
		smk_quad.material = smk_mat
		_smoke_meshes[key] = smk_quad

	_smoke_curve = Curve.new()
	_smoke_curve.add_point(Vector2(0.0, 0.35))
	_smoke_curve.add_point(Vector2(0.45, 0.95))
	_smoke_curve.add_point(Vector2(1.0, 1.65))

	_smoke_ramp = Gradient.new()
	_smoke_ramp.colors = PackedColorArray([
		Color(0.95, 0.95, 0.95, 0.78),
		Color(0.85, 0.87, 0.89, 0.42),
		Color(0.76, 0.79, 0.82, 0.0)
	])
	_smoke_ramp.offsets = PackedFloat32Array([0.0, 0.5, 1.0])

func align_to_normal(normal: Vector3) -> void:
	var n: Vector3 = normal.normalized() if normal.length_squared() > 0.001 else Vector3.UP
	var target: Vector3 = (global_position if is_inside_tree() else position) + n
	var up_vec: Vector3 = Vector3.FORWARD if absf(n.dot(Vector3.UP)) > 0.98 else Vector3.UP
	if is_inside_tree():
		look_at(target, up_vec)

func configure(
	_base_color: Color,
	fragment_count: int,
	_dust_scale: float,
	with_sparks: bool,
	surface_type: StringName = &"stone"
) -> void:
	_ensure_shared_fx_resources()
	var resolved_key: StringName = surface_type if _chip_meshes.has(surface_type) else &"stone"

	# 1. Crisp contact flash sprite (no OmniLight3D rebuild hitch!)
	_flash_quad = MeshInstance3D.new()
	_flash_quad.mesh = _flash_mesh
	_flash_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_flash_quad.position = Vector3(0.0, 0.0, -0.025)
	add_child(_flash_quad)

	# 2. Bullet mark (skip floating decal on dynamic characters)
	if surface_type != &"character":
		var mark := MeshInstance3D.new()
		mark.mesh = _mark_mesh
		mark.position = Vector3(0.0, 0.0, -0.008)
		mark.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mark)

	var out_dir: Vector3 = -global_basis.z if is_inside_tree() else Vector3.UP

	# 3. Directional fragments
	var frags := CPUParticles3D.new()
	frags.mesh = _chip_meshes[resolved_key] as BoxMesh
	frags.one_shot = true
	frags.explosiveness = 0.96
	frags.amount = clampi(fragment_count / 2, 4, 9)
	frags.lifetime = 0.42
	frags.local_coords = false
	frags.direction = out_dir
	frags.spread = 44.0
	frags.gravity = Vector3(0.0, -12.0, 0.0)
	frags.initial_velocity_min = 2.4
	frags.initial_velocity_max = 5.4
	add_child(frags)
	frags.emitting = true

	# 4. Realistic rising target/impact smoke wisps
	var smoke := CPUParticles3D.new()
	smoke.mesh = _smoke_meshes[resolved_key] as QuadMesh
	smoke.one_shot = true
	smoke.explosiveness = 0.88
	smoke.amount = 7 if surface_type == &"character" else 6
	smoke.lifetime = 0.95
	smoke.local_coords = false
	smoke.direction = (out_dir * 0.55 + Vector3.UP * 0.65).normalized()
	smoke.spread = 48.0
	smoke.gravity = Vector3(0.0, 1.35, 0.0)
	smoke.initial_velocity_min = 0.45
	smoke.initial_velocity_max = 1.45
	smoke.damping_min = 1.6
	smoke.damping_max = 2.8
	smoke.angle_min = -180.0
	smoke.angle_max = 180.0
	smoke.angular_velocity_min = -35.0
	smoke.angular_velocity_max = 35.0
	smoke.scale_amount_curve = _smoke_curve
	smoke.color_ramp = _smoke_ramp
	add_child(smoke)
	smoke.emitting = true

	# 5. Crisp high-speed sparks
	if with_sparks:
		var sparks := CPUParticles3D.new()
		sparks.mesh = _spark_mesh
		sparks.one_shot = true
		sparks.explosiveness = 0.98
		sparks.amount = 7
		sparks.lifetime = 0.20
		sparks.local_coords = false
		sparks.direction = out_dir
		sparks.spread = 52.0
		sparks.gravity = Vector3(0.0, -9.8, 0.0)
		sparks.initial_velocity_min = 4.5
		sparks.initial_velocity_max = 9.0
		add_child(sparks)
		sparks.emitting = true

	# 6. Pooled surface sound
	var snd_kind: StringName = &"metal" if surface_type == &"character" else resolved_key
	play_procedural_3d(self, snd_kind, -7.0)

func _process(delta: float) -> void:
	_age += delta
	if _age >= 0.042 and _flash_quad != null and _flash_quad.visible:
		_flash_quad.visible = false
	if _age >= _max_lifetime:
		queue_free()

static func spawn_impact_fx(
	scene_root: Node,
	world_pos: Vector3,
	normal: Vector3,
	surface_type: StringName
) -> ImpactEffect:
	if scene_root == null:
		return null
	var fx := ImpactEffect.new()
	scene_root.add_child(fx)
	fx.global_position = world_pos
	fx.align_to_normal(normal)

	match surface_type:
		&"stone":
			fx.configure(Color(0.65, 0.62, 0.56), 12, 0.60, true, &"stone")
		&"earth":
			fx.configure(Color(0.38, 0.27, 0.17), 10, 0.80, false, &"earth")
		&"metal":
			fx.configure(Color(1.0, 0.58, 0.20), 10, 0.45, true, &"metal")
		&"character":
			fx.configure(Color(0.45, 0.86, 1.0), 10, 0.55, true, &"character")
		_:
			fx.configure(Color(0.85, 0.85, 0.85), 8, 0.45, false, &"stone")
	return fx

static func get_synthesized_stream(sound_kind: StringName) -> AudioStreamWAV:
	if _audio_cache.has(sound_kind):
		return _audio_cache[sound_kind] as AudioStreamWAV

	var mix_rate: int = 22050
	var duration: float = 0.10
	match sound_kind:
		&"gunshot":
			duration = 0.12
		&"smoke_pop":
			duration = 0.42
		&"hit_marker":
			duration = 0.05
		&"reload":
			duration = 0.11
		_:
			duration = 0.085

	var sample_count: int = int(float(mix_rate) * duration)
	var bytes := PackedByteArray()
	bytes.resize(sample_count * 2)

	var rng := RandomNumberGenerator.new()
	rng.seed = int(sound_kind.hash())

	for i in range(sample_count):
		var t: float = float(i) / float(mix_rate)
		var env: float = exp(-t * 28.0)
		var sample: float = 0.0
		match sound_kind:
			&"gunshot":
				env = exp(-t * 26.0)
				var punch: float = sin(TAU * (165.0 * exp(-t * 20.0)) * t) * 0.68
				var crack: float = rng.randf_range(-1.0, 1.0) * exp(-t * 42.0) * 0.72
				sample = (punch + crack) * env
			&"metal":
				env = exp(-t * 34.0)
				sample = (sin(TAU * 1420.0 * t) * 0.42 + sin(TAU * 2380.0 * t) * 0.28 + rng.randf_range(-0.4, 0.4)) * env
			&"earth":
				env = exp(-t * 34.0)
				sample = (sin(TAU * 95.0 * t) * 0.55 + rng.randf_range(-0.6, 0.6) * 0.45) * env
			&"smoke_pop":
				var pop_env: float = exp(-t * 22.0)
				var hiss_env: float = exp(-t * 4.5) * 0.45
				sample = sin(TAU * 210.0 * t) * pop_env * 0.5 + rng.randf_range(-1.0, 1.0) * hiss_env
			&"hit_marker":
				env = exp(-t * 55.0)
				sample = (sin(TAU * 1850.0 * t) * 0.55 + sin(TAU * 2750.0 * t) * 0.35) * env
			&"reload":
				var click2: float = exp(-absf(t - 0.065) * 90.0)
				sample = rng.randf_range(-0.8, 0.8) * (exp(-t * 70.0) + click2) * 0.6
			&"bounce":
				env = exp(-t * 45.0)
				sample = (sin(TAU * 920.0 * t) * 0.5 + rng.randf_range(-0.3, 0.3)) * env
			_:
				env = exp(-t * 36.0)
				sample = (sin(TAU * 340.0 * t) * 0.35 + rng.randf_range(-0.8, 0.8) * 0.65) * env

		var pcm: int = clampi(int(clampf(sample, -1.0, 1.0) * 28000.0), -32767, 32767)
		bytes[i * 2] = pcm & 0xFF
		bytes[i * 2 + 1] = (pcm >> 8) & 0xFF

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = mix_rate
	wav.stereo = false
	wav.data = bytes
	_audio_cache[sound_kind] = wav
	return wav

static func play_procedural_3d(context_node: Node, sound_kind: StringName, volume_db: float = -5.0) -> void:
	if context_node == null or not context_node.is_inside_tree():
		return
	var scene_root: Node = context_node.get_tree().current_scene
	if scene_root == null:
		scene_root = context_node.get_tree().root

	# Prune freed pool entries (e.g. across test scene reloads)
	var valid_pool: Array[AudioStreamPlayer3D] = []
	for p in _pool_3d:
		if is_instance_valid(p) and p.is_inside_tree():
			valid_pool.append(p)
	_pool_3d = valid_pool

	while _pool_3d.size() < 8:
		var np := AudioStreamPlayer3D.new()
		np.max_distance = 45.0
		scene_root.add_child(np)
		_pool_3d.append(np)

	var player: AudioStreamPlayer3D = _pool_3d[_pool_3d_idx % _pool_3d.size()]
	_pool_3d_idx += 1
	if context_node is Node3D:
		player.global_position = (context_node as Node3D).global_position
	player.stream = get_synthesized_stream(sound_kind)
	player.volume_db = volume_db
	player.play()

static func play_procedural_2d(context_node: Node, sound_kind: StringName, volume_db: float = -6.0) -> void:
	if context_node == null or not context_node.is_inside_tree():
		return
	var scene_root: Node = context_node.get_tree().current_scene
	if scene_root == null:
		scene_root = context_node.get_tree().root

	var valid_pool: Array[AudioStreamPlayer] = []
	for p in _pool_2d:
		if is_instance_valid(p) and p.is_inside_tree():
			valid_pool.append(p)
	_pool_2d = valid_pool

	while _pool_2d.size() < 4:
		var np := AudioStreamPlayer.new()
		scene_root.add_child(np)
		_pool_2d.append(np)

	var player: AudioStreamPlayer = _pool_2d[_pool_2d_idx % _pool_2d.size()]
	_pool_2d_idx += 1
	player.stream = get_synthesized_stream(sound_kind)
	player.volume_db = volume_db
	player.play()
