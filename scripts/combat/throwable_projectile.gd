class_name ThrowableProjectile
extends RigidBody3D

## Physical replicated throwable canister supporting both:
## - &"smoke": 2.2s fuse -> realistic multi-layer volumetric SmokeCloud
## - &"frag":  1.8s fuse -> explosive blast damaging HealthVitals + breaching voxels via VoxelImpactAdapter

signal activated(projectile: ThrowableProjectile, world_pos: Vector3)

@export var fuse_seconds: float = 2.2
@export var initial_speed: float = 14.5
@export var upward_bias: float = 3.2

var grenade_kind: StringName = &"smoke"
var authority_start_msec: int = 0
var smoke_manager: SmokeManager
var voxel_adapter: VoxelImpactAdapter
var noise_bus: NoiseEventBus

var _armed: bool = false
var _activated: bool = false
var _bounce_sounds_played: int = 0
var _band_mat: StandardMaterial3D

func _ready() -> void:
	if grenade_kind == &"frag":
		fuse_seconds = 1.85
	collision_layer = 4
	collision_mask = 7
	mass = 0.65
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 2

	var phys_mat := PhysicsMaterial.new()
	phys_mat.bounce = 0.22
	phys_mat.friction = 0.72
	physics_material_override = phys_mat

	var col := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.065
	cap.height = 0.20
	col.shape = cap
	add_child(col)

	var body_mesh := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.055
	cyl.bottom_radius = 0.055
	cyl.height = 0.17
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.28, 0.18, 0.16) if grenade_kind == &"frag" else Color(0.24, 0.28, 0.23)
	mat.metallic = 0.45
	mat.roughness = 0.42
	cyl.material = mat
	body_mesh.mesh = cyl
	add_child(body_mesh)

	var band_mesh := MeshInstance3D.new()
	var band := CylinderMesh.new()
	band.top_radius = 0.058
	band.bottom_radius = 0.058
	band.height = 0.035
	_band_mat = StandardMaterial3D.new()
	var band_col: Color = Color(1.0, 0.20, 0.14) if grenade_kind == &"frag" else Color(0.35, 0.85, 1.0)
	_band_mat.albedo_color = band_col
	_band_mat.emission_enabled = true
	_band_mat.emission = band_col
	_band_mat.emission_energy_multiplier = 2.2
	band.material = _band_mat
	band_mesh.mesh = band
	band_mesh.position = Vector3(0.0, 0.03, 0.0)
	add_child(band_mesh)

	body_entered.connect(_on_body_entered)

static func compute_launch_velocity(
	direction: Vector3,
	inherited_velocity: Vector3,
	speed: float = 14.5,
	up_bias: float = 3.2
) -> Vector3:
	var dir_norm: Vector3 = direction.normalized() if direction.length_squared() > 0.001 else Vector3.FORWARD
	return dir_norm * speed + Vector3.UP * up_bias + inherited_velocity * 0.45

func launch(direction: Vector3, inherited_velocity: Vector3) -> void:
	if not _has_authority():
		freeze = true
		return

	_armed = true
	authority_start_msec = Time.get_ticks_msec()
	linear_velocity = compute_launch_velocity(direction, inherited_velocity, initial_speed, upward_bias)
	angular_velocity = Vector3(7.0, 4.0, 9.0)

func launch_visual_replica(direction: Vector3, inherited_velocity: Vector3) -> void:
	_armed = false
	linear_velocity = compute_launch_velocity(direction, inherited_velocity, initial_speed, upward_bias)
	angular_velocity = Vector3(7.0, 4.0, 9.0)

func _physics_process(_delta: float) -> void:
	if not _has_authority():
		return
	if not _armed or _activated:
		return

	var elapsed: float = float(Time.get_ticks_msec() - authority_start_msec) / 1000.0
	if elapsed >= fuse_seconds:
		_activate()

func _activate() -> void:
	_activated = true
	freeze = true
	var pos: Vector3 = global_position
	if noise_bus != null:
		if grenade_kind == &"frag":
			noise_bus.emit_noise(pos, NoiseEventBus.RADIUS_EXPLOSION, NoiseEventBus.TIER_COMBAT_LETHAL, 1, &"explosion")
		elif grenade_kind == &"noise":
			noise_bus.emit_noise(pos, 48.0, NoiseEventBus.TIER_COMBAT_LETHAL, 1, &"noise_grenade")
		elif grenade_kind == &"vacuum":
			noise_bus.emit_noise(pos, 24.0, NoiseEventBus.TIER_MOVEMENT_LOUD, 1, &"vacuum_implosion")
		else:
			noise_bus.emit_noise(pos, 20.0, NoiseEventBus.TIER_MOVEMENT_LOUD, 1, &"smoke_pop")
	if grenade_kind == &"frag":
		_apply_authoritative_frag_blast(pos)
	elif grenade_kind == &"vacuum" and voxel_adapter != null:
		voxel_adapter.carve_cylinder(pos - Vector3(0.0, 3.0, 0.0), 3.0, 6.0, 0.05, null, 128, 8.0)
	activated.emit(self, pos)
	if multiplayer.has_multiplayer_peer() and multiplayer.get_peers().size() > 0:
		activate_effect.rpc(pos, String(grenade_kind))
	else:
		activate_effect(pos, String(grenade_kind))

func _apply_authoritative_frag_blast(world_pos: Vector3) -> void:
	var parent_node: Node = get_parent()
	if parent_node == null:
		return

	# Damage all HealthVitals actors (turrets, range dummies, players) within 5.0m blast radius
	var radius: float = 5.0
	for child in parent_node.get_children():
		if child is Node3D:
			var n3 := child as Node3D
			var vitals := n3.get_node_or_null("HealthVitals") as HealthVitals
			if vitals != null and vitals.is_alive():
				var d: float = n3.global_position.distance_to(world_pos)
				if d <= radius:
					var falloff: float = clampf(1.0 - (d / radius) * 0.75, 0.25, 1.0)
					vitals.apply_damage(115.0 * falloff, 1)

	# Authorize structural voxel breaching through VoxelImpactAdapter
	if voxel_adapter != null:
		voxel_adapter.process_authoritative_explosion(world_pos, 28.0)

@rpc("authority", "call_local", "reliable")
func activate_effect(world_pos: Vector3, kind_str: String = "smoke") -> void:
	_activated = true
	freeze = true
	visible = false
	if is_inside_tree():
		global_position = world_pos

	if kind_str == "frag" or kind_str == "vacuum":
		_spawn_frag_explosion_fx(world_pos)
	elif kind_str == "noise":
		ImpactEffect.play_procedural_3d(self, &"hit_marker", 0.0)
	else:
		_spawn_smoke_effect(world_pos)

	var timer := get_tree().create_timer(2.0)
	timer.timeout.connect(func() -> void:
		if is_instance_valid(self):
			queue_free()
	)

func _spawn_smoke_effect(world_pos: Vector3) -> void:
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", -3.0)
	if smoke_manager != null:
		smoke_manager.spawn_smoke_cloud(world_pos, 0.0)

func _spawn_frag_explosion_fx(world_pos: Vector3) -> void:
	var root_node: Node = get_parent()
	if root_node == null:
		return
	ImpactEffect.play_procedural_3d(self, &"gunshot", 0.0)
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", -2.0)
	ImpactEffect.spawn_impact_fx(root_node, world_pos + Vector3(0.0, 0.15, 0.0), Vector3.UP, &"metal")
	ImpactEffect.spawn_impact_fx(root_node, world_pos + Vector3(0.35, 0.25, 0.0), Vector3.RIGHT, &"stone")
	ImpactEffect.spawn_impact_fx(root_node, world_pos + Vector3(-0.35, 0.25, 0.0), Vector3.LEFT, &"stone")

func _on_body_entered(_body: Node) -> void:
	if _bounce_sounds_played < 2 and linear_velocity.length() > 1.2:
		_bounce_sounds_played += 1
		ImpactEffect.play_procedural_3d(self, &"bounce", -9.0)
		if noise_bus != null and _has_authority():
			noise_bus.emit_noise(global_position, 16.0, NoiseEventBus.TIER_MOVEMENT_LOUD, 1, &"throw_bounce")

func _has_authority() -> bool:
	if not multiplayer.has_multiplayer_peer():
		return true
	return multiplayer.is_server()
