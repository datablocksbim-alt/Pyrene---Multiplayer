extends "res://scenes/arena/hybrid_test_arena.gd"

## Dimensions are metres. Edit building origins and storeys here.
@export var buildings: Array[Vector3] = [Vector3(-24, 0, -18), Vector3(12, 0, -18), Vector3(-24, 0, 14)]

func _build_compact_arena() -> void:
	var terrain: Node3D = load("res://assets/terrain/city_terrain.glb").instantiate()
	add_child(terrain)
	for mesh in terrain.find_children("*", "MeshInstance3D", true, false):
		(mesh as MeshInstance3D).create_trimesh_collision()
		for body in mesh.get_children():
			if body is StaticBody3D:
				body.collision_layer = 2
	_surface(Vector3(0, 0.015, 0), Vector3(12, 0.03, 92), Color("30363a"))
	_surface(Vector3(0, 0.02, 6), Vector3(88, 0.04, 10), Color("34393b"))
	for z in range(-42, 44, 6):
		_surface(Vector3(0, 0.045, z), Vector3(0.13, 0.02, 2.5), Color("d9ccb0"))
	for origin in buildings:
		_surface(origin + Vector3(6, 0.08, 6), Vector3(15, 0.16, 15), Color("8f9189"))
		_build_apartment(origin)
	chunk_renderer.update_all_chunks()

func _build_apartment(origin: Vector3) -> void:
	var base := VoxelChunkStore.world_to_grid(origin)
	for y in range(37):
		for x in range(48):
			for z in range(48):
				var slab := y % 12 == 0
				var edge := x == 0 or x == 47 or z == 0 or z == 47
				var stairwell := x >= 34 and x <= 43 and z >= 4 and z <= 33
				var window := y % 12 >= 5 and y % 12 <= 9 and ((z % 12 >= 3 and z % 12 <= 8) if x == 0 or x == 47 else (x % 12 >= 3 and x % 12 <= 8))
				var door := z == 47 and x >= 20 and x <= 25 and y >= 1 and y <= 9
				if (slab and (y == 0 or not stairwell)) or (edge and not window and not door):
					_set_voxel(base + Vector3i(x, y, z), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	# Broad, shallow voxel steps. Each rise is 25 cm over a 50 cm tread.
	for floor_index in range(3):
		for step in range(12):
			for x in range(35, 43):
				for z in range(6 + step * 2, 8 + step * 2):
					_set_voxel(base + Vector3i(x, floor_index * 12 + step + 1, z), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)

func _surface(pos: Vector3, dimensions: Vector3, color: Color) -> void:
	var body := StaticBody3D.new()
	body.position = pos
	body.collision_layer = 2
	var mesh := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = dimensions
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.95
	box.material = material
	mesh.mesh = box
	body.add_child(mesh)
	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = dimensions
	collision.shape = shape
	body.add_child(collision)
	add_child(body)

func _build_semi_realistic_props() -> void:
	_spawn_car_prop(Vector3(4, 0.1, -9), 0)
	_spawn_car_prop(Vector3(-4, 0.1, 23), 180)

func _spawn_range_dummies() -> void:
	pass
