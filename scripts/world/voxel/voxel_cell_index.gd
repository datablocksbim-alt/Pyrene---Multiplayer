extends RefCounted
class_name VoxelCellIndex

## Authoritative logical ownership index for grid-aligned runtime voxel objects.
## This deliberately knows nothing about rendering, terrain, physics, or chunk mode.
var _cell_to_id: Dictionary = {} # Vector3i -> String
var _id_to_cell: Dictionary = {} # String -> Vector3i

func occupant(g: Vector3i) -> String:
	return String(_cell_to_id.get(g, ""))

func has_cell(g: Vector3i) -> bool:
	return _cell_to_id.has(g)

func cell_of(id: String) -> Variant:
	return _id_to_cell.get(id)

func claim(g: Vector3i, id: String) -> bool:
	if id.is_empty():
		return false
	var holder := occupant(g)
	if not holder.is_empty() and holder != id:
		return false
	release(id)
	_cell_to_id[g] = id
	_id_to_cell[id] = g
	return true

func release(id: String) -> void:
	if not _id_to_cell.has(id):
		return
	var g: Vector3i = _id_to_cell[id]
	if String(_cell_to_id.get(g, "")) == id:
		_cell_to_id.erase(g)
	_id_to_cell.erase(id)

func clear() -> void:
	_cell_to_id.clear()
	_id_to_cell.clear()
