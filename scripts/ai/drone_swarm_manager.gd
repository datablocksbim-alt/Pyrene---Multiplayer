class_name DroneSwarmManager
extends Node3D

## Coordinates patrolling CombatDrones, routes NoiseEventBus acoustic triggers,
## monitors 4-drone spatial clustering (within 5m-10m), and drives the Level-4
## Hologram Summon sequence to spawn the building-destroying VirtualMonster.

signal swarm_state_changed(highest_alert: int, summoning: bool, summon_pct: float, monster_active: bool)

@export var required_cluster_drones: int = 4
@export var cluster_radius_m: float = 9.0 # Within the owner-requested 5m-10m convergence band
@export var summon_channel_seconds: float = 3.2
@export var summon_interval_seconds: float = 60.0 # 1-minute summon cycle
@export var drone_respawn_seconds: float = 14.0

var arena_root: Node3D
var noise_bus: NoiseEventBus
var smoke_manager: SmokeManager
var voxel_adapter: VoxelImpactAdapter

var active_drones: Array[CombatDrone] = []
var active_monster: VirtualMonster = null
## Boss data sheet used for the next summon. Null = res://data/bosses/virtual_guardian.tres
var boss_profile: BossProfile = null
var summon_countdown: float = 60.0

var _summoning_group: Array[CombatDrone] = []
var _saved_summon_vitals: Dictionary = {} # CombatDrone -> Dictionary
var _summon_focal: Vector3 = Vector3.ZERO
var _summon_elapsed: float = 0.0
var _is_summoning: bool = false
var _summon_cooldown: float = 0.0
var _rally_active: bool = false
var _rally_elapsed: float = 0.0
var _rally_focal: Vector3 = Vector3.ZERO
var _vortex_ring: MeshInstance3D
var _respawn_timers: Array[float] = []
var _hud_emit_accum: float = 0.0

# Map-wide patrol circuits spanning BOTH Zone 1 (West Market), Central Crossroads, and Zone 2 (East Extraction Garrison)
const PATROL_ROUTES: Array[Array] = [
	[Vector3(-32.0, 2.75, -18.0), Vector3(-14.0, 2.75, -24.0), Vector3(-14.0, 2.75, -2.0), Vector3(-32.0, 2.75, 12.0)],
	[Vector3(-30.0, 2.75, 16.0), Vector3(-12.0, 2.75, 18.0), Vector3(2.0, 2.75, 8.0), Vector3(-14.0, 2.75, -6.0)],
	[Vector3(18.0, 2.75, -20.0), Vector3(34.0, 2.75, -18.0), Vector3(32.0, 2.75, -2.0), Vector3(4.0, 2.75, -6.0)],
	[Vector3(20.0, 2.75, 16.0), Vector3(35.0, 2.75, 14.0), Vector3(32.0, 2.75, -8.0), Vector3(16.0, 2.75, 2.0)],
]

func setup(
	p_arena: Node3D,
	p_noise: NoiseEventBus,
	p_smoke: SmokeManager,
	p_voxel_adapter: VoxelImpactAdapter
) -> void:
	arena_root = p_arena
	noise_bus = p_noise
	smoke_manager = p_smoke
	voxel_adapter = p_voxel_adapter
	if noise_bus != null and not noise_bus.noise_emitted.is_connected(_on_noise_emitted):
		noise_bus.noise_emitted.connect(_on_noise_emitted)

func _ready() -> void:
	summon_countdown = summon_interval_seconds
	_build_summon_vortex_indicator()

func spawn_initial_squad() -> void:
	for i in range(required_cluster_drones):
		_spawn_drone_for_slot(i)

func _spawn_drone_for_slot(slot_idx: int) -> CombatDrone:
	if arena_root == null:
		return null
	var route_arr: Array = PATROL_ROUTES[slot_idx % PATROL_ROUTES.size()]
	var pts := PackedVector3Array()
	for v in route_arr:
		pts.append(v as Vector3)

	var drone := CombatDrone.new()
	drone.name = "CombatDrone_%d_%d" % [slot_idx + 1, Time.get_ticks_msec() % 10000]
	drone.smoke_manager = smoke_manager
	drone.swarm_manager = self
	drone.patrol_points = pts
	drone.position = pts[0]
	arena_root.add_child(drone)

	drone.drone_attacked.connect(_on_drone_attacked)
	drone.drone_destroyed.connect(_on_drone_destroyed)
	active_drones.append(drone)
	return drone

func _build_summon_vortex_indicator() -> void:
	_vortex_ring = MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 1.35
	torus.outer_radius = 1.62
	var mat := StandardMaterial3D.new()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(0.84, 0.25, 1.0, 0.85)
	mat.emission_enabled = true
	mat.emission = Color(0.80, 0.22, 1.0)
	mat.emission_energy_multiplier = 4.2
	torus.material = mat
	_vortex_ring.mesh = torus
	_vortex_ring.visible = false
	add_child(_vortex_ring)

func _on_noise_emitted(origin: Vector3, radius: float, tier: int, source_peer: int, _tag: StringName) -> void:
	_prune_drones()
	for drone in active_drones:
		drone.notify_global_sound_activity()
		drone.receive_noise_stimulus(origin, radius, tier, source_peer)

func _on_drone_attacked(attacked_drone: CombatDrone, attacker_peer: int, attacker_pos: Vector3) -> void:
	# Squad link: nearby drones within 16m escalate to Level 2/3 and converge!
	_prune_drones()
	for other in active_drones:
		if other == attacked_drone:
			continue
		if other.global_position.distance_to(attacked_drone.global_position) <= 16.0:
			other.receive_noise_stimulus(attacker_pos, 32.0, NoiseEventBus.TIER_COMBAT_LETHAL, attacker_peer)

func _on_drone_destroyed(_drone: CombatDrone, _attacker_peer: int) -> void:
	_prune_drones()
	_respawn_timers.append(drone_respawn_seconds)
	if _is_summoning and _count_valid_summoners() < required_cluster_drones:
		_abort_summon()

func _physics_process(delta: float) -> void:
	_prune_drones()

	# Process replacement drone respawns so the 4-drone loop stays testable indefinitely
	for i in range(_respawn_timers.size() - 1, -1, -1):
		_respawn_timers[i] -= delta
		if _respawn_timers[i] <= 0.0:
			_respawn_timers.remove_at(i)
			if active_drones.size() < required_cluster_drones:
				_spawn_drone_for_slot(active_drones.size())

	if _summon_cooldown > 0.0:
		_summon_cooldown = maxf(0.0, _summon_cooldown - delta)

	if _is_summoning:
		_update_active_summon(delta)
	elif active_monster == null and _summon_cooldown <= 0.0:
		_check_four_drone_cluster()

	_hud_emit_accum += delta
	if _hud_emit_accum >= 0.12:
		_hud_emit_accum = 0.0
		_emit_swarm_hud_state()

func trigger_scheduled_summon_rally() -> void:
	_prune_drones()
	# Ensure a full 4-drone squad is present for the 1-minute summon wave
	while active_drones.size() < required_cluster_drones and arena_root != null:
		_spawn_drone_for_slot(active_drones.size())
	_respawn_timers.clear()

	if active_drones.size() < required_cluster_drones:
		return

	_rally_focal = _resolve_summon_focal_near_players()
	_rally_active = true
	_rally_elapsed = 0.0
	var formation_offsets: Array[Vector3] = [
		Vector3(-2.6, 2.55, -2.6),
		Vector3(2.6, 2.55, -2.6),
		Vector3(-2.6, 2.55, 2.6),
		Vector3(2.6, 2.55, 2.6),
	]
	for i in range(required_cluster_drones):
		var d: CombatDrone = active_drones[i]
		d.rally_for_summon = true
		d.rally_target = _rally_focal + formation_offsets[i % formation_offsets.size()]
		if d.alert_level < CombatDrone.AlertLevel.LEVEL_2_ARMED_SEARCH:
			d._set_alert_level(CombatDrone.AlertLevel.LEVEL_2_ARMED_SEARCH, d.alert_decay_seconds_per_level)

func _update_scheduled_summon_rally(delta: float) -> void:
	if active_drones.size() < required_cluster_drones:
		_clear_rally_flags()
		return
	_rally_elapsed += delta
	var all_in_band: bool = true
	for i in range(required_cluster_drones):
		var d: CombatDrone = active_drones[i]
		var flat_d: float = Vector2(d.global_position.x - _rally_focal.x, d.global_position.z - _rally_focal.z).length()
		if flat_d > cluster_radius_m:
			all_in_band = false
			break

	if all_in_band or _rally_elapsed >= 4.0:
		var summoners: Array[CombatDrone] = []
		var snap_offsets: Array[Vector3] = [
			Vector3(-2.8, 2.55, -2.8),
			Vector3(2.8, 2.55, -2.8),
			Vector3(-2.8, 2.55, 2.8),
			Vector3(2.8, 2.55, 2.8),
		]
		for i in range(required_cluster_drones):
			var d: CombatDrone = active_drones[i]
			if not all_in_band:
				d.global_position = Vector3(_rally_focal.x, 0.0, _rally_focal.z) + snap_offsets[i]
			summoners.append(d)
		_clear_rally_flags()
		_begin_level_4_summon(summoners, Vector3(_rally_focal.x, 0.25, _rally_focal.z))

func _clear_rally_flags() -> void:
	_rally_active = false
	_rally_elapsed = 0.0
	for d in active_drones:
		if is_instance_valid(d):
			d.rally_for_summon = false

func _resolve_summon_focal_near_players() -> Vector3:
	if arena_root != null:
		for child in arena_root.get_children():
			if child is HybridPlayer and (child as HybridPlayer).vitals.is_alive():
				var p_pos: Vector3 = (child as HybridPlayer).global_position
				var candidate := Vector3(
					clampf(p_pos.x, -42.0, 42.0),
					0.25,
					clampf(p_pos.z - 4.5, -32.0, 30.0)
				)
				var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state if is_inside_tree() and get_world_3d() != null else null
				if space != null:
					var hit: Dictionary = space.intersect_ray(PhysicsRayQueryParameters3D.create(candidate + Vector3(0.0, 0.5, 0.0), candidate + Vector3(0.0, 18.0, 0.0), 2))
					if not hit.is_empty():
						return Vector3(0.0, 0.25, clampf(p_pos.z, -32.0, 30.0))
				return candidate
	return Vector3(0.0, 0.25, -4.0)

func _check_four_drone_cluster() -> bool:
	if active_drones.size() < required_cluster_drones:
		return false

	# Collect attacking drones (Alert Level >= 3)
	var alerted: Array[CombatDrone] = []
	for d in active_drones:
		if d.alert_level >= CombatDrone.AlertLevel.LEVEL_3_HOSTILE:
			alerted.append(d)

	if alerted.size() < required_cluster_drones:
		return false

	# Check if 4 alerted drones lie within cluster_radius_m (5m-10m band) of each other
	var centroid := Vector3.ZERO
	for i in range(required_cluster_drones):
		centroid += alerted[i].global_position
	centroid /= float(required_cluster_drones)

	for i in range(required_cluster_drones):
		var flat_d: float = Vector2(
			alerted[i].global_position.x - centroid.x,
			alerted[i].global_position.z - centroid.z
		).length()
		if flat_d > cluster_radius_m:
			return false

	var summoners: Array[CombatDrone] = []
	for i in range(required_cluster_drones):
		summoners.append(alerted[i])
	_clear_rally_flags()
	_begin_level_4_summon(summoners, Vector3(centroid.x, 0.25, centroid.z))
	return true

func _begin_level_4_summon(summoners: Array[CombatDrone], focal_pt: Vector3) -> void:
	_is_summoning = true
	_summon_elapsed = 0.0
	_summon_focal = focal_pt
	_summoning_group.clear()
	_saved_summon_vitals.clear()
	for d in summoners:
		d.rally_for_summon = false
		_summoning_group.append(d)
		if d.vitals != null:
			_saved_summon_vitals[d] = {"max_shield": d.vitals.max_shield, "shield": d.vitals.shield}
			d.vitals.max_shield = 1000.0
			d.vitals.shield = 1000.0
		d.enter_level_4_summon(_summon_focal)

	if _vortex_ring != null:
		_vortex_ring.visible = true
		_vortex_ring.global_position = _summon_focal + Vector3(0.0, 0.35, 0.0)
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", -1.5)

func _update_active_summon(delta: float) -> void:
	if _count_valid_summoners() < required_cluster_drones:
		_abort_summon()
		return

	_summon_elapsed += delta
	if _vortex_ring != null:
		_vortex_ring.rotation.y += delta * 4.5
		var s: float = lerpf(0.45, 1.35, clampf(_summon_elapsed / summon_channel_seconds, 0.0, 1.0))
		_vortex_ring.scale = Vector3(s, 1.0, s)

	if _summon_elapsed >= summon_channel_seconds:
		_complete_monster_summon()

func _complete_monster_summon() -> void:
	_is_summoning = false
	summon_countdown = summon_interval_seconds
	_summon_cooldown = summon_interval_seconds
	if _vortex_ring != null:
		_vortex_ring.visible = false
	for d in _summoning_group:
		if is_instance_valid(d) and d.vitals.is_alive():
			_restore_summon_vitals(d)
			d.exit_level_4_summon(CombatDrone.AlertLevel.LEVEL_3_HOSTILE)
	_summoning_group.clear()
	_saved_summon_vitals.clear()
	call_deferred("_deferred_spawn_monster", _summon_focal)

func _deferred_spawn_monster(focal: Vector3) -> void:
	if arena_root == null:
		return
	var spawn_pt: Vector3 = Vector3(focal.x, 0.40, focal.z)
	# Raycast down from sky so monster never spawns embedded inside a roof/wall!
	var space: PhysicsDirectSpaceState3D = arena_root.get_world_3d().direct_space_state
	if space != null:
		var rq := PhysicsRayQueryParameters3D.create(
			Vector3(focal.x, 12.0, focal.z),
			Vector3(focal.x, -1.0, focal.z),
			2
		)
		var hit: Dictionary = space.intersect_ray(rq)
		if not hit.is_empty():
			spawn_pt = (hit["position"] as Vector3) + Vector3(0.0, 0.15, 0.0)

	active_monster = VirtualMonster.new()
	active_monster.profile = boss_profile
	active_monster.name = "SummonedVirtualMonster"
	active_monster.voxel_adapter = voxel_adapter
	active_monster.smoke_manager = smoke_manager
	active_monster.noise_bus = noise_bus
	active_monster.position = spawn_pt
	arena_root.add_child(active_monster)
	active_monster.monster_defeated.connect(func() -> void:
		active_monster = null
		summon_countdown = summon_interval_seconds
		_summon_cooldown = summon_interval_seconds
	)
	ImpactEffect.spawn_impact_fx(arena_root, spawn_pt + Vector3(0.0, 1.0, 0.0), Vector3.UP, &"character")

func _abort_summon() -> void:
	_is_summoning = false
	_summon_elapsed = 0.0
	_clear_rally_flags()
	summon_countdown = minf(summon_countdown, 15.0)
	if _vortex_ring != null:
		_vortex_ring.visible = false
	for d in _summoning_group:
		if is_instance_valid(d) and d.vitals.is_alive():
			_restore_summon_vitals(d)
			d.exit_level_4_summon(CombatDrone.AlertLevel.LEVEL_3_HOSTILE)
	_summoning_group.clear()
	_saved_summon_vitals.clear()

func _restore_summon_vitals(d: CombatDrone) -> void:
	if _saved_summon_vitals.has(d) and d.vitals != null:
		var saved: Dictionary = _saved_summon_vitals[d]
		d.vitals.max_shield = float(saved.get("max_shield", d.vitals.max_shield))
		d.vitals.shield = minf(d.vitals.max_shield, float(saved.get("shield", d.vitals.shield)))

func _count_valid_summoners() -> int:
	var c: int = 0
	for d in _summoning_group:
		if is_instance_valid(d) and not d.is_queued_for_deletion() and d.vitals.is_alive():
			c += 1
	return c

func _prune_drones() -> void:
	var valid: Array[CombatDrone] = []
	for d in active_drones:
		if is_instance_valid(d) and not d.is_queued_for_deletion() and d.vitals.is_alive():
			valid.append(d)
	active_drones = valid

func get_highest_alert_level() -> int:
	if _is_summoning:
		return CombatDrone.AlertLevel.LEVEL_4_SUMMONING
	var highest: int = 0
	for d in active_drones:
		if is_instance_valid(d) and d.alert_level > highest:
			highest = d.alert_level
	return highest

func _emit_swarm_hud_state() -> void:
	var pct: float = clampf(_summon_elapsed / maxf(summon_channel_seconds, 0.1), 0.0, 1.0) if _is_summoning else 0.0
	var boss_alive: bool = active_monster != null and is_instance_valid(active_monster) and active_monster.vitals.is_alive()
	swarm_state_changed.emit(get_highest_alert_level(), _is_summoning, pct, boss_alive)
