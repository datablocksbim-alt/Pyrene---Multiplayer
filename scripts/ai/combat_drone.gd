class_name CombatDrone
extends CharacterBody3D

## Sound-sensitive aerial Combat Drone #1 (combat_drone_v2_final.glb).
## Visual & Behavioral Escalation:
## - Level 0 (PATROL):        Calm cyan optical lens, patrolling sector waypoints.
## - Level 1 (SCAN):          Non-aggressive passive scan — sweeps pinpoint laser beam across target/sound.
## - Level 2 (MOCK / ARMED):  Semi-aggressive mocking & ready-to-fire — red spotlight lock, taunting feint strafes, armed muzzle glow (holds fire).
## - Level 3 (SHOOT TO KILL): Aggressive lethal combat — crimson target lock + rapid top-rifle bursts to kill.
## - Level 4 (SUMMONING):     4-drone converging violet hologram beams summoning VirtualMonster.
## Blinded strictly when inside a SmokeCloud's active coverage radius. Drops 1 level per 10s when unseen & silent.

signal drone_destroyed(drone: CombatDrone, attacker_peer: int)
signal drone_attacked(drone: CombatDrone, attacker_peer: int, attacker_pos: Vector3)

enum AlertLevel {
	PATROL = 0,
	LEVEL_1_INVESTIGATE = 1,
	LEVEL_2_ARMED_SEARCH = 2,
	LEVEL_3_HOSTILE = 3,
	LEVEL_4_SUMMONING = 4,
}

const DRONE_MODEL_PATH: String = "res://assets/drones/combat_drone_v2_final.glb"
static var _cached_drone_scene: PackedScene = null
static var _shadow_proxy_mesh: SphereMesh = null
static var _thruster_core_mesh: CylinderMesh = null
static var _thruster_outer_mesh: CylinderMesh = null
static var _thruster_shader: Shader = null
static var _thruster_particle_mesh: QuadMesh = null
static var _wind_ring_shader: Shader = null
static var _wind_ring_mesh: QuadMesh = null
static var _wind_dust_mesh: QuadMesh = null

@export var drone_type_id: StringName = &"combat_drone_v2"
@export var hover_height: float = 2.55
@export var patrol_speed: float = 3.2
@export var investigate_speed: float = 4.6
@export var combat_speed: float = 6.4
@export var sight_range: float = 22.0
@export var sight_half_angle_deg: float = 44.0
@export var rifle_damage: float = 9.0
@export var fire_interval: float = 0.20
@export var alert_decay_seconds_per_level: float = 10.0 # Reduces 1 alert level every 10s when unseen & silent
@export var silence_to_patrol_seconds: float = 30.0 # Returns to map-wide Patrol after 30s of sound silence

var vitals := HealthVitals.new()
var smoke_manager: SmokeManager
var swarm_manager: Node = null
var nav_agent: NavigationAgent3D = null

var alert_level: int = AlertLevel.PATROL
var patrol_points: PackedVector3Array = PackedVector3Array()
var investigate_target: Vector3 = Vector3.ZERO
var summon_focal_point: Vector3 = Vector3.ZERO
var rally_for_summon: bool = false
var rally_target: Vector3 = Vector3.ZERO
var is_being_harvested_by_ufo: bool = false
var ufo_harvest_velocity: Vector3 = Vector3.ZERO
var target_player: HybridPlayer = null
var _blinded_in_smoke: bool = false
var _shield_break_timer: float = 0.0
var _flinch_timer: float = 0.0
var _rvo_safe_velocity: Vector3 = Vector3.ZERO
var _has_rvo_velocity: bool = false

var _patrol_idx: int = 0
var _alert_decay_timer: float = 0.0
var _silent_elapsed: float = 0.0
var _los_confirm_timer: float = 0.0
var _fire_cooldown: float = 0.0
var _burst_remaining: int = 5
var _burst_pause: float = 0.0
var _hover_phase: float = 0.0
var _strafe_sign: float = 1.0
var _mock_chirp_timer: float = 0.0
var _close_provoke_timer: float = 0.0
var _muzzle_ready_glow: MeshInstance3D = null

var _visual_pivot: Node3D
var _muzzle_marker: Marker3D
var _lens_marker: Marker3D

# Plasma VTOL + Rear Propulsion Thrusters (mapped to combat_drone_v2_final.glb pods)
var _left_thruster: Node3D
var _right_thruster: Node3D
var _rear_thruster: Node3D
var _vtol_plumes: Array[Node3D] = []
var _rear_plume: Node3D
var _thruster_mats: Array[ShaderMaterial] = []
var _rear_particles: CPUParticles3D
var _vtol_particles: Array[CPUParticles3D] = []
var _wind_gust_root: Node3D
var _wind_gust_ring: MeshInstance3D
var _wind_gust_ring_mat: ShaderMaterial
var _wind_gust_particles: CPUParticles3D
var _debris_wind_accum: float = 0.0
var last_wind_gust_strength: float = 0.0

# Realistic targeting optics (raycast-clamped so beams NEVER poke through walls!)
var _laser_beam: MeshInstance3D
var _laser_mat: StandardMaterial3D
var _laser_dot: MeshInstance3D
var _red_spotlight: SpotLight3D
var _red_light_shaft: MeshInstance3D
var _red_shaft_mat: StandardMaterial3D

var _summon_beam: MeshInstance3D
var _summon_beam_mat: StandardMaterial3D
var _lens_emissive_mats: Array[StandardMaterial3D] = []
var _badge_label: Label3D

static func preload_resources() -> void:
	if _cached_drone_scene == null and ResourceLoader.exists(DRONE_MODEL_PATH):
		_cached_drone_scene = load(DRONE_MODEL_PATH) as PackedScene
	if _shadow_proxy_mesh == null:
		_shadow_proxy_mesh = SphereMesh.new()
		_shadow_proxy_mesh.radius = 0.48
		_shadow_proxy_mesh.height = 0.65
		_shadow_proxy_mesh.radial_segments = 12
		_shadow_proxy_mesh.rings = 6
	if _thruster_shader == null:
		_thruster_shader = Shader.new()
		_thruster_shader.code = """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never;
uniform vec4 jet_color : source_color = vec4(0.26, 0.86, 1.0, 0.92);
uniform float intensity = 1.0;
void fragment() {
	float axial = clamp(1.0 - UV.y, 0.0, 1.0);
	float pulse = 0.86 + 0.14 * sin(TIME * 46.0 + UV.y * 16.0);
	float fres = pow(max(abs(dot(NORMAL, VIEW)), 0.0), 1.35);
	float alpha = pow(axial, 1.75) * fres * jet_color.a * pulse * intensity;
	ALBEDO = jet_color.rgb * (1.5 + axial * 2.2) * intensity;
	ALPHA = clamp(alpha, 0.0, 1.0);
}
"""
	if _thruster_core_mesh == null:
		_thruster_core_mesh = CylinderMesh.new()
		_thruster_core_mesh.top_radius = 0.052
		_thruster_core_mesh.bottom_radius = 0.008
		_thruster_core_mesh.height = 0.34
		_thruster_core_mesh.radial_segments = 10
		_thruster_core_mesh.cap_top = false
		_thruster_core_mesh.cap_bottom = false
	if _thruster_outer_mesh == null:
		_thruster_outer_mesh = CylinderMesh.new()
		_thruster_outer_mesh.top_radius = 0.092
		_thruster_outer_mesh.bottom_radius = 0.018
		_thruster_outer_mesh.height = 0.48
		_thruster_outer_mesh.radial_segments = 10
		_thruster_outer_mesh.cap_top = false
		_thruster_outer_mesh.cap_bottom = false
	if _thruster_particle_mesh == null:
		_thruster_particle_mesh = QuadMesh.new()
		_thruster_particle_mesh.size = Vector2(0.09, 0.09)
		var pmat := StandardMaterial3D.new()
		pmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		pmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		pmat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		pmat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		pmat.vertex_color_use_as_albedo = true
		pmat.albedo_texture = SmokeCloud.get_realistic_smoke_texture()
		pmat.albedo_color = Color(0.32, 0.88, 1.0, 0.58)
		_thruster_particle_mesh.material = pmat
	if _wind_ring_shader == null:
		_wind_ring_shader = Shader.new()
		_wind_ring_shader.code = """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;
uniform float gust_strength = 1.0;
void fragment() {
	vec2 uv = UV * 2.0 - 1.0;
	float r = length(uv);
	float wave1 = sin(r * 16.0 - TIME * 11.5) * 0.5 + 0.5;
	float wave2 = sin(r * 9.0 - TIME * 7.2 + atan(uv.y, uv.x) * 3.0) * 0.5 + 0.5;
	float env = smoothstep(0.12, 0.35, r) * (1.0 - smoothstep(0.62, 0.98, r));
	float alpha = env * (wave1 * 0.65 + wave2 * 0.35) * 0.22 * gust_strength;
	ALBEDO = vec3(0.84, 0.90, 0.96);
	ALPHA = clamp(alpha, 0.0, 0.42);
}
"""
	if _wind_ring_mesh == null:
		_wind_ring_mesh = QuadMesh.new()
		_wind_ring_mesh.size = Vector2(3.8, 3.8)
		_wind_ring_mesh.orientation = PlaneMesh.FACE_Y
	if _wind_dust_mesh == null:
		_wind_dust_mesh = QuadMesh.new()
		_wind_dust_mesh.size = Vector2(0.55, 0.34)
		var dmat := StandardMaterial3D.new()
		dmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		dmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		dmat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		dmat.billboard_keep_scale = true
		dmat.vertex_color_use_as_albedo = true
		dmat.albedo_texture = SmokeCloud.get_realistic_smoke_texture()
		dmat.albedo_color = Color(0.82, 0.85, 0.88, 0.30)
		_wind_dust_mesh.material = dmat

func _ready() -> void:
	preload_resources()
	collision_layer = 2
	collision_mask = 2
	_hover_phase = float(get_instance_id() % 100) * 0.17
	_strafe_sign = 1.0 if (get_instance_id() % 2 == 0) else -1.0

	vitals.name = "HealthVitals"
	vitals.max_shield = 45.0
	vitals.max_health = 90.0
	vitals.shield_fx_scale = 0.88
	vitals.shield_fx_height_offset = 0.0
	add_child(vitals)
	vitals.damaged.connect(_on_vitals_damaged)
	vitals.shield_broken.connect(_on_shield_broken)
	vitals.unshielded_flinch.connect(_on_unshielded_flinch)
	vitals.depleted.connect(_on_vitals_depleted)

	var col := CollisionShape3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = 0.58
	col.shape = sphere
	add_child(col)

	_setup_recast_nav_agent()
	_build_drone_visuals()
	_apply_alert_visuals()

func _setup_recast_nav_agent() -> void:
	nav_agent = NavigationAgent3D.new()
	nav_agent.name = "DroneNavAgent"
	nav_agent.avoidance_enabled = true
	nav_agent.use_3d_avoidance = true
	nav_agent.radius = 0.88
	nav_agent.neighbor_distance = 9.5
	nav_agent.max_neighbors = 8
	nav_agent.time_horizon_agents = 1.0
	nav_agent.max_speed = combat_speed * 1.3
	add_child(nav_agent)
	nav_agent.velocity_computed.connect(_on_nav_velocity_computed)

func _on_nav_velocity_computed(safe_vel: Vector3) -> void:
	_rvo_safe_velocity = safe_vel
	_has_rvo_velocity = true

func _build_drone_visuals() -> void:
	_visual_pivot = Node3D.new()
	_visual_pivot.name = "DroneVisualPivot"
	add_child(_visual_pivot)

	var loaded_glb: bool = false
	if _cached_drone_scene != null:
		var model := _cached_drone_scene.instantiate() as Node3D
		if model != null:
			model.rotation_degrees.y = 180.0
			model.scale = Vector3.ONE * 0.68
			_visual_pivot.add_child(model)
			_bind_lens_and_shadow_settings(model)
			loaded_glb = true

	if not loaded_glb:
		var fallback := MeshInstance3D.new()
		fallback.mesh = _shadow_proxy_mesh
		_visual_pivot.add_child(fallback)
	else:
		var shadow_proxy := MeshInstance3D.new()
		shadow_proxy.mesh = _shadow_proxy_mesh
		shadow_proxy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		_visual_pivot.add_child(shadow_proxy)

	_muzzle_marker = Marker3D.new()
	_muzzle_marker.name = "TopRifleMuzzle"
	_muzzle_marker.position = Vector3(0.0, 0.24, -0.48)
	_visual_pivot.add_child(_muzzle_marker)

	# Armed "Ready-to-Fire" muzzle warning glow for L2 Mocking / L3 Hostile
	_muzzle_ready_glow = MeshInstance3D.new()
	_muzzle_ready_glow.name = "MuzzleReadyGlow"
	var mg_sphere := SphereMesh.new()
	mg_sphere.radius = 0.036
	mg_sphere.height = 0.072
	var mg_mat := StandardMaterial3D.new()
	mg_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mg_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mg_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mg_mat.albedo_color = Color(1.0, 0.24, 0.14, 0.88)
	mg_sphere.material = mg_mat
	_muzzle_ready_glow.mesh = mg_sphere
	_muzzle_ready_glow.visible = false
	_muzzle_ready_glow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_muzzle_marker.add_child(_muzzle_ready_glow)

	_lens_marker = Marker3D.new()
	_lens_marker.name = "HologramLensOrigin"
	_lens_marker.position = Vector3(0.0, -0.18, -0.68)
	_visual_pivot.add_child(_lens_marker)

	# 1. Alert Level 1 Pinpoint Laser Beam + Laser Contact Dot (top_level, raycast-clamped!)
	_laser_mat = StandardMaterial3D.new()
	_laser_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_laser_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_laser_mat.albedo_color = Color(1.0, 0.22, 0.16, 0.92)
	_laser_mat.emission_enabled = true
	_laser_mat.emission = Color(1.0, 0.18, 0.12)
	_laser_mat.emission_energy_multiplier = 6.5

	_laser_beam = MeshInstance3D.new()
	_laser_beam.name = "AlertLaserBeam"
	var lbox := BoxMesh.new()
	lbox.size = Vector3(0.016, 0.016, 1.0)
	lbox.material = _laser_mat
	_laser_beam.mesh = lbox
	_laser_beam.visible = false
	_laser_beam.top_level = true
	_laser_beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_laser_beam)

	_laser_dot = MeshInstance3D.new()
	_laser_dot.name = "AlertLaserDot"
	var dmesh := SphereMesh.new()
	dmesh.radius = 0.042
	dmesh.height = 0.084
	dmesh.material = _laser_mat
	_laser_dot.mesh = dmesh
	_laser_dot.visible = false
	_laser_dot.top_level = true
	_laser_dot.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_laser_dot)

	# 2. Alert Level 2-3 Red Targeting SpotLight3D + Raycast-Clamped Volumetric Red Light Shaft
	_red_spotlight = SpotLight3D.new()
	_red_spotlight.name = "AlertRedSpotLight"
	_red_spotlight.visible = false
	_red_spotlight.top_level = true
	_red_spotlight.light_color = Color(1.0, 0.10, 0.08)
	_red_spotlight.light_energy = 6.5
	_red_spotlight.spot_range = 24.0
	_red_spotlight.spot_angle = 17.5
	_red_spotlight.spot_attenuation = 1.15
	_red_spotlight.shadow_enabled = false
	add_child(_red_spotlight)

	_red_shaft_mat = StandardMaterial3D.new()
	_red_shaft_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_red_shaft_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_red_shaft_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_red_shaft_mat.albedo_color = Color(1.0, 0.12, 0.10, 0.10)
	_red_shaft_mat.emission_enabled = true
	_red_shaft_mat.emission = Color(1.0, 0.10, 0.08)
	_red_shaft_mat.emission_energy_multiplier = 1.6

	_red_light_shaft = MeshInstance3D.new()
	_red_light_shaft.name = "AlertRedLightShaft"
	var shaft_cyl := CylinderMesh.new()
	shaft_cyl.top_radius = 0.045
	shaft_cyl.bottom_radius = 0.62
	shaft_cyl.height = 1.0
	shaft_cyl.radial_segments = 14
	shaft_cyl.material = _red_shaft_mat
	_red_light_shaft.mesh = shaft_cyl
	_red_light_shaft.visible = false
	_red_light_shaft.top_level = true
	_red_light_shaft.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_red_light_shaft)

	# 3. Alert Level 4 Summon Beam
	_summon_beam_mat = StandardMaterial3D.new()
	_summon_beam_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_summon_beam_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_summon_beam_mat.albedo_color = Color(0.84, 0.28, 1.0, 0.85)
	_summon_beam_mat.emission_enabled = true
	_summon_beam_mat.emission = Color(0.78, 0.20, 1.0)
	_summon_beam_mat.emission_energy_multiplier = 4.5

	_summon_beam = MeshInstance3D.new()
	var bmesh := BoxMesh.new()
	bmesh.size = Vector3(0.075, 0.075, 1.0)
	bmesh.material = _summon_beam_mat
	_summon_beam.mesh = bmesh
	_summon_beam.visible = false
	_summon_beam.top_level = true
	_summon_beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_summon_beam)

	_badge_label = Label3D.new()
	_badge_label.font_size = 24
	_badge_label.pixel_size = 0.0042
	_badge_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_badge_label.position = Vector3(0.0, 0.72, 0.0)
	add_child(_badge_label)

	_build_thruster_assemblies()

func _build_thruster_assemblies() -> void:
	# Exact scaled & 180-deg rotated nozzle coordinates from combat_drone_v2_final.glb:
	# - Left VTOL pod:  (-0.462, -0.218, -0.090) pointing -Y
	# - Right VTOL pod: (+0.467, -0.218, -0.093) pointing -Y
	# - Rear exhaust:   ( 0.000, -0.067, +0.612) pointing +Z (rotation_degrees.x = -90 maps -Y -> +Z)
	_left_thruster = _create_single_thruster(
		"LeftThruster",
		Vector3(-0.462, -0.218, -0.090),
		Vector3.ZERO,
		0.88,
		10
	)
	_vtol_plumes.append(_left_thruster.get_node("PlumeScale") as Node3D)
	_vtol_particles.append(_left_thruster.get_node("ExhaustParticles") as CPUParticles3D)

	_right_thruster = _create_single_thruster(
		"RightThruster",
		Vector3(0.467, -0.218, -0.093),
		Vector3.ZERO,
		0.88,
		10
	)
	_vtol_plumes.append(_right_thruster.get_node("PlumeScale") as Node3D)
	_vtol_particles.append(_right_thruster.get_node("ExhaustParticles") as CPUParticles3D)

	_rear_thruster = _create_single_thruster(
		"RearThruster",
		Vector3(0.0, -0.067, 0.612),
		Vector3(-90.0, 0.0, 0.0),
		1.18,
		14
	)
	_rear_plume = _rear_thruster.get_node("PlumeScale") as Node3D
	_rear_particles = _rear_thruster.get_node("ExhaustParticles") as CPUParticles3D

	# Ground-hugging Rotor-Wash / Thruster Gust of Wind assembly (top_level, projected onto surface beneath drone)
	_wind_gust_root = Node3D.new()
	_wind_gust_root.name = "ThrusterWindGust"
	_wind_gust_root.top_level = true
	add_child(_wind_gust_root)

	_wind_gust_ring_mat = ShaderMaterial.new()
	_wind_gust_ring_mat.shader = _wind_ring_shader
	_wind_gust_ring_mat.set_shader_parameter("gust_strength", 1.0)

	_wind_gust_ring = MeshInstance3D.new()
	_wind_gust_ring.name = "WindShearRing"
	_wind_gust_ring.mesh = _wind_ring_mesh
	_wind_gust_ring.material_override = _wind_gust_ring_mat
	_wind_gust_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_wind_gust_root.add_child(_wind_gust_ring)

	_wind_gust_particles = CPUParticles3D.new()
	_wind_gust_particles.name = "WindGustDust"
	_wind_gust_particles.amount = 20
	_wind_gust_particles.lifetime = 0.58
	_wind_gust_particles.local_coords = false
	_wind_gust_particles.mesh = _wind_dust_mesh
	_wind_gust_particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_RING
	_wind_gust_particles.emission_ring_axis = Vector3.UP
	_wind_gust_particles.emission_ring_height = 0.08
	_wind_gust_particles.emission_ring_radius = 1.05
	_wind_gust_particles.emission_ring_inner_radius = 0.35
	_wind_gust_particles.direction = Vector3(0.0, 0.18, 0.0)
	_wind_gust_particles.spread = 88.0
	_wind_gust_particles.gravity = Vector3(0.0, 0.35, 0.0)
	_wind_gust_particles.radial_accel_min = 6.5
	_wind_gust_particles.radial_accel_max = 11.5
	_wind_gust_particles.tangential_accel_min = 2.2
	_wind_gust_particles.tangential_accel_max = 4.2
	_wind_gust_particles.damping_min = 3.0
	_wind_gust_particles.damping_max = 5.0
	_wind_gust_particles.scale_amount_min = 0.75
	_wind_gust_particles.scale_amount_max = 1.55
	_wind_gust_particles.emitting = true
	_wind_gust_root.add_child(_wind_gust_particles)

func _create_single_thruster(
	thruster_name: String,
	local_pos: Vector3,
	local_rot_deg: Vector3,
	plume_width: float,
	particle_count: int
) -> Node3D:
	var root_n := Node3D.new()
	root_n.name = thruster_name
	root_n.position = local_pos
	root_n.rotation_degrees = local_rot_deg
	_visual_pivot.add_child(root_n)

	var plume_pivot := Node3D.new()
	plume_pivot.name = "PlumeScale"
	root_n.add_child(plume_pivot)

	var core_mat := ShaderMaterial.new()
	core_mat.shader = _thruster_shader
	core_mat.set_shader_parameter("jet_color", Color(0.55, 0.94, 1.0, 0.96))
	core_mat.set_shader_parameter("intensity", 1.25)
	_thruster_mats.append(core_mat)

	var core_mi := MeshInstance3D.new()
	core_mi.mesh = _thruster_core_mesh
	core_mi.material_override = core_mat
	core_mi.position = Vector3(0.0, -0.17, 0.0)
	core_mi.scale = Vector3(plume_width, 1.0, plume_width)
	core_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	plume_pivot.add_child(core_mi)

	var outer_mat := ShaderMaterial.new()
	outer_mat.shader = _thruster_shader
	outer_mat.set_shader_parameter("jet_color", Color(0.16, 0.68, 1.0, 0.55))
	outer_mat.set_shader_parameter("intensity", 1.0)
	_thruster_mats.append(outer_mat)

	var outer_mi := MeshInstance3D.new()
	outer_mi.mesh = _thruster_outer_mesh
	outer_mi.material_override = outer_mat
	outer_mi.position = Vector3(0.0, -0.24, 0.0)
	outer_mi.scale = Vector3(plume_width, 1.0, plume_width)
	outer_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	plume_pivot.add_child(outer_mi)

	var pt := CPUParticles3D.new()
	pt.name = "ExhaustParticles"
	pt.amount = particle_count
	pt.lifetime = 0.24
	pt.explosiveness = 0.0
	pt.local_coords = false
	pt.mesh = _thruster_particle_mesh
	pt.direction = Vector3(0.0, -1.0, 0.0)
	pt.spread = 11.0
	pt.gravity = Vector3.ZERO
	pt.initial_velocity_min = 2.4
	pt.initial_velocity_max = 4.2
	pt.scale_amount_min = 0.55
	pt.scale_amount_max = 1.15
	pt.emitting = true
	root_n.add_child(pt)

	return root_n

func _update_thruster_vfx(delta: float) -> void:
	var spd: float = velocity.length()
	var spd_ratio: float = clampf(spd / maxf(combat_speed, 0.1), 0.0, 1.55)
	var flicker: float = 0.92 + 0.08 * sin(_hover_phase * 14.0)

	var vtol_len: float = (0.78 + spd_ratio * 0.42 + maxf(velocity.y, 0.0) * 0.12) * flicker
	for vp in _vtol_plumes:
		if vp != null:
			vp.scale = Vector3(1.0, vtol_len, 1.0)

	if _rear_plume != null:
		var fwd_thrust: float = clampf((-global_basis.z).dot(velocity) / maxf(combat_speed, 0.1), 0.0, 1.6)
		var rear_len: float = (0.48 + maxf(spd_ratio, fwd_thrust) * 1.18) * flicker
		_rear_plume.scale = Vector3(1.0, rear_len, 1.0)

	if _rear_particles != null:
		_rear_particles.speed_scale = 0.85 + spd_ratio * 0.95

	var jet_boost: float = 1.0 + spd_ratio * 0.55
	var tint_core := Color(0.55, 0.94, 1.0, 0.96)
	var tint_outer := Color(0.16, 0.68, 1.0, 0.55)
	if alert_level == AlertLevel.LEVEL_4_SUMMONING or rally_for_summon:
		tint_core = Color(0.88, 0.52, 1.0, 0.96)
		tint_outer = Color(0.72, 0.22, 1.0, 0.62)
		jet_boost += 0.35
	elif alert_level >= AlertLevel.LEVEL_3_HOSTILE:
		tint_core = Color(0.68, 0.95, 1.0, 0.98)
		jet_boost += 0.22

	for i in range(_thruster_mats.size()):
		var smat: ShaderMaterial = _thruster_mats[i]
		if smat != null:
			smat.set_shader_parameter("jet_color", tint_core if (i % 2 == 0) else tint_outer)
			smat.set_shader_parameter("intensity", jet_boost)

	_update_thruster_wind_gust(delta, spd_ratio)

func _update_thruster_wind_gust(delta: float, spd_ratio: float) -> void:
	if _wind_gust_root == null or not is_inside_tree():
		return
	var ground_pt: Vector3 = Vector3(global_position.x, 0.26, global_position.z)
	var height_above: float = maxf(0.25, global_position.y - 0.25)
	var w3d: World3D = get_world_3d()
	if w3d != null and w3d.direct_space_state != null:
		var rq := PhysicsRayQueryParameters3D.create(
			global_position,
			global_position + Vector3(0.0, -6.5, 0.0),
			2,
			[get_rid()]
		)
		var hit: Dictionary = w3d.direct_space_state.intersect_ray(rq)
		if not hit.is_empty():
			ground_pt = (hit["position"] as Vector3) + Vector3(0.0, 0.04, 0.0)
			height_above = maxf(0.25, global_position.y - ground_pt.y)

	var alt_factor: float = clampf(1.0 - (height_above - 1.2) / 5.2, 0.18, 1.0)
	var gust_power: float = alt_factor * (0.95 + spd_ratio * 0.75)
	last_wind_gust_strength = gust_power

	# Offset ground wash slightly opposite horizontal flight velocity so rear exhaust + VTOL tilt push wind backward
	var trail_shift := Vector3(-velocity.x * 0.10, 0.0, -velocity.z * 0.10)
	_wind_gust_root.global_position = ground_pt + trail_shift
	var ring_scale: float = lerpf(0.85, 1.45, clampf(spd_ratio, 0.0, 1.0))
	_wind_gust_ring.scale = Vector3(ring_scale, 1.0, ring_scale)
	if _wind_gust_ring_mat != null:
		_wind_gust_ring_mat.set_shader_parameter("gust_strength", gust_power)
	if _wind_gust_particles != null:
		_wind_gust_particles.speed_scale = 0.85 + gust_power * 0.65

	# Physically push nearby smoke clouds outward with the thruster wind gust!
	if smoke_manager != null:
		smoke_manager.apply_thruster_wind_gust(ground_pt, 5.2, gust_power * 2.8, delta)

	# Gentle aerodynamic wind-buffet on loose voxel debris & nearby player camera directly under rotor wash
	_debris_wind_accum += delta
	if _debris_wind_accum >= 0.22:
		_debris_wind_accum = 0.0
		var arena: Node = get_parent()
		if arena != null:
			var pm := arena.get("physics_manager") as VoxelPhysicsManager
			if pm != null:
				pm.reactivate_debris_in_radius(ground_pt, 2.8, Vector3(velocity.x * 0.35, 1.4 * gust_power, velocity.z * 0.35))
			for child in arena.get_children():
				if child is HybridPlayer:
					var hp := child as HybridPlayer
					if hp.is_local_player and hp.camera_rig != null:
						var d_p: float = Vector2(hp.global_position.x - ground_pt.x, hp.global_position.z - ground_pt.z).length()
						if d_p < 3.4:
							hp.camera_rig.add_camera_impulse(sin(_hover_phase * 5.0) * 0.0018 * gust_power, cos(_hover_phase * 4.0) * 0.0018 * gust_power)

func _bind_lens_and_shadow_settings(model_root: Node) -> void:
	for node in model_root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if "LensPupil" in mi.name or "LensGlass" in mi.name or "LensIris" in mi.name:
			var dup := StandardMaterial3D.new()
			var is_glass: bool = "Glass" in mi.name
			dup.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA if is_glass else BaseMaterial3D.TRANSPARENCY_DISABLED
			dup.albedo_color = Color(0.20, 0.85, 1.0, 0.34 if is_glass else 1.0)
			dup.emission_enabled = true
			dup.emission = Color(0.15, 0.82, 1.0)
			dup.emission_energy_multiplier = 1.6 if is_glass else 3.4
			mi.material_override = dup
			_lens_emissive_mats.append(dup)

func is_blinded_by_smoke() -> bool:
	if smoke_manager == null:
		return false
	return smoke_manager.is_position_in_smoke(global_position)

func receive_noise_stimulus(noise_origin: Vector3, noise_radius: float, tier: int, source_peer: int) -> void:
	if not vitals.is_alive() or alert_level == AlertLevel.LEVEL_4_SUMMONING or is_blinded_by_smoke():
		return
	var dist: float = global_position.distance_to(noise_origin)
	if dist > noise_radius:
		return

	investigate_target = Vector3(noise_origin.x, hover_height, noise_origin.z)
	_assign_target_by_peer(source_peer)
	# Any audible sound resets both the 10s per-level decay and the 30s silence-to-patrol timer
	_silent_elapsed = 0.0
	_alert_decay_timer = alert_decay_seconds_per_level

	if tier >= NoiseEventBus.TIER_COMBAT_LETHAL:
		_set_alert_level(AlertLevel.LEVEL_3_HOSTILE, alert_decay_seconds_per_level)
	elif tier == NoiseEventBus.TIER_MOVEMENT_LOUD:
		if alert_level < AlertLevel.LEVEL_2_ARMED_SEARCH:
			_set_alert_level(AlertLevel.LEVEL_2_ARMED_SEARCH, alert_decay_seconds_per_level)
	elif tier == NoiseEventBus.TIER_WALK:
		if alert_level < AlertLevel.LEVEL_1_INVESTIGATE:
			_set_alert_level(AlertLevel.LEVEL_1_INVESTIGATE, alert_decay_seconds_per_level)

func enter_level_4_summon(focal_world_pos: Vector3) -> void:
	if not vitals.is_alive():
		return
	summon_focal_point = focal_world_pos
	_hide_targeting_beams()
	_set_alert_level(AlertLevel.LEVEL_4_SUMMONING, alert_decay_seconds_per_level)

func exit_level_4_summon(post_level: int = AlertLevel.LEVEL_3_HOSTILE) -> void:
	if _summon_beam != null:
		_summon_beam.visible = false
	_set_alert_level(post_level, alert_decay_seconds_per_level)

func _set_alert_level(new_level: int, hold_sec: float) -> void:
	var changed: bool = (alert_level != new_level)
	alert_level = new_level
	if new_level <= AlertLevel.PATROL:
		_alert_decay_timer = 0.0
	elif changed:
		_alert_decay_timer = hold_sec
	else:
		_alert_decay_timer = maxf(_alert_decay_timer, hold_sec)
	if changed:
		_apply_alert_visuals()
		if new_level >= AlertLevel.LEVEL_1_INVESTIGATE:
			ImpactEffect.play_procedural_3d(self, &"hit_marker", -6.0)

func get_alert_decay_remaining() -> float:
	return _alert_decay_timer

func notify_global_sound_activity() -> void:
	_silent_elapsed = 0.0

func return_to_map_patrol() -> void:
	if alert_level == AlertLevel.LEVEL_4_SUMMONING or rally_for_summon:
		return
	target_player = null
	_los_confirm_timer = 0.0
	_close_provoke_timer = 0.0
	_hide_targeting_beams()
	# Advance to next sector waypoint so the drone actively patrols around the map
	if patrol_points.size() > 1:
		_patrol_idx = (_patrol_idx + 1) % patrol_points.size()
	_set_alert_level(AlertLevel.PATROL, 0.0)

func _tick_silence_to_patrol(delta: float) -> bool:
	if alert_level <= AlertLevel.PATROL or alert_level == AlertLevel.LEVEL_4_SUMMONING or rally_for_summon:
		_silent_elapsed = 0.0
		return false
	_silent_elapsed += delta
	if _silent_elapsed >= silence_to_patrol_seconds:
		_silent_elapsed = 0.0
		return_to_map_patrol()
		return true
	return false

func _tick_unseen_quiet_alert_decay(delta: float) -> void:
	if alert_level > AlertLevel.PATROL and alert_level < AlertLevel.LEVEL_4_SUMMONING and not rally_for_summon:
		_alert_decay_timer -= delta
		if _alert_decay_timer <= 0.0:
			var next_lvl: int = alert_level - 1
			if next_lvl <= AlertLevel.PATROL:
				return_to_map_patrol()
			else:
				_set_alert_level(next_lvl, alert_decay_seconds_per_level)

func _hide_targeting_beams() -> void:
	if _laser_beam != null:
		_laser_beam.visible = false
	if _laser_dot != null:
		_laser_dot.visible = false
	if _red_spotlight != null:
		_red_spotlight.visible = false
	if _red_light_shaft != null:
		_red_light_shaft.visible = false
	if _muzzle_ready_glow != null and (_blinded_in_smoke or alert_level < AlertLevel.LEVEL_2_ARMED_SEARCH):
		_muzzle_ready_glow.visible = false

func _physics_process(delta: float) -> void:
	if not vitals.is_alive():
		return

	_hover_phase += delta * 2.6
	var bob_y: float = sin(_hover_phase) * 0.10
	_shield_break_timer = maxf(0.0, _shield_break_timer - delta)
	_flinch_timer = maxf(0.0, _flinch_timer - delta)

	# Caught outside the perimeter in the Colossal UFO's low-gravity harvesting beam!
	if is_being_harvested_by_ufo:
		_hide_targeting_beams()
		if _summon_beam != null:
			_summon_beam.visible = false
		velocity = velocity.lerp(ufo_harvest_velocity, 1.0 - exp(-6.0 * delta))
		move_and_slide()
		if _visual_pivot != null:
			_visual_pivot.rotation.z += delta * 6.5
			_visual_pivot.rotation.x = sin(_hover_phase * 3.0) * 0.45
		_update_thruster_vfx(delta)
		return

	var now_blinded: bool = is_blinded_by_smoke()
	if now_blinded != _blinded_in_smoke:
		_blinded_in_smoke = now_blinded
		_apply_alert_visuals()

	if _blinded_in_smoke:
		_hide_targeting_beams()
		if _summon_beam != null and _summon_beam.visible:
			_summon_beam.visible = false
		_los_confirm_timer = 0.0
		if not _tick_silence_to_patrol(delta):
			_tick_unseen_quiet_alert_decay(delta)
		velocity = velocity.lerp(Vector3(sin(_hover_phase) * 0.6, 0.0, cos(_hover_phase * 0.8) * 0.6), 1.0 - exp(-5.0 * delta))
		move_and_slide()
		_update_thruster_vfx(delta)
		return

	if alert_level == AlertLevel.LEVEL_4_SUMMONING:
		_hide_targeting_beams()
		_process_summoning_state(delta, bob_y)
		_update_thruster_vfx(delta)
		return

	if _summon_beam != null and _summon_beam.visible:
		_summon_beam.visible = false

	# If sound has been completely silent for 30 seconds, disengage and patrol around the map again!
	if _tick_silence_to_patrol(delta):
		_drive_aerial_movement(delta, bob_y, false)
		_update_thruster_vfx(delta)
		return

	var spotted: HybridPlayer = _scan_for_visible_player()
	if spotted != null:
		target_player = spotted
		investigate_target = Vector3(spotted.global_position.x, hover_height, spotted.global_position.z)
		_alert_decay_timer = alert_decay_seconds_per_level
		var player_spd: float = Vector2(spotted.velocity.x, spotted.velocity.z).length()
		var flat_dist_to_p: float = Vector2(global_position.x - spotted.global_position.x, global_position.z - spotted.global_position.z).length()

		if alert_level == AlertLevel.PATROL:
			# L1 for normal walking/still sighting; L2 if sprinting right in front of drone
			_set_alert_level(
				AlertLevel.LEVEL_2_ARMED_SEARCH if player_spd > 5.4 else AlertLevel.LEVEL_1_INVESTIGATE,
				alert_decay_seconds_per_level
			)
		elif alert_level == AlertLevel.LEVEL_1_INVESTIGATE and player_spd > 5.4:
			# Sprinting while being scanned escalates L1 Passive Scan -> L2 Semi-Aggressive Mocking
			_set_alert_level(AlertLevel.LEVEL_2_ARMED_SEARCH, alert_decay_seconds_per_level)
		elif alert_level == AlertLevel.LEVEL_2_ARMED_SEARCH:
			# L2 stays in Semi-Aggressive Mocking / Ready-to-Fire unless player charges point-blank (<2.4m for 3.5s)
			if flat_dist_to_p < 2.4:
				_close_provoke_timer += delta
				if _close_provoke_timer >= 3.5:
					_close_provoke_timer = 0.0
					_set_alert_level(AlertLevel.LEVEL_3_HOSTILE, alert_decay_seconds_per_level)
			else:
				_close_provoke_timer = maxf(0.0, _close_provoke_timer - delta)
			# Periodic mocking warning chirp while holding player at red-light gunpoint
			_mock_chirp_timer -= delta
			if _mock_chirp_timer <= 0.0:
				_mock_chirp_timer = 2.4
				ImpactEffect.play_procedural_3d(self, &"reload", -8.0)
	else:
		_los_confirm_timer = 0.0
		_close_provoke_timer = 0.0
		_tick_unseen_quiet_alert_decay(delta)

	if _muzzle_ready_glow != null:
		var show_armed: bool = (alert_level == AlertLevel.LEVEL_2_ARMED_SEARCH or alert_level == AlertLevel.LEVEL_3_HOSTILE) and not _blinded_in_smoke
		_muzzle_ready_glow.visible = show_armed
		if show_armed:
			var pulse_s: float = 0.85 + 0.35 * sin(_hover_phase * 7.0)
			_muzzle_ready_glow.scale = Vector3.ONE * pulse_s

	_drive_aerial_movement(delta, bob_y, spotted != null)
	_update_realistic_alert_optics()
	_update_thruster_vfx(delta)

	# ONLY Level 3 (Shoot to Kill) fires lethal bursts! L1 scans passively; L2 mocks ready-to-fire.
	if alert_level == AlertLevel.LEVEL_3_HOSTILE and spotted != null and not rally_for_summon:
		_process_top_rifle_combat(delta, spotted)

func _update_realistic_alert_optics() -> void:
	if _lens_marker == null or alert_level == AlertLevel.PATROL:
		_hide_targeting_beams()
		return

	# Resolve target point toward character (or last heard position) clamped cleanly by raycast against walls!
	var lens_origin: Vector3 = _lens_marker.global_position
	var desired_aim: Vector3 = Vector3(investigate_target.x, 1.15, investigate_target.z)
	if target_player != null and is_instance_valid(target_player) and target_player.vitals.is_alive():
		desired_aim = target_player.global_position + Vector3(0.0, 1.22, 0.0)
	else:
		var nearest_p: HybridPlayer = _find_closest_player_any()
		if nearest_p != null:
			desired_aim = nearest_p.global_position + Vector3(0.0, 1.22, 0.0)

	# L1 Passive Scan: sweep laser beam gently side-to-side across the subject rather than hard combat lock
	if alert_level == AlertLevel.LEVEL_1_INVESTIGATE:
		var scan_right: Vector3 = global_basis.x
		desired_aim += scan_right * (sin(_hover_phase * 1.35) * 0.55)

	var dir_vec: Vector3 = desired_aim - lens_origin
	var max_len: float = clampf(dir_vec.length(), 0.25, sight_range + 4.0)
	var dir_norm: Vector3 = dir_vec / maxf(dir_vec.length(), 0.001)
	var ray_end: Vector3 = lens_origin + dir_norm * max_len
	var end_pt: Vector3 = ray_end

	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space != null:
		var rq := PhysicsRayQueryParameters3D.create(lens_origin, ray_end, 7, [get_rid()])
		var hit: Dictionary = space.intersect_ray(rq)
		if not hit.is_empty():
			end_pt = hit["position"] as Vector3

	var seg: Vector3 = end_pt - lens_origin
	var seg_len: float = seg.length()
	if seg_len < 0.12:
		_hide_targeting_beams()
		return

	var seg_dir: Vector3 = seg / seg_len
	var up_v: Vector3 = Vector3.FORWARD if absf(seg_dir.dot(Vector3.UP)) > 0.98 else Vector3.UP

	if alert_level == AlertLevel.LEVEL_1_INVESTIGATE:
		# Alert 1: ONLY a pinpoint laser beam + contact dot pointing toward the character!
		_red_spotlight.visible = false
		_red_light_shaft.visible = false

		_laser_beam.visible = true
		_laser_beam.global_position = lens_origin.lerp(end_pt, 0.5)
		_laser_beam.look_at(end_pt, up_v)
		_laser_beam.scale = Vector3(1.0, 1.0, seg_len)

		_laser_dot.visible = true
		_laser_dot.global_position = end_pt - seg_dir * 0.03
	else:
		# Alert 2 & Alert 3: Red spotlight + raycast-clamped red light beam pointing at the character!
		var is_l3: bool = (alert_level >= AlertLevel.LEVEL_3_HOSTILE)
		_red_spotlight.visible = true
		_red_spotlight.global_position = lens_origin
		_red_spotlight.look_at(end_pt, up_v)
		_red_spotlight.light_energy = 9.0 if is_l3 else 6.0
		_red_spotlight.spot_angle = 15.0 if is_l3 else 19.0
		_red_spotlight.spot_range = maxf(4.0, seg_len + 2.5)

		# CylinderMesh height is along local +Y; align +Y along seg_dir so top_radius sits at lens & bottom_radius at target
		_red_light_shaft.visible = true
		var x_axis: Vector3 = up_v.cross(seg_dir).normalized()
		var z_axis: Vector3 = seg_dir.cross(x_axis).normalized()
		var shaft_basis := Basis(x_axis, seg_dir * seg_len, z_axis)
		_red_light_shaft.global_transform = Transform3D(shaft_basis, lens_origin.lerp(end_pt, 0.5))
		_red_shaft_mat.albedo_color = Color(1.0, 0.08, 0.08, 0.13 if is_l3 else 0.09)

		# Keep crisp center targeting laser active during L3 hostile lock
		_laser_beam.visible = is_l3
		_laser_dot.visible = is_l3
		if is_l3:
			_laser_beam.global_position = lens_origin.lerp(end_pt, 0.5)
			_laser_beam.look_at(end_pt, up_v)
			_laser_beam.scale = Vector3(1.0, 1.0, seg_len)
			_laser_dot.global_position = end_pt - seg_dir * 0.03

func _find_closest_player_any() -> HybridPlayer:
	var arena: Node = get_parent()
	if arena == null:
		return null
	var best: HybridPlayer = null
	var best_d: float = 999.0
	for c in arena.get_children():
		if c is HybridPlayer and (c as HybridPlayer).vitals.is_alive():
			var d: float = global_position.distance_to((c as HybridPlayer).global_position)
			if d < best_d:
				best_d = d
				best = c as HybridPlayer
	return best

func _drive_aerial_movement(delta: float, bob_y: float, has_live_los: bool) -> void:
	var goal: Vector3 = global_position
	var spd: float = patrol_speed

	if rally_for_summon:
		spd = combat_speed * 1.25
		goal = rally_target
	else:
		match alert_level:
			AlertLevel.PATROL:
				if patrol_points.size() > 0:
					var wp: Vector3 = patrol_points[_patrol_idx % patrol_points.size()]
					goal = Vector3(wp.x, hover_height, wp.z)
					if Vector2(global_position.x - goal.x, global_position.z - goal.z).length() < 1.1:
						_patrol_idx = (_patrol_idx + 1) % patrol_points.size()
			AlertLevel.LEVEL_1_INVESTIGATE:
				# L1 Non-aggressive passive scan: keep calm 8.0m observation distance while scanning
				spd = patrol_speed * 0.72
				var rel_l1: Vector3 = global_position - investigate_target
				rel_l1.y = 0.0
				var standoff_dir: Vector3 = rel_l1.normalized() if rel_l1.length_squared() > 0.05 else Vector3.BACK
				var gentle_tangent := Vector3(-standoff_dir.z, 0.0, standoff_dir.x)
				goal = investigate_target + standoff_dir * 8.0 + gentle_tangent * sin(_hover_phase * 0.45) * 1.6
			AlertLevel.LEVEL_2_ARMED_SEARCH:
				# L2 Semi-aggressive Mocking / Ready-to-Fire: taut figure-8 taunting weave around target at ~5.2m
				spd = investigate_speed * 1.18
				var anchor_l2: Vector3 = target_player.global_position if (target_player != null and is_instance_valid(target_player)) else investigate_target
				var rel_l2: Vector3 = global_position - anchor_l2
				rel_l2.y = 0.0
				var dir_l2: Vector3 = rel_l2.normalized() if rel_l2.length_squared() > 0.05 else Vector3.BACK
				var tang_l2: Vector3 = Vector3(-dir_l2.z, 0.0, dir_l2.x) * _strafe_sign
				goal = anchor_l2 + dir_l2 * (5.2 + sin(_hover_phase * 2.2) * 0.85) + tang_l2 * sin(_hover_phase * 1.65) * 2.9
				goal.y = hover_height + sin(_hover_phase * 3.2) * 0.22
			AlertLevel.LEVEL_3_HOSTILE:
				# L3 Aggressive Shoot-to-Kill pursuit & strafe
				spd = combat_speed * 1.12
				if target_player != null and is_instance_valid(target_player) and has_live_los:
					var to_me: Vector3 = global_position - target_player.global_position
					to_me.y = 0.0
					var flat_dir: Vector3 = to_me.normalized() if to_me.length_squared() > 0.05 else Vector3.BACK
					var tangent: Vector3 = Vector3(-flat_dir.z, 0.0, flat_dir.x) * _strafe_sign
					goal = target_player.global_position + flat_dir * 5.6 + tangent * sin(_hover_phase * 0.95) * 2.4
					goal.y = hover_height
				else:
					goal = investigate_target

	goal.y = hover_height + bob_y
	var to_goal: Vector3 = goal - global_position
	var dist: float = to_goal.length()
	var desired_vel: Vector3 = (to_goal / maxf(dist, 0.001)) * minf(spd, dist * 3.0) if dist > 0.12 else Vector3.ZERO

	# Feed desired velocity through Godot's built-in Recast/RVO3D avoidance so drones never clump
	if nav_agent != null and nav_agent.avoidance_enabled:
		nav_agent.max_speed = spd
		nav_agent.set_velocity(desired_vel)
		if _has_rvo_velocity:
			desired_vel = desired_vel.lerp(_rvo_safe_velocity, 0.65)

	velocity = velocity.lerp(desired_vel, 1.0 - exp(-7.5 * delta))
	move_and_slide()

	var look_pt: Vector3 = global_position - global_basis.z
	if alert_level >= AlertLevel.LEVEL_1_INVESTIGATE and target_player != null and is_instance_valid(target_player):
		look_pt = target_player.global_position + Vector3(0.0, 1.25, 0.0)
	elif alert_level >= AlertLevel.LEVEL_1_INVESTIGATE:
		look_pt = Vector3(investigate_target.x, global_position.y - 0.35, investigate_target.z)
	elif Vector2(velocity.x, velocity.z).length_squared() > 0.15:
		look_pt = global_position + Vector3(velocity.x, 0.0, velocity.z)

	var flat_look: Vector3 = look_pt - global_position
	if Vector2(flat_look.x, flat_look.z).length_squared() > 0.01:
		var want_yaw: float = atan2(-flat_look.x, -flat_look.z)
		rotation.y = lerp_angle(rotation.y, want_yaw, 1.0 - exp(-9.0 * delta))

	if _visual_pivot != null:
		var local_v: Vector3 = global_basis.inverse() * velocity
		var mock_roll: float = sin(_hover_phase * 5.2) * 0.16 if alert_level == AlertLevel.LEVEL_2_ARMED_SEARCH else 0.0
		var mock_pitch: float = cos(_hover_phase * 3.8) * 0.08 if alert_level == AlertLevel.LEVEL_2_ARMED_SEARCH else 0.0
		var break_wobble: float = sin(_shield_break_timer * 34.0) * 0.68 * (_shield_break_timer / 0.48) if _shield_break_timer > 0.0 else 0.0
		var flinch_pitch: float = -0.32 * (_flinch_timer / 0.22) if _flinch_timer > 0.0 else 0.0
		var flinch_roll: float = _strafe_sign * 0.28 * (_flinch_timer / 0.22) if _flinch_timer > 0.0 else 0.0
		_visual_pivot.rotation.x = lerpf(_visual_pivot.rotation.x, clampf(local_v.z * 0.045 + mock_pitch + flinch_pitch, -0.55, 0.45), 1.0 - exp(-12.0 * delta))
		_visual_pivot.rotation.z = lerpf(_visual_pivot.rotation.z, clampf(-local_v.x * 0.05 + mock_roll + break_wobble + flinch_roll, -0.78, 0.78), 1.0 - exp(-12.0 * delta))

func _process_summoning_state(delta: float, bob_y: float) -> void:
	var rel: Vector3 = global_position - summon_focal_point
	rel.y = 0.0
	var radial: Vector3 = rel.normalized() if rel.length_squared() > 0.01 else Vector3.FORWARD
	var hold_pos: Vector3 = summon_focal_point + radial * 3.1 + Vector3(0.0, hover_height + 0.4 + bob_y, 0.0)
	velocity = (hold_pos - global_position) * 4.2
	move_and_slide()

	var flat_to_center: Vector3 = summon_focal_point - global_position
	if Vector2(flat_to_center.x, flat_to_center.z).length_squared() > 0.01:
		rotation.y = lerp_angle(rotation.y, atan2(-flat_to_center.x, -flat_to_center.z), 1.0 - exp(-10.0 * delta))

	if _summon_beam != null and _lens_marker != null:
		var beam_start: Vector3 = _lens_marker.global_position
		var beam_end: Vector3 = summon_focal_point + Vector3(0.0, 1.35, 0.0)
		var b_vec: Vector3 = beam_end - beam_start
		var b_len: float = b_vec.length()
		if b_len > 0.15:
			_summon_beam.visible = true
			_summon_beam.global_position = beam_start.lerp(beam_end, 0.5)
			var up_v: Vector3 = Vector3.FORWARD if absf((b_vec / b_len).dot(Vector3.UP)) > 0.98 else Vector3.UP
			_summon_beam.look_at(beam_end, up_v)
			_summon_beam.scale = Vector3(1.0, 1.0, b_len)

func _process_top_rifle_combat(delta: float, target: HybridPlayer) -> void:
	if _burst_pause > 0.0:
		_burst_pause -= delta
		return
	_fire_cooldown -= delta
	if _fire_cooldown > 0.0:
		return

	var authoritative: bool = (not multiplayer.has_multiplayer_peer()) or multiplayer.is_server()
	if not authoritative:
		return

	var muzzle_pos: Vector3 = _muzzle_marker.global_position if _muzzle_marker != null else global_position
	var lead_offset: Vector3 = Vector3(target.velocity.x, 0.0, target.velocity.z) * 0.08
	var aim_pt: Vector3 = target.global_position + lead_offset + Vector3(
		randf_range(-0.14, 0.14),
		1.25 + randf_range(-0.12, 0.12),
		randf_range(-0.14, 0.14)
	)
	var shot_dir: Vector3 = (aim_pt - muzzle_pos).normalized()
	var end_pt: Vector3 = muzzle_pos + shot_dir * (sight_range + 5.0)

	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space != null:
		var q := PhysicsRayQueryParameters3D.create(muzzle_pos, end_pt, 7, [get_rid()])
		var hit: Dictionary = space.intersect_ray(q)
		if not hit.is_empty():
			end_pt = hit["position"] as Vector3
			var col: Object = hit.get("collider", null)
			if col is HybridPlayer:
				(col as HybridPlayer).vitals.apply_damage(rifle_damage, 0)
				ImpactEffect.spawn_impact_fx(get_parent(), end_pt, hit["normal"] as Vector3, &"character")
			else:
				ImpactEffect.spawn_impact_fx(get_parent(), end_pt, hit["normal"] as Vector3, &"stone")

	BulletTracer.spawn_muzzle_puff(get_parent(), muzzle_pos, shot_dir)
	BulletTracer.spawn_tracer_in_scene(get_parent(), muzzle_pos, end_pt)
	ImpactEffect.play_procedural_3d(self, &"gunshot", -5.5)

	_burst_remaining -= 1
	if _burst_remaining <= 0:
		_burst_remaining = 5
		_burst_pause = 0.72
	else:
		_fire_cooldown = fire_interval

func _scan_for_visible_player() -> HybridPlayer:
	if _blinded_in_smoke:
		return null
	var arena: Node = get_parent()
	if arena == null:
		return null
	var lens_pos: Vector3 = _lens_marker.global_position if _lens_marker != null else global_position
	var fwd: Vector3 = -global_basis.z.normalized()
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	var best: HybridPlayer = null
	var best_d: float = sight_range

	for child in arena.get_children():
		if not (child is HybridPlayer):
			continue
		var hp := child as HybridPlayer
		if not hp.vitals.is_alive():
			continue
		# In calm Patrol (L0), drones search for noise and movements — motionless silent players blend in!
		if alert_level == AlertLevel.PATROL and Vector2(hp.velocity.x, hp.velocity.z).length() < 0.45:
			continue
		var p_eye: Vector3 = hp.global_position + Vector3(0.0, 1.25, 0.0)
		var to_p: Vector3 = p_eye - lens_pos
		var d: float = to_p.length()
		if d > best_d or d < 0.5:
			continue

		var half_cone: float = sight_half_angle_deg if alert_level <= AlertLevel.LEVEL_1_INVESTIGATE else 75.0
		var ang: float = rad_to_deg(acos(clampf(fwd.dot(to_p / d), -1.0, 1.0)))
		if ang > half_cone:
			continue

		if space != null:
			var q := PhysicsRayQueryParameters3D.create(lens_pos, p_eye, 7, [get_rid()])
			var hit: Dictionary = space.intersect_ray(q)
			if not hit.is_empty() and hit.get("collider", null) != hp:
				continue

		best = hp
		best_d = d

	return best

func _assign_target_by_peer(peer_id: int) -> void:
	var arena: Node = get_parent()
	if arena == null:
		return
	for child in arena.get_children():
		if child is HybridPlayer and (child as HybridPlayer).peer_id == peer_id:
			target_player = child as HybridPlayer
			return

func _apply_alert_visuals() -> void:
	if _blinded_in_smoke:
		_hide_targeting_beams()
		var dim := Color(0.58, 0.62, 0.66)
		for mat in _lens_emissive_mats:
			mat.emission = dim * 0.35
		if _badge_label != null:
			_badge_label.text = "DRONE [BLINDED BY SMOKE]\n[%d SHD / %d HP]" % [
				int(round(vitals.shield)),
				int(round(vitals.health))
			]
			_badge_label.modulate = Color(0.78, 0.82, 0.86)
		return

	var col := Color(0.15, 0.85, 1.0)
	var title: String = "DRONE [L0: PATROL]"
	match alert_level:
		AlertLevel.LEVEL_1_INVESTIGATE:
			col = Color(1.0, 0.72, 0.24)
			title = "DRONE [L1: SCANNING]"
		AlertLevel.LEVEL_2_ARMED_SEARCH:
			col = Color(1.0, 0.30, 0.14)
			title = "DRONE [L2: MOCKING — READY TO FIRE]"
		AlertLevel.LEVEL_3_HOSTILE:
			col = Color(1.0, 0.06, 0.08)
			title = "DRONE [L3: SHOOT TO KILL]"
		AlertLevel.LEVEL_4_SUMMONING:
			col = Color(0.84, 0.25, 1.0)
			title = "DRONE [L4: SUMMONING]"

	for mat in _lens_emissive_mats:
		var a: float = mat.albedo_color.a
		mat.albedo_color = Color(col.r, col.g, col.b, a)
		mat.emission = col
	if _badge_label != null:
		_badge_label.text = "%s\n[%d SHD / %d HP]" % [title, int(round(vitals.shield)), int(round(vitals.health))]
		_badge_label.modulate = col
	if alert_level == AlertLevel.PATROL:
		_hide_targeting_beams()

func _on_vitals_damaged(_amount: float, _kind: StringName, attacker_peer: int) -> void:
	_silent_elapsed = 0.0
	_assign_target_by_peer(attacker_peer)
	var atk_pos: Vector3 = target_player.global_position if target_player != null else global_position
	investigate_target = Vector3(atk_pos.x, hover_height, atk_pos.z)
	if alert_level != AlertLevel.LEVEL_4_SUMMONING:
		_set_alert_level(AlertLevel.LEVEL_3_HOSTILE, alert_decay_seconds_per_level)
	else:
		_apply_alert_visuals()
	drone_attacked.emit(self, attacker_peer, atk_pos)

func _on_shield_broken(_attacker_peer: int) -> void:
	_shield_break_timer = 0.48
	velocity += Vector3(0.0, 1.4, 0.0) + global_basis.z * 2.4
	if _badge_label != null:
		_badge_label.text = "DRONE [SHIELD BROKEN!]\n[0 SHD / %d HP]" % int(round(vitals.health))

func _on_unshielded_flinch(_amount: float, _attacker_peer: int) -> void:
	_flinch_timer = 0.22
	_fire_cooldown = maxf(_fire_cooldown, 0.16)
	velocity += global_basis.z * 1.45 + Vector3(randf_range(-0.6, 0.6), 0.35, randf_range(-0.6, 0.6))

func _on_vitals_depleted(attacker_peer: int) -> void:
	_hide_targeting_beams()
	if _summon_beam != null:
		_summon_beam.visible = false
	ImpactEffect.spawn_impact_fx(get_parent(), global_position, Vector3.UP, &"metal")
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", -2.0)
	drone_destroyed.emit(self, attacker_peer)
	call_deferred("queue_free")
