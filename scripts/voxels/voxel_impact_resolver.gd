extends RefCounted
class_name VoxelImpactResolver

## PYR-VOXEL-PHYSICS-002: Fine-tuned impact-driven local activation resolver.
## No structural integrity, load, stress, or column dependency calculations.

static func resolve_impact(
	store: VoxelChunkStore,
	physics_states: Dictionary,
	hit_pos: Vector3,
	hit_normal: Vector3,
	impulse: Vector3,
	impact_energy: float,
	max_neighbors: int = 6,
	radius_cells: int = 1,
	impact_strength_scale: float = 1.0,
	distant_cutoff_cells: int = 2
) -> Array[Dictionary]:
	var results: Array[Dictionary] = []
	if store == null:
		return results

	var origin_cell := VoxelChunkStore.hit_to_grid(hit_pos, hit_normal)
	if not store.has_block(origin_cell):
		origin_cell = VoxelChunkStore.world_to_grid(hit_pos - hit_normal.normalized() * (VoxelChunkStore.CELL_SIZE * 0.25))
		if not store.has_block(origin_cell):
			return results

	var origin_mat := store.get_material(origin_cell)
	var origin_state: int = int(physics_states.get(origin_cell, VoxelPhysicsConfig.PhysicsState.TERRAIN_STATIC))
	if origin_state != VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC:
		return results

	var scaled_energy := impact_energy * maxf(impact_strength_scale, 0.0)
	var threshold := VoxelMaterialProperties.get_impact_threshold(origin_mat)
	if scaled_energy < threshold:
		return results

	# 1. Activate directly impacted voxel first.
	var mult := VoxelMaterialProperties.get_impulse_multiplier(origin_mat)
	results.append({
		"cell": origin_cell,
		"impulse": impulse * mult * impact_strength_scale,
		"is_direct": true,
	})

	if radius_cells <= 0 or max_neighbors <= 0:
		return results

	# 2. Destruction proportional to impact strength.
	var excess_ratio := clampf((scaled_energy - threshold) / maxf(threshold * 2.0, 1.0), 0.0, 1.0)
	var neighbor_budget := clampi(int(floor(excess_ratio * float(max_neighbors))), 0, max_neighbors)
	if neighbor_budget <= 0:
		return results

	# 3. Collect candidate neighbors within radius, respecting distant_cutoff_cells,
	#    and sort by Manhattan distance so immediate neighbors activate before diagonals.
	var candidates: Array[Dictionary] = []
	var effective_radius := mini(radius_cells, maxi(distant_cutoff_cells, 1))
	for dy in range(-effective_radius, effective_radius + 1):
		for dx in range(-effective_radius, effective_radius + 1):
			for dz in range(-effective_radius, effective_radius + 1):
				if dx == 0 and dy == 0 and dz == 0:
					continue
				var manhattan := absi(dx) + absi(dy) + absi(dz)
				if manhattan > distant_cutoff_cells:
					continue
				var n_cell := origin_cell + Vector3i(dx, dy, dz)
				if not store.has_block(n_cell):
					continue
				var n_state: int = int(physics_states.get(n_cell, VoxelPhysicsConfig.PhysicsState.TERRAIN_STATIC))
				if n_state != VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC:
					continue
				candidates.append({
					"cell": n_cell,
					"dx": dx,
					"dy": dy,
					"dz": dz,
					"dist": manhattan,
				})

	candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["dist"]) < int(b["dist"])
	)

	var added := 0
	for cand in candidates:
		if added >= neighbor_budget:
			break
		var n_cell: Vector3i = cand["cell"]
		var n_mat := store.get_material(n_cell)
		var n_mult := VoxelMaterialProperties.get_impulse_multiplier(n_mat)
		var dist_atten := 1.0 / (1.0 + float(cand["dist"]) * 0.5)
		var scatter := Vector3(float(cand["dx"]), float(cand["dy"]) + 0.25, float(cand["dz"])).normalized() * (impulse.length() * 0.3 * n_mult * dist_atten)
		results.append({
			"cell": n_cell,
			"impulse": (impulse * 0.4 * n_mult * dist_atten + scatter) * impact_strength_scale,
			"is_direct": false,
		})
		added += 1

	return results
