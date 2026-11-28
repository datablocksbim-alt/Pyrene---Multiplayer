extends Node3D
class_name VoxelPhysicsManager

## PYR-VOXEL-PHYSICS-001: Manages Jenga-style voxel destruction, activation budgets,
## debris pooling, settled rubble, and reactivation.

@export var max_active_bodies: int = 100
@export var max_activations_per_frame: int = 8
@export var max_total_debris: int = 500
@export var max_chain_neighbors: int = 6
@export_range(0, 3, 1) var activation_radius_cells: int = 1
@export_range(0.1, 5.0, 0.1) var impact_strength_scale: float = 1.0
@export_range(1, 4, 1) var distant_activation_cutoff_cells: int = 2
@export_range(1.0, 50.0, 0.5) var secondary_propagation_threshold: float = 10.0
@export_range(0.1, 1.0, 0.05) var secondary_energy_decay: float = 0.65

var store: VoxelChunkStore
var renderer: VoxelChunkRenderer

## Vector3i -> VoxelPhysicsConfig.PhysicsState
var physics_states: Dictionary = {}

var active_debris: Array[VoxelDebrisBody] = []
var settled_debris: Array[VoxelDebrisBody] = []
var _debris_pool: Array[VoxelDebrisBody] = []
var activation_queue := VoxelActivationQueue.new()

var _dirty_chunks_batch: Dictionary = {} # Vector3i -> bool
var _last_activation_latency_ms: float = 0.0
var _last_chunk_rebuild_ms: float = 0.0
var _total_activated_count: int = 0

func setup(p_store: VoxelChunkStore, p_renderer: VoxelChunkRenderer) -> void:
	store = p_store
	renderer = p_renderer

func set_cell_physics_state(cell: Vector3i, state: int) -> void:
	physics_states[cell] = state

func get_cell_physics_state(cell: Vector3i) -> int:
	return int(physics_states.get(cell, VoxelPhysicsConfig.PhysicsState.TERRAIN_STATIC))

func clear_physics_states() -> void:
	physics_states.clear()

func queue_activation(cell: Vector3i, impulse: Vector3, is_direct: bool = true) -> bool:
	return activation_queue.enqueue(cell, impulse, is_direct)

func apply_impact(hit_pos: Vector3, hit_normal: Vector3, impulse: Vector3, impact_energy: float) -> int:
	var requests := VoxelImpactResolver.resolve_impact(
		store,
		physics_states,
		hit_pos,
		hit_normal,
		impulse,
		impact_energy,
		max_chain_neighbors,
		activation_radius_cells,
		impact_strength_scale,
		distant_activation_cutoff_cells
	)
	var queued := 0
	for req in requests:
		if queue_activation(req["cell"], req["impulse"], bool(req["is_direct"])):
			queued += 1
	return queued

func _physics_process(_delta: float) -> void:
	var processed := 0
	var start_usec := Time.get_ticks_usec()

	while (
		not activation_queue.is_empty()
		and active_debris.size() < max_active_bodies
		and processed < max_activations_per_frame
	):
		var req := activation_queue.pop_next()
		if req.is_empty():
			break
		if activate_voxel(req["cell"], req["impulse"]):
			processed += 1

	if processed > 0:
		_last_activation_latency_ms = float(Time.get_ticks_usec() - start_usec) / 1000.0

	if not _dirty_chunks_batch.is_empty() and renderer != null:
		var t_chunk := Time.get_ticks_usec()
		var affected: Array[Vector3i] = []
		for c: Vector3i in _dirty_chunks_batch:
			affected.append(c)
		_dirty_chunks_batch.clear()
		renderer.update_chunks(affected, false, "voxel_physics_batch")
		_last_chunk_rebuild_ms = float(Time.get_ticks_usec() - t_chunk) / 1000.0

func activate_voxel(cell: Vector3i, impulse: Vector3) -> bool:
	if store == null:
		return false
	# 1. Validate voxel existence and classification.
	if not store.has_block(cell):
		return false
	var block_type := store.get_material(cell)
	if block_type == VoxelBlockTypes.AIR or not VoxelPhysicsConfig.is_supported_block_type(block_type):
		return false
	# 2. Reject terrain and duplicate activation.
	if get_cell_physics_state(cell) != VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC:
		return false

	# 3. Prepare equivalent debris body before mutating store so voxel data is preserved on failure.
	var body := _acquire_debris_body()
	if body == null:
		return false

	# 4. Update static mesh and collision (remove from store & batch dirty chunks).
	var affected := store.remove_block(cell)
	for c in affected:
		_dirty_chunks_batch[c] = true

	# 5. Transfer ownership to the debris system.
	physics_states[cell] = VoxelPhysicsConfig.PhysicsState.DEBRIS_DYNAMIC
	body.global_position = VoxelChunkStore.grid_to_cell_center(cell)
	body.rotation = Vector3.ZERO
	body.linear_velocity = Vector3.ZERO
	body.angular_velocity = Vector3.ZERO
	body.configure(block_type)
	body.visible = true
	body.set_physics_process(true)

	# 6. Apply the impact impulse.
	body.apply_central_impulse(impulse)

	# 7. Register the body in the active budget.
	active_debris.append(body)
	_total_activated_count += 1
	if block_type == VoxelBlockTypes.STONE:
		_spawn_concrete_dust(body.global_position)
	return true

func _acquire_debris_body() -> VoxelDebrisBody:
	# Enforce total rubble cap by recycling oldest settled debris if needed.
	while active_debris.size() + settled_debris.size() >= max_total_debris:
		if not settled_debris.is_empty():
			var oldest: VoxelDebrisBody = settled_debris.pop_front()
			_recycle_debris_body(oldest)
		else:
			return null

	if not _debris_pool.is_empty():
		return _debris_pool.pop_back()

	var body := VoxelDebrisBody.new()
	body.debris_settled.connect(_on_debris_settled)
	body.impact_propagated.connect(_on_debris_impact_propagated)
	add_child(body)
	return body

func _recycle_debris_body(body: VoxelDebrisBody) -> void:
	body.freeze = true
	body.visible = false
	body.set_physics_process(false)
	body.global_position = Vector3(0.0, -1000.0, 0.0)
	_debris_pool.append(body)

func _on_debris_settled(body: VoxelDebrisBody) -> void:
	var idx := active_debris.find(body)
	if idx != -1:
		active_debris.remove_at(idx)
	if not settled_debris.has(body):
		settled_debris.append(body)

func _on_debris_impact_propagated(
	_body: VoxelDebrisBody,
	_collider: Node,
	hit_pos: Vector3,
	hit_normal: Vector3,
	impact_energy: float
) -> void:
	if impact_energy < secondary_propagation_threshold:
		return
	var impulse := -hit_normal.normalized() * minf(impact_energy * 0.4, 15.0)
	apply_impact(hit_pos, hit_normal, impulse, impact_energy * secondary_energy_decay)

func reactivate_debris_in_radius(center: Vector3, radius: float, impulse: Vector3) -> int:
	var count := 0
	var to_reactivate: Array[VoxelDebrisBody] = []
	for body in settled_debris:
		if body.global_position.distance_to(center) <= radius:
			to_reactivate.append(body)
	for body in to_reactivate:
		settled_debris.erase(body)
		active_debris.append(body)
		var dir := (body.global_position - center).normalized()
		if dir.length_squared() < 0.001:
			dir = Vector3.UP
		body.reactivate(impulse + dir * 2.0)
		count += 1
	return count

func reset_all() -> void:
	activation_queue.clear()
	_dirty_chunks_batch.clear()
	for body in active_debris:
		_recycle_debris_body(body)
	active_debris.clear()
	for body in settled_debris:
		_recycle_debris_body(body)
	settled_debris.clear()
	_total_activated_count = 0

func _spawn_concrete_dust(pos: Vector3) -> void:
	if not is_inside_tree():
		return
	var dust := CPUParticles3D.new()
	dust.one_shot = true
	dust.explosiveness = 0.85
	dust.amount = 10
	dust.lifetime = 0.75
	dust.direction = Vector3.UP
	dust.spread = 65.0
	dust.initial_velocity_min = 0.6
	dust.initial_velocity_max = 1.8
	dust.gravity = Vector3(0.0, -0.4, 0.0)
	dust.damping_min = 1.5
	dust.damping_max = 2.5
	dust.scale_amount_min = 0.15
	dust.scale_amount_max = 0.35

	var mesh := SphereMesh.new()
	mesh.radius = 0.25
	mesh.height = 0.5
	mesh.radial_segments = 6
	mesh.rings = 3
	var mat := StandardMaterial3D.new()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(0.76, 0.76, 0.74, 0.28)
	mesh.material = mat
	dust.mesh = mesh

	add_child(dust)
	dust.global_position = pos
	dust.emitting = true
	get_tree().create_timer(1.0).timeout.connect(dust.queue_free)
