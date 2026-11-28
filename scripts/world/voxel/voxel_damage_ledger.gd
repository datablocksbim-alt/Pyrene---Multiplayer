class_name VoxelDamageLedger
extends RefCounted

## Authoritative Voxel Damage & Hit Ledger.
## Implements time-decay damage windows, per-actor rate limiting (stopping melee sweeps/burst glitches),
## and a bounded cache size to avoid unbounded memory growth.

const HIT_WINDOW_MSEC := 4000       # damage resets if no hit lands for this long
const MIN_HIT_INTERVAL_MSEC := 120  # per actor; stops multi-hits from one swing or burst
const MAX_TRACKED_CELLS := 512

var _cells: Dictionary = {}          # Vector3i -> {"hits": int, "last": int, "block_id": String, "material": int}
var _last_hit_by_actor: Dictionary = {} # String (actor_id) -> int (timestamp msec)

## Returns {"counted": bool, "hits": int, "broken": bool}.
func register_hit(cell: Vector3i, actor_id: String, material: int, block_id: String, required: int, now: int = Time.get_ticks_msec()) -> Dictionary:
	if now - int(_last_hit_by_actor.get(actor_id, -1000000)) < MIN_HIT_INTERVAL_MSEC:
		return {"counted": false, "hits": int(_cells.get(cell, {}).get("hits", 0)), "broken": false}
	_last_hit_by_actor[actor_id] = now
	var entry: Dictionary = _cells.get(cell, {})
	if entry.is_empty() or now - int(entry["last"]) > HIT_WINDOW_MSEC \
			or int(entry["material"]) != material or String(entry["block_id"]) != block_id:
		entry = {"hits": 0, "last": now, "block_id": block_id, "material": material}
	entry["hits"] = int(entry["hits"]) + 1
	entry["last"] = now
	if int(entry["hits"]) >= required:
		_cells.erase(cell)
		return {"counted": true, "hits": required, "broken": true}
	_cells[cell] = entry
	_prune(now)
	return {"counted": true, "hits": int(entry["hits"]), "broken": false}

func forget(cell: Vector3i) -> void:
	_cells.erase(cell)

func clear() -> void:
	_cells.clear()
	_last_hit_by_actor.clear()

func get_cell_hits(cell: Vector3i) -> int:
	return int(_cells.get(cell, {}).get("hits", 0))

func _prune(now: int) -> void:
	if _cells.size() <= MAX_TRACKED_CELLS:
		return
	for cell in _cells.keys():
		if now - int(_cells[cell]["last"]) > HIT_WINDOW_MSEC:
			_cells.erase(cell)
