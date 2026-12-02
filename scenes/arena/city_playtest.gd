extends "res://scenes/arena/hybrid_test_arena.gd"

## Dense Post-Robot-War 4-Zone City Layout matching the concept render:
## - Tight 8m urban asphalt streets (x = ±13.5, z = ±13.5) around a 19m x 19m Central Plaza
## - 19 real-scale 2-, 3-, and 4-story concrete apartment blocks lining both sides of streets & 3m alleys
## - Colossal Rusted Robot Head in the shattered central crater + 7 giant fallen war mechs (robot_002)
##   and 3 severed robot heads slumped against buildings and collapsed across streets as hard cover
## - NW Market (8 colorful stalls), NE Garrison (walls, stacked containers, 2 watchtowers, barracks),
##   SW Dense Residential, SE Fountain Square

@export var buildings: Array[Vector3] = [
	# North-Center & South-Center Urban Canyon Blocks (framing the central plaza)
	Vector3(-6, 0, -31), Vector3(-6, 0, -46),
	Vector3(-6, 0, 19), Vector3(-6, 0, 34),
	# West-Center & East-Center Street-Front Blocks
	Vector3(-31, 0, -6), Vector3(-46, 0, -6),
	Vector3(19, 0, -6), Vector3(34, 0, -6),
	# Zone 1: NW Market District L-Block
	Vector3(-31, 0, -46), Vector3(-46, 0, -31), Vector3(-46, 0, -46),
	# Zone 2: NE Garrison Command Barracks
	Vector3(38, 0, -34),
	# Zone 3: SW Dense Residential 4-Block Cluster
	Vector3(-31, 0, 19), Vector3(-46, 0, 19), Vector3(-31, 0, 34), Vector3(-46, 0, 34),
	# Zone 4: SE Fountain Square Perimeter Apartments
	Vector3(43, 0, 19), Vector3(43, 0, 34), Vector3(24, 0, 43),
]

@export var building_storeys: Array[int] = [
	4, 3, 2, 3,
	3, 2, 4, 3,
	3, 2, 4,
	2,
	3, 4, 2, 3,
	3, 4, 2,
]

static var _shared_robot_box: BoxShape3D = null
static var _shared_head_box: BoxShape3D = null

func _setup_desert_terrain_3d() -> void:
	terrain_system = DusthavenTerrainSystem.new()
	terrain_system.name = "DusthavenTerrainSystem"
	# Keep outer sandstone horizon mesas while depressing the entire 124m x 124m city basin below asphalt roads
	terrain_system.flat_town_y = -0.10
	terrain_system.basin_half_x = 62.0
	terrain_system.basin_half_z = 62.0
	add_child(terrain_system)
	terrain_system.setup_desert_terrain()

func _build_compact_arena() -> void:
	# Configure 12 Hidden Egg locations inside rooms, alleys, and risky zones across the 4-zone city
	_hidden_egg_spots = [
		Vector3(-28.0, 0.72, -42.0), # NW Market Apartment ground room
		Vector3(41.0, 0.72, -30.0),  # NE Garrison Barracks ground room
		Vector3(-28.0, 3.72, 23.0),  # SW Residential 2nd-floor room
		Vector3(46.0, 0.72, 23.0),   # SE Plaza Apartment ground room
		Vector3(-3.0, 3.72, -27.0),  # North-Center 4-story Tower 2nd-floor room
		Vector3(-42.0, 0.72, -26.0), # NW Market West Building
		Vector3(-42.0, 0.72, 24.0),  # SW Residential West Building
		Vector3(27.0, 0.72, 46.0),   # SE South Apartment
		Vector3(-3.0, 0.72, 23.0),   # South-Center Building
		Vector3(22.0, 0.72, -3.0),   # East-Center Building
		Vector3(-27.0, 0.72, -3.0),  # West-Center Building
		Vector3(-5.0, 0.72, -8.4),   # Risky: Near Sentry Turret
	]
	# Configure 5 open Goal markers (clear of all buildings and giant robot wrecks)
	_custom_goal_coords = [
		Vector3(27.0, 0.28, -36.0),  # Goal A: NE Garrison Courtyard
		Vector3(-25.0, 0.28, -24.0), # Goal B: NW Market Square
		Vector3(25.0, 0.28, 25.0),   # Goal C: SE Fountain Plaza
		Vector3(-13.5, 0.22, 27.0),  # Goal D: SW Residential Street Intersection
		Vector3(0.0, 0.22, -13.5),   # Goal E: Central Crossroads facing Colossus Head
	]

	var terrain: Node3D = load("res://assets/terrain/city_terrain.glb").instantiate()
	terrain.position.y = -0.50
	add_child(terrain)
	for mesh in terrain.find_children("*", "MeshInstance3D", true, false):
		(mesh as MeshInstance3D).create_trimesh_collision()
		for body in mesh.get_children():
			if body is StaticBody3D:
				body.collision_layer = 2

	var asphalt := Color("33383d")
	var line_col := Color("d8ccb4")
	var sidewalk := Color("9a9c95")
	var dark_crater := Color("424440")

	# 1. Full Urban Base & Tight 8m Asphalt Street Grid (x = ±13.5, z = ±13.5)
	_surface(Vector3(0, 0.02, 0), Vector3(116, 0.08, 116), Color("5d5f59"))
	_surface(Vector3(0, 0.06, -13.5), Vector3(114, 0.06, 8.0), asphalt)
	_surface(Vector3(0, 0.06, 13.5), Vector3(114, 0.06, 8.0), asphalt)
	_surface(Vector3(-13.5, 0.06, 0), Vector3(8.0, 0.06, 114), asphalt)
	_surface(Vector3(13.5, 0.06, 0), Vector3(8.0, 0.06, 114), asphalt)

	# Dashed road lane markings
	for d in range(-50, 54, 6):
		_surface(Vector3(d, 0.095, -13.5), Vector3(2.2, 0.015, 0.15), line_col)
		_surface(Vector3(d, 0.095, 13.5), Vector3(2.2, 0.015, 0.15), line_col)
		_surface(Vector3(-13.5, 0.095, d), Vector3(0.15, 0.015, 2.2), line_col)
		_surface(Vector3(13.5, 0.095, d), Vector3(0.15, 0.015, 2.2), line_col)

	# 2. Central Plaza (19m x 19m raised sidewalk + shattered crater slabs)
	_surface(Vector3(0, 0.14, 0), Vector3(19.0, 0.18, 19.0), sidewalk)
	_surface(Vector3(0, 0.235, -1.0), Vector3(11.5, 0.04, 11.5), dark_crater)
	for i in range(8):
		var ang: float = (TAU * float(i)) / 8.0
		var cpos := Vector3(cos(ang) * 4.8, 0.34, -1.0 + sin(ang) * 4.8)
		var slab := _surface(cpos, Vector3(2.4, 0.22, 1.6), Color("70726c"))
		slab.rotation_degrees = Vector3(-14.0 * cos(ang), rad_to_deg(-ang), 14.0 * sin(ang))

	# 3. Concrete Sidewalk Blocks under all 4 Zones & Center Strips
	_surface(Vector3(-35, 0.10, -35), Vector3(35, 0.14, 35), sidewalk)       # NW Market
	_surface(Vector3(35, 0.10, -35), Vector3(35, 0.14, 35), Color("7f7e74")) # NE Garrison
	_surface(Vector3(-35, 0.10, 35), Vector3(35, 0.14, 35), sidewalk)        # SW Residential
	_surface(Vector3(35, 0.10, 35), Vector3(35, 0.14, 35), Color("a6a7a0"))  # SE Plaza
	_surface(Vector3(0, 0.10, -35), Vector3(18, 0.14, 35), sidewalk)         # N-Center
	_surface(Vector3(0, 0.10, 35), Vector3(18, 0.14, 35), sidewalk)          # S-Center
	_surface(Vector3(-35, 0.10, 0), Vector3(35, 0.14, 18), sidewalk)         # W-Center
	_surface(Vector3(35, 0.10, 0), Vector3(35, 0.14, 18), sidewalk)          # E-Center

	# 4. 19 Dense Voxel Apartment Buildings (2, 3, and 4 storeys + parapet roofs)
	for i in range(buildings.size()):
		var origin: Vector3 = buildings[i]
		var storeys: int = building_storeys[i] if i < building_storeys.size() else 3
		_surface(origin + Vector3(6, 0.12, 6), Vector3(12.8, 0.16, 12.8), Color("8d8f88"))
		_build_apartment(origin, storeys)

	# 5. Zone Architecture & Street Lamps
	_build_nw_market_stalls()
	_build_ne_garrison()
	_build_se_plaza_fountain()
	_build_streetlights()

	chunk_renderer.update_all_chunks()

func _build_nw_market_stalls() -> void:
	var awning_colors: Array[Color] = [
		Color("b83a34"), Color("32689c"), Color("c87638"), Color("6f4885"),
		Color("2e8a8a"), Color("b84444"), Color("c28e36"), Color("3c6e54"),
	]
	var stall_positions: Array[Vector3] = [
		Vector3(-20.5, 0.17, -20.5), Vector3(-25.2, 0.17, -20.5), Vector3(-29.9, 0.17, -20.5), Vector3(-20.5, 0.17, -26.5),
		Vector3(-20.5, 0.17, -32.5), Vector3(-25.2, 0.17, -32.5), Vector3(-29.9, 0.17, -32.5), Vector3(-29.9, 0.17, -26.5),
	]
	for i in range(stall_positions.size()):
		var p: Vector3 = stall_positions[i]
		_surface(p + Vector3(0, 0.52, 0), Vector3(3.2, 0.96, 1.7), Color("7a5838"))
		for ox in [-1.45, 1.45]:
			for oz in [-0.70, 0.70]:
				_surface(p + Vector3(ox, 1.40, oz), Vector3(0.13, 2.6, 0.13), Color("59412a"))
		var canopy := _surface(p + Vector3(0, 2.75, 0), Vector3(3.6, 0.10, 2.2), awning_colors[i % awning_colors.size()])
		canopy.rotation_degrees.x = 12.0
		_surface(p + Vector3(1.9, 0.38, 0.2), Vector3(0.75, 0.75, 0.75), Color("8c6942"))

func _build_ne_garrison() -> void:
	var wall_col := Color("8d8b80")
	var olive := Color("4e5b3c")
	var dark_olive := Color("3e4930")
	var tan_cont := Color("9c8b68")
	var sandbag := Color("b4a37d")

	# Tight Garrison Perimeter Walls right along the street edge (x=18.5, z=-18.5) with gate gaps
	_surface(Vector3(24.5, 1.5, -18.5), Vector3(11.0, 2.8, 0.6), wall_col)
	_surface(Vector3(43.5, 1.5, -18.5), Vector3(15.0, 2.8, 0.6), wall_col)
	_surface(Vector3(18.5, 1.5, -24.5), Vector3(0.6, 2.8, 11.0), wall_col)
	_surface(Vector3(18.5, 1.5, -43.5), Vector3(0.6, 2.8, 15.0), wall_col)
	_surface(Vector3(51.5, 1.5, -35.0), Vector3(0.6, 2.8, 33.0), wall_col)
	_surface(Vector3(35.0, 1.5, -51.5), Vector3(33.0, 2.8, 0.6), wall_col)

	# Shipping Containers (including 2-high stack!)
	_surface(Vector3(26, 1.55, -46), Vector3(6.5, 2.7, 2.6), olive)
	_surface(Vector3(26, 4.25, -46), Vector3(6.5, 2.7, 2.6), tan_cont)
	_surface(Vector3(36, 1.55, -46), Vector3(6.5, 2.7, 2.6), dark_olive)
	_surface(Vector3(46, 1.55, -44), Vector3(2.6, 2.7, 6.5), olive)
	_surface(Vector3(33, 1.55, -23), Vector3(6.0, 2.7, 2.5), dark_olive)

	# Hesco / Sandbag Bunkers
	_surface(Vector3(24, 0.85, -27), Vector3(4.6, 1.4, 0.8), sandbag)
	_surface(Vector3(21.8, 0.85, -29.2), Vector3(0.8, 1.4, 4.6), sandbag)
	_surface(Vector3(33, 0.85, -39), Vector3(4.2, 1.4, 0.8), sandbag)

	# 2 Guard Watchtowers
	for wt_pos in [Vector3(48.0, 0.0, -48.0), Vector3(21.5, 0.0, -48.0)]:
		for ox in [-1.3, 1.3]:
			for oz in [-1.3, 1.3]:
				_surface(wt_pos + Vector3(ox, 3.1, oz), Vector3(0.26, 6.0, 0.26), Color("5e4b38"))
		_surface(wt_pos + Vector3(0, 5.9, 0), Vector3(3.4, 0.25, 3.4), Color("6e5a44"))
		_surface(wt_pos + Vector3(0, 8.3, 0), Vector3(3.8, 0.25, 3.8), Color("4f463d"))

func _build_se_plaza_fountain() -> void:
	var cx: float = 29.5
	var cz: float = 29.5
	var stone := Color("9e9d95")
	var grass := Color("4f7438")
	var bench := Color("6e5236")

	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			_surface(Vector3(cx + sx * 6.8, 0.45, cz + sz * 6.8), Vector3(4.6, 0.70, 4.6), stone)
			_surface(Vector3(cx + sx * 6.8, 0.78, cz + sz * 6.8), Vector3(3.8, 0.14, 3.8), grass)

	_surface(Vector3(cx, 0.45, cz - 6.8), Vector3(3.0, 0.50, 0.8), bench)
	_surface(Vector3(cx, 0.45, cz + 6.8), Vector3(3.0, 0.50, 0.8), bench)
	_surface(Vector3(cx - 6.8, 0.45, cz), Vector3(0.8, 0.50, 3.0), bench)
	_surface(Vector3(cx + 6.8, 0.45, cz), Vector3(0.8, 0.50, 3.0), bench)

	_surface(Vector3(cx, 0.48, cz), Vector3(4.4, 0.72, 4.4), stone)
	_surface(Vector3(cx, 0.82, cz), Vector3(3.6, 0.12, 3.6), Color("3a6e7d"))
	_surface(Vector3(cx, 1.45, cz), Vector3(1.1, 1.5, 1.1), stone)
	_surface(Vector3(cx, 2.25, cz), Vector3(2.0, 0.25, 2.0), stone)

func _build_streetlights() -> void:
	var pole_col := Color("3e4246")
	var lamp_pts: Array[Vector3] = [
		Vector3(-9.2, 0, -9.2), Vector3(9.2, 0, -9.2), Vector3(-9.2, 0, 9.2), Vector3(9.2, 0, 9.2),
		Vector3(-18.2, 0, -18.2), Vector3(18.2, 0, -18.2), Vector3(-18.2, 0, 18.2), Vector3(18.2, 0, 18.2),
	]
	for lp in lamp_pts:
		_surface(lp + Vector3(0, 2.8, 0), Vector3(0.16, 5.4, 0.16), pole_col)
		_surface(lp + Vector3(0, 5.45, 0), Vector3(0.85, 0.14, 0.32), pole_col)

func _build_apartment(origin: Vector3, storeys: int = 3) -> void:
	var base := VoxelChunkStore.world_to_grid(origin)
	var roof_y: int = storeys * 12
	var max_y: int = roof_y + 4 # +3 voxels (0.75m) rooftop parapet wall!
	for y in range(max_y):
		var is_parapet: bool = y > roof_y
		for x in range(48):
			for z in range(48):
				var edge := x == 0 or x == 47 or z == 0 or z == 47
				if is_parapet:
					if edge:
						_set_voxel(base + Vector3i(x, y, z), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
					continue
				var slab := y % 12 == 0
				var stairwell := x >= 34 and x <= 43 and z >= 4 and z <= 33
				var window := y % 12 >= 5 and y % 12 <= 9 and ((z % 12 >= 3 and z % 12 <= 8) if x == 0 or x == 47 else (x % 12 >= 3 and x % 12 <= 8))
				# 4-way ground-floor doorways (2.5m clear height) so every street & alley connects through interiors
				var door := y >= 1 and y <= 10 and (
					((z == 0 or z == 47) and x >= 18 and x <= 25)
					or ((x == 0 or x == 47) and z >= 18 and z <= 25)
				)
				var room_wall := (x == 22 and z >= 1 and z <= 32) and not (z >= 14 and z <= 20 and y % 12 >= 1 and y % 12 <= 10)
				if (slab and (y == 0 or not stairwell)) or (edge and not window and not door) or room_wall:
					_set_voxel(base + Vector3i(x, y, z), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	# Accessible 25 cm rise / 50 cm tread stairs up to every floor + rooftop
	for floor_index in range(storeys):
		for step in range(12):
			for x in range(35, 43):
				for z in range(6 + step * 2, 8 + step * 2):
					_set_voxel(base + Vector3i(x, floor_index * 12 + step + 1, z), VoxelBlockTypes.STONE, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)

func _surface(pos: Vector3, dimensions: Vector3, color: Color) -> StaticBody3D:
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
	return body

func _spawn_robot_wreck(scene: PackedScene, wreck_name: String, pos: Vector3, rot_deg: Vector3, uniform_scale: float, is_head: bool) -> void:
	if scene == null:
		return
	var inst := scene.instantiate() as Node3D
	if inst == null:
		return
	inst.name = wreck_name
	inst.position = pos
	inst.rotation_degrees = rot_deg
	inst.scale = Vector3.ONE * uniform_scale
	add_child(inst)

	# Fast, snag-free proxy StaticBody3D matching exact GLB bounds (avoids 648k-vert trimesh stalls)
	var col_body := StaticBody3D.new()
	col_body.collision_layer = 2
	col_body.set_meta(&"surface_type", &"metal")
	var col_shape := CollisionShape3D.new()
	if is_head:
		if _shared_head_box == null:
			_shared_head_box = BoxShape3D.new()
			_shared_head_box.size = Vector3(1.12, 1.85, 1.02)
		col_shape.shape = _shared_head_box
	else:
		if _shared_robot_box == null:
			_shared_robot_box = BoxShape3D.new()
			_shared_robot_box.size = Vector3(1.10, 1.92, 0.72)
		col_shape.shape = _shared_robot_box
	col_body.add_child(col_shape)
	inst.add_child(col_body)

func _build_semi_realistic_props() -> void:
	# Abandoned cars & street trees framing the dense streets & plazas
	_spawn_car_prop(Vector3(-13.5, 0.14, -5.5), 90)
	_spawn_car_prop(Vector3(-24.0, 0.14, 13.5), 12)
	_spawn_car_prop(Vector3(13.5, 0.14, 6.0), -85)
	_spawn_car_prop(Vector3(31.0, 0.14, -13.5), 175)

	_spawn_tree_prop(Vector3(-18.2, 0.18, 9.2), 1.05)
	_spawn_tree_prop(Vector3(-18.2, 0.18, 32.5), 1.15)
	_spawn_tree_prop(Vector3(22.7, 0.85, 22.7), 0.95)
	_spawn_tree_prop(Vector3(36.3, 0.85, 36.3), 1.05)
	_spawn_tree_prop(Vector3(9.2, 0.18, -22.0), 1.0)

	_spawn_desert_barrel_cluster(Vector3(-8.2, 0.24, 7.8))
	_spawn_desert_barrel_cluster(Vector3(8.2, 0.24, -7.8))
	_spawn_desert_barrel_cluster(Vector3(-19.5, 0.24, -36.0))
	_spawn_desert_barrel_cluster(Vector3(22.0, 0.24, -22.0))

	var head_scene: PackedScene = load("res://assets/props/rusted_head_final.glb") as PackedScene
	var robot_scene: PackedScene = load("res://assets/props/robot_002_pyrene_poc.glb") as PackedScene

	# 1. Central Plaza Colossus Head (upright, tilted ~24° out of the impact crater)
	_spawn_robot_wreck(head_scene, "CentralColossusHead", Vector3(0.0, 2.9, -1.2), Vector3(-12.0, -35.0, -24.0), 7.2, true)

	# 2. Seven Giant Fallen War Mechs (robot_002) scattered from the Robot War
	# - Slumped upright against SW Residential corner building (matches concept bottom-left)
	_spawn_robot_wreck(robot_scene, "FallenMech_SW_Slumped", Vector3(-18.2, 3.2, 18.2), Vector3(-28.0, 135.0, 8.0), 6.2, false)
	# - Collapsed across the North-West Ring Street as massive street cover
	_spawn_robot_wreck(robot_scene, "FallenMech_NorthStreet", Vector3(-13.5, 1.35, -24.0), Vector3(84.0, 32.0, -15.0), 6.4, false)
	# - Crashed face-down outside NE Garrison gate
	_spawn_robot_wreck(robot_scene, "FallenMech_NEGarrison", Vector3(14.5, 1.25, -23.5), Vector3(-80.0, -48.0, 14.0), 6.0, false)
	# - Lying sideways along the East Ring Avenue
	_spawn_robot_wreck(robot_scene, "FallenMech_EastAvenue", Vector3(26.5, 1.35, 13.5), Vector3(86.0, -75.0, 10.0), 6.2, false)
	# - Half-buried beside NW Market stalls
	_spawn_robot_wreck(robot_scene, "FallenMech_NWMarket", Vector3(-23.5, 1.35, -13.5), Vector3(-76.0, 110.0, -20.0), 5.8, false)
	# - Leaning against SE Fountain Square apartment wall
	_spawn_robot_wreck(robot_scene, "FallenMech_SEPlaza", Vector3(41.8, 3.0, 26.5), Vector3(-32.0, -90.0, -12.0), 5.8, false)
	# - Collapsed war frame in the South Avenue canyon
	_spawn_robot_wreck(robot_scene, "FallenMech_SouthCanyon", Vector3(13.5, 1.30, 32.0), Vector3(85.0, 155.0, 12.0), 5.8, false)

	# 3. Three Severed Half-Buried Robot Heads in Alleys & Courtyards
	_spawn_robot_wreck(head_scene, "SeveredHead_NWAlley", Vector3(-34.0, 1.15, -18.5), Vector3(15.0, 45.0, 32.0), 3.5, true)
	_spawn_robot_wreck(head_scene, "SeveredHead_NEGarrison", Vector3(31.5, 1.15, -31.0), Vector3(-18.0, -120.0, -28.0), 3.6, true)
	_spawn_robot_wreck(head_scene, "SeveredHead_SWAlley", Vector3(-30.0, 1.10, 32.5), Vector3(22.0, 80.0, -35.0), 3.4, true)

func _spawn_range_dummies() -> void:
	pass
