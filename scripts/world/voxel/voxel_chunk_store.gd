extends RefCounted
class_name VoxelChunkStore

## PYR-VOXEL-001: chunked block index on Pyrene's 25 cm grid.
## Pure data (no nodes). Holds, per 16x16x16 chunk, one material byte per cell and,
## globally, grid -> block_id and block_id -> grid maps so that meshing several
## blocks together never loses their logical identity.
##
## Coordinate conventions
##   grid g       : integer cell coordinate. A block whose bottom-centre anchor is
##                  at world (x, y, z) has g = round((x, y, z) / 0.25).
##   cell bounds  : min corner = g * 0.25 + GRID_ORIGIN, size 0.25.
##   chunk c      : g >> 4 (arithmetic shift == floor division, valid for negatives)
##   local l      : g & 15

const CHUNK_SIZE: int = 16
const CHUNK_SHIFT: int = 4
const CHUNK_MASK: int = 15
const CHUNK_VOLUME: int = 4096
const CELL_SIZE: float = 0.25
const GRID_ORIGIN := Vector3(-0.125, 0.0, -0.125)
const ALIGN_TOLERANCE: float = 0.01

const NEIGHBOR_OFFSETS: Array[Vector3i] = [
	Vector3i(1, 0, 0), Vector3i(-1, 0, 0),
	Vector3i(0, 1, 0), Vector3i(0, -1, 0),
	Vector3i(0, 0, 1), Vector3i(0, 0, -1),
]

## chunk Vector3i -> PackedByteArray(4096) of materials
var chunks: Dictionary = {}
## chunk Vector3i -> int (non-air cells)
var chunk_counts: Dictionary = {}
## grid Vector3i -> String block_id
var block_ids: Dictionary = {}
## String block_id -> grid Vector3i
var id_to_grid: Dictionary = {}
## Immutable baked terrain; saves contain only changes relative to this data.
var base_chunks: Dictionary = {}
var base_chunk_counts: Dictionary = {}
var edited_cells: Dictionary = {}
## A streamed world loads the source districts for saved edits before replay.
var base_world_id := "pyrene_island_v1"
var prepare_saved_edits: Callable

# Effective mesh-data revisions also invalidate border-dependent neighbors.
var _render_versions: Dictionary = {}
var _revision_serial := 0

func get_render_version(coord: Vector3i) -> int:
	return int(_render_versions.get(coord, 0))

func _bump_render_versions(affected: Array[Vector3i]) -> void:
	_revision_serial += 1
	for coord in affected: _render_versions[coord] = _revision_serial

func mark_chunk_data_changed(coord: Vector3i) -> void:
	var affected: Array[Vector3i] = [coord]
	for offset in NEIGHBOR_OFFSETS: affected.append(coord + offset)
	_bump_render_versions(affected)

signal chunk_created(chunk: Vector3i)
signal chunk_removed(chunk: Vector3i)

# ---------------------------------------------------------------- coordinates

static func anchor_to_grid(anchor: Vector3) -> Vector3i:
	return Vector3i(roundi(anchor.x / CELL_SIZE), roundi(anchor.y / CELL_SIZE), roundi(anchor.z / CELL_SIZE))

static func grid_to_anchor(g: Vector3i) -> Vector3:
	return Vector3(float(g.x) * CELL_SIZE, float(g.y) * CELL_SIZE, float(g.z) * CELL_SIZE)

static func grid_to_cell_min(g: Vector3i) -> Vector3:
	return Vector3(float(g.x), float(g.y), float(g.z)) * CELL_SIZE + GRID_ORIGIN

static func grid_to_cell_center(g: Vector3i) -> Vector3:
	return grid_to_cell_min(g) + Vector3.ONE * (CELL_SIZE * 0.5)

## Maps an arbitrary world point (e.g. a point strictly inside a cell) to its cell.
static func world_to_grid(world_pos: Vector3) -> Vector3i:
	var p := (world_pos - GRID_ORIGIN) / CELL_SIZE
	return Vector3i(floori(p.x), floori(p.y), floori(p.z))

## Resolves the cell hit by a ray: step slightly into the surface along -normal.
static func hit_to_grid(hit_position: Vector3, hit_normal: Vector3) -> Vector3i:
	return world_to_grid(hit_position - hit_normal.normalized() * (CELL_SIZE * 0.05))

static func is_anchor_grid_aligned(anchor: Vector3) -> bool:
	var snapped := grid_to_anchor(anchor_to_grid(anchor))
	return absf(snapped.x - anchor.x) <= ALIGN_TOLERANCE and absf(snapped.y - anchor.y) <= ALIGN_TOLERANCE and absf(snapped.z - anchor.z) <= ALIGN_TOLERANCE

static func grid_to_chunk(g: Vector3i) -> Vector3i:
	return Vector3i(g.x >> CHUNK_SHIFT, g.y >> CHUNK_SHIFT, g.z >> CHUNK_SHIFT)

static func grid_to_local(g: Vector3i) -> Vector3i:
	return Vector3i(g.x & CHUNK_MASK, g.y & CHUNK_MASK, g.z & CHUNK_MASK)

static func chunk_local_to_grid(c: Vector3i, l: Vector3i) -> Vector3i:
	return c * CHUNK_SIZE + l

static func local_index(l: Vector3i) -> int:
	return l.x + (l.z << CHUNK_SHIFT) + (l.y << (CHUNK_SHIFT * 2))

static func chunk_world_origin(c: Vector3i) -> Vector3:
	return grid_to_cell_min(c * CHUNK_SIZE)

# ---------------------------------------------------------------- queries

func get_material(g: Vector3i) -> int:
	var c := grid_to_chunk(g)
	var data: Variant = chunks.get(c)
	if data == null:
		return VoxelBlockTypes.AIR
	return (data as PackedByteArray)[local_index(grid_to_local(g))]

func has_block(g: Vector3i) -> bool:
	return block_ids.has(g) or get_material(g) != VoxelBlockTypes.AIR

func is_unchanged_baked_terrain(g: Vector3i) -> bool:
	var baseline: PackedByteArray = base_chunks.get(grid_to_chunk(g), PackedByteArray())
	if baseline.size() != CHUNK_VOLUME or block_ids.has(g):
		return false
	var base_material: int = int(baseline[local_index(grid_to_local(g))])
	return base_material != VoxelBlockTypes.AIR and get_material(g) == base_material

func get_block_id(g: Vector3i) -> String:
	return String(block_ids.get(g, ""))

func has_block_id(block_id: String) -> bool:
	return id_to_grid.has(block_id)

func get_grid_of(block_id: String) -> Vector3i:
	return id_to_grid.get(block_id, Vector3i.ZERO)

func get_block_count() -> int:
	var total := 0
	for c in chunk_counts:
		total += int(chunk_counts[c])
	return total

func get_chunk_coords() -> Array[Vector3i]:
	var out: Array[Vector3i] = []
	for c in chunks:
		out.append(c)
	return out

func get_chunk_block_count(c: Vector3i) -> int:
	return int(chunk_counts.get(c, 0))

func get_chunk_data(c: Vector3i) -> PackedByteArray:
	return chunks.get(c, PackedByteArray())

## Returns {offset Vector3i: block_id} for the six face neighbours that are occupied.
func get_neighbors(g: Vector3i) -> Dictionary:
	var out := {}
	for off in NEIGHBOR_OFFSETS:
		var n := g + off
		if get_material(n) != VoxelBlockTypes.AIR:
			out[off] = get_block_id(n)
	return out

## Chunks that must be re-meshed when cell g changes: its own chunk plus each
## existing neighbour chunk across a border the cell touches.
func get_affected_chunks(g: Vector3i) -> Array[Vector3i]:
	var c := grid_to_chunk(g)
	var l := grid_to_local(g)
	var out: Array[Vector3i] = [c]
	var candidates: Array[Vector3i] = []
	if l.x == 0: candidates.append(c + Vector3i(-1, 0, 0))
	if l.x == CHUNK_MASK: candidates.append(c + Vector3i(1, 0, 0))
	if l.y == 0: candidates.append(c + Vector3i(0, -1, 0))
	if l.y == CHUNK_MASK: candidates.append(c + Vector3i(0, 1, 0))
	if l.z == 0: candidates.append(c + Vector3i(0, 0, -1))
	if l.z == CHUNK_MASK: candidates.append(c + Vector3i(0, 0, 1))
	for n in candidates:
		if chunks.has(n):
			out.append(n)
	return out

# ---------------------------------------------------------------- mutation

## Places (or replaces) a block. Returns affected chunk coordinates. Fails (returns
## empty) when the cell is held by a different block_id, so a block can never
## silently overwrite another block's identity.
func set_block(g: Vector3i, material: int, block_id: String = "") -> Array[Vector3i]:
	if material == VoxelBlockTypes.AIR:
		return remove_block(g)
	var existing_id := get_block_id(g)
	if not existing_id.is_empty() and existing_id != block_id:
		return []
	if not block_id.is_empty() and id_to_grid.has(block_id) and id_to_grid[block_id] != g:
		var moved := remove_block(id_to_grid[block_id])
		var merged := _set_cell(g, material, block_id)
		for c in moved:
			if not merged.has(c):
				merged.append(c)
		return merged
	return _set_cell(g, material, block_id)

## Typed, fail-closed companion API for callers that need to distinguish an
## occupied cell from an unchanged/no-op write. Keep set_block's Array contract
## for existing world-creator and benchmark callers.
func try_set_block(g: Vector3i, material: int, block_id: String = "", allow_overwrite_anonymous: bool = true) -> Dictionary:
	if material == VoxelBlockTypes.AIR:
		return try_remove_block(g)
	var existing_id := get_block_id(g)
	if not existing_id.is_empty() and existing_id != block_id:
		return {"ok": false, "reason": "CELL_HELD_BY_OTHER_ID", "holder": existing_id, "affected": [] as Array[Vector3i]}
	if not allow_overwrite_anonymous and existing_id.is_empty() and get_material(g) != VoxelBlockTypes.AIR:
		return {"ok": false, "reason": "CELL_HELD_BY_TERRAIN", "holder": "", "affected": [] as Array[Vector3i]}
	return {"ok": true, "reason": "", "holder": "", "affected": set_block(g, material, block_id)}

func try_remove_block(g: Vector3i) -> Dictionary:
	if get_material(g) == VoxelBlockTypes.AIR:
		return {"ok": false, "reason": "CELL_EMPTY", "holder": "", "affected": [] as Array[Vector3i]}
	return {"ok": true, "reason": "", "holder": "", "affected": remove_block(g)}

func remove_block(g: Vector3i) -> Array[Vector3i]:
	var c := grid_to_chunk(g)
	if not chunks.has(c):
		return []
	var data: PackedByteArray = chunks[c]
	var idx := local_index(grid_to_local(g))
	if data[idx] == VoxelBlockTypes.AIR:
		return []
	var affected := get_affected_chunks(g)
	_bump_render_versions(affected)
	data[idx] = VoxelBlockTypes.AIR
	chunks[c] = data
	var bid := get_block_id(g)
	block_ids.erase(g)
	if not bid.is_empty():
		id_to_grid.erase(bid)
	var count := int(chunk_counts.get(c, 1)) - 1
	if count <= 0:
		chunks.erase(c)
		chunk_counts.erase(c)
		chunk_removed.emit(c)
	else:
		chunk_counts[c] = count
	_mark_edit(g, VoxelBlockTypes.AIR, "")
	return affected

func remove_block_by_id(block_id: String) -> Array[Vector3i]:
	if not id_to_grid.has(block_id):
		return []
	return remove_block(id_to_grid[block_id])

func clear() -> void:
	for c in chunks.keys():
		chunk_removed.emit(c)
	chunks.clear()
	chunk_counts.clear()
	block_ids.clear()
	id_to_grid.clear()
	edited_cells.clear()

func load_baked_island(path: String) -> bool:
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary or parsed.get("format", "") != "pyrene_voxel_island" or int(parsed.get("version", 0)) != 1:
		return false
	if int(parsed.get("chunk_size", 0)) != CHUNK_SIZE or not is_equal_approx(float(parsed.get("cell_size", 0.0)), CELL_SIZE):
		return false
	var loaded_chunks := {}
	var loaded_counts := {}
	for entry in parsed.get("chunks", []):
		if not entry is Array or (entry.size() != 4 and entry.size() != 5):
			return false
		var coord := Vector3i(int(entry[0]), int(entry[1]), int(entry[2]))
		var bytes := Marshalls.base64_to_raw(String(entry[3]))
		if bytes.size() != CHUNK_VOLUME:
			return false
		loaded_chunks[coord] = bytes
		var count := int(entry[4]) if entry.size() == 5 else _count_solid(bytes)
		loaded_counts[coord] = count
	base_chunks = loaded_chunks
	base_chunk_counts = loaded_counts
	reset_to_base()
	return true

func _count_solid(bytes: PackedByteArray) -> int:
	var count := 0
	for value in bytes:
		if value != VoxelBlockTypes.AIR:
			count += 1
	return count

func reset_to_base() -> void:
	for coord in chunks.keys():
		chunk_removed.emit(coord)
	chunks = base_chunks.duplicate(true)
	chunk_counts = base_chunk_counts.duplicate()
	block_ids.clear()
	id_to_grid.clear()
	edited_cells.clear()
	for coord in chunks:
		mark_chunk_data_changed(coord)
		chunk_created.emit(coord)

func _set_cell(g: Vector3i, material: int, block_id: String) -> Array[Vector3i]:
	var c := grid_to_chunk(g)
	if not chunks.has(c):
		var fresh := PackedByteArray()
		fresh.resize(CHUNK_VOLUME)
		fresh.fill(VoxelBlockTypes.AIR)
		chunks[c] = fresh
		chunk_counts[c] = 0
		chunk_created.emit(c)
	var data: PackedByteArray = chunks[c]
	var idx := local_index(grid_to_local(g))
	var changed := data[idx] != material
	var was_air := data[idx] == VoxelBlockTypes.AIR
	data[idx] = material
	chunks[c] = data
	if was_air:
		chunk_counts[c] = int(chunk_counts[c]) + 1
	if not block_id.is_empty():
		block_ids[g] = block_id
		id_to_grid[block_id] = g
	_mark_edit(g, material, block_id)
	var affected := get_affected_chunks(g)
	if changed: _bump_render_versions(affected)
	return affected

func _mark_edit(g: Vector3i, material: int, block_id: String) -> void:
	var baseline: PackedByteArray = base_chunks.get(grid_to_chunk(g), PackedByteArray())
	var base_material := int(baseline[local_index(grid_to_local(g))]) if baseline.size() == CHUNK_VOLUME else VoxelBlockTypes.AIR
	if material == base_material and block_id.is_empty():
		edited_cells.erase(g)
	else:
		edited_cells[g] = true

# ---------------------------------------------------------------- persistence

## Store edits against the baked island, rather than serializing every terrain cell.
func serialize() -> Dictionary:
	var edits: Array = []
	for coord in edited_cells:
		var g: Vector3i = coord
		edits.append([g.x, g.y, g.z, get_material(g), get_block_id(g)])
	return {"format": "pyr_voxel_chunk_store", "version": 2, "chunk_size": CHUNK_SIZE, "cell_size": CELL_SIZE, "base": base_world_id if not base_chunks.is_empty() else "", "edits": edits}

func deserialize(d: Dictionary) -> bool:
	if String(d.get("format", "")) != "pyr_voxel_chunk_store" or int(d.get("version", 0)) not in [1, 2]:
		return false
	if int(d.get("version", 0)) == 2 and String(d.get("base", "")) != (base_world_id if not base_chunks.is_empty() else ""):
		return false
	if prepare_saved_edits.is_valid() and not prepare_saved_edits.call(d.get("edits", [])):
		return false
	reset_to_base()
	var entries: Array = d.get("edits", []) if int(d.get("version", 0)) == 2 else d.get("blocks", [])
	for entry in entries:
		var arr: Array = entry
		var g := Vector3i(int(arr[0]), int(arr[1]), int(arr[2]))
		if int(arr[3]) == VoxelBlockTypes.AIR:
			remove_block(g)
		else:
			set_block(g, int(arr[3]), String(arr[4]))
	return true
