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

const PLAYTEST_DURATION_SEC: float = 1800.0 # 30-minute match limit (PUBG perimeter shrinks at 25:00 in-game)

var chunk_store: VoxelChunkStore
var chunk_renderer: VoxelChunkRenderer
var physics_manager: VoxelPhysicsManager
var voxel_adapter: VoxelImpactAdapter
var smoke_manager: SmokeManager
var noise_bus: NoiseEventBus
var swarm_manager: DroneSwarmManager
var session_manager: MatchSessionManager
var nav_region: NavigationRegion3D
var easter_egg: GlowingEasterEgg
var extraction_zone: ExtractionZoneController
var shrinking_zone: ShrinkingZoneController
static var _micro_normal_tex: ImageTexture = null

var player: HybridPlayer
var hud: PlaytestHUD
var pause_menu: PauseMenu
var radial_menu: RadialMenu

var _range_dummies: Array[StaticBody3D] = []
var _remaining_sec: float = PLAYTEST_DURATION_SEC
var _auto_exit_on_timer: bool = false

func _ready() -> void:
	HybridPlayer.ensure_input_actions()
	_parse_slice_flags()
	_setup_natural_lighting()
	_setup_voxel_engine()
	_build_compact_arena()
	_build_semi_realistic_props()
	_spawn_supply_crate("SupplyCrate_Main", Vector3(2.8, 0.25, 1.2))
	_spawn_supply_crate("SupplyCrate_Cover", Vector3(-5.0, 0.25, -0.8))
	_spawn_breachable_bunker_door(Vector3(0.0, 0.25, 3.5))
	_spawn_range_dummies()
	_spawn_tactical_sentry_encounter()
	_setup_easter_egg_and_extraction_objective()
	_setup_recast_navigation()
	_setup_combat_and_network()
	_setup_ui_layers()
	session_manager.bootstrap_from_cmdline()
	swarm_manager.spawn_initial_squad()

func _parse_slice_flags() -> void:
	for arg in OS.get_cmdline_args():
		if arg == "--five-min-test":
			_auto_exit_on_timer = true

func _setup_natural_lighting() -> void:
	var sun := DirectionalLight3D.new()
	sun.name = "SunLight"
	sun.rotation_degrees = Vector3(-37.0, 38.0, 0.0)
	sun.light_color = Color(1.0, 0.94, 0.86)
	sun.light_energy = 2.05
	sun.light_angular_distance = 0.54
	sun.shadow_enabled = true
	sun.shadow_bias = 0.03
	sun.shadow_normal_bias = 1.4
	sun.directional_shadow_max_distance = 120.0
	add_child(sun)

	# Soft atmospheric sky-bounce fill light (zero shadow cost, natural cool shadow fill)
	var sky_fill := DirectionalLight3D.new()
	sky_fill.name = "SkyBounceFill"
	sky_fill.rotation_degrees = Vector3(45.0, -142.0, 0.0)
	sky_fill.light_color = Color(0.56, 0.74, 0.96)
	sky_fill.light_energy = 0.28
	sky_fill.shadow_enabled = false
	add_child(sky_fill)

	var sky_mat := PhysicalSkyMaterial.new()
	sky_mat.rayleigh_coefficient = 2.2
	sky_mat.mie_coefficient = 0.006
	sky_mat.mie_eccentricity = 0.82
	sky_mat.turbidity = 3.2
	sky_mat.sun_disk_scale = 1.15
	var sky := Sky.new()
	sky.sky_material = sky_mat

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 0.88
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.05
	env.tonemap_white = 6.0

	# Hyper-realistic Forward+ SSR + SSAO + Lightweight Froxel Volumetric Fog + Softlight HDR Bloom
	env.ssr_enabled = true
	env.ssr_max_steps = 32
	env.ssr_fade_in = 0.15
	env.ssr_fade_out = 2.0

	env.ssao_enabled = true
	env.ssao_radius = 1.15
	env.ssao_intensity = 1.65
	env.ssao_light_affect = 0.22

	env.volumetric_fog_enabled = true
	env.volumetric_fog_density = 0.0085
	env.volumetric_fog_albedo = Color(0.78, 0.86, 0.96)
	env.volumetric_fog_anisotropy = 0.62
	env.volumetric_fog_length = 64.0
	env.volumetric_fog_ambient_inject = 0.35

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
	# Ground slab: 40m x 40m (-80..79 cells at 0.25m)
	for x in range(-80, 80):
		for z in range(-80, 80):
			_set_voxel(Vector3i(x, -1, z), VoxelBlockTypes.EARTH, VoxelPhysicsConfig.PhysicsState.TERRAIN_STATIC)
			_set_voxel(Vector3i(x, 0, z), VoxelBlockTypes.GRASS, VoxelPhysicsConfig.PhysicsState.TERRAIN_STATIC)

	# Destructible concrete cover walls & ore-reinforced flank wall
	_build_box(Vector3i(-16, 1, -24), Vector3i(16, 12, -21), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	_build_box(Vector3i(-28, 1, -10), Vector3i(-25, 10, 14), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	_build_box(Vector3i(24, 1, -12), Vector3i(27, 10, 12), VoxelBlockTypes.ORE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)

	# Destructible courtyard cover walls, pillars & stone plaza slabs so Boss Ground Slam / High Jump / Fissure visibly crater the battlefield!
	_build_box(Vector3i(10, 1, -8), Vector3i(15, 7, -6), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	_build_box(Vector3i(-14, 1, -14), Vector3i(-11, 9, -11), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	_build_box(Vector3i(6, 1, 6), Vector3i(8, 10, 8), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	_build_box(Vector3i(-6, 1, -8), Vector3i(6, 1, -2), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)

	# Central destructible bunker with doorway
	for y in range(1, 13):
		for x in range(-8, 9):
			for z in range(14, 29):
				var is_wall: bool = (x == -8 or x == 8 or z == 14 or z == 28 or y == 12)
				var is_door: bool = (z == 14 and absi(x) <= 2 and y <= 8)
				if is_wall and not is_door:
					_set_voxel(Vector3i(x, y, z), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)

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
	_spawn_car_prop(Vector3(-3.5, 0.25, -2.5), 25.0)
	_spawn_car_prop(Vector3(6.5, 0.25, -4.0), -35.0)
	_spawn_tree_prop(Vector3(-11.0, 0.25, 4.0), 1.1)
	_spawn_tree_prop(Vector3(11.5, 0.25, 2.0), 0.95)
	_spawn_tree_prop(Vector3(10.0, 0.25, -10.0), 1.25)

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
	car_mat.albedo_color = Color(0.16, 0.24, 0.33)
	car_mat.metallic = 0.78
	car_mat.roughness = 0.22
	car_mat.clearcoat_enabled = true
	car_mat.clearcoat = 0.65
	car_mat.clearcoat_roughness = 0.12
	car_mat.normal_enabled = true
	car_mat.normal_texture = _get_micro_detail_normal_map()
	car_mat.normal_scale = 0.25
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

func _spawn_breachable_bunker_door(pos: Vector3) -> void:
	var door := StaticBody3D.new()
	door.name = "BunkerBreachDoor"
	door.position = pos
	door.collision_layer = 2
	door.set_meta(&"surface_type", &"metal")
	door.set_meta(&"locked", true)
	door.add_to_group(&"breach_door")

	var col := CollisionShape3D.new()
	col.name = "DoorCollision"
	var box := BoxShape3D.new()
	box.size = Vector3(1.30, 2.05, 0.18)
	col.shape = box
	col.position = Vector3(0.0, 1.02, 0.0)
	door.add_child(col)

	var panel := MeshInstance3D.new()
	panel.name = "DoorPanel"
	var pm := BoxMesh.new()
	pm.size = Vector3(1.28, 2.02, 0.14)
	var pmat := StandardMaterial3D.new()
	pmat.albedo_color = Color(0.32, 0.35, 0.38)
	pmat.metallic = 0.72
	pmat.roughness = 0.38
	pm.material = pmat
	panel.mesh = pm
	panel.position = Vector3(0.0, 1.01, 0.0)
	door.add_child(panel)

	var keypad := Label3D.new()
	keypad.name = "DoorLabel"
	keypad.text = "LOCKED BUNKER\nHOLD [E] BREACH"
	keypad.font_size = 22
	keypad.pixel_size = 0.0040
	keypad.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	keypad.modulate = Color(1.0, 0.74, 0.24)
	keypad.position = Vector3(0.0, 1.55, -0.22)
	door.add_child(keypad)
	add_child(door)

	# Bonus supply crate inside the locked bunker
	_spawn_supply_crate("SupplyCrate_Bunker", Vector3(0.0, 0.25, 5.5))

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
	# 1. Containment Shrine + Heavy Glowing Easter Egg (South-West sector)
	var shrine := StaticBody3D.new()
	shrine.name = "EasterEggShrine"
	shrine.position = Vector3(-9.5, 0.25, 8.5)
	shrine.collision_layer = 2
	shrine.set_meta(&"surface_type", &"stone")

	var s_col := CollisionShape3D.new()
	var s_cyl := CylinderShape3D.new()
	s_cyl.radius = 0.72
	s_cyl.height = 0.32
	s_col.shape = s_cyl
	s_col.position = Vector3(0.0, 0.16, 0.0)
	shrine.add_child(s_col)

	var s_mi := MeshInstance3D.new()
	var s_mesh := CylinderMesh.new()
	s_mesh.top_radius = 0.62
	s_mesh.bottom_radius = 0.76
	s_mesh.height = 0.32
	var s_mat := StandardMaterial3D.new()
	s_mat.albedo_color = Color(0.18, 0.20, 0.25)
	s_mat.metallic = 0.72
	s_mat.roughness = 0.28
	s_mat.normal_enabled = true
	s_mat.normal_texture = _get_micro_detail_normal_map()
	s_mat.normal_scale = 0.35
	s_mesh.material = s_mat
	s_mi.mesh = s_mesh
	s_mi.position = Vector3(0.0, 0.16, 0.0)
	shrine.add_child(s_mi)
	add_child(shrine)

	easter_egg = GlowingEasterEgg.new()
	easter_egg.name = "GlowingEasterEgg"
	easter_egg.position = Vector3(-9.5, 0.57, 8.5)
	easter_egg.home_spawn_position = easter_egg.position
	add_child(easter_egg)

	# 2. Extraction Zone Pad + Interactive Terminal (North-East sector, ~28m cross-arena escort)
	extraction_zone = ExtractionZoneController.new()
	extraction_zone.name = "ExtractionZone"
	extraction_zone.position = Vector3(10.5, 0.25, -11.5)
	extraction_zone.tracked_egg = easter_egg
	extraction_zone.noise_bus = noise_bus
	add_child(extraction_zone)

	# 3. Colossal Map-Wide UFO & Low-Gravity Harvester Perimeter (arrives at 20:00 in-game -> 30:00)
	shrinking_zone = ShrinkingZoneController.new()
	shrinking_zone.name = "ShrinkingZone"
	shrinking_zone.position = Vector3(4.5, 0.25, -4.5)
	shrinking_zone.arena_root = self
	shrinking_zone.chunk_store = chunk_store
	shrinking_zone.physics_manager = physics_manager
	shrinking_zone.match_duration_sec = PLAYTEST_DURATION_SEC
	shrinking_zone.ufo_arrival_elapsed_sec = 1200.0 # 20 minutes in-game
	shrinking_zone.shrink_start_elapsed_sec = 1200.0 # UFO arrival triggers perimeter harvest shrink
	add_child(shrinking_zone)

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
	NavigationServer3D.bake_from_source_geometry_data(nav_mesh, src_geom)

	if nav_mesh.get_polygon_count() == 0:
		nav_mesh.set_vertices(PackedVector3Array([
			Vector3(-19.5, 0.25, -19.5),
			Vector3(19.5, 0.25, -19.5),
			Vector3(19.5, 0.25, 19.5),
			Vector3(-19.5, 0.25, 19.5),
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
	session_manager.local_player_spawned.connect(_on_local_player_spawned)
	session_manager.session_status_changed.connect(_on_session_status_changed)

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
	_remaining_sec = maxf(0.0, _remaining_sec - delta)
	var elapsed_sec: float = PLAYTEST_DURATION_SEC - _remaining_sec
	if shrinking_zone != null:
		shrinking_zone.set_match_elapsed_seconds(elapsed_sec)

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
				extraction_zone.countdown_remaining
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
		else:
			_remaining_sec = PLAYTEST_DURATION_SEC
