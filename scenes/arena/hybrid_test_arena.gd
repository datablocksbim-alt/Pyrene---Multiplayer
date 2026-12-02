extends Node3D

## Pyrene World — Reference-Feel Multiplayer Vertical Slice Arena
## Combines:
## - Frozen 2048x2048 destructible voxels + Jolt Physics (integrated strictly via VoxelImpactAdapter)
## - Natural Forward+ daylight (PhysicalSkyMaterial, DirectionalLight3D, SDFGI, SSAO, ACES)
## - 2-Player ENet MatchSessionManager (standalone host-ready + live Host/Join)
## - Tactical SmokeManager + armored practice range target dummies
## - Peripheral PlaytestHUD + multiplayer-safe RadialMenu & PauseMenu (never pauses SceneTree)

const WEAPON_SCENE: PackedScene = preload("res://assets/weapons/scifi_bullpup.tscn")
const PLAYTEST_HUD := preload("res://scripts/ui/playtest_hud.gd")
const PAUSE_MENU := preload("res://scripts/ui/pause_menu.gd")
const RADIAL_MENU := preload("res://scripts/ui/radial_menu.gd")

const PLAYTEST_DURATION_SEC: float = 1200.0 # 20-minute continuous match (UFO & lock at 17:00)

var chunk_store: VoxelChunkStore
var chunk_renderer: VoxelChunkRenderer
var physics_manager: VoxelPhysicsManager
var voxel_adapter: VoxelImpactAdapter
var terrain_system: DusthavenTerrainSystem
var smoke_manager: SmokeManager
var noise_bus: NoiseEventBus
var swarm_manager: DroneSwarmManager
var session_manager: MatchSessionManager
var nav_region: NavigationRegion3D
var easter_egg: GlowingEasterEgg
var easter_eggs: Array[GlowingEasterEgg] = []
var extraction_zone: ExtractionZoneController
var goal_manager: GoalManager
var shrinking_zone: ShrinkingZoneController
var built_building_count: int = 0
var built_zone_count: int = 0
var _hidden_egg_spots: Array[Vector3] = []
var _custom_goal_coords: Array[Vector3] = []
static var _micro_normal_tex: ImageTexture = null

var player: HybridPlayer
var hud: PlaytestHUD
var pause_menu: PauseMenu
var radial_menu: RadialMenu

var _range_dummies: Array[StaticBody3D] = []
var _remaining_sec: float = PLAYTEST_DURATION_SEC
var _auto_exit_on_timer: bool = false
var _match_ended: bool = false
var _capture_snaps_dir: String = ""

func _ready() -> void:
	HybridPlayer.ensure_input_actions()
	_parse_slice_flags()
	_setup_natural_lighting()
	_setup_desert_terrain_3d()
	_setup_voxel_engine()
	_build_compact_arena()
	_build_semi_realistic_props()
	_load_custom_props()
	var gy: float = terrain_system.get_ground_height(Vector3.ZERO) if terrain_system != null else 0.25
	_spawn_supply_crate("SupplyCrate_Main", Vector3(3.2, gy, 2.4))
	_spawn_supply_crate("SupplyCrate_Cover", Vector3(-4.6, gy, -1.2))
	_spawn_supply_crate("SupplyCrate_Zone1_Market", Vector3(-28.0, gy, 4.5))
	_spawn_supply_crate("SupplyCrate_Zone2_Helipad", Vector3(22.0, gy, -14.0))
	_spawn_range_dummies()
	_spawn_tactical_sentry_encounter()
	_setup_easter_egg_and_extraction_objective()
	_setup_recast_navigation()
	_setup_combat_and_network()
	_setup_ui_layers()
	session_manager.bootstrap_from_cmdline()
	swarm_manager.spawn_initial_squad()
	if not _capture_snaps_dir.is_empty():
		_run_snapshot_capture_sequence(_capture_snaps_dir)

func _parse_slice_flags() -> void:
	var all_args: PackedStringArray = OS.get_cmdline_args()
	for u_arg in OS.get_cmdline_user_args():
		all_args.append(u_arg)
	for arg in all_args:
		if arg == "--five-min-test":
			_auto_exit_on_timer = true
		elif arg.begins_with("--capture-snaps="):
			_capture_snaps_dir = arg.trim_prefix("--capture-snaps=").strip_edges()

func _setup_desert_terrain_3d() -> void:
	terrain_system = DusthavenTerrainSystem.new()
	terrain_system.name = "DusthavenTerrainSystem"
	add_child(terrain_system)
	terrain_system.setup_desert_terrain()

func _setup_natural_lighting() -> void:
	var sun := DirectionalLight3D.new()
	sun.name = "SunLight"
	sun.rotation_degrees = Vector3(-39.0, 36.0, 0.0)
	sun.light_color = Color(1.0, 0.93, 0.82)
	sun.light_energy = 2.15
	sun.light_angular_distance = 0.54
	sun.shadow_enabled = true
	sun.shadow_bias = 0.03
	sun.shadow_normal_bias = 1.4
	sun.directional_shadow_max_distance = 270.0
	add_child(sun)

	# Warm desert sand bounce + sky fill light (LIGHT_ONLY so it never overrides PhysicalSkyMaterial sun!)
	var sky_fill := DirectionalLight3D.new()
	sky_fill.name = "SkyBounceFill"
	sky_fill.rotation_degrees = Vector3(42.0, -144.0, 0.0)
	sky_fill.light_color = Color(0.90, 0.84, 0.74)
	sky_fill.light_energy = 0.36
	sky_fill.shadow_enabled = false
	sky_fill.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	add_child(sky_fill)

	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.30, 0.56, 0.86)
	sky_mat.sky_horizon_color = Color(0.82, 0.86, 0.88)
	sky_mat.sky_curve = 0.11
	sky_mat.ground_bottom_color = Color(0.76, 0.64, 0.46)
	sky_mat.ground_horizon_color = Color(0.84, 0.80, 0.72)
	sky_mat.sun_angle_max = 28.0
	sky_mat.sun_curve = 0.12
	sky_mat.sky_energy_multiplier = 1.08
	var sky := Sky.new()
	sky.sky_material = sky_mat

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 0.88
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.02
	env.tonemap_white = 6.0

	# Hyper-realistic Forward+ SSR + SSAO + Sunlit Desert Atmospheric Dust Fog + Softlight HDR Bloom
	env.ssr_enabled = true
	env.ssr_max_steps = 32
	env.ssr_fade_in = 0.15
	env.ssr_fade_out = 2.0

	env.ssao_enabled = true
	env.ssao_radius = 1.15
	env.ssao_intensity = 1.65
	env.ssao_light_affect = 0.22

	# Light dust fog: soft golden-ochre haze catching sunlight, gentle ground falloff preserving mesa silhouettes
	var fx: FxTuning = FxTuning.get_active()
	env.volumetric_fog_enabled = true
	env.volumetric_fog_density = fx.fog_density
	env.volumetric_fog_albedo = fx.fog_color
	env.volumetric_fog_emission = Color(0.12, 0.09, 0.05)
	env.volumetric_fog_emission_energy = 0.25
	env.volumetric_fog_anisotropy = fx.fog_anisotropy
	env.volumetric_fog_length = fx.fog_length
	env.volumetric_fog_ambient_inject = 0.42
	env.volumetric_fog_temporal_reprojection_enabled = true
	env.volumetric_fog_temporal_reprojection_amount = 0.90

	env.sdfgi_enabled = false
	env.glow_enabled = true
	env.glow_normalized = true
	env.glow_intensity = 0.48
	env.glow_bloom = 0.08
	env.glow_hdr_threshold = 1.05
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SOFTLIGHT

	env.adjustment_enabled = true
	env.adjustment_contrast = 1.06
	env.adjustment_saturation = 1.08

	var world_env := WorldEnvironment.new()
	world_env.name = "NaturalEnvironment"
	world_env.environment = env
	add_child(world_env)

	_setup_desert_dust_wind_system()

	# Pre-warm static combat FX, drone, monster & Easter Egg shaders/meshes at startup
	_get_micro_detail_normal_map()
	SmokeCloud.get_realistic_smoke_texture()
	BulletTracer._ensure_shared_resources()
	ImpactEffect._ensure_shared_fx_resources()
	CombatDrone.preload_resources()
	VirtualMonster.preload_resources()
	GlowingEasterEgg.preload_resources()
	ShrinkingZoneController.preload_resources()
	HealthVitals._ensure_shield_fx_resources()

static var _dust_particle_texture: Texture2D = null

static func _get_dust_particle_texture() -> Texture2D:
	if _dust_particle_texture != null:
		return _dust_particle_texture
	var img := Image.create(128, 128, false, Image.FORMAT_RGBA8)
	var fn := FastNoiseLite.new()
	fn.seed = 8821
	fn.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	fn.fractal_octaves = 3
	fn.frequency = 0.05
	var center := Vector2(64.0, 64.0)
	for y in range(128):
		for x in range(128):
			var d: float = center.distance_to(Vector2(float(x), float(y))) / 64.0
			if d >= 1.0:
				img.set_pixel(x, y, Color(0.0, 0.0, 0.0, 0.0))
				continue
			var falloff: float = cos(d * PI * 0.5)
			var n: float = fn.get_noise_2d(float(x), float(y)) * 0.35 + 0.65
			var alpha: float = clampf(falloff * n * 0.75, 0.0, 1.0)
			# Warm desert dust tint with subtle noise modulation
			img.set_pixel(x, y, Color(0.92, 0.83, 0.68, alpha))
	img.generate_mipmaps()
	_dust_particle_texture = ImageTexture.create_from_image(img)
	return _dust_particle_texture

func _setup_desert_dust_wind_system() -> void:
	# 1. Broad Desert Dust Haze & Wind Drift (covers entire settlement and outer dunes)
	var fx: FxTuning = FxTuning.get_active()
	var wind_dir: Vector3 = fx.wind_direction.normalized() if fx.wind_direction.length_squared() > 0.0001 else Vector3.LEFT
	var dust_particles := GPUParticles3D.new()
	dust_particles.name = "DesertDustWindParticles"
	add_child(dust_particles)
	dust_particles.amount = maxi(fx.dust_amount, 1)
	dust_particles.emitting = fx.dust_amount > 0
	dust_particles.lifetime = 11.0
	dust_particles.preprocess = 6.0
	dust_particles.randomness = 0.4
	dust_particles.visibility_aabb = AABB(Vector3(-140.0, -10.0, -120.0), Vector3(280.0, 45.0, 240.0))
	dust_particles.position = Vector3(15.0, 4.5, 5.0)

	var pmat := ParticleProcessMaterial.new()
	pmat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pmat.emission_box_extents = Vector3(115.0, 6.5, 95.0)
	# Dominant desert wind drifting West-South-West with gentle rising turbulence
	pmat.direction = wind_dir
	pmat.spread = 16.0
	pmat.initial_velocity_min = fx.dust_speed_min
	pmat.initial_velocity_max = maxf(fx.dust_speed_max, fx.dust_speed_min)
	pmat.gravity = Vector3(0.0, -0.06, 0.0)
	pmat.angle_min = -180.0
	pmat.angle_max = 180.0
	pmat.angular_velocity_min = -12.0
	pmat.angular_velocity_max = 12.0
	pmat.scale_min = 2.4
	pmat.scale_max = 5.2

	var scale_curve := Curve.new()
	scale_curve.add_point(Vector2(0.0, 0.45))
	scale_curve.add_point(Vector2(0.25, 1.0))
	scale_curve.add_point(Vector2(0.75, 1.15))
	scale_curve.add_point(Vector2(1.0, 1.6))
	var scale_tex := CurveTexture.new()
	scale_tex.curve = scale_curve
	pmat.scale_curve = scale_tex

	var alpha_curve := Curve.new()
	alpha_curve.add_point(Vector2(0.0, 0.0))
	alpha_curve.add_point(Vector2(0.18, 0.38))
	alpha_curve.add_point(Vector2(0.65, 0.32))
	alpha_curve.add_point(Vector2(1.0, 0.0))
	var alpha_tex := CurveTexture.new()
	alpha_tex.curve = alpha_curve
	pmat.alpha_curve = alpha_tex
	pmat.color = fx.dust_color

	dust_particles.process_material = pmat

	var draw_mat := StandardMaterial3D.new()
	draw_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	draw_mat.blend_mode = BaseMaterial3D.BLEND_MODE_MIX
	draw_mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
	draw_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	draw_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	draw_mat.billboard_keep_scale = true
	draw_mat.vertex_color_use_as_albedo = true
	draw_mat.albedo_color = Color(1.0, 0.98, 0.94, fx.dust_opacity)
	draw_mat.albedo_texture = _get_dust_particle_texture()
	draw_mat.roughness = 0.95
	# Depth fade ensures seamless intersection with ground, voxel walls, and dunes without clipping seams
	draw_mat.proximity_fade_enabled = true
	draw_mat.proximity_fade_distance = 1.6

	var quad := QuadMesh.new()
	quad.size = Vector2(3.5, 3.5)
	quad.material = draw_mat
	dust_particles.draw_pass_1 = quad

	# 2. Fast Ground-Skimming Wind Streaks (low-altitude blowing sand sweeps across streets & alleyways)
	var sand_skimmer := GPUParticles3D.new()
	sand_skimmer.name = "GroundSandSkimParticles"
	add_child(sand_skimmer)
	sand_skimmer.amount = maxi(fx.skim_amount, 1)
	sand_skimmer.emitting = fx.skim_amount > 0
	sand_skimmer.lifetime = 4.2
	sand_skimmer.preprocess = 3.0
	sand_skimmer.randomness = 0.5
	sand_skimmer.visibility_aabb = AABB(Vector3(-90.0, -2.0, -80.0), Vector3(180.0, 12.0, 160.0))
	sand_skimmer.position = Vector3(10.0, 0.9, 0.0)

	var skim_mat := ParticleProcessMaterial.new()
	skim_mat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	skim_mat.emission_box_extents = Vector3(85.0, 0.8, 70.0)
	skim_mat.direction = Vector3(wind_dir.x, -0.01, wind_dir.z).normalized()
	skim_mat.spread = 11.0
	skim_mat.initial_velocity_min = 8.5
	skim_mat.initial_velocity_max = 14.5
	skim_mat.gravity = Vector3(0.0, -0.15, 0.0)
	skim_mat.scale_min = 1.2
	skim_mat.scale_max = 2.8

	var skim_alpha := Curve.new()
	skim_alpha.add_point(Vector2(0.0, 0.0))
	skim_alpha.add_point(Vector2(0.12, 0.45))
	skim_alpha.add_point(Vector2(0.70, 0.30))
	skim_alpha.add_point(Vector2(1.0, 0.0))
	var skim_alpha_tex := CurveTexture.new()
	skim_alpha_tex.curve = skim_alpha
	skim_mat.alpha_curve = skim_alpha_tex
	skim_mat.color = Color(0.95, 0.86, 0.70, 0.75)
	sand_skimmer.process_material = skim_mat

	var skim_draw_mat := StandardMaterial3D.new()
	skim_draw_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	skim_draw_mat.blend_mode = BaseMaterial3D.BLEND_MODE_MIX
	skim_draw_mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
	skim_draw_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	skim_draw_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	skim_draw_mat.billboard_keep_scale = true
	skim_draw_mat.vertex_color_use_as_albedo = true
	skim_draw_mat.albedo_color = Color(1.0, 0.96, 0.90, 0.65)
	skim_draw_mat.albedo_texture = _get_dust_particle_texture()
	skim_draw_mat.proximity_fade_enabled = true
	skim_draw_mat.proximity_fade_distance = 0.9

	var skim_quad := QuadMesh.new()
	skim_quad.size = Vector2(2.8, 1.6)
	skim_quad.material = skim_draw_mat
	sand_skimmer.draw_pass_1 = skim_quad

	# 3. Ambient Desert Wind Audio Stream (procedural gentle desert wind loop)
	_setup_desert_wind_audio()

func _setup_desert_wind_audio() -> void:
	var fx: FxTuning = FxTuning.get_active()
	if not fx.wind_enabled:
		return
	var wind_player := AudioStreamPlayer.new()
	wind_player.name = "DesertWindAudio"
	wind_player.bus = &"Master"
	wind_player.volume_db = fx.wind_volume_db

	# Optional override: drop wind_loop.wav/.ogg/.mp3 into assets/audio/ambient/
	for ext in ["wav", "ogg", "mp3"]:
		var wpath: String = "res://assets/audio/ambient/wind_loop." + ext
		if ResourceLoader.exists(wpath):
			var custom: Resource = load(wpath)
			if custom is AudioStream:
				wind_player.stream = custom as AudioStream
				wind_player.autoplay = true
				add_child(wind_player)
				return

	# Procedurally generate a gentle continuous stereo wind noise loop (44.1kHz, 3.0s seamless loop)
	var sample_rate: float = 44100.0
	var dur_sec: float = 3.0
	var total_samples: int = int(sample_rate * dur_sec)
	var pcm := PackedByteArray()
	pcm.resize(total_samples * 2) # 16-bit mono

	var fn := FastNoiseLite.new()
	fn.seed = 9912
	fn.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	fn.fractal_octaves = 4
	fn.frequency = 0.012

	for i in range(total_samples):
		var t_norm: float = float(i) / float(total_samples)
		# Circular sample for seamless loop
		var angle: float = t_norm * TAU
		var nx: float = cos(angle) * 15.0
		var ny: float = sin(angle) * 15.0
		var raw_val: float = fn.get_noise_2d(nx, ny)
		# Gentle low-frequency rumble / breath of desert wind
		var s: float = clampf(raw_val * 0.42, -0.9, 0.9)
		var int_val: int = int(s * 32767.0)
		pcm.encode_s16(i * 2, int_val)

	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = int(sample_rate)
	stream.stereo = false
	stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
	stream.loop_begin = 0
	stream.loop_end = total_samples
	stream.data = pcm

	wind_player.stream = stream
	wind_player.autoplay = true
	add_child(wind_player)
	wind_player.play()

static func _get_micro_detail_normal_map() -> Texture2D:
	if _micro_normal_tex != null:
		return _micro_normal_tex
	var fn := FastNoiseLite.new()
	fn.seed = 2049
	fn.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	fn.fractal_octaves = 3
	fn.frequency = 0.18
	var img := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	for y in range(64):
		for x in range(64):
			var h: float = fn.get_noise_2d(float(x), float(y)) * 0.5 + 0.5
			img.set_pixel(x, y, Color(h, h, h, 1.0))
	img.bump_map_to_normal_map(2.2)
	img.generate_mipmaps()
	_micro_normal_tex = ImageTexture.create_from_image(img)
	return _micro_normal_tex

func _setup_voxel_engine() -> void:
	chunk_store = VoxelChunkStore.new()
	chunk_renderer = VoxelChunkRenderer.new()
	chunk_renderer.name = "VoxelChunkRenderer"
	chunk_renderer.use_greedy_meshing = true
	add_child(chunk_renderer)
	chunk_renderer.bind_store(chunk_store)

	physics_manager = VoxelPhysicsManager.new()
	physics_manager.name = "VoxelPhysicsManager"
	physics_manager.max_active_bodies = 150
	physics_manager.max_activations_per_frame = 24
	physics_manager.max_total_debris = 500
	physics_manager.setup(chunk_store, chunk_renderer)
	add_child(physics_manager)

	voxel_adapter = VoxelImpactAdapter.new()
	voxel_adapter.name = "VoxelImpactAdapter"
	voxel_adapter.setup(chunk_store, physics_manager)
	add_child(voxel_adapter)

	smoke_manager = SmokeManager.new()
	smoke_manager.name = "SmokeManager"
	add_child(smoke_manager)

	noise_bus = NoiseEventBus.new()
	noise_bus.name = "NoiseEventBus"
	add_child(noise_bus)

	swarm_manager = DroneSwarmManager.new()
	swarm_manager.name = "DroneSwarmManager"
	swarm_manager.setup(self, noise_bus, smoke_manager, voxel_adapter)
	add_child(swarm_manager)

func _build_compact_arena() -> void:
	# Ensure voxel shader renders all buildings across both zones cleanly up to long desert sightlines!
	var atlas_mat: ShaderMaterial = VoxelBlockTypes.get_atlas_material()
	if atlas_mat != null:
		atlas_mat.set_shader_parameter("fade_start", 260.0)
		atlas_mat.set_shader_parameter("fade_end", 310.0)

	var gy: float = terrain_system.get_ground_height(Vector3.ZERO) if terrain_system != null else 0.25
	var info: Dictionary = DusthavenOutpostBuilder.build_settlement(self, chunk_store, physics_manager, gy)
	voxel_adapter.ground_y = gy
	built_building_count = int(info.get("building_count", 0))
	built_zone_count = int(info.get("zone_count", 2))
	_hidden_egg_spots.clear()
	for pt in (info.get("hidden_egg_spots", []) as Array):
		_hidden_egg_spots.append(pt as Vector3)

	var doors: Array = info.get("door_spots", []) as Array
	var swing_idx: int = 0
	var breach_idx: int = 0
	for d_entry in doors:
		var dd := d_entry as Dictionary
		var d_pos: Vector3 = dd["pos"] as Vector3
		var d_yaw: float = float(dd["yaw"])
		var kind: String = String(dd["kind"])
		if kind == "breach" or kind == "breach_ns":
			breach_idx += 1
			var crate_ofs: Vector3 = Vector3(0.0, 0.0, -2.6) if kind == "breach_ns" else Vector3(2.6, 0.0, 0.0)
			_spawn_breachable_bunker_door(d_pos, d_yaw, breach_idx, crate_ofs)
		else:
			swing_idx += 1
			var open_init: bool = bool(dd.get("start_open", false))
			_spawn_swing_house_door("SandstoneDoor_%d" % swing_idx, d_pos, d_yaw, open_init)

	chunk_renderer.update_all_chunks()

func _set_voxel(cell: Vector3i, block_type: int, state: int) -> void:
	chunk_store.set_block(cell, block_type)
	physics_manager.set_cell_physics_state(cell, state)

func _build_box(min_c: Vector3i, max_c: Vector3i, block_type: int, state: int) -> void:
	for y in range(min_c.y, max_c.y + 1):
		for z in range(min_c.z, max_c.z + 1):
			for x in range(min_c.x, max_c.x + 1):
				_set_voxel(Vector3i(x, y, z), block_type, state)

func _build_semi_realistic_props() -> void:
	# Desert vehicles & supply barrels distributed across Zone 1 (Market), Central Boulevard & Zone 2 (Garrison)
	_spawn_car_prop(Vector3(-12.5, 0.25, 11.5), 22.0)
	_spawn_car_prop(Vector3(-31.0, 0.25, -8.5), -35.0)
	_spawn_car_prop(Vector3(18.5, 0.25, -9.5), -18.0)
	_spawn_desert_barrel_cluster(Vector3(-16.5, 0.25, 3.8))
	_spawn_desert_barrel_cluster(Vector3(7.6, 0.25, 5.2))
	_spawn_desert_barrel_cluster(Vector3(33.5, 0.25, -12.0))

func _load_custom_props() -> void:
	# Designer-editable prop layer: open res://scenes/props/custom_props.tscn, drop props in, save.
	var path: String = "res://scenes/props/custom_props.tscn"
	if not ResourceLoader.exists(path):
		return
	var packed: PackedScene = load(path) as PackedScene
	if packed == null:
		return
	var layer: Node = packed.instantiate()
	layer.name = "CustomProps"
	add_child(layer)

func _spawn_desert_barrel_cluster(pos: Vector3) -> void:
	var grp := StaticBody3D.new()
	grp.position = pos
	grp.collision_layer = 2
	grp.set_meta(&"surface_type", &"metal")
	var rust_mat := StandardMaterial3D.new()
	rust_mat.albedo_color = Color(0.46, 0.25, 0.16)
	rust_mat.metallic = 0.62
	rust_mat.roughness = 0.68
	rust_mat.normal_enabled = true
	rust_mat.normal_texture = _get_micro_detail_normal_map()
	for i in range(2):
		var mi := MeshInstance3D.new()
		var cyl := CylinderMesh.new()
		cyl.top_radius = 0.28
		cyl.bottom_radius = 0.28
		cyl.height = 0.86
		cyl.material = rust_mat
		mi.mesh = cyl
		mi.position = Vector3(float(i) * 0.62, 0.43, float(i) * 0.22)
		grp.add_child(mi)
	var col := CollisionShape3D.new()
	var cbox := BoxShape3D.new()
	cbox.size = Vector3(1.2, 0.88, 0.8)
	col.shape = cbox
	col.position = Vector3(0.3, 0.44, 0.1)
	grp.add_child(col)
	add_child(grp)

func _spawn_car_prop(pos: Vector3, yaw_deg: float) -> void:
	var car := StaticBody3D.new()
	car.position = pos
	car.rotation_degrees.y = yaw_deg
	car.collision_layer = 2
	car.set_meta(&"surface_type", &"metal")

	var body := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(1.9, 0.75, 4.2)
	var car_mat := StandardMaterial3D.new()
	car_mat.albedo_color = Color(0.42, 0.24, 0.16)
	car_mat.metallic = 0.58
	car_mat.roughness = 0.62
	car_mat.normal_enabled = true
	car_mat.normal_texture = _get_micro_detail_normal_map()
	car_mat.normal_scale = 0.45
	bm.material = car_mat
	body.mesh = bm
	body.position = Vector3(0.0, 0.55, 0.0)
	car.add_child(body)

	var cabin := MeshInstance3D.new()
	var cm := BoxMesh.new()
	cm.size = Vector3(1.65, 0.55, 2.0)
	var glass_mat := StandardMaterial3D.new()
	glass_mat.albedo_color = Color(0.10, 0.14, 0.18)
	glass_mat.metallic = 0.85
	glass_mat.roughness = 0.12
	cm.material = glass_mat
	cabin.mesh = cm
	cabin.position = Vector3(0.0, 1.15, -0.1)
	car.add_child(cabin)

	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(1.95, 1.4, 4.25)
	col.shape = shape
	col.position = Vector3(0.0, 0.75, 0.0)
	car.add_child(col)
	add_child(car)

func _spawn_tree_prop(pos: Vector3, scale_val: float) -> void:
	var tree := StaticBody3D.new()
	tree.position = pos
	tree.scale = Vector3.ONE * scale_val
	tree.collision_layer = 2
	tree.set_meta(&"surface_type", &"earth")

	var trunk := MeshInstance3D.new()
	var tm := CylinderMesh.new()
	tm.top_radius = 0.18
	tm.bottom_radius = 0.28
	tm.height = 3.2
	var bark := StandardMaterial3D.new()
	bark.albedo_color = Color(0.28, 0.20, 0.14)
	bark.roughness = 0.92
	tm.material = bark
	trunk.mesh = tm
	trunk.position = Vector3(0.0, 1.6, 0.0)
	tree.add_child(trunk)

	var canopy := MeshInstance3D.new()
	var fm := SphereMesh.new()
	fm.radius = 1.75
	fm.height = 2.8
	var leaves := StandardMaterial3D.new()
	leaves.albedo_color = Color(0.18, 0.36, 0.16)
	leaves.roughness = 0.85
	fm.material = leaves
	canopy.mesh = fm
	canopy.position = Vector3(0.0, 3.8, 0.0)
	tree.add_child(canopy)

	var col := CollisionShape3D.new()
	var shape := CylinderShape3D.new()
	shape.radius = 0.3
	shape.height = 3.2
	col.shape = shape
	col.position = Vector3(0.0, 1.6, 0.0)
	tree.add_child(col)
	add_child(tree)

func _spawn_supply_crate(crate_name: String, pos: Vector3) -> void:
	var crate_body := StaticBody3D.new()
	crate_body.name = crate_name + "_Body"
	crate_body.position = pos
	crate_body.collision_layer = 2
	crate_body.set_meta(&"surface_type", &"metal")

	var col := CollisionShape3D.new()
	var cbox := BoxShape3D.new()
	cbox.size = Vector3(1.15, 0.72, 0.75)
	col.shape = cbox
	col.position = Vector3(0.0, 0.36, 0.0)
	crate_body.add_child(col)

	var mesh_i := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(1.12, 0.68, 0.72)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.24, 0.30, 0.22)
	mat.metallic = 0.35
	mat.roughness = 0.55
	bm.material = mat
	mesh_i.mesh = bm
	mesh_i.position = Vector3(0.0, 0.34, 0.0)
	crate_body.add_child(mesh_i)

	var strip := MeshInstance3D.new()
	var sm := BoxMesh.new()
	sm.size = Vector3(1.14, 0.08, 0.74)
	var smat := StandardMaterial3D.new()
	smat.albedo_color = Color(0.28, 0.86, 1.0)
	smat.emission_enabled = true
	smat.emission = Color(0.22, 0.78, 1.0)
	smat.emission_energy_multiplier = 2.0
	sm.material = smat
	strip.mesh = sm
	strip.position = Vector3(0.0, 0.58, 0.0)
	crate_body.add_child(strip)

	var weapon_vis: Node3D = WEAPON_SCENE.instantiate() as Node3D
	if weapon_vis != null:
		weapon_vis.position = Vector3(0.0, 0.74, 0.0)
		weapon_vis.rotation_degrees = Vector3(0.0, 28.0, 88.0)
		crate_body.add_child(weapon_vis)

	var tag := Label3D.new()
	tag.text = "[E] SUPPLY CRATE\nAMMO + GRENADES"
	tag.font_size = 22
	tag.pixel_size = 0.0042
	tag.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	tag.modulate = Color(0.48, 0.92, 1.0, 0.95)
	tag.position = Vector3(0.0, 1.28, 0.0)
	crate_body.add_child(tag)
	add_child(crate_body)

	var pickup := Area3D.new()
	pickup.name = crate_name
	pickup.position = pos + Vector3(0.0, 0.4, 0.0)
	pickup.add_to_group(&"weapon_pickup")
	var pcol := CollisionShape3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = 2.1
	pcol.shape = sphere
	pickup.add_child(pcol)
	add_child(pickup)

func _spawn_swing_house_door(door_name: String, pos: Vector3, yaw_deg: float, start_open: bool = false) -> void:
	var hinge := Node3D.new()
	hinge.name = door_name
	hinge.position = pos + Vector3(0.0, 0.0, -0.68).rotated(Vector3.UP, deg_to_rad(yaw_deg))
	hinge.rotation_degrees.y = yaw_deg + (86.0 if start_open else 0.0)
	hinge.set_meta(&"base_yaw", yaw_deg)
	hinge.set_meta(&"is_open", start_open)
	hinge.add_to_group(&"swing_door")

	var body := StaticBody3D.new()
	body.collision_layer = 2
	body.set_meta(&"surface_type", &"earth")
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(0.10, 2.10, 1.38)
	col.shape = box
	col.position = Vector3(0.0, 1.05, 0.69)
	body.add_child(col)

	var leaf := MeshInstance3D.new()
	var lbm := BoxMesh.new()
	lbm.size = Vector3(0.09, 2.08, 1.36)
	var dmat := StandardMaterial3D.new()
	dmat.albedo_color = Color(0.46, 0.31, 0.19)
	dmat.roughness = 0.82
	dmat.normal_enabled = true
	dmat.normal_texture = _get_micro_detail_normal_map()
	lbm.material = dmat
	leaf.mesh = lbm
	leaf.position = Vector3(0.0, 1.04, 0.69)
	body.add_child(leaf)
	hinge.add_child(body)
	add_child(hinge)

func toggle_swing_door(hinge: Node3D, actor_peer: int = 1) -> void:
	if hinge == null or not is_instance_valid(hinge):
		return
	var now_open: bool = not bool(hinge.get_meta(&"is_open", false))
	var base_y: float = float(hinge.get_meta(&"base_yaw", 0.0))
	hinge.set_meta(&"is_open", now_open)
	var target_yaw: float = base_y + (86.0 if now_open else 0.0)
	var tw: Tween = hinge.create_tween()
	tw.tween_property(hinge, "rotation_degrees:y", target_yaw, 0.22).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	ImpactEffect.play_procedural_3d(hinge, &"door", -4.0)
	if noise_bus != null:
		noise_bus.emit_noise(hinge.global_position, NoiseEventBus.RADIUS_WALK_STEP * 1.3, NoiseEventBus.TIER_MOVEMENT_LOUD, actor_peer, &"door_open")

func _spawn_breachable_bunker_door(
	pos: Vector3,
	yaw_deg: float = 0.0,
	idx: int = 1,
	crate_offset: Vector3 = Vector3(2.6, 0.0, 0.0)
) -> void:
	var door := StaticBody3D.new()
	door.name = "BunkerBreachDoor" if idx == 1 else ("BunkerBreachDoor_%d" % idx)
	door.position = pos
	door.rotation_degrees.y = yaw_deg
	door.collision_layer = 2
	door.set_meta(&"surface_type", &"metal")
	door.set_meta(&"locked", true)
	door.add_to_group(&"breach_door")

	var col := CollisionShape3D.new()
	col.name = "DoorCollision"
	var box := BoxShape3D.new()
	box.size = Vector3(1.42, 2.15, 0.18)
	col.shape = box
	col.position = Vector3(0.0, 1.07, 0.0)
	door.add_child(col)

	var panel := MeshInstance3D.new()
	panel.name = "DoorPanel"
	var pm := BoxMesh.new()
	pm.size = Vector3(1.40, 2.12, 0.14)
	var pmat := StandardMaterial3D.new()
	pmat.albedo_color = Color(0.32, 0.35, 0.38)
	pmat.metallic = 0.78
	pmat.roughness = 0.34
	pmat.normal_enabled = true
	pmat.normal_texture = _get_micro_detail_normal_map()
	pm.material = pmat
	panel.mesh = pm
	panel.position = Vector3(0.0, 1.06, 0.0)
	door.add_child(panel)

	var keypad := Label3D.new()
	keypad.name = "DoorLabel"
	keypad.text = "LOCKED CONCRETE BUNKER\nHOLD [E] BREACH"
	keypad.font_size = 22
	keypad.pixel_size = 0.0040
	keypad.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	keypad.modulate = Color(1.0, 0.74, 0.24)
	keypad.position = Vector3(0.0, 1.55, -0.22)
	door.add_child(keypad)
	add_child(door)

	_spawn_supply_crate("SupplyCrate_Bunker_%d" % idx, pos + crate_offset)

func complete_door_breach(door: Node3D) -> void:
	if door == null or not is_instance_valid(door):
		return
	door.set_meta(&"locked", false)
	var col := door.get_node_or_null("DoorCollision") as CollisionShape3D
	if col != null:
		col.set_deferred("disabled", true)
	var panel := door.get_node_or_null("DoorPanel") as Node3D
	if panel != null:
		panel.position.x = 1.18
	var lbl := door.get_node_or_null("DoorLabel") as Label3D
	if lbl != null:
		lbl.text = "BREACHED [OPEN]"
		lbl.modulate = Color(0.35, 0.95, 0.52)
	ImpactEffect.spawn_impact_fx(self, door.global_position + Vector3(0.0, 1.1, 0.0), Vector3.FORWARD, &"metal")

func _spawn_tactical_sentry_encounter() -> void:
	# Waist-high metal barricade for peeking/cover/vaulting (070920.mp4 01:51-02:19)
	var cover := StaticBody3D.new()
	cover.name = "TacticalBarricade"
	cover.position = Vector3(-4.8, 0.25, -2.6)
	cover.collision_layer = 2
	cover.set_meta(&"surface_type", &"metal")
	var ccol := CollisionShape3D.new()
	var cbox := BoxShape3D.new()
	cbox.size = Vector3(2.8, 1.18, 0.42)
	ccol.shape = cbox
	ccol.position = Vector3(0.0, 0.59, 0.0)
	cover.add_child(ccol)
	var cmesh := MeshInstance3D.new()
	var cbm := BoxMesh.new()
	cbm.size = Vector3(2.8, 1.18, 0.40)
	var cmat := StandardMaterial3D.new()
	cmat.albedo_color = Color(0.36, 0.33, 0.28)
	cmat.metallic = 0.55
	cmat.roughness = 0.48
	cbm.material = cmat
	cmesh.mesh = cbm
	cmesh.position = Vector3(0.0, 0.59, 0.0)
	cover.add_child(cmesh)
	add_child(cover)

	# Automated Sentry Turret scanning the west lane (use Smoke, Cover, Anvil, or Frag to defeat!)
	var sentry := SentryTurret.new()
	sentry.name = "CompoundSentryTurret"
	sentry.position = Vector3(-5.0, 0.25, -8.4)
	sentry.rotation_degrees.y = 180.0
	sentry.smoke_manager = smoke_manager
	add_child(sentry)

func _setup_easter_egg_and_extraction_objective() -> void:
	# 1. Spawn 5 Hidden Glowing Easter Eggs concealed inside rooms, behind partitions & upstairs across BOTH zones!
	easter_eggs.clear()
	var spots: Array[Vector3] = _hidden_egg_spots
	if spots.is_empty():
		spots = [Vector3(-41.0, 0.57, 3.8)]

	var s_mat := StandardMaterial3D.new()
	s_mat.albedo_color = Color(0.22, 0.24, 0.28)
	s_mat.metallic = 0.68
	s_mat.roughness = 0.32
	s_mat.normal_enabled = true
	s_mat.normal_texture = _get_micro_detail_normal_map()
	s_mat.normal_scale = 0.35

	for i in range(spots.size()):
		var e_pos: Vector3 = spots[i]
		var shrine := StaticBody3D.new()
		shrine.name = "EasterEggPedestal_%d" % (i + 1)
		shrine.position = Vector3(e_pos.x, e_pos.y - 0.32, e_pos.z)
		shrine.collision_layer = 2
		shrine.set_meta(&"surface_type", &"stone")

		var s_col := CollisionShape3D.new()
		var s_cyl := CylinderShape3D.new()
		s_cyl.radius = 0.62
		s_cyl.height = 0.28
		s_col.shape = s_cyl
		s_col.position = Vector3(0.0, 0.14, 0.0)
		shrine.add_child(s_col)

		var s_mi := MeshInstance3D.new()
		var s_mesh := CylinderMesh.new()
		s_mesh.top_radius = 0.54
		s_mesh.bottom_radius = 0.66
		s_mesh.height = 0.28
		s_mesh.material = s_mat
		s_mi.mesh = s_mesh
		s_mi.position = Vector3(0.0, 0.14, 0.0)
		shrine.add_child(s_mi)
		add_child(shrine)

		var ge := GlowingEasterEgg.new()
		ge.name = "GlowingEasterEgg" if i == 0 else ("GlowingEasterEgg_%d" % (i + 1))
		ge.egg_id = i
		ge.hidden_mode = true
		ge.position = e_pos
		ge.home_spawn_position = e_pos
		add_child(ge)
		easter_eggs.append(ge)

	easter_egg = easter_eggs[0]

	# 2. Extraction Zone Helipad + Interactive Terminal in Zone 2 (East Garrison Compound)
	extraction_zone = ExtractionZoneController.new()
	extraction_zone.name = "ExtractionZone"
	extraction_zone.position = Vector3(28.0, 0.25, -18.0)
	extraction_zone.tracked_egg = easter_egg
	extraction_zone.tracked_eggs = easter_eggs
	extraction_zone.noise_bus = noise_bus
	add_child(extraction_zone)

	# 3. Colossal Map-Wide UFO & Low-Gravity Harvester Perimeter (120m diameter covering both Zone 1 & Zone 2!)
	shrinking_zone = ShrinkingZoneController.new()
	shrinking_zone.name = "ShrinkingZone"
	shrinking_zone.position = Vector3(2.0, 0.25, -4.0)
	shrinking_zone.arena_root = self
	shrinking_zone.chunk_store = chunk_store
	shrinking_zone.physics_manager = physics_manager
	shrinking_zone.match_duration_sec = PLAYTEST_DURATION_SEC
	shrinking_zone.ufo_arrival_elapsed_sec = 1020.0 # 17:00 in-game
	shrinking_zone.shrink_start_elapsed_sec = 1020.0 # UFO arrival triggers perimeter harvest shrink
	add_child(shrinking_zone)

	# 4. GoalManager + 5 Marker3D positions (GoalA..GoalE)
	var goal_coords: Array[Vector3] = _custom_goal_coords if not _custom_goal_coords.is_empty() else [
		Vector3(28.0, 0.25, -18.0),
		Vector3(-24.0, 0.25, -12.0),
		Vector3(14.0, 0.25, 14.0),
		Vector3(-18.0, 0.25, 18.0),
		Vector3(2.0, 0.25, -4.0),
	]
	if not goal_coords.is_empty():
		extraction_zone.position = goal_coords[0]
	var goal_markers: Array[Marker3D] = []
	for gi in range(goal_coords.size()):
		var gm_node := Marker3D.new()
		gm_node.name = "Goal%s" % char(65 + gi)
		gm_node.position = goal_coords[gi]
		add_child(gm_node)
		goal_markers.append(gm_node)

	goal_manager = GoalManager.new()
	goal_manager.name = "GoalManager"
	add_child(goal_manager)
	goal_manager.setup(extraction_zone, shrinking_zone, goal_markers)
	extraction_zone.goal_manager = goal_manager

func _setup_recast_navigation() -> void:
	nav_region = NavigationRegion3D.new()
	nav_region.name = "ArenaNavigationRegion"

	var nav_mesh := NavigationMesh.new()
	nav_mesh.cell_size = 0.25
	nav_mesh.cell_height = 0.20
	nav_mesh.agent_radius = 0.75
	nav_mesh.agent_height = 2.80
	nav_mesh.agent_max_climb = 0.60
	nav_mesh.geometry_parsed_geometry_type = NavigationMesh.PARSED_GEOMETRY_STATIC_COLLIDERS
	nav_mesh.geometry_collision_mask = 2

	var src_geom := NavigationMeshSourceGeometryData3D.new()
	NavigationServer3D.parse_source_geometry_data(nav_mesh, src_geom, self)
	# Cover both Zone 1 (West Market) and Zone 2 (East Garrison) leveled Terrain3D floor!
	src_geom.add_faces(PackedVector3Array([
		Vector3(-52.0, 0.25, -42.0), Vector3(52.0, 0.25, -42.0), Vector3(52.0, 0.25, 42.0),
		Vector3(-52.0, 0.25, -42.0), Vector3(52.0, 0.25, 42.0), Vector3(-52.0, 0.25, 42.0),
	]), Transform3D.IDENTITY)
	NavigationServer3D.bake_from_source_geometry_data(nav_mesh, src_geom)

	if nav_mesh.get_polygon_count() == 0:
		nav_mesh.set_vertices(PackedVector3Array([
			Vector3(-50.0, 0.25, -40.0),
			Vector3(50.0, 0.25, -40.0),
			Vector3(50.0, 0.25, 40.0),
			Vector3(-50.0, 0.25, 40.0),
		]))
		nav_mesh.add_polygon(PackedInt32Array([0, 1, 2, 3]))

	nav_region.navigation_mesh = nav_mesh
	add_child(nav_region)

func _spawn_range_dummies() -> void:
	# Practice-range armored dummies (like Review video) for testing shield/health hit markers & smoke LOS
	_create_range_dummy("RangeDummy_Center", Vector3(0.2, 0.25, -2.8))
	_create_range_dummy("RangeDummy_Flank", Vector3(4.0, 0.25, -4.6))

func _create_range_dummy(dummy_name: String, pos: Vector3) -> void:
	var dummy := StaticBody3D.new()
	dummy.name = dummy_name
	dummy.position = pos
	dummy.collision_layer = 2

	var vitals := HealthVitals.new()
	vitals.name = "HealthVitals"
	vitals.max_shield = 50.0
	vitals.max_health = 100.0
	dummy.add_child(vitals)

	var col := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.34
	cap.height = 1.75
	col.shape = cap
	col.position = Vector3(0.0, 0.88, 0.0)
	dummy.add_child(col)

	var torso := MeshInstance3D.new()
	var tm := CapsuleMesh.new()
	tm.radius = 0.30
	tm.height = 1.35
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.78, 0.34, 0.16)
	mat.roughness = 0.55
	tm.material = mat
	torso.mesh = tm
	torso.position = Vector3(0.0, 0.95, 0.0)
	dummy.add_child(torso)

	var head_mesh := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.20
	sm.height = 0.40
	sm.material = mat
	head_mesh.mesh = sm
	head_mesh.position = Vector3(0.0, 1.72, 0.0)
	dummy.add_child(head_mesh)

	var plate_lbl := Label3D.new()
	plate_lbl.text = "TARGET [50 SHD / 100 HP]"
	plate_lbl.font_size = 24
	plate_lbl.pixel_size = 0.0042
	plate_lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	plate_lbl.modulate = Color(0.55, 0.92, 1.0, 0.92)
	plate_lbl.position = Vector3(0.0, 2.12, 0.0)
	dummy.add_child(plate_lbl)

	vitals.vitals_changed.connect(func(shd: float, _ms: float, hp: float, _mh: float) -> void:
		plate_lbl.text = "TARGET [%d SHD / %d HP]" % [int(round(shd)), int(round(hp))]
		plate_lbl.modulate = Color(0.32, 0.88, 1.0) if shd > 0.0 else Color(1.0, 0.48, 0.24)
	)
	vitals.shield_broken.connect(func(_attacker: int) -> void:
		plate_lbl.text = "TARGET [SHIELD BROKEN!]"
		var tw_b: Tween = dummy.create_tween()
		tw_b.tween_property(torso, "rotation:x", deg_to_rad(-18.0), 0.08)
		tw_b.tween_property(torso, "rotation:x", 0.0, 0.28)
	)
	vitals.unshielded_flinch.connect(func(_amt: float, _attacker: int) -> void:
		var tw_f: Tween = dummy.create_tween()
		tw_f.tween_property(torso, "rotation:x", deg_to_rad(-10.0), 0.05)
		tw_f.tween_property(torso, "rotation:x", 0.0, 0.14)
	)
	vitals.depleted.connect(func(_attacker: int) -> void:
		torso.visible = false
		head_mesh.visible = false
		plate_lbl.text = "DOWN — RESETTING..."
		var t := get_tree().create_timer(2.2)
		t.timeout.connect(func() -> void:
			if is_instance_valid(dummy):
				torso.visible = true
				head_mesh.visible = true
				vitals.reset_full()
		)
	)

	add_child(dummy)
	_range_dummies.append(dummy)

func _setup_combat_and_network() -> void:
	session_manager = MatchSessionManager.new()
	session_manager.name = "MatchSessionManager"
	session_manager.noise_bus = noise_bus
	session_manager.setup(
		self,
		chunk_store,
		chunk_renderer,
		physics_manager,
		voxel_adapter,
		smoke_manager
	)
	add_child(session_manager)
	if extraction_zone != null:
		extraction_zone.session_manager = session_manager
		extraction_zone.deliverer_bonus_awarded.connect(session_manager.award_points)
		extraction_zone.cashout_payout_awarded.connect(session_manager.award_points)
	if goal_manager != null:
		goal_manager.session_manager = session_manager
		goal_manager.setup_eggs(easter_eggs, _hidden_egg_spots, _compute_risky_spots())
	session_manager.local_player_spawned.connect(_on_local_player_spawned)
	session_manager.session_status_changed.connect(_on_session_status_changed)

func _compute_risky_spots() -> Array[Vector3]:
	var anchors: Array[Vector3] = [Vector3(-5.0, 0.25, -8.4), Vector3(24.0, 0.25, -27.0), Vector3(33.0, 0.25, -39.0)]
	var out: Array[Vector3] = []
	for s in _hidden_egg_spots:
		for a in anchors:
			if Vector2(s.x - a.x, s.z - a.z).length() <= 14.0:
				out.append(s)
				break
	return out

func _setup_ui_layers() -> void:
	hud = PLAYTEST_HUD.new()
	hud.name = "PlaytestHUD"
	add_child(hud)

	var radial_layer := CanvasLayer.new()
	radial_layer.layer = 8
	add_child(radial_layer)
	radial_menu = RADIAL_MENU.new()
	radial_menu.name = "RadialMenu"
	radial_layer.add_child(radial_menu)
	radial_menu.menu_visibility_changed.connect(_on_radial_visibility_changed)
	radial_menu.slot_selected.connect(_on_radial_slot_selected)

	var pause_layer := CanvasLayer.new()
	pause_layer.layer = 10
	add_child(pause_layer)
	pause_menu = PAUSE_MENU.new()
	pause_menu.name = "PauseMenu"
	pause_layer.add_child(pause_menu)
	pause_menu.pause_toggled.connect(_on_pause_toggled)
	pause_menu.host_requested.connect(func() -> void: session_manager.host_match())
	pause_menu.join_requested.connect(func(ip: String) -> void: session_manager.join_match(ip))
	pause_menu.resupply_requested.connect(func() -> void:
		if player != null and is_instance_valid(player):
			player.refill_loadout()
	)

func _unhandled_input(event: InputEvent) -> void:
	if pause_menu != null and pause_menu.is_open:
		return
	if event.is_action_pressed(&"radial_menu"):
		if player != null and is_instance_valid(player):
			radial_menu.set_counts(player.smoke_grenades, player.shield_cells, player.frag_grenades)
		radial_menu.open_menu()
	elif event.is_action_released(&"radial_menu"):
		radial_menu.close_menu(true)

func _on_local_player_spawned(p_player: HybridPlayer) -> void:
	player = p_player
	if hud != null:
		hud.bind_player(player)
	if radial_menu != null:
		radial_menu.set_counts(player.smoke_grenades, player.shield_cells, player.frag_grenades)
		player.tactical_counts_changed.connect(func(smk: int, shd: int, frg: int, _act: StringName) -> void:
			radial_menu.set_counts(smk, shd, frg)
		)

func _on_session_status_changed(status_text: String) -> void:
	if hud != null:
		hud.set_session_status(status_text)
	if pause_menu != null:
		pause_menu.set_status_text(status_text)

func _on_pause_toggled(is_open: bool) -> void:
	if is_open and radial_menu != null and radial_menu.is_open:
		radial_menu.close_menu(false)
	if player != null and is_instance_valid(player):
		player.set_pause_suppressed(is_open)

func _on_radial_visibility_changed(is_open: bool) -> void:
	if player != null and is_instance_valid(player):
		player.set_radial_suppressed(is_open)

func _on_radial_slot_selected(slot_id: StringName) -> void:
	if player != null and is_instance_valid(player):
		player.handle_radial_selection(slot_id)

func _process(delta: float) -> void:
	if _match_ended:
		return
	var is_authoritative := (not multiplayer.has_multiplayer_peer() or multiplayer.is_server())
	if is_authoritative:
		_remaining_sec = maxf(0.0, _remaining_sec - delta)
	var elapsed_sec: float = PLAYTEST_DURATION_SEC - _remaining_sec
	if shrinking_zone != null:
		shrinking_zone.set_match_elapsed_seconds(elapsed_sec)
	if goal_manager != null:
		goal_manager.update_match_elapsed(elapsed_sec)

	if hud != null:
		var outside_perimeter: bool = (
			shrinking_zone != null
			and player != null
			and is_instance_valid(player)
			and shrinking_zone.is_outside_safe_zone(player.global_position)
		)
		hud.set_remaining_time(
			_remaining_sec,
			shrinking_zone.is_shrinking if shrinking_zone != null else false,
			shrinking_zone.get_seconds_until_shrink() if shrinking_zone != null else -1.0,
			shrinking_zone.current_radius if shrinking_zone != null else -1.0,
			outside_perimeter
		)
		if swarm_manager != null and noise_bus != null:
			var boss_on: bool = (
				swarm_manager.active_monster != null
				and is_instance_valid(swarm_manager.active_monster)
				and swarm_manager.active_monster.vitals.is_alive()
			)
			var pct: float = (
				clampf(swarm_manager._summon_elapsed / maxf(swarm_manager.summon_channel_seconds, 0.1), 0.0, 1.0)
				if swarm_manager._is_summoning
				else 0.0
			)
			var sound_display: String = noise_bus.last_local_noise_tag
			if sound_display == "SILENT" and swarm_manager.get_highest_alert_level() > 0:
				sound_display = "SILENT (%ds/30s)" % mini(30, int(floor(noise_bus.silent_duration_sec)))
			hud.set_swarm_and_noise_state(
				swarm_manager.get_highest_alert_level(),
				swarm_manager._is_summoning,
				pct,
				boss_on,
				sound_display,
				swarm_manager.summon_countdown
			)

		if extraction_zone != null:
			var carrying_now: bool = player != null and is_instance_valid(player) and player.is_carrying_heavy_item()
			hud.set_objective_and_extraction_state(
				carrying_now,
				extraction_zone.is_egg_in_extraction_zone(),
				extraction_zone.state,
				extraction_zone.countdown_remaining,
				extraction_zone.extracted_count,
				extraction_zone.get_total_egg_count()
			)
			if goal_manager != null and player != null and is_instance_valid(player):
				var goal_dist: float = player.global_position.distance_to(goal_manager.get_active_goal_position())
				hud.set_goal_and_cashout_state(
					goal_manager.get_active_goal_name(),
					goal_dist,
					goal_manager.seconds_until_relocation,
					goal_manager.warning_active,
					goal_manager.get_next_goal_name(),
					goal_manager.is_final_cycle(),
					extraction_zone.current_holder_team,
					extraction_zone.pot_value,
					extraction_zone.cycle_time_remaining,
					extraction_zone.cycle_phase,
					session_manager.team_scores if session_manager != null else {}
				)

		# Live authoritative smoke coverage check: shows when enemies inside smoke coverage are blinded
		var any_enemy_blinded: bool = false
		if smoke_manager != null and swarm_manager != null:
			for d in swarm_manager.active_drones:
				if is_instance_valid(d) and d.is_blinded_by_smoke():
					any_enemy_blinded = true
					break
			if not any_enemy_blinded and swarm_manager.active_monster != null and is_instance_valid(swarm_manager.active_monster):
				any_enemy_blinded = swarm_manager.active_monster.is_blinded_by_smoke()
		hud.set_smoke_los_obscured(any_enemy_blinded)

	if _remaining_sec <= 0.0:
		if _auto_exit_on_timer:
			get_tree().quit(0)
		elif not multiplayer.has_multiplayer_peer() or multiplayer.is_server():
			_end_match()

func _end_match() -> void:
	if _match_ended:
		return
	if extraction_zone != null and extraction_zone.has_method("resolve_cycle_payout"):
		extraction_zone.resolve_cycle_payout(true)
	var score_lines: Array[String] = []
	var best_team: int = -1
	var best_score: int = -1
	var tied: bool = false

	if session_manager != null:
		var team_ids: Array = []
		for pid_val in session_manager.players.keys():
			var tid: int = session_manager.get_team_id(int(pid_val))
			if not team_ids.has(tid):
				team_ids.append(tid)
		for tid_val in session_manager.team_scores.keys():
			var tid: int = int(tid_val)
			if not team_ids.has(tid):
				team_ids.append(tid)
		team_ids.sort()
		for tid_v in team_ids:
			var tid: int = int(tid_v)
			var pts: int = session_manager.get_team_score(tid)
			score_lines.append("Team %d: %d pts" % [tid, pts])
			if pts > best_score:
				best_score = pts
				best_team = tid
				tied = false
			elif pts == best_score:
				tied = true

	var winner_text: String = "MATCH COMPLETE — DRAW"
	if best_team > 0 and not tied:
		winner_text = "MATCH COMPLETE — TEAM %d WINS! (%d PTS)" % [best_team, best_score]
	var scores_text: String = "\n".join(score_lines) if not score_lines.is_empty() else "No active players"
	apply_replicated_match_end(winner_text, scores_text)
	if session_manager != null and multiplayer.has_multiplayer_peer() and multiplayer.is_server():
		session_manager.broadcast_match_ended.rpc(winner_text, scores_text)

func apply_replicated_match_end(winner_text: String, scores_text: String) -> void:
	if _match_ended:
		return
	_match_ended = true
	_remaining_sec = 0.0
	if player != null and is_instance_valid(player):
		player.set_physics_process(false)
		player.set_process_input(false)
	if session_manager != null:
		for pid in session_manager.players:
			var p := session_manager.players[pid] as HybridPlayer
			if p != null and is_instance_valid(p):
				p.set_physics_process(false)
				p.set_process_input(false)
	if swarm_manager != null:
		swarm_manager.set_physics_process(false)
	if extraction_zone != null:
		extraction_zone.set_physics_process(false)
	if shrinking_zone != null:
		shrinking_zone.set_physics_process(false)
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	if hud != null:
		hud.show_match_end_overlay(winner_text, scores_text)

func _run_snapshot_capture_sequence(out_dir: String) -> void:
	if DisplayServer.get_name() == "headless":
		get_tree().quit(0)
		return
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	DisplayServer.window_set_size(Vector2i(1600, 900))
	DirAccess.make_dir_recursive_absolute(out_dir)

	# Keep showcase shot clean of stray turret scan/laser fire while preserving normal gameplay outside --capture-snaps
	var turret := get_node_or_null("CompoundSentryTurret") as SentryTurret
	if turret != null:
		turret.set_physics_process(false)
		turret.set_process(false)
		turret.visible = false
	if player != null and player.vitals != null:
		player.vitals.reset_full()

	# Open SE Adobe Workshop hinged door so Shot 3 & Shot 4 clearly showcase walk-in hinged doors!
	var se_door := get_node_or_null("ShantyDoor_3") as Node3D
	if se_door != null and not bool(se_door.get_meta(&"is_open", false)):
		toggle_swing_door(se_door, 1)

	var snap_cam := Camera3D.new()
	snap_cam.fov = 52.0
	snap_cam.far = 850.0
	add_child(snap_cam)

	# Let Terrain3D GPU clipmap, 1024px PBR textures, SSR, volumetric fog & particles warm up
	for _i in range(24):
		await get_tree().process_frame

	# Shot 1: Grand Two-Zone Aerial Overview (Zone 1 West Sandstone Market + Central Crossroads + Zone 2 East Concrete/Sandstone Garrison + Mesas)
	if hud != null:
		hud.visible = false
	snap_cam.current = true
	snap_cam.fov = 54.0
	snap_cam.global_position = Vector3(-2.0, 26.5, 62.0)
	snap_cam.look_at(Vector3(0.0, 2.5, -16.0), Vector3.UP)
	for _i in range(12):
		await get_tree().process_frame
	var p1: String = out_dir.path_join("dusthaven_2zone_01_wide_overview.png")
	var img1: Image = get_viewport().get_texture().get_image()
	img1.save_png(p1)
	print("SNAP_SAVED=", p1)

	# Shot 2: Live Raider 3rd-Person Playable Street View (looking across Central Plaza between Pure Sandstone 2-Story Hall & Pure Concrete Armory)
	if hud != null:
		hud.visible = true
	if player != null and player.get_camera() != null:
		player.vitals.reset_full()
		player.global_position = Vector3(-2.5, 0.35, 16.5)
		player._aim_yaw = -0.08
		player._pitch = -0.02
		player.get_camera().current = true
	for _i in range(12):
		await get_tree().process_frame
	var p2: String = out_dir.path_join("dusthaven_2zone_02_raider_gameplay.png")
	var img2: Image = get_viewport().get_texture().get_image()
	img2.save_png(p2)
	print("SNAP_SAVED=", p2)

	# Shot 3: Architectural Material Consistency Showcase (Pure Dressed Sandstone Walls, Pure Poured Concrete Bunker, Pure Wood Stairs & Reflective Glass Windows)
	if hud != null:
		hud.visible = false
	snap_cam.current = true
	snap_cam.fov = 52.0
	snap_cam.global_position = Vector3(2.5, 5.6, 22.5)
	snap_cam.look_at(Vector3(21.5, 2.8, 3.5), Vector3.UP)
	for _i in range(10):
		await get_tree().process_frame
	var p3: String = out_dir.path_join("dusthaven_2zone_03_material_consistency.png")
	var img3: Image = get_viewport().get_texture().get_image()
	img3.save_png(p3)
	print("SNAP_SAVED=", p3)

	# Shot 4: Hidden Glowing Easter Egg Concealed Inside Z1-3 Sandstone Villa Behind Interior Sandstone Partition & Wood Crates
	snap_cam.fov = 64.0
	snap_cam.global_position = Vector3(-40.4, 1.52, -0.2)
	snap_cam.look_at(Vector3(-41.1, 0.78, 3.8), Vector3.UP)
	for _i in range(10):
		await get_tree().process_frame
	var p4: String = out_dir.path_join("dusthaven_2zone_04_hidden_easter_egg.png")
	var img4: Image = get_viewport().get_texture().get_image()
	img4.save_png(p4)
	print("SNAP_SAVED=", p4)

	get_tree().quit(0)
