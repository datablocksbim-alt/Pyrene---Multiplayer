class_name ShrinkingZoneController
extends Node3D

## Colossal Map-Wide Mothership UFO & Low-Gravity Harvesting Perimeter:
## - Total Match Limit: 30 minutes (1800.0s).
## - At 20 minutes in-game (1200.0s elapsed), a Colossal UFO as wide as the map (~57m diameter)
##   descends from high orbit and begins shrinking the safe inner perimeter (28.5m -> 3.5m).
## - Outside the safe perimeter:
##   1. Gravity drops to low anti-gravity (0.22x normal gravity) with upward tractor pull.
##   2. Static destructible voxels (STRUCTURE_STATIC) & dynamic rubble get peeled loose and sucked skyward into the UFO!
##   3. Enemy CombatDrones & VirtualMonster caught outside get sucked up into the UFO harvester!
##   4. Players outside take periodic harvesting beam damage while floating in low gravity.

signal ufo_arrived_overhead()
signal zone_shrink_started()
signal player_damaged_outside_zone(peer_id: int, damage_applied: float)

@export var match_duration_sec: float = 1200.0 # 20 minutes total match limit
@export var ufo_arrival_elapsed_sec: float = 1020.0 # Colossal UFO shrink starts at 17:00 in-game
@export var shrink_start_elapsed_sec: float = 1020.0 # UFO shrink at 17:00 initiates perimeter harvest shrink
@export var initial_radius: float = 60.0 # Map-wide diameter (~120m covering both Zone 1 & Zone 2!)
@export var final_radius: float = 4.5
@export var ufo_hover_height: float = 32.0
@export var outside_gravity_multiplier: float = 0.22 # Low gravity outside safe perimeter!
@export var base_damage_per_sec: float = 7.5
@export var max_damage_per_sec: float = 16.0
@export var damage_tick_interval: float = 0.50

var arena_root: Node3D = null
var chunk_store: VoxelChunkStore = null
var physics_manager: VoxelPhysicsManager = null

var current_radius: float = 60.0
var elapsed_match_sec: float = 0.0
var ufo_active: bool = false
var is_shrinking: bool = false
var harvested_voxel_count: int = 0
var harvested_enemy_count: int = 0

var _ufo_root: Node3D
var _ufo_ring_outer: MeshInstance3D
var _ufo_ring_inner: MeshInstance3D
var _wall_mesh: MeshInstance3D
var _wall_mat: ShaderMaterial
var _ground_ring: MeshInstance3D
var _upward_particles: CPUParticles3D
var _damage_tick_accum: float = 0.0
var _voxel_peel_accum: float = 0.0
var _scan_angle: float = 0.0

static var _zone_wall_shader: Shader = null
static var _ufo_core_shader: Shader = null
static var _harvest_mote_mesh: BoxMesh = null

static func preload_resources() -> void:
	if _zone_wall_shader == null:
		_zone_wall_shader = Shader.new()
		_zone_wall_shader.code = """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never;
uniform vec4 zone_color : source_color = vec4(0.16, 0.86, 1.0, 0.42);
uniform float active_boost = 1.0;
varying vec3 v_world;
void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}
void fragment() {
	// Upward-streaming tractor-beam plasma curtain from ground into the Mothership UFO!
	float grid_x = step(0.86, fract(UV.x * 76.0 + sin(TIME * 2.0 + v_world.y * 0.4) * 0.2));
	float upward_stream = step(0.76, fract(v_world.y * 1.4 - TIME * 4.8));
	float wave = 0.72 + 0.28 * sin(TIME * 5.2 + UV.x * 20.0);
	float alpha = clamp((0.14 + (grid_x * 0.22 + upward_stream * 0.34)) * wave * active_boost, 0.0, 0.72);
	ALBEDO = mix(zone_color.rgb, vec3(0.55, 1.0, 0.85), upward_stream) * (1.35 * active_boost);
	ALPHA = alpha;
}
"""
	if _ufo_core_shader == null:
		_ufo_core_shader = Shader.new()
		_ufo_core_shader.code = """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled;
void fragment() {
	vec2 uv = UV * 2.0 - 1.0;
	float r = length(uv);
	float swirl = sin(r * 14.0 - TIME * 6.5 + atan(uv.y, uv.x) * 4.0) * 0.5 + 0.5;
	float mask = (1.0 - smoothstep(0.15, 1.0, r)) * (0.55 + 0.45 * swirl);
	ALBEDO = mix(vec3(0.18, 0.95, 1.0), vec3(0.68, 0.32, 1.0), r) * 2.8;
	ALPHA = clamp(mask, 0.0, 0.95);
}
"""
	if _harvest_mote_mesh == null:
		_harvest_mote_mesh = BoxMesh.new()
		_harvest_mote_mesh.size = Vector3(0.16, 0.16, 0.16)
		var mmat := StandardMaterial3D.new()
		mmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mmat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		mmat.albedo_color = Color(0.32, 0.96, 1.0, 0.82)
		_harvest_mote_mesh.material = mmat

func _ready() -> void:
	preload_resources()
	current_radius = initial_radius
	_build_colossal_ufo()
	_build_visual_perimeter()
	_update_visual_scale()

func _build_colossal_ufo() -> void:
	_ufo_root = Node3D.new()
	_ufo_root.name = "ColossalMothershipUFO"
	_ufo_root.position = Vector3(0.0, 92.0, 0.0)
	_ufo_root.visible = true
	add_child(_ufo_root)

	var hull_mat := StandardMaterial3D.new()
	hull_mat.albedo_color = Color(0.10, 0.13, 0.17)
	hull_mat.metallic = 0.88
	hull_mat.roughness = 0.24
	hull_mat.emission_enabled = true
	hull_mat.emission = Color(0.05, 0.16, 0.24)
	hull_mat.emission_energy_multiplier = 0.65

	# 1. Map-wide 120m Saucer Lower Disc (radius = initial_radius)
	var lower_disc := MeshInstance3D.new()
	var l_cyl := CylinderMesh.new()
	l_cyl.top_radius = initial_radius
	l_cyl.bottom_radius = initial_radius * 0.42
	l_cyl.height = 4.6
	l_cyl.radial_segments = 64
	l_cyl.material = hull_mat
	lower_disc.mesh = l_cyl
	lower_disc.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ufo_root.add_child(lower_disc)

	# 2. Upper Armored Saucer Crown
	var upper_disc := MeshInstance3D.new()
	var u_cyl := CylinderMesh.new()
	u_cyl.top_radius = 11.5
	u_cyl.bottom_radius = 28.5
	u_cyl.height = 4.2
	u_cyl.radial_segments = 48
	u_cyl.material = hull_mat
	upper_disc.mesh = u_cyl
	upper_disc.position = Vector3(0.0, 3.9, 0.0)
	upper_disc.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ufo_root.add_child(upper_disc)

	# 3. Command Bridge Dome
	var dome := MeshInstance3D.new()
	var d_sph := SphereMesh.new()
	d_sph.radius = 9.5
	d_sph.height = 7.5
	d_sph.radial_segments = 32
	d_sph.material = hull_mat
	dome.mesh = d_sph
	dome.position = Vector3(0.0, 6.2, 0.0)
	dome.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ufo_root.add_child(dome)

	# 4. Counter-Rotating Glowing Alien Reactor Rings on Underbelly
	var ring_mat_cyan := StandardMaterial3D.new()
	ring_mat_cyan.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ring_mat_cyan.albedo_color = Color(0.22, 0.94, 1.0)
	_ufo_ring_outer = MeshInstance3D.new()
	var r_out := TorusMesh.new()
	r_out.inner_radius = 23.8
	r_out.outer_radius = 25.0
	r_out.rings = 48
	r_out.material = ring_mat_cyan
	_ufo_ring_outer.mesh = r_out
	_ufo_ring_outer.position = Vector3(0.0, -0.6, 0.0)
	_ufo_ring_outer.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ufo_root.add_child(_ufo_ring_outer)

	var ring_mat_violet := StandardMaterial3D.new()
	ring_mat_violet.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ring_mat_violet.albedo_color = Color(0.78, 0.32, 1.0)
	_ufo_ring_inner = MeshInstance3D.new()
	var r_in := TorusMesh.new()
	r_in.inner_radius = 14.2
	r_in.outer_radius = 15.1
	r_in.rings = 40
	r_in.material = ring_mat_violet
	_ufo_ring_inner.mesh = r_in
	_ufo_ring_inner.position = Vector3(0.0, -1.3, 0.0)
	_ufo_ring_inner.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ufo_root.add_child(_ufo_ring_inner)

	# 5. Central Abduction Harvester Vortex Maw
	var maw := MeshInstance3D.new()
	var maw_quad := QuadMesh.new()
	maw_quad.size = Vector2(13.5, 13.5)
	maw_quad.orientation = PlaneMesh.FACE_Y
	var maw_mat := ShaderMaterial.new()
	maw_mat.shader = _ufo_core_shader
	maw_quad.material = maw_mat
	maw.mesh = maw_quad
	maw.rotation_degrees.x = 180.0
	maw.position = Vector3(0.0, -1.85, 0.0)
	maw.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ufo_root.add_child(maw)

	# 6. Rising Anti-Gravity Harvester Particles across the arena perimeter
	_upward_particles = CPUParticles3D.new()
	_upward_particles.name = "UFOHarvestStreamParticles"
	_upward_particles.amount = 64
	_upward_particles.lifetime = 2.4
	_upward_particles.mesh = _harvest_mote_mesh
	_upward_particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_RING
	_upward_particles.emission_ring_axis = Vector3.UP
	_upward_particles.emission_ring_height = 1.0
	_upward_particles.emission_ring_radius = 26.0
	_upward_particles.emission_ring_inner_radius = 18.0
	_upward_particles.direction = Vector3.UP
	_upward_particles.spread = 8.0
	_upward_particles.gravity = Vector3(0.0, 5.5, 0.0)
	_upward_particles.initial_velocity_min = 4.0
	_upward_particles.initial_velocity_max = 8.5
	_upward_particles.emitting = false
	add_child(_upward_particles)

func _build_visual_perimeter() -> void:
	_wall_mat = ShaderMaterial.new()
	_wall_mat.shader = _zone_wall_shader
	_wall_mat.set_shader_parameter("active_boost", 0.35)

	_wall_mesh = MeshInstance3D.new()
	_wall_mesh.name = "BlueZoneWall"
	var cyl := CylinderMesh.new()
	cyl.top_radius = 1.0
	cyl.bottom_radius = 1.0
	cyl.height = ufo_hover_height
	cyl.radial_segments = 48
	cyl.rings = 2
	cyl.cap_top = false
	cyl.cap_bottom = false
	_wall_mesh.mesh = cyl
	_wall_mesh.material_override = _wall_mat
	_wall_mesh.position = Vector3(0.0, ufo_hover_height * 0.5, 0.0)
	_wall_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_wall_mesh)

	_ground_ring = MeshInstance3D.new()
	_ground_ring.name = "BlueZoneGroundRing"
	var torus := TorusMesh.new()
	torus.inner_radius = 0.985
	torus.outer_radius = 1.005
	torus.rings = 48
	torus.ring_segments = 8
	var rmat := StandardMaterial3D.new()
	rmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	rmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	rmat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	rmat.albedo_color = Color(0.20, 0.88, 1.0, 0.85)
	torus.material = rmat
	_ground_ring.mesh = torus
	_ground_ring.position = Vector3(0.0, 0.08, 0.0)
	_ground_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_ground_ring)

func set_match_elapsed_seconds(elapsed_sec: float) -> void:
	elapsed_match_sec = clampf(elapsed_sec, 0.0, match_duration_sec)
	var was_ufo: bool = ufo_active
	ufo_active = elapsed_match_sec >= ufo_arrival_elapsed_sec
	if ufo_active and not was_ufo:
		_trigger_ufo_arrival_shake()
		ufo_arrived_overhead.emit()

	var shrink_window: float = maxf(1.0, match_duration_sec - shrink_start_elapsed_sec)
	if elapsed_match_sec < shrink_start_elapsed_sec:
		is_shrinking = false
		current_radius = initial_radius
	else:
		if not is_shrinking:
			is_shrinking = true
			zone_shrink_started.emit()
		var t: float = clampf((elapsed_match_sec - shrink_start_elapsed_sec) / shrink_window, 0.0, 1.0)
		current_radius = lerpf(initial_radius, final_radius, t)
	_update_visual_scale()

func _trigger_ufo_arrival_shake() -> void:
	var host_node: Node = arena_root if arena_root != null else get_parent()
	if host_node == null:
		return
	for child in host_node.get_children():
		if child is HybridPlayer:
			var hp := child as HybridPlayer
			if hp.camera_rig != null:
				hp.camera_rig.add_ground_tremor(0.042, 0.85)
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", 2.0)

func get_seconds_until_shrink() -> float:
	return maxf(0.0, ufo_arrival_elapsed_sec - elapsed_match_sec)

func get_shrink_progress() -> float:
	if elapsed_match_sec <= shrink_start_elapsed_sec:
		return 0.0
	var shrink_window: float = maxf(1.0, match_duration_sec - shrink_start_elapsed_sec)
	return clampf((elapsed_match_sec - shrink_start_elapsed_sec) / shrink_window, 0.0, 1.0)

func is_outside_safe_zone(world_pos: Vector3) -> bool:
	var flat_d: float = Vector2(world_pos.x - global_position.x, world_pos.z - global_position.z).length()
	return flat_d > current_radius

func get_gravity_multiplier_at(world_pos: Vector3) -> float:
	if ufo_active and is_outside_safe_zone(world_pos):
		return outside_gravity_multiplier
	return 1.0

func get_ufo_maw_global_position() -> Vector3:
	return global_position + Vector3(0.0, ufo_hover_height - 1.5, 0.0)

func _process(delta: float) -> void:
	if _ufo_root != null and ufo_active:
		var descent_t: float = clampf((elapsed_match_sec - ufo_arrival_elapsed_sec) / 6.0, 0.0, 1.0)
		_ufo_root.position.y = lerpf(88.0, ufo_hover_height, smoothstep(0.0, 1.0, descent_t))
		_ufo_root.rotation.y += delta * 0.14
		if _ufo_ring_outer != null:
			_ufo_ring_outer.rotation.y -= delta * 0.45
		if _ufo_ring_inner != null:
			_ufo_ring_inner.rotation.y += delta * 0.75

func _physics_process(delta: float) -> void:
	var host_node: Node = arena_root if arena_root != null else get_parent()
	if host_node == null:
		return

	if ufo_active:
		_harvest_voxels_outside_perimeter(delta)
		_harvest_enemies_outside_perimeter(host_node, delta)

	_damage_tick_accum += delta
	if _damage_tick_accum < damage_tick_interval:
		return
	var step_dt: float = _damage_tick_accum
	_damage_tick_accum = 0.0

	if not _is_authoritative():
		return

	var dps: float = lerpf(base_damage_per_sec, max_damage_per_sec, get_shrink_progress())
	var dmg_amount: float = dps * step_dt

	for child in host_node.get_children():
		if child is HybridPlayer:
			var hp := child as HybridPlayer
			if hp.vitals.is_alive() and is_outside_safe_zone(hp.global_position):
				hp.vitals.apply_damage(dmg_amount, 0)
				player_damaged_outside_zone.emit(hp.peer_id, dmg_amount)

func _harvest_voxels_outside_perimeter(delta: float) -> void:
	if physics_manager == null:
		return

	var maw_pos: Vector3 = get_ufo_maw_global_position()

	# 1. Peel static destructible STRUCTURE_STATIC voxels outside the shrinking circle into floating debris!
	if _is_authoritative() and chunk_store != null:
		_voxel_peel_accum += delta
		if _voxel_peel_accum >= 0.16:
			_voxel_peel_accum = 0.0
			var peeled_this_step: int = 0
			for _probe in range(10):
				if peeled_this_step >= 3:
					break
				_scan_angle = fmod(_scan_angle + 0.83, TAU)
				for dist_offset in [0.8, 2.2, 4.5]:
					var sample_r: float = current_radius + float(dist_offset)
					var wx: float = global_position.x + cos(_scan_angle) * sample_r
					var wz: float = global_position.z + sin(_scan_angle) * sample_r
					for h_cell in range(12, 0, -2):
						var cell: Vector3i = VoxelChunkStore.world_to_grid(Vector3(wx, float(h_cell) * 0.25, wz))
						if chunk_store.has_block(cell) and physics_manager.get_cell_physics_state(cell) == VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC:
							var lift_impulse := Vector3(
								(maw_pos.x - wx) * 0.18,
								6.8,
								(maw_pos.z - wz) * 0.18
							)
							if physics_manager.activate_voxel(cell, lift_impulse):
								peeled_this_step += 1
								harvested_voxel_count += 1
							break
					if peeled_this_step >= 3:
						break

	# 2. Wake settled rubble outside the perimeter so it floats up too!
	for sb: VoxelDebrisBody in physics_manager.settled_debris.keys():
		if sb != null and is_instance_valid(sb) and is_outside_safe_zone(sb.global_position):
			physics_manager.settled_debris.erase(sb)
			physics_manager.active_debris[sb] = true
			sb.gravity_scale = 0.08
			sb.reactivate(Vector3(0.0, 4.2, 0.0))

	# 3. Pull active dynamic voxel debris outside the perimeter (or already lifted > 3.2m) skyward into the UFO maw!
	for ab: VoxelDebrisBody in physics_manager.active_debris.keys():
		if ab == null or not is_instance_valid(ab):
			physics_manager.active_debris.erase(ab)
			continue
		var in_beam: bool = is_outside_safe_zone(ab.global_position) or ab.global_position.y > 3.4
		if in_beam:
			ab.gravity_scale = 0.05
			ab.settled_time = 0.0
			var to_maw: Vector3 = maw_pos - ab.global_position
			var horiz_in: Vector3 = Vector3(to_maw.x, 0.0, to_maw.z)
			var swirl_tan := Vector3(-horiz_in.z, 0.0, horiz_in.x).normalized() * 3.2
			var pull_vel := horiz_in * 0.45 + swirl_tan + Vector3(0.0, 8.6, 0.0)
			ab.linear_velocity = ab.linear_velocity.lerp(pull_vel, 1.0 - exp(-5.0 * delta))
			ab.angular_velocity = Vector3(2.4, 4.2, 1.8)
			if ab.global_position.y >= ufo_hover_height - 2.5:
				ab.gravity_scale = 1.0
				physics_manager.active_debris.erase(ab)
				physics_manager._recycle_debris_body(ab)
				harvested_voxel_count += 1
		else:
			ab.gravity_scale = 1.0

func _harvest_enemies_outside_perimeter(host_node: Node, delta: float) -> void:
	var maw_pos: Vector3 = get_ufo_maw_global_position()
	for child in host_node.get_children():
		if child is CombatDrone:
			var d := child as CombatDrone
			if not d.vitals.is_alive():
				continue
			if is_outside_safe_zone(d.global_position) or d.is_being_harvested_by_ufo:
				d.is_being_harvested_by_ufo = true
				var to_maw: Vector3 = maw_pos - d.global_position
				var swirl := Vector3(-to_maw.z, 0.0, to_maw.x).normalized() * 4.0
				d.ufo_harvest_velocity = Vector3(to_maw.x * 0.42, 7.8, to_maw.z * 0.42) + swirl
				if d.global_position.y >= ufo_hover_height - 2.8 and _is_authoritative():
					harvested_enemy_count += 1
					d.vitals.apply_damage(9999.0, 0)
		elif child is VirtualMonster:
			var m := child as VirtualMonster
			if not m.vitals.is_alive():
				continue
			if is_outside_safe_zone(m.global_position) or m.is_being_harvested_by_ufo:
				m.is_being_harvested_by_ufo = is_outside_safe_zone(m.global_position) or m.global_position.y > 4.5
				if m.is_being_harvested_by_ufo:
					var to_maw_m: Vector3 = maw_pos - m.global_position
					m.ufo_harvest_velocity = Vector3(to_maw_m.x * 0.35, 6.4, to_maw_m.z * 0.35)
					if m.global_position.y >= ufo_hover_height - 3.2 and _is_authoritative():
						harvested_enemy_count += 1
						m.vitals.apply_damage(9999.0, 0)
		elif child is SentryTurret and _is_authoritative():
			var st := child as SentryTurret
			if st.state != SentryTurret.State.DESTROYED and is_outside_safe_zone(st.global_position):
				st.vitals.apply_damage(12.0 * delta, 0)

func _update_visual_scale() -> void:
	var r: float = maxf(0.5, current_radius)
	if _wall_mesh != null:
		_wall_mesh.visible = ufo_active
		_wall_mesh.scale = Vector3(r, 1.0, r)
	if _ground_ring != null:
		_ground_ring.visible = ufo_active
		_ground_ring.scale = Vector3(r, 1.0, r)
	if _wall_mat != null:
		_wall_mat.set_shader_parameter("active_boost", 1.35 if ufo_active else 0.32)
	if _ufo_root != null:
		_ufo_root.visible = ufo_active
		if ufo_active and _ufo_root.position.y > ufo_hover_height + 50.0:
			_ufo_root.position.y = ufo_hover_height
	if _upward_particles != null:
		_upward_particles.emitting = ufo_active
		if ufo_active:
			_upward_particles.emission_ring_inner_radius = maxf(1.0, r)
			_upward_particles.emission_ring_radius = maxf(r + 3.5, initial_radius)

func _is_authoritative() -> bool:
	return (not multiplayer.has_multiplayer_peer()) or multiplayer.is_server()
