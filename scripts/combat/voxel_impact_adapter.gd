class_name VoxelImpactAdapter
extends Node

## Narrow authority-owned adapter between weapon/explosive combat and VoxelPhysicsManager.
## Keeps ordinary surface impacts separate from structural destruction: individual low-energy
## rifle rounds accumulate chip stress on STRUCTURE_STATIC cells and only invoke
## VoxelPhysicsManager.apply_impact(...) once threshold is met.

var chunk_store: VoxelChunkStore
var physics_manager: VoxelPhysicsManager

## Vector3i -> float accumulated chip energy
var _cell_stress: Dictionary = {}
var _decay_accum: float = 0.0

func setup(p_store: VoxelChunkStore, p_physics: VoxelPhysicsManager) -> void:
	chunk_store = p_store
	physics_manager = p_physics

func process_authoritative_shot(
	hit_pos: Vector3,
	hit_normal: Vector3,
	shot_direction: Vector3,
	shot_energy: float
) -> Dictionary:
	if chunk_store == null or physics_manager == null:
		return {"authorized": false, "queued": 0}

	var target_pos: Vector3 = hit_pos - hit_normal.normalized() * 0.08
	var cell: Vector3i = VoxelChunkStore.hit_to_grid(hit_pos, hit_normal)
	if not chunk_store.has_block(cell):
		cell = VoxelChunkStore.world_to_grid(target_pos)
	if not chunk_store.has_block(cell):
		return {"authorized": false, "queued": 0}

	var state: int = physics_manager.get_cell_physics_state(cell)
	if state != VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC:
		return {"authorized": false, "queued": 0}

	var block_type: int = chunk_store.get_material(cell)
	var threshold: float = VoxelMaterialProperties.get_impact_threshold(block_type)
	var accumulated: float = float(_cell_stress.get(cell, 0.0)) + shot_energy

	if accumulated < threshold:
		_cell_stress[cell] = accumulated
		return {"authorized": false, "queued": 0}

	_cell_stress.erase(cell)
	var authorized_energy: float = maxf(accumulated, threshold + 2.0)
	var impulse: Vector3 = shot_direction.normalized() * minf(authorized_energy, 22.0)
	var queued: int = physics_manager.apply_impact(target_pos, hit_normal, impulse, authorized_energy)

	return {
		"authorized": queued > 0,
		"queued": queued,
		"target_pos": target_pos,
		"hit_normal": hit_normal,
		"impulse": impulse,
		"energy": authorized_energy,
	}

func process_authoritative_explosion(world_pos: Vector3, blast_energy: float = 28.0) -> int:
	if chunk_store == null or physics_manager == null:
		return 0
	var total_queued: int = 0
	var dirs: Array[Vector3] = [
		Vector3.FORWARD, Vector3.BACK, Vector3.LEFT, Vector3.RIGHT, Vector3.DOWN
	]
	for d in dirs:
		var probe: Vector3 = world_pos + d * 0.65
		var impulse: Vector3 = (d + Vector3.UP * 0.35).normalized() * 18.0
		total_queued += physics_manager.apply_impact(probe, -d, impulse, blast_energy)
	physics_manager.reactivate_debris_in_radius(world_pos, 2.5, Vector3.UP * 5.0)
	return total_queued

func breach_structural_corridor(
	monster_origin: Vector3,
	forward_dir: Vector3,
	breach_energy: float = 36.0
) -> int:
	# Effortlessly carves a 2.2m wide x 3.0m tall corridor through STRUCTURE_STATIC walls/pillars
	if chunk_store == null or physics_manager == null:
		return 0
	var fwd: Vector3 = Vector3(forward_dir.x, 0.0, forward_dir.z).normalized()
	if fwd.length_squared() < 0.01:
		fwd = Vector3.FORWARD
	var right: Vector3 = fwd.cross(Vector3.UP).normalized()
	var total_queued: int = 0

	var heights: Array[float] = [0.30, 0.95, 1.65, 2.35]
	var lat_offsets: Array[float] = [-0.85, -0.30, 0.30, 0.85]
	for h in heights:
		for lat in lat_offsets:
			if total_queued >= 24:
				break
			var probe_start: Vector3 = monster_origin + Vector3(0.0, h, 0.0) + right * lat
			for step_i in range(9):
				var dist_step: float = 0.45 + float(step_i) * 0.20
				var sample_pt: Vector3 = probe_start + fwd * dist_step
				var cell: Vector3i = VoxelChunkStore.world_to_grid(sample_pt)
				if chunk_store.has_block(cell) and physics_manager.get_cell_physics_state(cell) == VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC:
					var face_hit: Vector3 = VoxelChunkStore.grid_to_cell_center(cell) - fwd * 0.12
					var impulse: Vector3 = (fwd + Vector3.UP * 0.30).normalized() * 18.0
					total_queued += physics_manager.apply_impact(face_hit, -fwd, impulse, breach_energy)
					break
	return total_queued

func execute_boss_radial_shatter(
	epicenter: Vector3,
	radius_m: float = 4.2,
	blast_energy: float = 44.0,
	max_queued: int = 30
) -> int:
	# Heavy radial voxel destruction for Boss Ground Slam & High Jump Meteor Leap!
	if chunk_store == null or physics_manager == null:
		return 0
	var total_queued: int = 0
	var ring_steps: int = 12
	var radii: Array[float] = [0.6, 1.35, 2.2, 3.1, minf(radius_m, 4.2)]
	var heights: Array[float] = [0.28, 0.85, 1.55, 2.25]

	for r in radii:
		if total_queued >= max_queued:
			break
		for i in range(ring_steps):
			if total_queued >= max_queued:
				break
			var ang: float = TAU * float(i) / float(ring_steps)
			var out_dir := Vector3(cos(ang), 0.0, sin(ang))
			for h in heights:
				var sample_pt: Vector3 = Vector3(epicenter.x, 0.0, epicenter.z) + out_dir * r + Vector3(0.0, h, 0.0)
				var cell: Vector3i = VoxelChunkStore.world_to_grid(sample_pt)
				if chunk_store.has_block(cell) and physics_manager.get_cell_physics_state(cell) == VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC:
					var face_hit: Vector3 = VoxelChunkStore.grid_to_cell_center(cell) - out_dir * 0.12
					var launch_impulse: Vector3 = (out_dir * 0.75 + Vector3.UP * 0.85).normalized() * 20.0
					total_queued += physics_manager.apply_impact(face_hit, -out_dir, launch_impulse, blast_energy)
					break

	physics_manager.reactivate_debris_in_radius(epicenter, radius_m + 1.0, Vector3.UP * 8.5)
	return total_queued

func execute_boss_landing_tremor(
	epicenter: Vector3,
	radius_m: float = 2.8,
	tremor_energy: float = 28.0
) -> int:
	# Small seismic ground-shake tremor when the Main Boss lands from jumps:
	# pops/cracks nearby STRUCTURE_STATIC slabs & wall bases and rattles loose voxel debris!
	if chunk_store == null or physics_manager == null:
		return 0
	var total_queued: int = 0
	var ring_steps: int = 10
	var radii: Array[float] = [0.55, 1.25, 2.0, minf(radius_m, 2.9)]
	var heights: Array[float] = [0.26, 0.62, 1.15]

	for r in radii:
		if total_queued >= 14:
			break
		for i in range(ring_steps):
			if total_queued >= 14:
				break
			var ang: float = TAU * float(i) / float(ring_steps)
			var out_dir := Vector3(cos(ang), 0.0, sin(ang))
			for h in heights:
				var sample_pt: Vector3 = Vector3(epicenter.x, 0.0, epicenter.z) + out_dir * r + Vector3(0.0, h, 0.0)
				var cell: Vector3i = VoxelChunkStore.world_to_grid(sample_pt)
				if chunk_store.has_block(cell) and physics_manager.get_cell_physics_state(cell) == VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC:
					var face_hit: Vector3 = VoxelChunkStore.grid_to_cell_center(cell) - out_dir * 0.12
					var hop_impulse: Vector3 = (out_dir * 0.45 + Vector3.UP * 0.92).normalized() * 14.5
					total_queued += physics_manager.apply_impact(face_hit, Vector3.DOWN, hop_impulse, tremor_energy)
					break

	physics_manager.reactivate_debris_in_radius(epicenter, radius_m + 2.2, Vector3.UP * 5.8)
	return total_queued

func execute_boss_fissure_line(
	start_pos: Vector3,
	direction: Vector3,
	length_m: float = 12.0,
	blast_energy: float = 42.0
) -> int:
	# Rips a linear seismic shockwave straight through cover walls & surface slabs along direction!
	if chunk_store == null or physics_manager == null:
		return 0
	var fwd: Vector3 = Vector3(direction.x, 0.0, direction.z).normalized()
	if fwd.length_squared() < 0.01:
		fwd = Vector3.FORWARD
	var right: Vector3 = fwd.cross(Vector3.UP).normalized()
	var total_queued: int = 0
	var step_count: int = int(clampf(length_m / 0.75, 4.0, 18.0))

	for s in range(1, step_count + 1):
		if total_queued >= 28:
			break
		var base_pt: Vector3 = Vector3(start_pos.x, 0.0, start_pos.z) + fwd * (float(s) * 0.75)
		for lat in [-0.45, 0.0, 0.45]:
			for h in [0.28, 0.95, 1.70]:
				var sample_pt: Vector3 = base_pt + right * float(lat) + Vector3(0.0, float(h), 0.0)
				var cell: Vector3i = VoxelChunkStore.world_to_grid(sample_pt)
				if chunk_store.has_block(cell) and physics_manager.get_cell_physics_state(cell) == VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC:
					var face_hit: Vector3 = VoxelChunkStore.grid_to_cell_center(cell) - fwd * 0.12
					var impulse: Vector3 = (fwd * 0.6 + Vector3.UP * 0.9).normalized() * 19.0
					total_queued += physics_manager.apply_impact(face_hit, -fwd, impulse, blast_energy)
					break

	physics_manager.reactivate_debris_in_radius(start_pos + fwd * (length_m * 0.5), length_m * 0.5, Vector3.UP * 7.0)
	return total_queued

func apply_replicated_impact(
	target_pos: Vector3,
	hit_normal: Vector3,
	impulse: Vector3,
	energy: float
) -> int:
	if physics_manager == null:
		return 0
	return physics_manager.apply_impact(target_pos, hit_normal, impulse, energy)

func _process(delta: float) -> void:
	if _cell_stress.is_empty():
		return
	_decay_accum += delta
	if _decay_accum < 1.0:
		return
	_decay_accum = 0.0
	var to_remove: Array[Vector3i] = []
	for cell: Vector3i in _cell_stress:
		var next_val: float = float(_cell_stress[cell]) - 1.5
		if next_val <= 0.0:
			to_remove.append(cell)
		else:
			_cell_stress[cell] = next_val
	for cell in to_remove:
		_cell_stress.erase(cell)
