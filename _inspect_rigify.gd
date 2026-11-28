extends SceneTree
func _init() -> void:
	var s: PackedScene = load("res://assets/characters/robot_002_rigify.glb")
	var inst := s.instantiate()
	var skel := inst.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
	var names: Array[String] = []
	for i in range(skel.get_bone_count()):
		names.append(skel.get_bone_name(i))
	print("Rigify Skeleton3D bones (", names.size(), "): ", names)
	var mi := inst.find_children("*", "MeshInstance3D", true, false)[0] as MeshInstance3D
	print("Mesh aabb:", mi.get_aabb())
	quit()
