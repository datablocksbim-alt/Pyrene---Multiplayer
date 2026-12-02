class_name GlowingEasterEgg
extends Node3D

## Heavy Hyper-Realistic Glowing Easter Egg Objective.
## - Must be carried to the Extraction Zone.
## - Heavy encumbrance: carrier is restricted strictly to WALKING (no sprint, jump, mantle, or dodge).
## - Supports dropping ([X]) onto the ground/pad and re-carrying ([E]) at any time.

signal picked_up(carrier_peer: int)
signal dropped(world_pos: Vector3)
signal secured_at_extraction()

enum EggTier {
	WHITE = 0,
	BLUE = 1,
	GOLD = 2,
}

@export var pickup_radius: float = 2.45
@export var heavy_walk_speed: float = 3.10
@export var egg_id: int = 0
@export var hidden_mode: bool = true
@export var egg_tier: int = EggTier.WHITE
@export var tuning: GoalTuning = preload("res://data/goal_tuning.tres")

var carrier: HybridPlayer = null
var is_extracted: bool = false
var home_spawn_position: Vector3 = Vector3.ZERO
var current_heat_value: float = 100.0
var loose_timer: float = 0.0
var _is_loose_on_ground: bool = false
var _respawn_cooldown: float = 0.0

var _egg_pivot: Node3D
var _egg_mesh: MeshInstance3D
var _egg_light: OmniLight3D
var _mote_particles: CPUParticles3D
var _pedestal_ring: MeshInstance3D
var _label: Label3D
var _hover_time: float = 0.0

static var _egg_shader: Shader = null
static var _mote_mesh: QuadMesh = null

static func preload_resources() -> void:
	if _egg_shader == null:
		_egg_shader = Shader.new()
		_egg_shader.code = """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;
uniform vec4 shell_gold : source_color = vec4(1.0, 0.78, 0.28, 1.0);
uniform vec4 core_cyan : source_color = vec4(0.18, 0.95, 1.0, 1.0);
uniform vec4 pulse_violet : source_color = vec4(0.92, 0.32, 1.0, 1.0);
uniform float glow_power = 3.4;
varying vec3 v_local;
void vertex() {
	v_local = VERTEX;
}
void fragment() {
	float lat = abs(sin(v_local.y * 18.0 - TIME * 2.4));
	float lon = abs(sin(atan(v_local.x, v_local.z) * 6.0 + v_local.y * 8.0));
	float filigree = smoothstep(0.86, 0.99, lat) + smoothstep(0.88, 0.99, lon) * 0.75;
	float fresnel = pow(1.0 - clamp(abs(dot(NORMAL, VIEW)), 0.0, 1.0), 2.4);
	float heart = 0.65 + 0.35 * sin(TIME * 3.6 + v_local.y * 5.0);
	vec3 base_col = mix(vec3(0.12, 0.16, 0.22), shell_gold.rgb, clamp(filigree, 0.0, 1.0));
	vec3 irid = mix(core_cyan.rgb, pulse_violet.rgb, clamp(fresnel * 1.2, 0.0, 1.0));
	ALBEDO = base_col;
	METALLIC = 0.82;
	ROUGHNESS = mix(0.26, 0.08, clamp(filigree + fresnel, 0.0, 1.0));
	SPECULAR = 0.9;
	EMISSION = (irid * (0.45 + fresnel * 1.45) + shell_gold.rgb * filigree * 1.35) * glow_power * heart;
}
"""
	if _mote_mesh == null:
		_mote_mesh = QuadMesh.new()
		_mote_mesh.size = Vector2(0.038, 0.038)
		var mmat := StandardMaterial3D.new()
		mmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mmat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		mmat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		mmat.albedo_color = Color(1.0, 0.86, 0.38, 0.92)
		_mote_mesh.material = mmat

func _ready() -> void:
	preload_resources()
	add_to_group(&"easter_egg")
	if tuning == null:
		tuning = load("res://data/goal_tuning.tres") as GoalTuning
	if tuning != null:
		set_egg_tier(egg_tier)
	if home_spawn_position == Vector3.ZERO:
		home_spawn_position = position
	_build_visuals()
	_refresh_visual_state()

func set_egg_tier(new_tier: int) -> void:
	egg_tier = clampi(new_tier, EggTier.WHITE, EggTier.GOLD)
	if tuning != null:
		match egg_tier:
			EggTier.WHITE:
				current_heat_value = float(tuning.egg_value_white)
			EggTier.BLUE:
				current_heat_value = float(tuning.egg_value_blue)
			EggTier.GOLD:
				current_heat_value = float(tuning.egg_value_gold)
	_refresh_visual_state()

func _build_visuals() -> void:
	_pedestal_ring = MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 0.42
	torus.outer_radius = 0.56
	var rmat := StandardMaterial3D.new()
	rmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	rmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	rmat.albedo_color = Color(1.0, 0.82, 0.28, 0.85)
	rmat.emission_enabled = true
	rmat.emission = Color(1.0, 0.75, 0.22)
	rmat.emission_energy_multiplier = 3.2
	torus.material = rmat
	_pedestal_ring.mesh = torus
	_pedestal_ring.position = Vector3(0.0, 0.05, 0.0)
	_pedestal_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_pedestal_ring)

	_egg_pivot = Node3D.new()
	_egg_pivot.name = "EggPivot"
	_egg_pivot.position = Vector3(0.0, 0.52, 0.0)
	add_child(_egg_pivot)

	_egg_mesh = MeshInstance3D.new()
	var sphere := SphereMesh.new()
	sphere.radius = 0.24
	sphere.height = 0.64
	sphere.radial_segments = 32
	sphere.rings = 24
	var smat := ShaderMaterial.new()
	smat.shader = _egg_shader
	sphere.material = smat
	_egg_mesh.mesh = sphere
	_egg_mesh.scale = Vector3(1.0, 1.08, 1.0)
	_egg_pivot.add_child(_egg_mesh)

	_egg_light = OmniLight3D.new()
	_egg_light.light_color = Color(0.45, 0.92, 1.0)
	_egg_light.light_energy = 2.6
	_egg_light.omni_range = 6.5
	_egg_light.shadow_enabled = false
	_egg_pivot.add_child(_egg_light)

	_mote_particles = CPUParticles3D.new()
	_mote_particles.amount = 24
	_mote_particles.lifetime = 1.35
	_mote_particles.mesh = _mote_mesh
	_mote_particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	_mote_particles.emission_sphere_radius = 0.34
	_mote_particles.direction = Vector3.UP
	_mote_particles.spread = 45.0
	_mote_particles.gravity = Vector3(0.0, 0.65, 0.0)
	_mote_particles.initial_velocity_min = 0.12
	_mote_particles.initial_velocity_max = 0.38
	_mote_particles.emitting = true
	_egg_pivot.add_child(_mote_particles)

	_label = Label3D.new()
	_label.font_size = 24
	_label.pixel_size = 0.0042
	_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_label.modulate = Color(1.0, 0.88, 0.36, 0.98)
	_label.position = Vector3(0.0, 1.18, 0.0)
	add_child(_label)

func can_be_picked_up_by(player: HybridPlayer) -> bool:
	if is_extracted or carrier != null or player == null or not is_instance_valid(player):
		return false
	if not player.vitals.is_alive() or player.is_carrying_heavy_item():
		return false
	return global_position.distance_to(player.global_position) <= pickup_radius

func attach_to_carrier(player: HybridPlayer) -> bool:
	if player == null or not is_instance_valid(player) or is_extracted:
		return false
	carrier = player
	_is_loose_on_ground = false
	loose_timer = 0.0
	_refresh_visual_state()
	ImpactEffect.play_procedural_3d(self, &"pickup", -3.0)
	picked_up.emit(player.peer_id)
	return true

func drop_to_ground(drop_world_pos: Vector3) -> void:
	carrier = null
	_is_loose_on_ground = true
	loose_timer = 0.0
	var resolved_pos: Vector3 = drop_world_pos
	if is_inside_tree() and get_world_3d() != null:
		var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
		if space != null:
			var rq := PhysicsRayQueryParameters3D.create(
				drop_world_pos + Vector3(0.0, 1.6, 0.0),
				drop_world_pos - Vector3(0.0, 4.0, 0.0),
				2
			)
			var hit: Dictionary = space.intersect_ray(rq)
			if not hit.is_empty():
				resolved_pos = (hit["position"] as Vector3) + Vector3(0.0, 0.02, 0.0)
	global_position = resolved_pos
	rotation = Vector3.ZERO
	_refresh_visual_state()
	ImpactEffect.play_procedural_3d(self, &"stone", -4.0)
	dropped.emit(resolved_pos)

func mark_placed() -> void:
	if carrier != null and is_instance_valid(carrier):
		carrier.clear_carried_egg_reference()
	carrier = null
	_is_loose_on_ground = false
	loose_timer = 0.0
	is_extracted = true
	visible = false
	_respawn_cooldown = 0.0

func mark_extracted(respawn_delay_sec: float = -1.0) -> void:
	if carrier != null and is_instance_valid(carrier):
		carrier.clear_carried_egg_reference()
	carrier = null
	_is_loose_on_ground = false
	loose_timer = 0.0
	is_extracted = true
	visible = false
	if respawn_delay_sec >= 0.0:
		_respawn_cooldown = respawn_delay_sec
	elif tuning != null:
		_respawn_cooldown = tuning.egg_respawn_delay_sec
	secured_at_extraction.emit()

func reset_to_shrine() -> void:
	if carrier != null and is_instance_valid(carrier):
		carrier.clear_carried_egg_reference()
	carrier = null
	_is_loose_on_ground = false
	loose_timer = 0.0
	_respawn_cooldown = 0.0
	is_extracted = false
	set_egg_tier(egg_tier)
	visible = true
	position = home_spawn_position
	rotation = Vector3.ZERO
	_refresh_visual_state()

func _process(delta: float) -> void:
	var is_auth: bool = (not multiplayer.has_multiplayer_peer() or multiplayer.is_server())
	if is_extracted:
		if is_auth and _respawn_cooldown > 0.0:
			_respawn_cooldown -= delta
			if _respawn_cooldown <= 0.0:
				reset_to_shrine()
		return
	var pulse_spd: float = 2.6
	if tuning != null:
		match egg_tier:
			EggTier.WHITE:
				pulse_spd = tuning.egg_pulse_speed_white
			EggTier.BLUE:
				pulse_spd = tuning.egg_pulse_speed_blue
			EggTier.GOLD:
				pulse_spd = tuning.egg_pulse_speed_gold
	_hover_time += delta * pulse_spd
	if carrier != null and is_instance_valid(carrier):
		if is_auth and tuning != null and tuning.egg_heat_growth_sec > 0.0:
			var rate: float = (tuning.egg_heat_cap - tuning.egg_heat_start) / tuning.egg_heat_growth_sec
			current_heat_value = minf(tuning.egg_heat_cap, current_heat_value + rate * delta)
		# Hold heavy glowing egg directly inside the Raider's two-handed Walk_Carry cradle
		global_position = carrier.get_carry_cradle_global_position()
		rotation.y = carrier.rotation.y
		if _egg_pivot != null:
			_egg_pivot.position = Vector3.ZERO
			_egg_pivot.rotation = Vector3(0.12, _hover_time * 0.45, 0.0)
	else:
		if is_auth and _is_loose_on_ground and tuning != null:
			loose_timer += delta
			if loose_timer >= tuning.loose_egg_lifetime_sec:
				reset_to_shrine()
				return
		if _egg_pivot != null:
			_egg_pivot.position = Vector3(0.0, 0.50 + 0.07 * sin(_hover_time), 0.0)
			_egg_pivot.rotation = Vector3(0.0, _hover_time * 0.85, 0.08 * sin(_hover_time * 0.7))
		if _label != null and hidden_mode and is_inside_tree():
			# Keep hidden Easter Eggs concealed from across the map — reveal floating label only when an explorer gets close!
			var near_explorer: bool = false
			var parent_n: Node = get_parent()
			if parent_n != null:
				for ch in parent_n.get_children():
					if ch is HybridPlayer and (ch as HybridPlayer).global_position.distance_to(global_position) <= 4.5:
						near_explorer = true
						break
			_label.visible = near_explorer

func _refresh_visual_state() -> void:
	var on_ground: bool = (carrier == null)
	if _pedestal_ring != null:
		_pedestal_ring.visible = on_ground
	if _label != null:
		_label.visible = on_ground and (not hidden_mode)
		var tier_name: String = "GOLD" if egg_tier == EggTier.GOLD else ("BLUE" if egg_tier == EggTier.BLUE else "WHITE")
		_label.text = "%s EGG (%d PTS) [HEAVY]\n[E] CARRY TO TERMINAL" % [tier_name, int(round(current_heat_value))]
	if _egg_light != null:
		match egg_tier:
			EggTier.GOLD:
				_egg_light.light_color = Color(1.0, 0.82, 0.22)
			EggTier.BLUE:
				_egg_light.light_color = Color(0.24, 0.72, 1.0)
			_:
				_egg_light.light_color = Color(0.92, 0.96, 1.0)
		_egg_light.light_energy = 2.2 if on_ground else 1.45
		_egg_light.omni_range = 4.6 if on_ground else 3.6
