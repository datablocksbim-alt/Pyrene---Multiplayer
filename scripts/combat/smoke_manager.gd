class_name SmokeManager
extends Node3D

## Tracks active tactical smoke clouds and answers authoritative smoke coverage queries.
## Smoke grenades blind enemies strictly within each cloud's active coverage radius.

var active_clouds: Array[SmokeCloud] = []

func spawn_smoke_cloud(world_position: Vector3, already_elapsed_sec: float = 0.0) -> SmokeCloud:
	var cloud := SmokeCloud.new()
	add_child(cloud)
	cloud.global_position = world_position
	cloud.start_synced(already_elapsed_sec)
	active_clouds.append(cloud)
	cloud.tree_exited.connect(_prune_invalid_clouds)
	return cloud

func is_position_in_smoke(world_pos: Vector3) -> bool:
	_prune_invalid_clouds()
	for cloud in active_clouds:
		if cloud.current_radius <= 0.15:
			continue
		var c_pos: Vector3 = cloud.global_position
		var flat_d: float = Vector2(world_pos.x - c_pos.x, world_pos.z - c_pos.z).length()
		var dy: float = world_pos.y - c_pos.y
		if flat_d <= cloud.current_radius and dy >= -0.8 and dy <= cloud.current_radius * 1.15:
			return true
	return false

func apply_thruster_wind_gust(origin: Vector3, radius_m: float, strength: float, delta: float) -> int:
	_prune_invalid_clouds()
	var affected: int = 0
	for cloud in active_clouds:
		if cloud.current_radius <= 0.15:
			continue
		var diff: Vector3 = cloud.global_position - origin
		var flat_diff := Vector3(diff.x, 0.0, diff.z)
		var d: float = flat_diff.length()
		if d <= radius_m + cloud.current_radius * 0.65:
			var push_dir: Vector3 = flat_diff / maxf(d, 0.05) if d > 0.05 else Vector3.BACK
			var falloff: float = 1.0 - clampf(d / maxf(radius_m + 2.0, 1.0), 0.0, 0.85)
			cloud.apply_wind_gust(push_dir, strength * falloff, delta)
			affected += 1
	return affected

func is_line_obscured(start: Vector3, finish: Vector3) -> bool:
	_prune_invalid_clouds()
	return segment_obscured_by_smoke(start, finish, active_clouds)

static func segment_obscured_by_smoke(
	start: Vector3,
	finish: Vector3,
	clouds: Array[SmokeCloud]
) -> bool:
	for cloud in clouds:
		if not is_instance_valid(cloud) or cloud.is_queued_for_deletion():
			continue
		if cloud.current_radius <= 0.05:
			continue
		var center: Vector3 = cloud.global_position + Vector3(0.0, cloud.current_radius * 0.45, 0.0)
		var closest: Vector3 = Geometry3D.get_closest_point_to_segment(center, start, finish)
		if closest.distance_to(center) <= cloud.current_radius:
			return true
	return false

func _prune_invalid_clouds() -> void:
	var valid: Array[SmokeCloud] = []
	for cloud in active_clouds:
		if is_instance_valid(cloud) and not cloud.is_queued_for_deletion():
			valid.append(cloud)
	active_clouds = valid
