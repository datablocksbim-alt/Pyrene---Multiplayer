class_name ShotResolver
extends RefCounted

## Two-stage muzzle-authoritative shot resolution:
## 1. Aim ray from camera determines intended aim_point.
## 2. Actual shot ray from weapon Muzzle to aim_point resolves cover obstruction and hit target.

static func resolve_shot(
	space: PhysicsDirectSpaceState3D,
	aim_origin: Vector3,
	aim_direction: Vector3,
	muzzle_origin: Vector3,
	range_m: float,
	collision_mask: int,
	exclude: Array[RID]
) -> Dictionary:
	var clean_dir: Vector3 = aim_direction.normalized() if aim_direction.length_squared() > 0.0001 else Vector3.FORWARD
	var aim_end: Vector3 = aim_origin + clean_dir * range_m

	if space == null:
		return {
			"origin": muzzle_origin,
			"direction": clean_dir,
			"aim_point": aim_end,
			"end": muzzle_origin + clean_dir * range_m,
			"hit": {},
			"obstructed": false,
		}

	var aim_query := PhysicsRayQueryParameters3D.create(
		aim_origin,
		aim_end,
		collision_mask,
		exclude
	)
	var aim_hit: Dictionary = space.intersect_ray(aim_query)
	var aim_point: Vector3 = aim_end
	if not aim_hit.is_empty():
		aim_point = aim_hit["position"] as Vector3

	var delta_to_aim: Vector3 = aim_point - muzzle_origin
	var shot_direction: Vector3 = delta_to_aim.normalized() if delta_to_aim.length_squared() > 0.0001 else clean_dir
	var muzzle_end: Vector3 = muzzle_origin + shot_direction * range_m

	var shot_query := PhysicsRayQueryParameters3D.create(
		muzzle_origin,
		muzzle_end,
		collision_mask,
		exclude
	)
	var hit: Dictionary = space.intersect_ray(shot_query)
	var end_point: Vector3 = muzzle_end
	var obstructed: bool = false

	if not hit.is_empty():
		end_point = hit["position"] as Vector3
		if end_point.distance_to(aim_point) > 0.45:
			obstructed = true

	return {
		"origin": muzzle_origin,
		"direction": shot_direction,
		"aim_point": aim_point,
		"end": end_point,
		"hit": hit,
		"obstructed": obstructed,
	}

static func classify_hit(hit: Dictionary, chunk_store: VoxelChunkStore) -> Dictionary:
	if hit.is_empty():
		return {
			"category": &"none",
			"surface_type": &"none",
			"vitals": null,
			"collider": null,
		}

	var collider: Object = hit.get("collider", null)
	var hit_pos: Vector3 = hit["position"] as Vector3
	var hit_normal: Vector3 = hit["normal"] as Vector3

	if collider is Node:
		var node := collider as Node
		var vitals: HealthVitals = _find_vitals(node)
		if vitals != null:
			return {
				"category": &"character",
				"surface_type": &"character",
				"vitals": vitals,
				"collider": node,
			}

		if node.has_meta(&"surface_type"):
			return {
				"category": &"world",
				"surface_type": node.get_meta(&"surface_type") as StringName,
				"vitals": null,
				"collider": node,
			}

		if node is VoxelDebrisBody:
			return {
				"category": &"world",
				"surface_type": &"stone",
				"vitals": null,
				"collider": node,
			}

	if chunk_store != null:
		var cell: Vector3i = VoxelChunkStore.hit_to_grid(hit_pos, hit_normal)
		if not chunk_store.has_block(cell):
			cell = VoxelChunkStore.world_to_grid(hit_pos - hit_normal.normalized() * 0.06)
		if chunk_store.has_block(cell):
			var mat_id: int = chunk_store.get_material(cell)
			var surf: StringName = &"stone"
			match mat_id:
				VoxelBlockTypes.EARTH, VoxelBlockTypes.GRASS, VoxelBlockTypes.WOOD:
					surf = &"earth"
				VoxelBlockTypes.ORE:
					surf = &"metal"
				_:
					surf = &"stone"
			return {
				"category": &"voxel",
				"surface_type": surf,
				"vitals": null,
				"collider": collider,
			}

	return {
		"category": &"world",
		"surface_type": &"stone",
		"vitals": null,
		"collider": collider,
	}

static func _find_vitals(node: Node) -> HealthVitals:
	var cur: Node = node
	var depth: int = 0
	while cur != null and depth < 4:
		var v := cur.get_node_or_null("HealthVitals") as HealthVitals
		if v != null:
			return v
		if cur is HealthVitals:
			return cur as HealthVitals
		cur = cur.get_parent()
		depth += 1
	return null
