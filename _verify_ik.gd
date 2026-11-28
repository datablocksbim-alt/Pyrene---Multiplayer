extends SceneTree
func _init() -> void:
	var p := HybridPlayer.new()
	root.add_child(p)
	var skel := p._visual_root.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
	var ik := p._ik
	ik.update_ik(0.016, Vector3(0, 0, -4.2), ProceduralIKLocomotion.GaitMode.NORMAL_WALK, false, false, true)
	ik.update_ik(0.15, Vector3(0, 0, -4.2), ProceduralIKLocomotion.GaitMode.NORMAL_WALK, false, false, true)
	var lh := p.to_local(skel.to_global(skel.get_bone_global_pose(skel.find_bone("mixamorig_LeftUpLeg")).origin))
	var lk := p.to_local(skel.to_global(skel.get_bone_global_pose(skel.find_bone("mixamorig_LeftLeg")).origin))
	var lf := p.to_local(skel.to_global(skel.get_bone_global_pose(skel.find_bone("mixamorig_LeftFoot")).origin))
	var rf := p.to_local(skel.to_global(skel.get_bone_global_pose(skel.find_bone("mixamorig_RightFoot")).origin))
	print("WALK L_Hip:", lh, " L_Knee:", lk, " L_Foot:", lf, " R_Foot:", rf)
	ik.update_ik(0.15, Vector3(-4.2, 0, 0), ProceduralIKLocomotion.GaitMode.NORMAL_WALK, false, false, true)
	lf = p.to_local(skel.to_global(skel.get_bone_global_pose(skel.find_bone("mixamorig_LeftFoot")).origin))
	rf = p.to_local(skel.to_global(skel.get_bone_global_pose(skel.find_bone("mixamorig_RightFoot")).origin))
	print("SIDE_LEFT L_Foot:", lf, " R_Foot:", rf)
	quit()
