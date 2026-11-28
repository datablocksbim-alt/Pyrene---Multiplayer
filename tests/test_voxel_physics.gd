extends SceneTree

## PYR-VOXEL-PHYSICS-001: Automated functional tests for Jenga-style voxel physics.

var _passed: int = 0
var _failed: int = 0

func _assert(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL: ", msg)

func _initialize() -> void:
	var root_node := Node3D.new()
	root.add_child(root_node)

	var store := VoxelChunkStore.new()
	var renderer := VoxelChunkRenderer.new()
	renderer.store = store
	root_node.add_child(renderer)

	var mgr := VoxelPhysicsManager.new()
	mgr.max_active_bodies = 100
	mgr.max_activations_per_frame = 8
	mgr.setup(store, renderer)
	root_node.add_child(mgr)

	# 1. Exact voxel dimension
	_assert(is_equal_approx(VoxelChunkStore.CELL_SIZE, 0.25), "CELL_SIZE must be 0.25m")
	_assert(is_equal_approx(VoxelPhysicsConfig.CELL_SIZE, 0.25), "VoxelPhysicsConfig.CELL_SIZE must be 0.25m")

	# 2. Only 4 supported materials
	_assert(VoxelPhysicsConfig.is_supported_block_type(VoxelBlockTypes.STONE), "STONE supported")
	_assert(VoxelPhysicsConfig.is_supported_block_type(VoxelBlockTypes.GRASS), "GRASS supported")
	_assert(VoxelPhysicsConfig.is_supported_block_type(VoxelBlockTypes.EARTH), "EARTH supported")
	_assert(VoxelPhysicsConfig.is_supported_block_type(VoxelBlockTypes.ORE), "ORE supported")
	_assert(not VoxelPhysicsConfig.is_supported_block_type(VoxelBlockTypes.WOOD), "WOOD excluded")

	# 3. Terrain static rejects activation
	var terrain_cell := Vector3i(0, 0, 0)
	store.set_block(terrain_cell, VoxelBlockTypes.GRASS)
	mgr.set_cell_physics_state(terrain_cell, VoxelPhysicsConfig.PhysicsState.TERRAIN_STATIC)
	var terrain_act := mgr.activate_voxel(terrain_cell, Vector3(0, 0, -5))
	_assert(not terrain_act, "TERRAIN_STATIC must reject activation")
	_assert(store.has_block(terrain_cell), "TERRAIN_STATIC voxel must remain in store")

	# 4. Structure static activates, removes from store, spawns debris
	var struct_cell := Vector3i(2, 2, 2)
	store.set_block(struct_cell, VoxelBlockTypes.STONE)
	mgr.set_cell_physics_state(struct_cell, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	var struct_act := mgr.activate_voxel(struct_cell, Vector3(0, 0, -10))
	_assert(struct_act, "STRUCTURE_STATIC must activate")
	_assert(not store.has_block(struct_cell), "Activated voxel must be removed from static store")
	_assert(mgr.active_debris.size() == 1, "One active debris body expected")

	# 5. Duplicate activation rejected
	var dup_act := mgr.activate_voxel(struct_cell, Vector3(0, 0, -10))
	_assert(not dup_act, "Duplicate activation must be rejected")

	# 6. Impact threshold check (low energy must not activate STONE)
	var wall_cell := Vector3i(5, 2, 5)
	store.set_block(wall_cell, VoxelBlockTypes.STONE)
	mgr.set_cell_physics_state(wall_cell, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	var hit_pos := VoxelChunkStore.grid_to_cell_center(wall_cell) + Vector3(0, 0, 0.12)
	var low_queued := mgr.apply_impact(hit_pos, Vector3(0, 0, 1), Vector3(0, 0, -2), 4.0)
	_assert(low_queued == 0, "Below-threshold impact must not activate STONE")

	# 7. Above-threshold impact activates STONE + limited neighbors
	for dx in range(-1, 2):
		store.set_block(wall_cell + Vector3i(dx, 0, 0), VoxelBlockTypes.STONE)
		mgr.set_cell_physics_state(wall_cell + Vector3i(dx, 0, 0), VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	var high_queued := mgr.apply_impact(hit_pos, Vector3(0, 0, 1), Vector3(0, 0, -15), 25.0)
	_assert(high_queued >= 2, "Above-threshold impact must activate target and neighbors")

	# 8. Queue deduplication and priority
	var q := VoxelActivationQueue.new()
	q.enqueue(Vector3i(10, 1, 10), Vector3.FORWARD, false)
	q.enqueue(Vector3i(10, 1, 10), Vector3.FORWARD, true)
	q.enqueue(Vector3i(11, 1, 10), Vector3.FORWARD, false)
	_assert(q.size() == 2, "Queue must deduplicate identical coordinates")
	var first := q.pop_next()
	_assert(first["cell"] == Vector3i(10, 1, 10) and bool(first["is_direct"]), "Direct impact must be prioritized")

	# 9. Reset clears debris
	mgr.reset_all()
	_assert(mgr.active_debris.is_empty() and mgr.settled_debris.is_empty(), "reset_all must clear all debris")

	print("TEST_SUMMARY passed=%d failed=%d" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
