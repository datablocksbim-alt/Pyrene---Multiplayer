extends RefCounted
class_name VoxelActivationQueue

## PYR-VOXEL-PHYSICS-001: Bounded, deduplicated activation queue.
## Prioritizes direct impacts over secondary chain reactions.

var max_queue_size: int = 512
var _direct_queue: Array[Vector3i] = []
var _secondary_queue: Array[Vector3i] = []
var _pending: Dictionary = {} # Vector3i -> Dictionary { "impulse": Vector3, "is_direct": bool }

func enqueue(cell: Vector3i, impulse: Vector3, is_direct: bool = false) -> bool:
	if _pending.has(cell):
		var existing: Dictionary = _pending[cell]
		# Accumulate impulse, upgrade to direct if needed.
		existing["impulse"] = (existing["impulse"] as Vector3) + impulse
		if is_direct and not bool(existing["is_direct"]):
			existing["is_direct"] = true
			_direct_queue.append(cell)
		return true

	if _pending.size() >= max_queue_size:
		return false

	_pending[cell] = {
		"impulse": impulse,
		"is_direct": is_direct,
	}
	if is_direct:
		_direct_queue.append(cell)
	else:
		_secondary_queue.append(cell)
	return true

func pop_next() -> Dictionary:
	while not _direct_queue.is_empty():
		var cell: Vector3i = _direct_queue.pop_front()
		if _pending.has(cell):
			var data: Dictionary = _pending[cell]
			_pending.erase(cell)
			return {"cell": cell, "impulse": data["impulse"], "is_direct": true}

	while not _secondary_queue.is_empty():
		var cell: Vector3i = _secondary_queue.pop_front()
		if _pending.has(cell):
			var data: Dictionary = _pending[cell]
			_pending.erase(cell)
			return {"cell": cell, "impulse": data["impulse"], "is_direct": false}

	return {}

func is_empty() -> bool:
	return _pending.is_empty()

func size() -> int:
	return _pending.size()

func clear() -> void:
	_direct_queue.clear()
	_secondary_queue.clear()
	_pending.clear()
