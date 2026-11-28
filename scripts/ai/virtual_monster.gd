class_name VirtualMonster
extends CharacterBody3D

## Summoned Virtual Holographic Boss Monster (stone_guardian_unified_glow.glb).
## Effortlessly shatters destructible voxels and wields 4 heavy voxel-destroying boss skills:
## 1. GROUND SLAM:     Telegraphed radial shockwave cratering walls, pillars & plaza slabs in 4.2m radius.
## 2. HIGH JUMP LEAP:  Ballistic super-jump over/into structures with a 4.8m meteor landing shatter.
## 3. BULLDOZER RUSH:  High-speed unstoppable charge plowing a 2.2m tunnel straight through buildings.
## 4. SEISMIC FISSURE: Ranged ground-ripping shockwave tearing through cover walls toward the target.
## Blinded strictly when inside a SmokeCloud's active coverage radius.

signal monster_defeated()

enum BossSkill {
	NONE = 0,
	GROUND_SLAM_WINDUP = 1,
	HIGH_JUMP_AIRBORNE = 2,
	BULLDOZER_CHARGE = 3,
	SEISMIC_FISSURE_CAST = 4,
}

const MONSTER_GLB_PATH: String = "res://assets/characters/stone_guardian_unified_glow.glb"
static var _cached_monster_scene: PackedScene = null
static var _shock_ring_mat: StandardMaterial3D = null
static var _pixel_aura_shader: Shader = null
static var _fine_pixel_mesh: BoxMesh = null
static var _fine_pixel_ring_mesh: BoxMesh = null

@export var move_speed: float = 5.6
@export var charge_speed: float = 12.8
@export var melee_range: float = 2.7
@export var melee_damage: float = 26.0
@export var breach_interval: float = 0.38

var vitals := HealthVitals.new()
var voxel_adapter: VoxelImpactAdapter
var smoke_manager: SmokeManager
var nav_agent: NavigationAgent3D = null
var active_skill: int = BossSkill.NONE

var _visual_root: Node3D
var _anim_player: AnimationPlayer
var _active_clip: StringName = &""
var _attack_cooldown: float = 0.0
var _breach_cooldown: float = 0.25
var _stuck_timer: float = 0.0
var _last_flat_pos: Vector2 = Vector2.ZERO
var _pulse_time: float = 0.0
var _blinded: bool = false
var _rvo_safe_vel: Vector3 = Vector3.ZERO
var _has_rvo_vel: bool = false

# Skill timers & cooldowns
var _skill_timer: float = 0.0
var _skill_dir: Vector3 = Vector3.FORWARD
var _leap_horiz_vel: Vector3 = Vector3.ZERO
var _cd_ground_slam: float = 2.0
var _cd_high_jump: float = 4.0
var _cd_charge: float = 5.5
var _cd_fissure: float = 3.5
var _cd_tactical_hop: float = 2.8
var _was_airborne: bool = false
var _peak_fall_speed: float = 0.0
var last_landing_tremor_voxels: int = 0
var is_being_harvested_by_ufo: bool = false
var ufo_harvest_velocity: Vector3 = Vector3.ZERO
var _shield_break_stagger: float = 0.0
var _flinch_timer: float = 0.0

var _holo_materials: Array[StandardMaterial3D] = []
var _pixel_aura_mat: ShaderMaterial = null
var _pixel_aura_particles: CPUParticles3D = null
var _pixel_ground_particles: CPUParticles3D = null
var _boss_label: Label3D

static func preload_resources() -> void:
	if _cached_monster_scene == null and ResourceLoader.exists(MONSTER_GLB_PATH):
		_cached_monster_scene = load(MONSTER_GLB_PATH) as PackedScene
	if _shock_ring_mat == null:
		_shock_ring_mat = StandardMaterial3D.new()
		_shock_ring_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_shock_ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_shock_ring_mat.albedo_color = Color(0.85, 0.28, 1.0, 0.88)
		_shock_ring_mat.emission_enabled = true
		_shock_ring_mat.emission = Color(0.75, 0.22, 1.0)
		_shock_ring_mat.emission_energy_multiplier = 4.8
	if _pixel_aura_shader == null:
		_pixel_aura_shader = Shader.new()
		_pixel_aura_shader.code = """
shader_type spatial;
render_mode unshaded, blend_add, cull_back, depth_draw_never;
uniform vec4 aura_cyan : source_color = vec4(0.24, 0.90, 1.0, 0.85);
uniform vec4 aura_violet : source_color = vec4(0.86, 0.28, 1.0, 0.85);
uniform float aura_boost = 1.0;
varying vec3 v_world_pos;
void vertex() {
	VERTEX += NORMAL * 0.016;
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}
void fragment() {
	// Quantize screen & world coordinates into a fine micro-pixel digital grid (~2.2px)
	vec2 pix = floor(FRAGCOORD.xy / 2.2);
	vec3 wpix = floor(v_world_pos * 38.0);
	float tick = floor(TIME * 15.0);
	float cell_hash = fract(sin(dot(pix, vec2(12.9898, 78.233)) + dot(wpix.xz, vec2(3.17, 7.41)) + tick * 0.73) * 43758.5453);
	float scan = step(0.32, fract(v_world_pos.y * 28.0 - TIME * 2.8));
	float fresnel = pow(1.0 - clamp(abs(dot(NORMAL, VIEW)), 0.0, 1.0), 2.1);
	float sparkle = step(0.42, cell_hash);
	float mask = clamp(fresnel * 1.35 * (0.45 + 0.55 * sparkle) + sparkle * scan * 0.22, 0.0, 1.0);
	vec3 col = mix(aura_cyan.rgb, aura_violet.rgb, fract(cell_hash * 2.3 + v_world_pos.y * 0.35));
	ALBEDO = col * (1.85 * aura_boost);
	ALPHA = clamp(mask * 0.78 * aura_boost, 0.0, 0.95);
}
"""
	if _fine_pixel_mesh == null:
		_fine_pixel_mesh = BoxMesh.new()
		_fine_pixel_mesh.size = Vector3(0.024, 0.024, 0.024)
		var pmat := StandardMaterial3D.new()
		pmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		pmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		pmat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		pmat.vertex_color_use_as_albedo = true
		pmat.albedo_color = Color(0.42, 0.92, 1.0, 0.92)
		_fine_pixel_mesh.material = pmat
	if _fine_pixel_ring_mesh == null:
		_fine_pixel_ring_mesh = BoxMesh.new()
		_fine_pixel_ring_mesh.size = Vector3(0.020, 0.020, 0.020)
		var rmat := StandardMaterial3D.new()
		rmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		rmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		rmat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		rmat.vertex_color_use_as_albedo = true
		rmat.albedo_color = Color(0.86, 0.34, 1.0, 0.90)
		_fine_pixel_ring_mesh.material = rmat

func _ready() -> void:
	preload_resources()
	collision_layer = 2
	collision_mask = 3 # Players (1) + Static World/Voxels (2), never Dynamic Debris (4)
	_last_flat_pos = Vector2(global_position.x, global_position.z)

	vitals.name = "HealthVitals"
	vitals.max_shield = 140.0
	vitals.max_health = 360.0
	vitals.shield_regen_delay = 8.0
	vitals.shield_fx_scale = 2.05
	vitals.shield_fx_height_offset = 1.45
	add_child(vitals)
	vitals.damaged.connect(_on_damaged)
	vitals.shield_broken.connect(_on_shield_broken)
	vitals.unshielded_flinch.connect(_on_unshielded_flinch)
	vitals.depleted.connect(_on_depleted)

	var col := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.62
	cap.height = 2.85
	col.shape = cap
	col.position = Vector3(0.0, 1.43, 0.0)
	add_child(col)

	_setup_recast_nav_agent()
	_build_monster_visuals()

func _setup_recast_nav_agent() -> void:
	nav_agent = NavigationAgent3D.new()
	nav_agent.name = "MonsterNavAgent"
	nav_agent.path_desired_distance = 1.1
	nav_agent.target_desired_distance = 1.8
	nav_agent.avoidance_enabled = true
	nav_agent.use_3d_avoidance = false
	nav_agent.radius = 0.85
	nav_agent.height = 2.85
	nav_agent.max_speed = move_speed
	add_child(nav_agent)
	nav_agent.velocity_computed.connect(_on_nav_velocity_computed)

func _on_nav_velocity_computed(safe_vel: Vector3) -> void:
	_rvo_safe_vel = safe_vel
	_has_rvo_vel = true

func _build_monster_visuals() -> void:
	_visual_root = Node3D.new()
	_visual_root.name = "MonsterVisual"
	add_child(_visual_root)

	_pixel_aura_mat = ShaderMaterial.new()
	_pixel_aura_mat.shader = _pixel_aura_shader
	_pixel_aura_mat.set_shader_parameter("aura_boost", 1.0)

	if _cached_monster_scene != null:
		var model := _cached_monster_scene.instantiate() as Node3D
		if model != null:
			model.rotation_degrees.y = 180.0
			model.scale = Vector3.ONE * 1.65
			_visual_root.add_child(model)
			_anim_player = _find_anim_player(model)
			_apply_virtual_hologram_tint(model)
			if _anim_player != null:
				for cname in [&"Run_Anime", &"Walk", &"Idle_A"]:
					if _anim_player.has_animation(cname):
						_anim_player.get_animation(cname).loop_mode = Animation.LOOP_LINEAR
				_play_anim(&"Idle_A")

	_build_fine_pixel_aura_particles()

	_boss_label = Label3D.new()
	_boss_label.text = "VIRTUAL GUARDIAN [140 SHD / 360 HP]"
	_boss_label.font_size = 30
	_boss_label.pixel_size = 0.0048
	_boss_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_boss_label.modulate = Color(0.86, 0.35, 1.0, 0.98)
	_boss_label.position = Vector3(0.0, 3.42, 0.0)
	add_child(_boss_label)

func _build_fine_pixel_aura_particles() -> void:
	# 1. Fine digital micro-pixel cloud enveloping the summoned monster's silhouette (~2.4cm pixels)
	_pixel_aura_particles = CPUParticles3D.new()
	_pixel_aura_particles.name = "FinePixelAuraParticles"
	_pixel_aura_particles.amount = 72
	_pixel_aura_particles.lifetime = 1.05
	_pixel_aura_particles.local_coords = true
	_pixel_aura_particles.mesh = _fine_pixel_mesh
	_pixel_aura_particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	_pixel_aura_particles.emission_box_extents = Vector3(0.78, 1.42, 0.58)
	_pixel_aura_particles.position = Vector3(0.0, 1.52, 0.0)
	_pixel_aura_particles.direction = Vector3(0.0, 1.0, 0.0)
	_pixel_aura_particles.spread = 24.0
	_pixel_aura_particles.gravity = Vector3(0.0, 1.25, 0.0)
	_pixel_aura_particles.initial_velocity_min = 0.25
	_pixel_aura_particles.initial_velocity_max = 0.72
	_pixel_aura_particles.tangential_accel_min = -0.8
	_pixel_aura_particles.tangential_accel_max = 0.8
	_pixel_aura_particles.scale_amount_min = 0.55
	_pixel_aura_particles.scale_amount_max = 1.25
	_pixel_aura_particles.emitting = true
	add_child(_pixel_aura_particles)

	# 2. Ground-level fine pixel digital ring shimmering around its stance
	_pixel_ground_particles = CPUParticles3D.new()
	_pixel_ground_particles.name = "AuraGroundPixels"
	_pixel_ground_particles.amount = 36
	_pixel_ground_particles.lifetime = 0.85
	_pixel_ground_particles.local_coords = true
	_pixel_ground_particles.mesh = _fine_pixel_ring_mesh
	_pixel_ground_particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_RING
	_pixel_ground_particles.emission_ring_axis = Vector3.UP
	_pixel_ground_particles.emission_ring_height = 0.12
	_pixel_ground_particles.emission_ring_radius = 1.15
	_pixel_ground_particles.emission_ring_inner_radius = 0.68
	_pixel_ground_particles.position = Vector3(0.0, 0.18, 0.0)
	_pixel_ground_particles.direction = Vector3(0.0, 1.0, 0.0)
	_pixel_ground_particles.spread = 14.0
	_pixel_ground_particles.gravity = Vector3(0.0, 1.65, 0.0)
	_pixel_ground_particles.initial_velocity_min = 0.35
	_pixel_ground_particles.initial_velocity_max = 0.95
	_pixel_ground_particles.scale_amount_min = 0.65
	_pixel_ground_particles.scale_amount_max = 1.30
	_pixel_ground_particles.emitting = true
	add_child(_pixel_ground_particles)

func _apply_virtual_hologram_tint(root_node: Node) -> void:
	for node in root_node.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		if mi.mesh == null:
			continue
		var base_mat: Material = mi.mesh.surface_get_material(0)
		var holo := StandardMaterial3D.new()
		if base_mat is StandardMaterial3D:
			holo.albedo_texture = (base_mat as StandardMaterial3D).albedo_texture
		holo.albedo_color = Color(0.52, 0.86, 1.0, 1.0)
		holo.emission_enabled = true
		holo.emission = Color(0.62, 0.24, 1.0)
		holo.emission_energy_multiplier = 2.3
		holo.rim_enabled = true
		holo.rim = 0.85
		mi.material_override = holo
		mi.material_overlay = _pixel_aura_mat
		_holo_materials.append(holo)

func is_blinded_by_smoke() -> bool:
	if smoke_manager == null:
		return false
	return smoke_manager.is_position_in_smoke(global_position + Vector3(0.0, 1.5, 0.0))

func _physics_process(delta: float) -> void:
	if not vitals.is_alive():
		return

	_pulse_time += delta * (8.0 if active_skill != BossSkill.NONE else 4.0)
	var boost: float = 1.4 if active_skill != BossSkill.NONE else 0.0
	for hm in _holo_materials:
		hm.emission_energy_multiplier = 2.0 + boost + sin(_pulse_time) * 0.65
	if _pixel_aura_mat != null:
		var aura_lvl: float = 0.42 if _blinded else (1.75 if active_skill != BossSkill.NONE else 1.0 + 0.16 * sin(_pulse_time))
		_pixel_aura_mat.set_shader_parameter("aura_boost", aura_lvl)
	if _pixel_aura_particles != null:
		_pixel_aura_particles.speed_scale = 1.85 if active_skill != BossSkill.NONE else 1.0
	if _pixel_ground_particles != null:
		_pixel_ground_particles.speed_scale = 1.85 if active_skill != BossSkill.NONE else 1.0

	_cd_ground_slam = maxf(0.0, _cd_ground_slam - delta)
	_cd_high_jump = maxf(0.0, _cd_high_jump - delta)
	_cd_charge = maxf(0.0, _cd_charge - delta)
	_cd_fissure = maxf(0.0, _cd_fissure - delta)
	_cd_tactical_hop = maxf(0.0, _cd_tactical_hop - delta)
	_attack_cooldown = maxf(0.0, _attack_cooldown - delta)
	_breach_cooldown = maxf(0.0, _breach_cooldown - delta)
	_shield_break_stagger = maxf(0.0, _shield_break_stagger - delta)
	_flinch_timer = maxf(0.0, _flinch_timer - delta)

	if _visual_root != null:
		var stagger_x: float = -0.34 * (_shield_break_stagger / 0.55) if _shield_break_stagger > 0.0 else 0.0
		var flinch_x: float = -0.18 * (_flinch_timer / 0.22) if _flinch_timer > 0.0 else 0.0
		var flinch_z: float = sin(_flinch_timer * 42.0) * 0.12 if _flinch_timer > 0.0 else 0.0
		_visual_root.rotation.x = lerpf(_visual_root.rotation.x, stagger_x + flinch_x, 1.0 - exp(-16.0 * delta))
		_visual_root.rotation.z = lerpf(_visual_root.rotation.z, flinch_z, 1.0 - exp(-16.0 * delta))

	if is_being_harvested_by_ufo:
		active_skill = BossSkill.NONE
		velocity = velocity.lerp(ufo_harvest_velocity, 1.0 - exp(-5.0 * delta))
		move_and_slide()
		_play_anim(&"Jump_2", 0.7)
		return

	if _shield_break_stagger > 0.15:
		if not is_on_floor():
			velocity.y -= 18.0 * delta
		velocity.x = move_toward(velocity.x, 0.0, 22.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 22.0 * delta)
		move_and_slide()
		return

	# Process active boss skill first (e.g. mid-air High Jump must land even if passing smoke!)
	if active_skill != BossSkill.NONE:
		_process_active_skill(delta)
		return

	if not is_on_floor():
		_was_airborne = true
		_peak_fall_speed = maxf(_peak_fall_speed, -velocity.y)
		velocity.y -= 18.0 * delta
	elif _was_airborne:
		var impact_spd: float = _peak_fall_speed
		_was_airborne = false
		_peak_fall_speed = 0.0
		if impact_spd >= 2.5:
			execute_jump_landing_tremor(global_position)

	var now_blinded: bool = is_blinded_by_smoke()
	if now_blinded != _blinded:
		_blinded = now_blinded
		_refresh_boss_label()
	if _blinded:
		velocity.x = move_toward(velocity.x, 0.0, 14.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 14.0 * delta)
		move_and_slide()
		_play_anim(&"Idle_A", 0.8)
		return

	var target: HybridPlayer = _find_nearest_alive_player()
	if target == null:
		velocity.x = move_toward(velocity.x, 0.0, 20.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 20.0 * delta)
		move_and_slide()
		_play_anim(&"Idle_A")
		return

	var to_target: Vector3 = target.global_position - global_position
	var flat_to: Vector3 = Vector3(to_target.x, 0.0, to_target.z)
	var dist: float = flat_to.length()
	var dir: Vector3 = flat_to / maxf(dist, 0.001)

	if dist > 0.15:
		rotation.y = lerp_angle(rotation.y, atan2(-dir.x, -dir.z), 1.0 - exp(-9.5 * delta))

	# Choose signature voxel-destroying boss skills dynamically!
	if is_on_floor() and _try_trigger_boss_skill(target, dir, dist):
		return

	var blocked: bool = _is_blocked_by_structure(dir, minf(dist, 2.5))
	var move_dir: Vector3 = dir
	if nav_agent != null and not blocked:
		nav_agent.target_position = target.global_position
		if nav_agent.is_target_reachable() and not nav_agent.is_navigation_finished():
			var next_wp: Vector3 = nav_agent.get_next_path_position()
			var flat_wp := Vector3(next_wp.x - global_position.x, 0.0, next_wp.z - global_position.z)
			if flat_wp.length_squared() > 0.04:
				move_dir = flat_wp.normalized()

	if dist <= melee_range and not blocked:
		_stuck_timer = 0.0
		velocity.x = move_toward(velocity.x, 0.0, 24.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 24.0 * delta)
		if _attack_cooldown <= 0.0:
			_attack_cooldown = 0.95
			_perform_melee_smash(dir)
	else:
		var desired_horiz := Vector3(move_dir.x * move_speed, 0.0, move_dir.z * move_speed)
		if nav_agent != null and nav_agent.avoidance_enabled:
			nav_agent.set_velocity(desired_horiz)
			if _has_rvo_vel:
				desired_horiz = desired_horiz.lerp(Vector3(_rvo_safe_vel.x, 0.0, _rvo_safe_vel.z), 0.45)
		velocity.x = desired_horiz.x
		velocity.z = desired_horiz.z
		if _attack_cooldown <= 0.40:
			_play_anim(&"Run_Anime", 1.18)

	move_and_slide()

	# Passive Juggernaut Wall Destruction: effortlessly smash through blocking walls/structures!
	var cur_flat := Vector2(global_position.x, global_position.z)
	var step_moved: float = cur_flat.distance_to(_last_flat_pos)
	_last_flat_pos = cur_flat

	if dist > melee_range and step_moved < (move_speed * delta * 0.40):
		_stuck_timer += delta
	else:
		_stuck_timer = maxf(0.0, _stuck_timer - delta * 0.5)

	if _breach_cooldown <= 0.0 and dist > 1.0:
		if blocked or _stuck_timer >= 0.18:
			_breach_cooldown = breach_interval
			_stuck_timer = 0.0
			_perform_structural_wall_breach(dir)

func _try_trigger_boss_skill(target: HybridPlayer, dir: Vector3, dist: float) -> bool:
	# 1. GROUND SLAM when close (<= 4.8m) or surrounded by destructible cover!
	if _cd_ground_slam <= 0.0 and dist <= 4.8:
		start_ground_slam(dir)
		return true

	# 2. HIGH JUMP METEOR LEAP when player is mid-far (5.5m..18m) or behind/inside a building!
	if _cd_high_jump <= 0.0 and dist >= 5.5 and dist <= 18.5:
		start_high_jump_leap(target.global_position)
		return true

	# 3. BULLDOZER CHARGE when a wall blocks path or player is 4m..13m ahead!
	if _cd_charge <= 0.0 and dist >= 3.8 and dist <= 13.5 and _is_blocked_by_structure(dir, 3.2):
		start_bulldozer_charge(dir)
		return true

	# 4. SEISMIC FISSURE WAVE to rip through ranged cover along the sightline!
	if _cd_fissure <= 0.0 and dist >= 4.5 and dist <= 15.0:
		start_seismic_fissure(dir)
		return true

	# 5. TACTICAL PURSUIT JUMP: heavy bounding hop that triggers ground-shake + nearby voxel tremor on landing!
	if _cd_tactical_hop <= 0.0 and dist >= 3.5 and dist <= 16.0:
		start_tactical_jump(dir)
		return true

	return false

func start_tactical_jump(dir: Vector3) -> void:
	_cd_tactical_hop = 4.6
	_was_airborne = true
	_peak_fall_speed = 6.0
	var clean_d: Vector3 = Vector3(dir.x, 0.0, dir.z).normalized()
	velocity = Vector3(clean_d.x * (move_speed * 1.35), 8.2, clean_d.z * (move_speed * 1.35))
	_play_anim(&"Jump_2", 1.0, true)
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", -3.0)

func start_ground_slam(dir: Vector3) -> void:
	active_skill = BossSkill.GROUND_SLAM_WINDUP
	_skill_dir = dir
	_skill_timer = 0.42
	_cd_ground_slam = 5.8
	velocity.x = 0.0
	velocity.z = 0.0
	_play_anim(&"OverhandThrow", 1.15, true)
	_set_skill_banner("GROUND SLAM!")
	ImpactEffect.play_procedural_3d(self, &"hit_marker", -2.0)

func start_high_jump_leap(target_pos: Vector3) -> void:
	active_skill = BossSkill.HIGH_JUMP_AIRBORNE
	_cd_high_jump = 8.2
	var delta_p: Vector3 = target_pos - global_position
	var flat_delta := Vector3(delta_p.x, 0.0, delta_p.z)
	var flight_time: float = 1.18
	_leap_horiz_vel = flat_delta / flight_time
	if _leap_horiz_vel.length() > 15.0:
		_leap_horiz_vel = _leap_horiz_vel.normalized() * 15.0
	_skill_dir = _leap_horiz_vel.normalized() if _leap_horiz_vel.length_squared() > 0.01 else -global_basis.z
	_skill_timer = 0.15 # Grace time after takeoff before checking floor landing

	# Shatter voxels around launch pad on liftoff!
	if _is_authoritative() and voxel_adapter != null:
		voxel_adapter.execute_boss_radial_shatter(global_position, 2.8, 40.0, 16)
	_spawn_shockwave_ring(global_position + Vector3(0.0, 0.3, 0.0), 2.8)
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", -1.0)

	velocity = Vector3(_leap_horiz_vel.x, 13.8, _leap_horiz_vel.z)
	_play_anim(&"Jump_2", 0.85, true)
	_set_skill_banner("HIGH JUMP METEOR!")

func start_bulldozer_charge(dir: Vector3) -> void:
	active_skill = BossSkill.BULLDOZER_CHARGE
	_skill_dir = Vector3(dir.x, 0.0, dir.z).normalized()
	_skill_timer = 0.90
	_breach_cooldown = 0.0
	_cd_charge = 7.2
	_play_anim(&"Run_Anime", 1.65, true)
	_set_skill_banner("BULLDOZER BREACH!")
	ImpactEffect.play_procedural_3d(self, &"gunshot", -1.5)

func start_seismic_fissure(dir: Vector3) -> void:
	active_skill = BossSkill.SEISMIC_FISSURE_CAST
	_skill_dir = Vector3(dir.x, 0.0, dir.z).normalized()
	_skill_timer = 0.36
	_cd_fissure = 6.5
	velocity.x = 0.0
	velocity.z = 0.0
	_play_anim(&"OverhandThrow", 1.30, true)
	_set_skill_banner("SEISMIC FISSURE!")

func _process_active_skill(delta: float) -> void:
	match active_skill:
		BossSkill.GROUND_SLAM_WINDUP:
			if not is_on_floor():
				velocity.y -= 18.0 * delta
			move_and_slide()
			_skill_timer -= delta
			if _skill_timer <= 0.0:
				_execute_ground_slam_impact(global_position + _skill_dir * 0.8, 4.2, 32.0)
				active_skill = BossSkill.NONE
				_refresh_boss_label()

		BossSkill.HIGH_JUMP_AIRBORNE:
			_skill_timer = maxf(0.0, _skill_timer - delta)
			velocity.x = _leap_horiz_vel.x
			velocity.z = _leap_horiz_vel.z
			velocity.y -= 22.0 * delta
			# Smash through roofs/walls encountered mid-leap!
			if _breach_cooldown <= 0.0 and _is_authoritative() and voxel_adapter != null:
				_breach_cooldown = 0.16
				voxel_adapter.breach_structural_corridor(global_position, _skill_dir, 42.0)
			move_and_slide()
			if _skill_timer <= 0.0 and is_on_floor():
				_was_airborne = false
				_peak_fall_speed = 0.0
				execute_jump_landing_tremor(global_position)
				_damage_players_in_radius(global_position, 4.2, 34.0, false)
				active_skill = BossSkill.NONE
				_refresh_boss_label()

		BossSkill.BULLDOZER_CHARGE:
			if not is_on_floor():
				velocity.y -= 18.0 * delta
			velocity.x = _skill_dir.x * charge_speed
			velocity.z = _skill_dir.z * charge_speed
			rotation.y = atan2(-_skill_dir.x, -_skill_dir.z)
			if _breach_cooldown <= 0.0:
				_breach_cooldown = 0.14
				_perform_structural_wall_breach(_skill_dir)
			move_and_slide()
			_damage_players_in_radius(global_position, 2.3, 22.0 * delta * 3.0, true)
			_skill_timer -= delta
			if _skill_timer <= 0.0:
				active_skill = BossSkill.NONE
				_refresh_boss_label()

		BossSkill.SEISMIC_FISSURE_CAST:
			if not is_on_floor():
				velocity.y -= 18.0 * delta
			move_and_slide()
			_skill_timer -= delta
			if _skill_timer <= 0.0:
				_execute_seismic_fissure_wave()
				active_skill = BossSkill.NONE
				_refresh_boss_label()

func execute_jump_landing_tremor(epicenter: Vector3) -> int:
	# Small seismic ground shake + nearby voxel cracking/rattling whenever the Main Boss lands from a jump!
	_spawn_shockwave_ring(epicenter + Vector3(0.0, 0.28, 0.0), 3.1)
	ImpactEffect.spawn_impact_fx(get_parent(), epicenter + Vector3(0.0, 0.30, 0.0), Vector3.UP, &"stone")
	ImpactEffect.spawn_impact_fx(get_parent(), epicenter + Vector3(0.75, 0.30, 0.45), Vector3.UP, &"earth")
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", -0.5)

	_apply_ground_shake_to_nearby_players(epicenter, 24.0, 0.038, 0.44)

	var queued: int = 0
	if _is_authoritative() and voxel_adapter != null:
		queued = voxel_adapter.execute_boss_landing_tremor(epicenter, 2.9, 28.0)
	last_landing_tremor_voxels = queued
	return queued

func _apply_ground_shake_to_nearby_players(epicenter: Vector3, max_dist: float, peak_amp: float, duration: float) -> void:
	var parent_n: Node = get_parent()
	if parent_n == null:
		return
	for child in parent_n.get_children():
		if child is HybridPlayer:
			var hp := child as HybridPlayer
			if hp.camera_rig != null and hp.vitals.is_alive():
				var d: float = hp.global_position.distance_to(epicenter)
				if d <= max_dist:
					var atten: float = 1.0 - clampf(d / max_dist, 0.0, 0.85)
					hp.camera_rig.add_ground_tremor(peak_amp * atten, duration)

func _execute_ground_slam_impact(epicenter: Vector3, radius_m: float, dmg: float) -> void:
	_apply_ground_shake_to_nearby_players(epicenter, 24.0, 0.044, 0.48)
	_spawn_shockwave_ring(epicenter + Vector3(0.0, 0.32, 0.0), radius_m)
	ImpactEffect.spawn_impact_fx(get_parent(), epicenter + Vector3(0.0, 0.35, 0.0), Vector3.UP, &"stone")
	ImpactEffect.spawn_impact_fx(get_parent(), epicenter + Vector3(1.1, 0.35, 0.0), Vector3.UP, &"metal")
	ImpactEffect.spawn_impact_fx(get_parent(), epicenter + Vector3(-1.1, 0.35, 0.0), Vector3.UP, &"stone")
	ImpactEffect.play_procedural_3d(self, &"gunshot", 0.5)
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", 0.0)

	if not _is_authoritative():
		return

	_breach_nearby_doors(epicenter, radius_m + 1.0)
	if voxel_adapter != null:
		voxel_adapter.execute_boss_radial_shatter(epicenter, radius_m, 46.0, 30)

	_damage_players_in_radius(epicenter, radius_m, dmg, false)

func _execute_seismic_fissure_wave() -> void:
	var origin: Vector3 = global_position + _skill_dir * 1.1
	for step_d in [2.5, 5.5, 8.5, 11.5]:
		var fx_pt: Vector3 = global_position + _skill_dir * float(step_d) + Vector3(0.0, 0.35, 0.0)
		ImpactEffect.spawn_impact_fx(get_parent(), fx_pt, Vector3.UP, &"stone")
	_spawn_shockwave_ring(origin + _skill_dir * 4.5 + Vector3(0.0, 0.3, 0.0), 3.6)
	ImpactEffect.play_procedural_3d(self, &"gunshot", 0.0)

	if not _is_authoritative():
		return

	if voxel_adapter != null:
		voxel_adapter.execute_boss_fissure_line(origin, _skill_dir, 12.0, 44.0)

	var parent_n: Node = get_parent()
	if parent_n != null:
		var line_end: Vector3 = origin + _skill_dir * 12.0
		for child in parent_n.get_children():
			if child is HybridPlayer:
				var hp := child as HybridPlayer
				if hp.vitals.is_alive():
					var closest: Vector3 = Geometry3D.get_closest_point_to_segment(hp.global_position, origin, line_end)
					if Vector2(hp.global_position.x - closest.x, hp.global_position.z - closest.z).length() <= 1.8:
						hp.vitals.apply_damage(24.0, 0)
						if hp.camera_rig != null:
							hp.camera_rig.add_camera_impulse(0.035, 0.018)

func _spawn_shockwave_ring(center: Vector3, max_r: float) -> void:
	var arena: Node = get_parent()
	if arena == null:
		return
	var ring := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 0.78
	torus.outer_radius = 1.0
	torus.material = _shock_ring_mat
	ring.mesh = torus
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	arena.add_child(ring)
	ring.global_position = center

	var tw: Tween = ring.create_tween()
	ring.scale = Vector3(0.4, 1.0, 0.4)
	tw.tween_property(ring, "scale", Vector3(max_r, 1.0, max_r), 0.32).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_callback(ring.queue_free)

func _damage_players_in_radius(epicenter: Vector3, radius_m: float, dmg: float, knock_impulse: bool) -> void:
	var parent_n: Node = get_parent()
	if parent_n == null:
		return
	for child in parent_n.get_children():
		if child is HybridPlayer:
			var hp := child as HybridPlayer
			if not hp.vitals.is_alive():
				continue
			var d: float = hp.global_position.distance_to(epicenter)
			if d <= radius_m:
				# Jumping over Ground Slam reduces shockwave damage!
				var air_dodge_scale: float = 0.35 if (not knock_impulse and not hp.is_on_floor() and hp.global_position.y > epicenter.y + 0.75) else 1.0
				hp.vitals.apply_damage(dmg * air_dodge_scale, 0)
				if hp.camera_rig != null:
					hp.camera_rig.add_camera_impulse(0.045, 0.022)

func _breach_nearby_doors(center: Vector3, radius_m: float) -> void:
	var arena: Node = get_parent()
	if arena == null:
		return
	for dnode in get_tree().get_nodes_in_group(&"breach_door"):
		if dnode is Node3D and is_instance_valid(dnode):
			var dn := dnode as Node3D
			if dn.global_position.distance_to(center) <= radius_m and bool(dn.get_meta(&"locked", false)):
				if arena.has_method("complete_door_breach"):
					arena.call("complete_door_breach", dn)

func _is_blocked_by_structure(dir: Vector3, check_dist: float) -> bool:
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space == null:
		return false
	for h in [0.55, 1.50]:
		var from_pt: Vector3 = global_position + Vector3(0.0, float(h), 0.0)
		var to_pt: Vector3 = from_pt + dir * check_dist
		var q := PhysicsRayQueryParameters3D.create(from_pt, to_pt, 2, [get_rid()])
		var hit: Dictionary = space.intersect_ray(q)
		if not hit.is_empty():
			return true
	return false

func _perform_structural_wall_breach(dir: Vector3) -> void:
	_play_anim(&"OverhandThrow", 1.35, true)
	var slam_pos: Vector3 = global_position + dir * 1.25 + Vector3(0.0, 1.1, 0.0)
	ImpactEffect.spawn_impact_fx(get_parent(), slam_pos, -dir, &"stone")
	ImpactEffect.play_procedural_3d(self, &"gunshot", -1.5)

	if not _is_authoritative():
		return

	_breach_nearby_doors(global_position, 3.2)
	if voxel_adapter != null:
		voxel_adapter.breach_structural_corridor(global_position, dir, 38.0)

func _perform_melee_smash(dir: Vector3) -> void:
	_play_anim(&"OverhandThrow", 1.35, true)
	var slam_pos: Vector3 = global_position + dir * 1.5 + Vector3(0.0, 0.9, 0.0)
	ImpactEffect.spawn_impact_fx(get_parent(), slam_pos, Vector3.UP, &"metal")
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", -1.5)

	if not _is_authoritative():
		return

	if voxel_adapter != null:
		voxel_adapter.breach_structural_corridor(global_position, dir, 38.0)
	_damage_players_in_radius(slam_pos, 3.0, melee_damage, false)

func _find_nearest_alive_player() -> HybridPlayer:
	var parent_n: Node = get_parent()
	if parent_n == null:
		return null
	var best: HybridPlayer = null
	var best_d: float = 999.0
	for child in parent_n.get_children():
		if child is HybridPlayer:
			var hp := child as HybridPlayer
			if hp.vitals.is_alive():
				var d: float = global_position.distance_to(hp.global_position)
				if d < best_d:
					best_d = d
					best = hp
	return best

func _find_anim_player(n: Node) -> AnimationPlayer:
	if n is AnimationPlayer:
		return n as AnimationPlayer
	for c in n.get_children():
		var f: AnimationPlayer = _find_anim_player(c)
		if f != null:
			return f
	return null

func _play_anim(clip: StringName, speed: float = 1.0, force: bool = false) -> void:
	if _anim_player == null or not _anim_player.has_animation(clip):
		return
	if force or _active_clip != clip or not _anim_player.is_playing():
		_active_clip = clip
		_anim_player.play(clip, 0.10, speed)

func _set_skill_banner(skill_name: String) -> void:
	if _boss_label != null:
		_boss_label.text = "VIRTUAL GUARDIAN — %s" % skill_name
		_boss_label.modulate = Color(1.0, 0.55, 0.95, 1.0)

func _refresh_boss_label() -> void:
	if _boss_label == null:
		return
	if _blinded:
		_boss_label.text = "VIRTUAL GUARDIAN [BLINDED BY SMOKE]"
		_boss_label.modulate = Color(0.75, 0.80, 0.85)
	else:
		_boss_label.text = "VIRTUAL GUARDIAN [%d SHD / %d HP]" % [
			int(round(vitals.shield)),
			int(round(vitals.health))
		]
		_boss_label.modulate = Color(0.86, 0.35, 1.0, 0.98)

func _on_damaged(_amount: float, _kind: StringName, _attacker: int) -> void:
	if active_skill == BossSkill.NONE and _shield_break_stagger <= 0.0:
		_refresh_boss_label()

func _on_shield_broken(_attacker: int) -> void:
	_shield_break_stagger = 0.55
	if _anim_player != null and _anim_player.has_animation(&"Idle_Shield_Break"):
		_play_anim(&"Idle_Shield_Break", 1.2, true)
	elif _anim_player != null and _anim_player.has_animation(&"Hit_Chest"):
		_play_anim(&"Hit_Chest", 1.2, true)
	_set_skill_banner("SHIELD BROKEN!")

func _on_unshielded_flinch(_amount: float, _attacker: int) -> void:
	_flinch_timer = 0.22
	if active_skill == BossSkill.NONE and _anim_player != null and _anim_player.has_animation(&"Hit_Chest"):
		_play_anim(&"Hit_Chest", 1.45, true)

func _on_depleted(_attacker: int) -> void:
	ImpactEffect.spawn_impact_fx(get_parent(), global_position + Vector3(0.0, 1.4, 0.0), Vector3.UP, &"metal")
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", 0.0)
	monster_defeated.emit()
	call_deferred("queue_free")

func _is_authoritative() -> bool:
	return (not multiplayer.has_multiplayer_peer()) or multiplayer.is_server()
