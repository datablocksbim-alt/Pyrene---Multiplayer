extends RefCounted
class_name VoxelChunkMesher

## PYR-VOXEL-001: Procedural ArrayMesh builder for a 16x16x16 chunk.
## Generates optimized mesh surfaces using face culling and optional greedy meshing.
## Vertices and indices are packed directly into PackedVector3Array / PackedInt32Array
## and committed via ArrayMesh.add_surface_from_arrays for maximum performance.

# Direction indices:
# 0: +Y (Top)
# 1: -Y (Bottom)
# 2: +Z (South)
# 3: -Z (North)
# 4: +X (East)
# 5: -X (West)

const ATLAS_GEN := preload("res://scripts/world/voxel/voxel_texture_atlas_generator.gd")

const FACE_NORMALS: Array[Vector3] = [
	Vector3(0, 1, 0),
	Vector3(0, -1, 0),
	Vector3(0, 0, 1),
	Vector3(0, 0, -1),
	Vector3(1, 0, 0),
	Vector3(-1, 0, 0),
]

const FACE_OFFSETS: Array[Vector3i] = [
	Vector3i(0, 1, 0),
	Vector3i(0, -1, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
]

# Quad corners for each face in standard Godot clockwise winding order (viewed from outside)
# Each quad is defined by 4 vertices relative to local cell min (0,0,0) to max (1,1,1).
static func _get_face_vertices(face_idx: int, min_p: Vector3, size: Vector3) -> Array[Vector3]:
	var x0 := min_p.x
	var y0 := min_p.y
	var z0 := min_p.z
	var x1 := min_p.x + size.x
	var y1 := min_p.y + size.y
	var z1 := min_p.z + size.z

	match face_idx:
		0: # +Y (Top): normal (0, 1, 0), CW from above
			return [
				Vector3(x0, y1, z0),
				Vector3(x1, y1, z0),
				Vector3(x1, y1, z1),
				Vector3(x0, y1, z1)
			]
		1: # -Y (Bottom): normal (0, -1, 0), CW from below
			return [
				Vector3(x0, y0, z1),
				Vector3(x1, y0, z1),
				Vector3(x1, y0, z0),
				Vector3(x0, y0, z0)
			]
		2: # +Z (South): normal (0, 0, 1), CW from +Z
			return [
				Vector3(x0, y0, z1),
				Vector3(x0, y1, z1),
				Vector3(x1, y1, z1),
				Vector3(x1, y0, z1)
			]
		3: # -Z (North): normal (0, 0, -1), CW from -Z
			return [
				Vector3(x1, y0, z0),
				Vector3(x1, y1, z0),
				Vector3(x0, y1, z0),
				Vector3(x0, y0, z0)
			]
		4: # +X (East): normal (1, 0, 0), CW from +X
			return [
				Vector3(x1, y0, z1),
				Vector3(x1, y1, z1),
				Vector3(x1, y1, z0),
				Vector3(x1, y0, z0)
			]
		5: # -X (West): normal (-1, 0, 0), CW from -X
			return [
				Vector3(x0, y0, z0),
				Vector3(x0, y1, z0),
				Vector3(x0, y1, z1),
				Vector3(x0, y0, z1)
			]
	return []

## Calculates per-face pixel-art UV coordinates for seamless Minecraft-style tiling.
## Each 25 cm voxel face maps to exactly 1.0 UV unit, scaling with greedy quad dimensions.
static func _calculate_face_uv(face_idx: int, vert: Vector3, min_p: Vector3, size: Vector3, cell_size: float) -> Vector2:
	var x0 := min_p.x
	var y1 := min_p.y + size.y
	var z0 := min_p.z
	var z1 := min_p.z + size.z
	match face_idx:
		0: # +Y (Top): X is horizontal (U), Z is vertical (V)
			return Vector2((vert.x - x0) / cell_size, (vert.z - z0) / cell_size)
		1: # -Y (Bottom): X is horizontal (U), Z is vertical (V)
			return Vector2((vert.x - x0) / cell_size, (vert.z - z0) / cell_size)
		2: # +Z (South): X is horizontal (U), Y is vertical (V inverted so top is 0)
			return Vector2((vert.x - x0) / cell_size, (y1 - vert.y) / cell_size)
		3: # -Z (North): X is horizontal (U), Y is vertical (V inverted so top is 0)
			return Vector2((vert.x - x0) / cell_size, (y1 - vert.y) / cell_size)
		4: # +X (East): Z is horizontal (U), Y is vertical (V inverted so top is 0)
			return Vector2((z1 - vert.z) / cell_size, (y1 - vert.y) / cell_size)
		5: # -X (West): Z is horizontal (U), Y is vertical (V inverted so top is 0)
			return Vector2((vert.z - z0) / cell_size, (y1 - vert.y) / cell_size)
	return Vector2.ZERO

static func vertex_ao_level(side1: bool, side2: bool, corner: bool) -> int:
	if side1 and side2:
		return 3
	return int(side1) + int(side2) + int(corner)

static func ao_level_to_brightness(level: int) -> float:
	const LUT: Array[float] = [1.0, 0.8, 0.65, 0.5]
	return LUT[clampi(level, 0, 3)]

static func _is_occluding_at(store: VoxelChunkStore, chunk_coord: Vector3i, chunk_data: PackedByteArray, local: Vector3i) -> bool:
	var m: int = 0
	if local.x >= 0 and local.x < 16 and local.y >= 0 and local.y < 16 and local.z >= 0 and local.z < 16:
		m = int(chunk_data[local.x + local.z * 16 + local.y * 256])
	elif store != null:
		m = store.get_material(VoxelChunkStore.chunk_local_to_grid(chunk_coord, local))
	return VoxelBlockTypes.is_opaque(m)

static func _compute_face_ao_key(store: VoxelChunkStore, chunk_coord: Vector3i, chunk_data: PackedByteArray, local: Vector3i, face_idx: int) -> int:
	var n_off := FACE_OFFSETS[face_idx]
	var axis := 1 if (face_idx < 2) else (2 if face_idx < 4 else 0)
	var a1 := (axis + 1) % 3
	var a2 := (axis + 2) % 3
	var base := Vector3(local)
	var f_verts := _get_face_vertices(face_idx, base, Vector3.ONE)
	var key := 0
	for vi in 4:
		var v := f_verts[vi] - (base + Vector3(0.5, 0.5, 0.5))
		var t1 := Vector3i.ZERO
		var t2 := Vector3i.ZERO
		t1[a1] = 1 if v[a1] > 0.0 else -1
		t2[a2] = 1 if v[a2] > 0.0 else -1
		var s1 := _is_occluding_at(store, chunk_coord, chunk_data, local + n_off + t1)
		var s2 := _is_occluding_at(store, chunk_coord, chunk_data, local + n_off + t2)
		var cr := false if (s1 and s2) else _is_occluding_at(store, chunk_coord, chunk_data, local + n_off + t1 + t2)
		var lvl := vertex_ao_level(s1, s2, cr)
		key |= (lvl << (vi * 2))
	return key

## Builds an ArrayMesh for the specified chunk using standard face culling.
## Surfaces are split by material to allow proper material assignment.
static func build_chunk_mesh(store: VoxelChunkStore, chunk_coord: Vector3i, greedy: bool = false) -> ArrayMesh:
	if store != null and store.chunk_counts.get(chunk_coord, 0) == 0:
		return null
	if greedy:
		return build_chunk_mesh_greedy(store, chunk_coord)
	return build_chunk_mesh_culled(store, chunk_coord)

## Standard face-culled mesher (1 quad = 2 triangles per exposed face)
static func build_chunk_mesh_culled(store: VoxelChunkStore, chunk_coord: Vector3i) -> ArrayMesh:
	if store != null and store.chunk_counts.get(chunk_coord, 0) == 0:
		return null
	var chunk_data := store.get_chunk_data(chunk_coord)
	if chunk_data.is_empty():
		return null

	# Material -> { "vertices": PackedVector3Array, "normals": PackedVector3Array, "indices": PackedInt32Array }
	var surfaces_data: Dictionary = {}
	var cell_size := VoxelChunkStore.CELL_SIZE

	for y in range(VoxelChunkStore.CHUNK_SIZE):
		var y_off: int = y * 256
		for z in range(VoxelChunkStore.CHUNK_SIZE):
			var z_off: int = z * 16
			for x in range(VoxelChunkStore.CHUNK_SIZE):
				var local := Vector3i(x, y, z)
				var idx: int = x + z_off + y_off
				var mat: int = int(chunk_data[idx])
				if mat == VoxelBlockTypes.AIR:
					continue

				var world_grid := VoxelChunkStore.chunk_local_to_grid(chunk_coord, local)

				# Check all 6 faces using direct chunk buffer lookups when within chunk bounds
				for f in range(6):
					var neighbor_mat: int = 0
					match f:
						0: # +Y
							neighbor_mat = int(chunk_data[idx + 256]) if y < 15 else store.get_material(world_grid + Vector3i.UP)
						1: # -Y
							neighbor_mat = int(chunk_data[idx - 256]) if y > 0 else store.get_material(world_grid + Vector3i.DOWN)
						2: # +Z
							neighbor_mat = int(chunk_data[idx + 16]) if z < 15 else store.get_material(world_grid + Vector3i.BACK)
						3: # -Z
							neighbor_mat = int(chunk_data[idx - 16]) if z > 0 else store.get_material(world_grid + Vector3i.FORWARD)
						4: # +X
							neighbor_mat = int(chunk_data[idx + 1]) if x < 15 else store.get_material(world_grid + Vector3i.RIGHT)
						5: # -X
							neighbor_mat = int(chunk_data[idx - 1]) if x > 0 else store.get_material(world_grid + Vector3i.LEFT)

					if VoxelBlockTypes.face_visible(mat, neighbor_mat):
						# Water, fire and light require their own transparent/emissive material
						# surface rather than being folded into the opaque atlas terrain.
						var surface_key := mat if mat in [VoxelBlockTypes.GLASS_TEST, VoxelBlockTypes.WATER, VoxelBlockTypes.FIRE, VoxelBlockTypes.LIGHT] else 0
						if not surfaces_data.has(surface_key):
							surfaces_data[surface_key] = {
								"vertices": PackedVector3Array(),
								"normals": PackedVector3Array(),
								"colors": PackedColorArray(),
								"uvs": PackedVector2Array(),
								"uv2": PackedVector2Array(),
								"indices": PackedInt32Array()
							}
						var s_data: Dictionary = surfaces_data[surface_key]
						var verts: PackedVector3Array = s_data["vertices"]
						var norms: PackedVector3Array = s_data["normals"]
						var cols: PackedColorArray = s_data["colors"]
						var uvs: PackedVector2Array = s_data["uvs"]
						var uv2: PackedVector2Array = s_data["uv2"]
						var indices: PackedInt32Array = s_data["indices"]
						var tile: Vector2i = ATLAS_GEN.TILE_COORDS.get(VoxelBlockTypes.material_name(mat), Vector2i.ZERO)

						var local_cell_min := Vector3(float(x), float(y), float(z)) * cell_size
						var face_verts := _get_face_vertices(f, local_cell_min, Vector3.ONE * cell_size)
						var norm: Vector3 = FACE_NORMALS[f]
						var v_start: int = verts.size()
						var ao_key := _compute_face_ao_key(store, chunk_coord, chunk_data, local, f)
						var ao_vals: Array[float] = [
							ao_level_to_brightness(ao_key & 3),
							ao_level_to_brightness((ao_key >> 2) & 3),
							ao_level_to_brightness((ao_key >> 4) & 3),
							ao_level_to_brightness((ao_key >> 6) & 3)
						]

						for vi in 4:
							var v := face_verts[vi]
							var ao_b := ao_vals[vi]
							verts.append(v)
							norms.append(norm)
							cols.append(Color(ao_b, ao_b, ao_b, 1.0))
							uvs.append(_calculate_face_uv(f, v, local_cell_min, Vector3.ONE * cell_size, cell_size))
							uv2.append(Vector2(tile))

						if ao_vals[0] + ao_vals[2] > ao_vals[1] + ao_vals[3]:
							indices.append(v_start + 1)
							indices.append(v_start + 2)
							indices.append(v_start + 3)
							indices.append(v_start + 1)
							indices.append(v_start + 3)
							indices.append(v_start)
						else:
							indices.append(v_start)
							indices.append(v_start + 1)
							indices.append(v_start + 2)
							indices.append(v_start)
							indices.append(v_start + 2)
							indices.append(v_start + 3)

	if surfaces_data.is_empty():
		return null

	var array_mesh := ArrayMesh.new()
	for mat in surfaces_data:
		var s_data: Dictionary = surfaces_data[mat]
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = s_data["vertices"]
		arrays[Mesh.ARRAY_NORMAL] = s_data["normals"]
		arrays[Mesh.ARRAY_COLOR] = s_data["colors"]
		arrays[Mesh.ARRAY_TEX_UV] = s_data["uvs"]
		arrays[Mesh.ARRAY_TEX_UV2] = s_data["uv2"]
		arrays[Mesh.ARRAY_INDEX] = s_data["indices"]

		var surf_idx := array_mesh.get_surface_count()
		array_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		array_mesh.surface_set_material(surf_idx, VoxelBlockTypes.get_atlas_material() if mat == 0 else VoxelBlockTypes.get_render_material(mat))

	return array_mesh

## 2D Greedy Meshing implementation per chunk slice.
## Merges adjacent coplanar faces of identical material into larger quads.
static func build_chunk_mesh_greedy(store: VoxelChunkStore, chunk_coord: Vector3i) -> ArrayMesh:
	if store != null and store.chunk_counts.get(chunk_coord, 0) == 0:
		return null
	var chunk_data := store.get_chunk_data(chunk_coord)
	if chunk_data.is_empty():
		return null

	var surfaces_data: Dictionary = {}
	var cell_size := VoxelChunkStore.CELL_SIZE
	var cs := VoxelChunkStore.CHUNK_SIZE

	var mask: Array[int] = []
	mask.resize(cs * cs)

	# 6 directions
	for d in range(6):
		var norm := FACE_NORMALS[d]
		var offset := FACE_OFFSETS[d]
		# Determine axes: u, v are slice plane, w is sweep normal axis
		# 0,1: Y normal (sweep Y, plane XZ)
		# 2,3: Z normal (sweep Z, plane XY)
		# 4,5: X normal (sweep X, plane YZ)
		var axis := 1 if (d < 2) else (2 if d < 4 else 0)
		var u_axis := (axis + 1) % 3
		var v_axis := (axis + 2) % 3

		for w in range(cs):
			# Mask for the slice: stores material of exposed face, or 0 (AIR) if hidden
			mask.fill(0)

			for v in range(cs):
				for u in range(cs):
					var local := Vector3i.ZERO
					local[axis] = w
					local[u_axis] = u
					local[v_axis] = v

					var idx := local.x + local.z * 16 + local.y * 256
					var mat: int = int(chunk_data[idx])
					if mat == VoxelBlockTypes.AIR:
						continue

					var n_local := local + offset
					var neighbor_mat: int = 0
					if n_local.x >= 0 and n_local.x < 16 and n_local.y >= 0 and n_local.y < 16 and n_local.z >= 0 and n_local.z < 16:
						neighbor_mat = int(chunk_data[n_local.x + n_local.z * 16 + n_local.y * 256])
					else:
						var world_grid := VoxelChunkStore.chunk_local_to_grid(chunk_coord, local)
						neighbor_mat = store.get_material(world_grid + offset)

					if VoxelBlockTypes.face_visible(mat, neighbor_mat):
						var ao_key := _compute_face_ao_key(store, chunk_coord, chunk_data, local, d)
						mask[u + v * cs] = mat | (ao_key << 8)

			# Greedily merge quads on this slice (only merging faces whose material and 4 AO values match)
			for v in range(cs):
				var u := 0
				while u < cs:
					var m_packed := mask[u + v * cs]
					if m_packed == 0:
						u += 1
						continue

					# Determine width along u
					var width := 1
					var mergeable := (m_packed >> 8) == 0
					if mergeable:
						while (u + width) < cs and mask[(u + width) + v * cs] == m_packed:
							width += 1

					# Determine height along v
					var height := 1
					var can_expand := mergeable
					while (v + height) < cs and can_expand:
						for k in range(width):
							if mask[(u + k) + (v + height) * cs] != m_packed:
								can_expand = false
								break
						if can_expand:
							height += 1

					# Clear the merged area in mask
					for dy in range(height):
						for dx in range(width):
							mask[(u + dx) + (v + dy) * cs] = 0

					var m := m_packed & 0xFF
					var ao_key := (m_packed >> 8) & 0xFF
					var ao_vals: Array[float] = [
						ao_level_to_brightness(ao_key & 3),
						ao_level_to_brightness((ao_key >> 2) & 3),
						ao_level_to_brightness((ao_key >> 4) & 3),
						ao_level_to_brightness((ao_key >> 6) & 3)
					]

					# Create merged quad
					var surface_key := m if m in [VoxelBlockTypes.GLASS_TEST, VoxelBlockTypes.WATER, VoxelBlockTypes.FIRE, VoxelBlockTypes.LIGHT] else 0
					if not surfaces_data.has(surface_key):
						surfaces_data[surface_key] = {
							"vertices": PackedVector3Array(),
							"normals": PackedVector3Array(),
							"colors": PackedColorArray(),
							"uvs": PackedVector2Array(),
							"uv2": PackedVector2Array(),
							"indices": PackedInt32Array()
						}
					var s_data: Dictionary = surfaces_data[surface_key]
					var verts: PackedVector3Array = s_data["vertices"]
					var norms: PackedVector3Array = s_data["normals"]
					var cols: PackedColorArray = s_data["colors"]
					var uvs: PackedVector2Array = s_data["uvs"]
					var uv2: PackedVector2Array = s_data["uv2"]
					var indices: PackedInt32Array = s_data["indices"]
					var tile: Vector2i = ATLAS_GEN.TILE_COORDS.get(VoxelBlockTypes.material_name(m), Vector2i.ZERO)

					var min_p := Vector3.ZERO
					min_p[axis] = float(w) * cell_size
					min_p[u_axis] = float(u) * cell_size
					min_p[v_axis] = float(v) * cell_size

					var quad_size := Vector3.ZERO
					quad_size[axis] = cell_size
					quad_size[u_axis] = float(width) * cell_size
					quad_size[v_axis] = float(height) * cell_size

					var face_verts := _get_face_vertices(d, min_p, quad_size)
					var v_start: int = verts.size()

					for vi in 4:
						var vert := face_verts[vi]
						var ao_b := ao_vals[vi]
						verts.append(vert)
						norms.append(norm)
						cols.append(Color(ao_b, ao_b, ao_b, 1.0))
						uvs.append(_calculate_face_uv(d, vert, min_p, quad_size, cell_size))
						uv2.append(Vector2(tile))

					if ao_vals[0] + ao_vals[2] > ao_vals[1] + ao_vals[3]:
						indices.append(v_start + 1)
						indices.append(v_start + 2)
						indices.append(v_start + 3)
						indices.append(v_start + 1)
						indices.append(v_start + 3)
						indices.append(v_start)
					else:
						indices.append(v_start)
						indices.append(v_start + 1)
						indices.append(v_start + 2)
						indices.append(v_start)
						indices.append(v_start + 2)
						indices.append(v_start + 3)

					u += width

	if surfaces_data.is_empty():
		return null

	var array_mesh := ArrayMesh.new()
	for mat in surfaces_data:
		var s_data: Dictionary = surfaces_data[mat]
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = s_data["vertices"]
		arrays[Mesh.ARRAY_NORMAL] = s_data["normals"]
		arrays[Mesh.ARRAY_COLOR] = s_data["colors"]
		arrays[Mesh.ARRAY_TEX_UV] = s_data["uvs"]
		arrays[Mesh.ARRAY_TEX_UV2] = s_data["uv2"]
		arrays[Mesh.ARRAY_INDEX] = s_data["indices"]

		var surf_idx := array_mesh.get_surface_count()
		array_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		array_mesh.surface_set_material(surf_idx, VoxelBlockTypes.get_atlas_material() if mat == 0 else VoxelBlockTypes.get_render_material(mat))

	return array_mesh

## Builds a list of merged BoxShape3D collision shapes for a chunk.
## Using solid box shapes maintains physical solidity for characters and
## accurate shape collision intersection testing in Jolt physics.
static func build_chunk_collision_shapes(store: VoxelChunkStore, chunk_coord: Vector3i) -> Array[Dictionary]:
	var shapes: Array[Dictionary] = []
	if store != null and store.chunk_counts.get(chunk_coord, 0) == 0:
		return shapes
	var chunk_data := store.get_chunk_data(chunk_coord)
	if chunk_data.is_empty():
		return shapes

	var cs := VoxelChunkStore.CHUNK_SIZE
	var cell_size := VoxelChunkStore.CELL_SIZE

	# 3D greedy box merger:
	# Occupied flag buffer for chunk
	var visited: Array[bool] = []
	visited.resize(cs * cs * cs)
	visited.fill(false)

	for y in range(cs):
		for z in range(cs):
			for x in range(cs):
				var idx := VoxelChunkStore.local_index(Vector3i(x, y, z))
				if visited[idx] or chunk_data[idx] == VoxelBlockTypes.AIR:
					continue

				# Grow along X
				var dx := 1
				while (x + dx) < cs:
					var n_idx := VoxelChunkStore.local_index(Vector3i(x + dx, y, z))
					if visited[n_idx] or chunk_data[n_idx] == VoxelBlockTypes.AIR:
						break
					dx += 1

				# Grow along Z
				var dz := 1
				var can_z := true
				while (z + dz) < cs and can_z:
					for ix in range(dx):
						var n_idx := VoxelChunkStore.local_index(Vector3i(x + ix, y, z + dz))
						if visited[n_idx] or chunk_data[n_idx] == VoxelBlockTypes.AIR:
							can_z = false
							break
					if can_z:
						dz += 1

				# Grow along Y
				var dy := 1
				var can_y := true
				while (y + dy) < cs and can_y:
					for iz in range(dz):
						for ix in range(dx):
							var n_idx := VoxelChunkStore.local_index(Vector3i(x + ix, y + dy, z + iz))
							if visited[n_idx] or chunk_data[n_idx] == VoxelBlockTypes.AIR:
								can_y = false
								break
						if not can_y:
							break
					if can_y:
						dy += 1

				# Mark visited
				for iy in range(dy):
					for iz in range(dz):
						for ix in range(dx):
							visited[VoxelChunkStore.local_index(Vector3i(x + ix, y + iy, z + iz))] = true

				var box := BoxShape3D.new()
				box.size = Vector3(float(dx) * cell_size, float(dy) * cell_size, float(dz) * cell_size)
				var center := Vector3(
					(float(x) + float(dx) * 0.5) * cell_size,
					(float(y) + float(dy) * 0.5) * cell_size,
					(float(z) + float(dz) * 0.5) * cell_size
				)
				shapes.append({
					"shape": box,
					"position": center
				})

	return shapes
