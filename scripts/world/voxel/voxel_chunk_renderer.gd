extends Node3D
class_name VoxelChunkRenderer

## PYR-VOXEL-001: Chunk-based voxel manager and rendering node.
## Maintains per-chunk MeshInstance3D and StaticBody3D nodes.
## Listens to VoxelChunkStore updates and selectively rebuilds only modified/dirty chunks.

@export var use_greedy_meshing: bool = true
@export var max_chunk_updates_per_frame: int = 2
## [Guessing] main-thread start budget; one chunk may overrun it.
@export_range(0.1, 50.0, 0.1) var rebuild_budget_ms := 4.0
var last_frame_rebuilds: Array[Dictionary] = []

const MESH_CACHE_VERSION := 4
const MESH_CACHE_DIR := "user://baked_mainland_meshes_v4"

var store: VoxelChunkStore
var chunk_nodes: Dictionary = {} # Vector3i -> Dictionary of { "mesh_inst": MeshInstance3D, "body": StaticBody3D, "shapes": Array[CollisionShape3D] }
var _dirty_chunks: Dictionary = {} # Vector3i -> bool
var streaming_enabled := false
var active_chunks: Dictionary = {}
var _worker_mutex := Mutex.new()
var _in_flight: Dictionary = {} # Vector3i -> int (WorkerThreadPool task id)
var _completed_jobs: Array[Dictionary] = []
const MAX_IN_FLIGHT_WORKERS := 16
var worker_stale_discards: int = 0
var worker_peak_in_flight: int = 0
var worker_max_wait_ms: float = 0.0
var worker_commit_us_samples: Array[int] = []
var worker_gen_us_samples: Array[int] = []

static var stab_rebuild_samples: Array[Dictionary] = []
var _stab_enabled := "--stab-log" in OS.get_cmdline_user_args()


var _rebuild_requests: Dictionary = {}
var _rebuild_counts: Dictionary = {}
var _reason_counts: Dictionary = {}
var _stats_started_usec := Time.get_ticks_usec()
var _last_frame_usec := 0
var _rebuild_total := 0
static var stab_world_events: Array[Dictionary] = []

static func record_world_event(kind: String, started: int, caller: String) -> void:
	if not "--stab-log" in OS.get_cmdline_user_args(): return
	var event := {"kind": kind, "caller": caller, "start_usec": started, "end_usec": Time.get_ticks_usec(), "frame": Engine.get_process_frames()}
	stab_world_events.append(event)
	if stab_world_events.size() > 128: stab_world_events.pop_front()
	print("STAB_WORLD_EVENT ", JSON.stringify(event))

func get_rebuild_stats() -> Dictionary:
	var seconds := maxf(float(Time.get_ticks_usec() - _stats_started_usec) / 1000000.0, 0.000001)
	var rates := {}
	for coord in _rebuild_counts:
		rates[str(coord)] = {"count": _rebuild_counts[coord], "per_minute": _rebuild_counts[coord] * 60.0 / seconds}
	return {"elapsed_sec": seconds, "rebuilds": _rebuild_total, "chunks": rates, "reasons": _reason_counts}

func _stab_report_frame() -> void:
	if not _stab_enabled: return
	var now := Time.get_ticks_usec()
	if _last_frame_usec > 0 and now - _last_frame_usec > 50000:
		var events: Array = []
		for event in stab_world_events:
			if event.end_usec >= _last_frame_usec and event.start_usec <= now: events.append(event)
		print("STAB_FRAME_WORK ", JSON.stringify({"end_usec": now, "frame_ms": (now - _last_frame_usec) / 1000.0, "world_events": events, "prior_rebuilds": last_frame_rebuilds}))
	_last_frame_usec = now

func _exit_tree() -> void:
	for tid in _in_flight.values():
		WorkerThreadPool.wait_for_task_completion(int(tid))
	_in_flight.clear()
	_worker_mutex.lock()
	_completed_jobs.clear()
	_worker_mutex.unlock()
	if _stab_enabled: print("STAB_REBUILD_SUMMARY ", JSON.stringify(get_rebuild_stats()))

func _request_caller() -> String:
	var frames := get_stack()
	if frames.size() > 2:
		return "%s:%s:%s" % [frames[2].source, frames[2].line, frames[2].function]
	return "unavailable"

func set_active_chunks(coords: Dictionary) -> void:
	streaming_enabled = true
	active_chunks = coords
	for c in chunk_nodes.keys():
		if not active_chunks.has(c): _destroy_chunk_node(c)
	for c in _dirty_chunks.keys():
		if not active_chunks.has(c):
			_dirty_chunks.erase(c)
			_rebuild_requests.erase(c)
	for c in active_chunks:
		if store.chunks.has(c): update_chunk(c, false, "refresh", "set_active_chunks")

func _enter_tree() -> void:
	add_to_group("voxel_manager")

func pending_jobs() -> int:
	return _dirty_chunks.size() + _in_flight.size()

func is_stream_ready() -> bool:
	return _dirty_chunks.is_empty() and _in_flight.is_empty() and _completed_jobs.is_empty()

func _process(_delta: float) -> void:
	_stab_report_frame()
	last_frame_rebuilds.clear()
	var frame_started := Time.get_ticks_usec()
	var count := _drain_completed_worker_jobs(frame_started)
	if _dirty_chunks.is_empty():
		return
	var player_chunks: Array[Vector3i] = []
	var actors := get_tree().get_nodes_in_group("player")
	for member in get_tree().get_nodes_in_group("characters"):
		if "player_id" in member and String(member.get("player_id")).begins_with("human_player") and not actors.has(member):
			actors.append(member)
	for actor in actors:
		if actor is Node3D:
			player_chunks.append(VoxelChunkStore.grid_to_chunk(VoxelChunkStore.world_to_grid(to_local(actor.global_position))))
	var queue: Array[Dictionary] = []
	for coord: Vector3i in _dirty_chunks:
		var distance_sq := INF
		var nearby := false
		for player_chunk in player_chunks:
			var offset := coord - player_chunk
			distance_sq = minf(distance_sq, Vector3(offset).length_squared())
			if streaming_enabled:
				nearby = nearby or (offset.x == 0 and offset.z == 0 and (offset.y == 0 or offset.y == -1))
			else:
				nearby = nearby or maxi(absi(offset.x), maxi(absi(offset.y), absi(offset.z))) <= 1
		queue.append({"coord": coord, "distance_sq": distance_sq, "near_player": nearby})
	queue.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a.near_player != b.near_player: return a.near_player
		if a.distance_sq != b.distance_sq: return a.distance_sq < b.distance_sq
		var ac: Vector3i = a.coord
		var bc: Vector3i = b.coord
		if ac.x != bc.x: return ac.x < bc.x
		if ac.y != bc.y: return ac.y < bc.y
		return ac.z < bc.z)
	var max_per_frame := 4 if streaming_enabled else maxi(1, max_chunk_updates_per_frame)
	for entry in queue:
		var started := Time.get_ticks_usec()
		var elapsed := started - frame_started
		# Completed worker results and new rebuilds share one main-thread
		# budget. Always allow one indivisible operation so work progresses.
		if count > 0 and (elapsed >= rebuild_budget_ms * 1000.0 or count >= max_per_frame):
			break
		if streaming_enabled and not entry.near_player and DisplayServer.get_name() != "headless":
			if _in_flight.size() >= MAX_IN_FLIGHT_WORKERS:
				continue
			_dirty_chunks.erase(entry.coord)
			_enqueue_worker_rebuild(entry.coord)
		else:
			_dirty_chunks.erase(entry.coord)
			_rebuild_chunk_immediate(entry.coord)
		var duration := Time.get_ticks_usec() - started
		entry["start_elapsed_us"] = elapsed
		entry["duration_us"] = duration
		last_frame_rebuilds.append(entry)
		count += 1
		if _stab_enabled and duration > rebuild_budget_ms * 1000.0:
			print("STAB_CHUNK_OVERRUN coord=", entry.coord, " duration_us=", duration, " budget_ms=", rebuild_budget_ms)

func _init() -> void:
	pass

func bind_store(p_store: VoxelChunkStore) -> void:
	if store != null:
		if store.chunk_created.is_connected(_on_chunk_created):
			store.chunk_created.disconnect(_on_chunk_created)
		if store.chunk_removed.is_connected(_on_chunk_removed):
			store.chunk_removed.disconnect(_on_chunk_removed)

	store = p_store
	if store != null:
		store.chunk_created.connect(_on_chunk_created)
		store.chunk_removed.connect(_on_chunk_removed)

func _on_chunk_created(chunk_coord: Vector3i) -> void:
	if streaming_enabled and not active_chunks.has(chunk_coord): return
	_ensure_chunk_node(chunk_coord)

func _on_chunk_removed(chunk_coord: Vector3i) -> void:
	_destroy_chunk_node(chunk_coord)

func _ensure_chunk_node(chunk_coord: Vector3i) -> Dictionary:
	if chunk_nodes.has(chunk_coord):
		return chunk_nodes[chunk_coord]

	var chunk_root := Node3D.new()
	chunk_root.name = "Chunk_%d_%d_%d" % [chunk_coord.x, chunk_coord.y, chunk_coord.z]
	chunk_root.position = VoxelChunkStore.chunk_world_origin(chunk_coord)
	add_child(chunk_root)

	var mesh_inst := MeshInstance3D.new()
	mesh_inst.name = "Mesh"
	chunk_root.add_child(mesh_inst)

	var body := StaticBody3D.new()
	body.name = "StaticBody"
	body.collision_layer = 2
	body.collision_mask = 1
	body.add_to_group("terrain")
	chunk_root.add_child(body)
	var effects := Node3D.new()
	effects.name = "ElementEffects"
	chunk_root.add_child(effects)

	var data := {
		"root": chunk_root,
		"mesh_inst": mesh_inst,
		"body": body,
		"effects": effects,
		"collision_shapes": [] as Array[CollisionShape3D]
	}
	chunk_nodes[chunk_coord] = data
	return data

func _destroy_chunk_node(chunk_coord: Vector3i) -> void:
	_rebuild_requests.erase(chunk_coord)
	if not chunk_nodes.has(chunk_coord):
		return
	var data: Dictionary = chunk_nodes[chunk_coord]
	chunk_nodes.erase(chunk_coord)
	var root_node: Node3D = data.get("root")
	if root_node != null and is_instance_valid(root_node):
		root_node.queue_free()

## Rebuilds visual mesh and collision shapes for a single chunk.
## If immediate is false (default for bulk operations), queues chunk into _dirty_chunks to budget frame time.
func _render_signature(coord: Vector3i) -> Array:
	return [store.get_instance_id(), store.get_render_version(coord), use_greedy_meshing]

func _already_built(coord: Vector3i) -> bool:
	return store != null and chunk_nodes.has(coord) and chunk_nodes[coord].get("render_signature", []) == _render_signature(coord)

func is_chunk_visual_current(coord: Vector3i) -> bool:
	return _already_built(coord)

func is_region_visual_current(coords: Array[Vector3i]) -> bool:
	for coord in coords:
		if not is_chunk_visual_current(coord):
			return false
	return true

func has_collision(coord: Vector3i) -> bool:
	return chunk_nodes.has(coord) and not (chunk_nodes[coord].get("collision_shapes", []) as Array).is_empty()

func _cache_path_for(chunk_coord: Vector3i) -> String:
	return "%s/c_%d_%d_%d.res" % [MESH_CACHE_DIR, chunk_coord.x, chunk_coord.y, chunk_coord.z]

func _has_all_direct_neighbors(chunk_coord: Vector3i) -> bool:
	if store == null:
		return false
	for offset: Vector3i in [Vector3i.LEFT, Vector3i.RIGHT, Vector3i.UP, Vector3i.DOWN, Vector3i.FORWARD, Vector3i.BACK]:
		if not store.chunks.has(chunk_coord + offset):
			return false
	return true

func invalidate_cache(coords: Array[Vector3i]) -> void:
	for coord in coords:
		var path := _cache_path_for(coord)
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))

func _save_mesh_to_cache(mesh: ArrayMesh, chunk_coord: Vector3i, new_shapes: Array, cache_path: String) -> void:
	if mesh == null or not _has_all_direct_neighbors(chunk_coord):
		return
	var packed_boxes := PackedVector3Array()
	for s_entry in new_shapes:
		var bs := s_entry["shape"] as BoxShape3D
		if bs != null:
			packed_boxes.append(s_entry["position"] as Vector3)
			packed_boxes.append(bs.size)
	mesh.set_meta("collision_boxes", packed_boxes)
	mesh.set_meta("cache_version", MESH_CACHE_VERSION)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(MESH_CACHE_DIR))
	var prev_mat: Material = mesh.surface_get_material(0) if mesh.get_surface_count() > 0 else null
	if mesh.get_surface_count() > 0:
		mesh.surface_set_material(0, null)
	ResourceSaver.save(mesh, cache_path, ResourceSaver.FLAG_COMPRESS)
	if mesh.get_surface_count() > 0 and prev_mat != null:
		mesh.surface_set_material(0, prev_mat)

func update_chunk(chunk_coord: Vector3i, immediate: bool = true, reason: String = "refresh", caller: String = "") -> void:
	if reason != "refresh":
		invalidate_cache([chunk_coord])
	if streaming_enabled and not active_chunks.has(chunk_coord): return
	if _already_built(chunk_coord): return
	if caller.is_empty(): caller = _request_caller()
	if not _rebuild_requests.has(chunk_coord): _rebuild_requests[chunk_coord] = []
	var request := {"reason": reason, "caller": caller}
	if not _rebuild_requests[chunk_coord].has(request): _rebuild_requests[chunk_coord].append(request)
	if immediate:
		_dirty_chunks.erase(chunk_coord)
		_rebuild_chunk_immediate(chunk_coord)
	else:
		_dirty_chunks[chunk_coord] = true

func _enqueue_worker_rebuild(chunk_coord: Vector3i) -> void:
	if _in_flight.has(chunk_coord) or _already_built(chunk_coord):
		return
	if streaming_enabled and not active_chunks.has(chunk_coord):
		return
	if store == null or not store.chunks.has(chunk_coord) or store.chunk_counts.get(chunk_coord, 0) == 0:
		_destroy_chunk_node(chunk_coord)
		return

	var expected_sig := _render_signature(chunk_coord)
	# Snapshot chunk + 6 direct neighbors for thread-safe worker meshing
	var snap := VoxelChunkStore.new()
	for off in [Vector3i.ZERO, Vector3i.LEFT, Vector3i.RIGHT, Vector3i.UP, Vector3i.DOWN, Vector3i.FORWARD, Vector3i.BACK]:
		var nc: Vector3i = chunk_coord + off
		if store.chunks.has(nc):
			snap.chunks[nc] = store.chunks[nc].duplicate()
			snap.chunk_counts[nc] = int(store.chunk_counts.get(nc, 0))
	var greedy := use_greedy_meshing
	var enq_us := Time.get_ticks_usec()
	var tid := WorkerThreadPool.add_task(func():
		var w_t0 := Time.get_ticks_usec()
		var m := VoxelChunkMesher.build_chunk_mesh(snap, chunk_coord, greedy)
		var sh := VoxelChunkMesher.build_chunk_collision_shapes(snap, chunk_coord)
		var w_dt := Time.get_ticks_usec() - w_t0
		_worker_mutex.lock()
		_completed_jobs.append({"coord": chunk_coord, "sig": expected_sig, "mesh": m, "shapes": sh, "gen_us": w_dt, "enq_us": enq_us})
		_worker_mutex.unlock()
	)
	_in_flight[chunk_coord] = tid
	worker_peak_in_flight = maxi(worker_peak_in_flight, _in_flight.size())

func _drain_completed_worker_jobs(frame_started_usec: int) -> int:
	var committed := 0
	while true:
		# Installing mesh and collision nodes is main-thread work. Leave excess
		# completed results queued instead of committing an entire worker batch.
		if committed > 0 and Time.get_ticks_usec() - frame_started_usec >= rebuild_budget_ms * 1000.0:
			break
		_worker_mutex.lock()
		if _completed_jobs.is_empty():
			_worker_mutex.unlock()
			break
		var job: Dictionary = _completed_jobs.pop_front()
		_worker_mutex.unlock()

		var c_t0 := Time.get_ticks_usec()
		var coord: Vector3i = job["coord"]
		if _in_flight.has(coord):
			WorkerThreadPool.wait_for_task_completion(int(_in_flight[coord]))
			_in_flight.erase(coord)
		if streaming_enabled and not active_chunks.has(coord):
			continue
		if store == null or not store.chunks.has(coord) or store.chunk_counts.get(coord, 0) == 0:
			_destroy_chunk_node(coord)
			continue
		# Chunk revision safety: discard stale worker result if chunk or neighbors changed
		if job["sig"] != _render_signature(coord):
			worker_stale_discards += 1
			_dirty_chunks[coord] = true
			continue
		var mesh: ArrayMesh = job["mesh"]
		var new_shapes: Array = job["shapes"]
		if mesh != null and mesh.get_surface_count() > 0 and DisplayServer.get_name() != "headless":
			mesh.surface_set_material(0, VoxelBlockTypes.get_atlas_material())
		var data := _ensure_chunk_node(coord)
		var mesh_inst: MeshInstance3D = data["mesh_inst"]
		var body: StaticBody3D = data["body"]
		# Headless validation needs collision but has no rendering device. Avoid
		# handing worker-created mesh RIDs to the dummy renderer during scene reloads.
		if DisplayServer.get_name() != "headless":
			mesh_inst.mesh = mesh
		else:
			mesh_inst.mesh = null
		var replacement_shapes: Array[CollisionShape3D] = []
		var replacement := StaticBody3D.new()
		replacement.name = "StaticBody"
		replacement.collision_layer = body.collision_layer
		replacement.collision_mask = body.collision_mask
		replacement.add_to_group("terrain")
		for s_entry in new_shapes:
			var c_node := CollisionShape3D.new()
			c_node.shape = s_entry["shape"]
			c_node.position = s_entry["position"]
			replacement.add_child(c_node)
			replacement_shapes.append(c_node)
		(data["root"] as Node3D).add_child(replacement)
		data["body"] = replacement
		data["collision_shapes"] = replacement_shapes
		body.queue_free()
		_sync_element_effects(data, coord)
		data["render_signature"] = _render_signature(coord)
		worker_gen_us_samples.append(int(job.get("gen_us", 0)))
		worker_commit_us_samples.append(Time.get_ticks_usec() - c_t0)
		worker_max_wait_ms = maxf(worker_max_wait_ms, float(Time.get_ticks_usec() - int(job.get("enq_us", c_t0))) / 1000.0)
		committed += 1
	return committed

func _rebuild_chunk_immediate(chunk_coord: Vector3i) -> void:
	if _already_built(chunk_coord):
		_rebuild_requests.erase(chunk_coord)
		return
	if streaming_enabled and not active_chunks.has(chunk_coord): return
	if store == null or not store.chunks.has(chunk_coord) or store.chunk_counts.get(chunk_coord, 0) == 0:
		_destroy_chunk_node(chunk_coord)
		return

	var requests: Array = _rebuild_requests.get(chunk_coord, [{"reason": "refresh", "caller": "internal"}])
	_rebuild_requests.erase(chunk_coord)
	var started := Time.get_ticks_usec() if _stab_enabled else 0
	var data := _ensure_chunk_node(chunk_coord)
	var nodes_us := float(Time.get_ticks_usec() - started) if _stab_enabled else 0.0
	var mesh_inst: MeshInstance3D = data["mesh_inst"]
	var body: StaticBody3D = data["body"]
	var replacement_shapes: Array[CollisionShape3D] = []

	# 1. Update visual mesh (with persistent binary disk cache for unedited baseline chunks)
	var mesh_started := Time.get_ticks_usec() if _stab_enabled else 0
	var mesh: ArrayMesh = null
	var is_unedited_mainland: bool = store.base_chunks.has(chunk_coord) and use_greedy_meshing and (store.chunks.get(chunk_coord) == store.base_chunks.get(chunk_coord))
	var res_cache_path := "res://assets/baked_mainland/c_%d_%d_%d.res" % [chunk_coord.x, chunk_coord.y, chunk_coord.z]
	var cache_path := _cache_path_for(chunk_coord)
	if is_unedited_mainland:
		if FileAccess.file_exists(res_cache_path):
			mesh = ResourceLoader.load(res_cache_path) as ArrayMesh
		elif FileAccess.file_exists(cache_path):
			var cached_mesh := ResourceLoader.load(cache_path) as ArrayMesh
			if cached_mesh != null and int(cached_mesh.get_meta("cache_version", 0)) == MESH_CACHE_VERSION:
				mesh = cached_mesh
		if mesh != null and mesh.get_surface_count() > 0 and DisplayServer.get_name() != "headless":
			mesh.surface_set_material(0, VoxelBlockTypes.get_atlas_material())
	var new_shapes: Array = []
	var collision_started := Time.get_ticks_usec() if _stab_enabled else 0
	if mesh != null and is_unedited_mainland and mesh.has_meta("collision_boxes"):
		var packed_boxes: PackedVector3Array = mesh.get_meta("collision_boxes")
		var idx := 0
		while idx + 1 < packed_boxes.size():
			var box_shape := BoxShape3D.new()
			box_shape.size = packed_boxes[idx + 1]
			new_shapes.append({"shape": box_shape, "position": packed_boxes[idx]})
			idx += 2
	else:
		new_shapes = VoxelChunkMesher.build_chunk_collision_shapes(store, chunk_coord)
	if mesh == null:
		mesh = VoxelChunkMesher.build_chunk_mesh(store, chunk_coord, use_greedy_meshing)
		if is_unedited_mainland and not streaming_enabled:
			_save_mesh_to_cache(mesh, chunk_coord, new_shapes, cache_path)
	elif is_unedited_mainland and not mesh.has_meta("collision_boxes"):
		_save_mesh_to_cache(mesh, chunk_coord, new_shapes, cache_path)
	mesh_inst.mesh = mesh
	var mesh_us := float(Time.get_ticks_usec() - mesh_started) if _stab_enabled else 0.0
	var collision_us := float(Time.get_ticks_usec() - collision_started) if _stab_enabled else 0.0
	var nodes_started := Time.get_ticks_usec() if _stab_enabled else 0
	var replacement := StaticBody3D.new()
	replacement.name = "StaticBody"
	replacement.collision_layer = body.collision_layer
	replacement.collision_mask = body.collision_mask
	replacement.add_to_group("terrain")
	for s_entry in new_shapes:
		var c_node := CollisionShape3D.new()
		c_node.shape = s_entry["shape"]
		c_node.position = s_entry["position"]
		replacement.add_child(c_node)
		replacement_shapes.append(c_node)
	(data["root"] as Node3D).add_child(replacement)
	data["body"] = replacement
	data["collision_shapes"] = replacement_shapes
	# queue_free retains the old body through the replacement installation.
	body.queue_free()
	if _stab_enabled:
		nodes_us += Time.get_ticks_usec() - nodes_started
	var effects_started := Time.get_ticks_usec() if _stab_enabled else 0
	_sync_element_effects(data, chunk_coord)
	data["render_signature"] = _render_signature(chunk_coord)
	if _stab_enabled:
		var ended := Time.get_ticks_usec()
		_rebuild_total += 1
		_rebuild_counts[chunk_coord] = int(_rebuild_counts.get(chunk_coord, 0)) + 1
		for request in requests:
			_reason_counts[request.reason] = int(_reason_counts.get(request.reason, 0)) + 1
		print("STAB_REBUILD ", JSON.stringify({"timestamp_usec": ended, "coord": str(chunk_coord), "requests": requests, "duration_us": ended - started, "mesh_us": mesh_us, "collision_us": collision_us, "nodes_us": nodes_us, "effects_us": ended - effects_started}))
		stab_rebuild_samples.append({"end_usec": ended, "stages_us": Vector4(mesh_us, collision_us, nodes_us, float(ended - effects_started))})
		if stab_rebuild_samples.size() > 64:
			stab_rebuild_samples.pop_front()

func _sync_element_effects(data: Dictionary, chunk_coord: Vector3i) -> void:
	var effects := data.get("effects") as Node3D
	if effects == null:
		return
	for child in effects.get_children():
		child.queue_free()
	var positions := {VoxelBlockTypes.FIRE: [], VoxelBlockTypes.LIGHT: []}
	var chunk_data := store.get_chunk_data(chunk_coord)
	for y in range(VoxelChunkStore.CHUNK_SIZE):
		for z in range(VoxelChunkStore.CHUNK_SIZE):
			for x in range(VoxelChunkStore.CHUNK_SIZE):
				var material := int(chunk_data[VoxelChunkStore.local_index(Vector3i(x, y, z))])
				if positions.has(material):
					positions[material].append(Vector3(float(x), float(y), float(z)) * VoxelChunkStore.CELL_SIZE)
	for material in positions:
		var points: Array = positions[material]
		if points.is_empty():
			continue
		var centre := Vector3.ZERO
		for point in points:
			centre += point as Vector3
		centre /= float(points.size())
		var glow := OmniLight3D.new()
		glow.position = centre + Vector3(0.125, 0.18, 0.125)
		glow.light_color = Color("ff7a22") if material == VoxelBlockTypes.FIRE else Color("ffe66b")
		glow.light_energy = 2.4 if material == VoxelBlockTypes.FIRE else 1.6
		glow.omni_range = 4.5 if material == VoxelBlockTypes.FIRE else 3.0
		effects.add_child(glow)
		if material == VoxelBlockTypes.FIRE:
			var embers := CPUParticles3D.new()
			embers.position = glow.position
			embers.amount = mini(24, points.size() * 3)
			embers.lifetime = 1.35
			embers.emitting = true
			embers.direction = Vector3.UP
			embers.spread = 28.0
			embers.initial_velocity_min = 0.35
			embers.initial_velocity_max = 0.75
			var ember_mesh := SphereMesh.new()
			ember_mesh.radius = 0.025
			ember_mesh.height = 0.05
			var ember_mat := StandardMaterial3D.new()
			ember_mat.emission_enabled = true
			ember_mat.emission = Color("ff9b2f")
			ember_mat.emission_energy_multiplier = 5.0
			ember_mesh.material = ember_mat
			embers.mesh = ember_mesh
			effects.add_child(embers)

## Rebuilds all chunks currently present in the store.
func update_all_chunks() -> void:
	if store == null:
		return
	var caller := _request_caller()
	for c in store.get_chunk_coords():
		update_chunk(c, true, "refresh", caller)

## Selective batch update for affected chunks.
func update_chunks(affected: Array[Vector3i], immediate: bool = false, reason: String = "refresh") -> void:
	if reason != "refresh":
		invalidate_cache(affected)
	var caller := _request_caller()
	for i in affected.size():
		update_chunk(affected[i], immediate, "neighbor_update" if i > 0 and reason != "refresh" else reason, caller)

func get_total_triangles() -> int:
	var total := 0
	for c in chunk_nodes:
		var data: Dictionary = chunk_nodes[c]
		var mesh_inst: MeshInstance3D = data["mesh_inst"]
		if mesh_inst != null and mesh_inst.mesh != null:
			var m := mesh_inst.mesh
			for s in range(m.get_surface_count()):
				var arrs := m.surface_get_arrays(s)
				if arrs.size() > Mesh.ARRAY_INDEX and arrs[Mesh.ARRAY_INDEX] != null:
					total += (arrs[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
	return total

func clear_all() -> void:
	for c in chunk_nodes.keys():
		_destroy_chunk_node(c)
	chunk_nodes.clear()
