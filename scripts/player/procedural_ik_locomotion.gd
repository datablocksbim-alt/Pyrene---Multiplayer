extends Node
class_name ProceduralIKLocomotion

## Coordinate-system-independent Procedural IK Locomotion for Mixamo Skeleton3D.
## All IK targets, strides, lifts, and knee poles are computed in CharacterBody3D meter space
## (+Y = Up, -Z = Forward, +X = Right) and transformed cleanly into Skeleton3D space.

enum GaitMode {
	IDLE,
	SLOW_WALK,
	NORMAL_WALK,
	SPRINT,
}

const BONE_HIPS := &"DEF-spine"
const BONE_SPINE := &"DEF-spine.001"
const BONE_SPINE1 := &"DEF-spine.002"
const BONE_SPINE2 := &"DEF-spine.003"
const BONE_NECK := &"DEF-spine.005"
const BONE_L_UP_LEG := &"DEF-thigh.L"
const BONE_L_LEG := &"DEF-shin.L"
const BONE_L_FOOT := &"DEF-foot.L"
const BONE_L_TOE := &"DEF-toe.L"
const BONE_R_UP_LEG := &"DEF-thigh.R"
const BONE_R_LEG := &"DEF-shin.R"
const BONE_R_FOOT := &"DEF-foot.R"
const BONE_R_TOE := &"DEF-toe.R"
const BONE_L_ARM := &"DEF-upper_arm.L"
const BONE_L_FOREARM := &"DEF-forearm.L"
const BONE_R_ARM := &"DEF-upper_arm.R"
const BONE_R_FOREARM := &"DEF-forearm.R"

var _skeleton: Skeleton3D
var _character_body: CharacterBody3D
var _bones: Dictionary = {} # StringName -> int
var _rest_measured: bool = false

# Measured in CharacterBody3D meter space (+Y up, -Z forward, +X right)
var _thigh_len_m: float = 0.40
var _shin_len_m: float = 0.36
var _hip_rest_pos_skel: Vector3 = Vector3.ZERO
var _l_foot_rest_char: Vector3 = Vector3(0.14, 0.08, 0.0)
var _r_foot_rest_char: Vector3 = Vector3(-0.14, 0.08, 0.0)

var _gait_phase: float = 0.0
var _crouch_blend: float = 0.0
var _carry_blend: float = 0.0
var _throw_timer: float = 0.0
var _throw_duration: float = 0.42

func setup(skeleton: Skeleton3D, body: CharacterBody3D) -> void:
	_skeleton = skeleton
	_character_body = body
	_rest_measured = false
	if _skeleton == null or _character_body == null:
		return
	if not _rest_measured:
		_measure_rest_in_tree()
		if not _rest_measured:
			return

	var needed: Array[StringName] = [
		BONE_HIPS, BONE_SPINE, BONE_SPINE1, BONE_SPINE2, BONE_NECK,
		BONE_L_UP_LEG, BONE_L_LEG, BONE_L_FOOT, BONE_L_TOE,
		BONE_R_UP_LEG, BONE_R_LEG, BONE_R_FOOT, BONE_R_TOE,
		BONE_L_ARM, BONE_L_FOREARM, BONE_R_ARM, BONE_R_FOREARM
	]
	for bname in needed:
		_bones[bname] = _skeleton.find_bone(bname)

	var hips := _idx(BONE_HIPS)
	if hips >= 0:
		_hip_rest_pos_skel = _skeleton.get_bone_rest(hips).origin

func _measure_rest_in_tree() -> void:
	if _rest_measured or _skeleton == null or _character_body == null:
		return
	if not _skeleton.is_inside_tree() or not _character_body.is_inside_tree():
		return
	var l_up := _idx(BONE_L_UP_LEG)
	var l_leg := _idx(BONE_L_LEG)
	var l_foot := _idx(BONE_L_FOOT)
	var r_foot := _idx(BONE_R_FOOT)

	if l_up >= 0 and l_leg >= 0 and l_foot >= 0:
		var p_up_c := _skel_to_char(_skeleton.get_bone_global_rest(l_up).origin)
		var p_leg_c := _skel_to_char(_skeleton.get_bone_global_rest(l_leg).origin)
		var p_foot_c := _skel_to_char(_skeleton.get_bone_global_rest(l_foot).origin)
		_thigh_len_m = maxf(p_up_c.distance_to(p_leg_c), 0.15)
		_shin_len_m = maxf(p_leg_c.distance_to(p_foot_c), 0.15)
		_l_foot_rest_char = p_foot_c
	if r_foot >= 0:
		_r_foot_rest_char = _skel_to_char(_skeleton.get_bone_global_rest(r_foot).origin)
	_rest_measured = true

func trigger_throw() -> void:
	_throw_timer = _throw_duration

func update_ik(
	delta: float,
	local_velocity: Vector3,
	gait: int,
	is_crouching: bool,
	is_carrying: bool,
	is_grounded: bool,
	is_first_person: bool = false,
	preserve_base_pose: bool = false
) -> void:
	if _skeleton == null or _character_body == null:
		return
	if not _rest_measured:
		_measure_rest_in_tree()
		if not _rest_measured:
			return

	if not preserve_base_pose:
		_skeleton.reset_bone_poses()
	else:
		# Keep Mixamo clips centered in capsule XZ; lock Y during Jump_Up
		var h_idx := _idx(BONE_HIPS)
		if h_idx >= 0:
			var hp := _skeleton.get_bone_pose_position(h_idx)
			hp.x = _hip_rest_pos_skel.x
			hp.z = _hip_rest_pos_skel.z
			if not is_grounded:
				hp.y = _hip_rest_pos_skel.y
			_skeleton.set_bone_pose_position(h_idx, hp)

	# Hide head/neck in 1st person
	var neck_idx := _idx(BONE_NECK)
	if neck_idx >= 0 and is_first_person:
		_skeleton.set_bone_pose_scale(neck_idx, Vector3(0.001, 0.001, 0.001))

	_crouch_blend = move_toward(_crouch_blend, 1.0 if is_crouching else 0.0, delta * 8.0)
	_carry_blend = move_toward(_carry_blend, 1.0 if is_carrying else 0.0, delta * 7.0)
	if _throw_timer > 0.0:
		_throw_timer = maxf(0.0, _throw_timer - delta)

	var speed := Vector2(local_velocity.x, local_velocity.z).length()
	var move_dir := Vector3.ZERO
	if speed > 0.05:
		move_dir = Vector3(local_velocity.x, 0.0, local_velocity.z).normalized()

	var stride_len := 0.0
	var step_height := 0.0
	var cadence := 0.0
	var forward_lean := 0.0
	var arm_swing_amp := 0.0

	match gait:
		GaitMode.SLOW_WALK:
			stride_len = 0.34
			step_height = 0.07
			cadence = 5.5
			forward_lean = 0.05
			arm_swing_amp = 0.25
		GaitMode.NORMAL_WALK:
			stride_len = 0.58
			step_height = 0.13
			cadence = 8.4
			forward_lean = 0.09
			arm_swing_amp = 0.50
		GaitMode.SPRINT:
			stride_len = 0.84
			step_height = 0.18
			cadence = 11.8
			forward_lean = 0.24
			arm_swing_amp = 0.85
		_:
			stride_len = 0.0
			step_height = 0.0
			cadence = 1.8
			forward_lean = 0.0
			arm_swing_amp = 0.0

	if not is_grounded:
		stride_len = 0.30
		step_height = 0.14
	elif speed > 0.1:
		_gait_phase = wrapf(_gait_phase + delta * cadence, 0.0, TAU)
	else:
		_gait_phase = wrapf(_gait_phase + delta * 1.5, 0.0, TAU)

	if not preserve_base_pose:
		# 1. Pelvis drop for crouch + natural stride bob (in character meters -> skeleton space)
		var bob_m := -absf(sin(_gait_phase)) * (0.045 if gait == GaitMode.SPRINT else 0.025) if (speed > 0.1 and is_grounded) else 0.0
		var crouch_m := -0.36 * _crouch_blend
		var hips_idx := _idx(BONE_HIPS)
		if hips_idx >= 0:
			var hip_char := _skel_to_char(_hip_rest_pos_skel)
			# Note: Hips rest is relative to skeleton origin
			var offset_char := Vector3(0.0, crouch_m + bob_m, 0.0)
			var offset_skel := _char_vec_to_skel(offset_char)
			_skeleton.set_bone_pose_position(hips_idx, _hip_rest_pos_skel + offset_skel)

		# 2. Spine forward lean (Character +X pitch -> forward lean)
		var spine_lean := forward_lean + (0.28 * _crouch_blend)
		_apply_char_delta_rotation(BONE_SPINE, Quaternion(Vector3.LEFT, spine_lean * 0.5))
		_apply_char_delta_rotation(BONE_SPINE1, Quaternion(Vector3.LEFT, spine_lean * 0.5))

		# 3. 2-Bone Leg IK in CharacterBody3D meter space (+Y up, -Z forward, +X right)
		var l_target_c := _compute_foot_target_char(_l_foot_rest_char, _gait_phase, move_dir, stride_len, step_height, is_grounded, true)
		var r_target_c := _compute_foot_target_char(_r_foot_rest_char, _gait_phase + PI, move_dir, stride_len, step_height, is_grounded, false)

		var knee_pole_c := Vector3(0.0, 0.0, -1.0)
		_solve_two_bone_ik_char(BONE_L_UP_LEG, BONE_L_LEG, BONE_L_FOOT, l_target_c, knee_pole_c)
		_solve_two_bone_ik_char(BONE_R_UP_LEG, BONE_R_LEG, BONE_R_FOOT, r_target_c, knee_pole_c)

	# 4. Upper-Body Arms (Swing vs Carry vs Throw vs 1P Arms-to-Fingers)
	if not preserve_base_pose or _carry_blend > 0.01 or _throw_timer > 0.0 or is_first_person:
		_update_arms(speed, arm_swing_amp, gait == GaitMode.SPRINT, is_first_person)

func get_lowest_foot_world_y() -> float:
	if _skeleton == null or not _skeleton.is_inside_tree():
		return 0.0
	var lowest := INF
	for bname in [BONE_L_FOOT, BONE_R_FOOT, BONE_L_TOE, BONE_R_TOE]:
		var idx := _idx(bname)
		if idx >= 0:
			var wy := _skeleton.to_global(_skeleton.get_bone_global_pose(idx).origin).y
			if wy < lowest:
				lowest = wy
	return lowest if lowest < INF else 0.0

func _compute_foot_target_char(
	rest_char: Vector3,
	phase: float,
	move_dir: Vector3,
	stride_len: float,
	step_height: float,
	is_grounded: bool,
	is_left: bool
) -> Vector3:
	var swing := sin(phase)
	var lift := maxf(0.0, cos(phase)) * step_height
	if stride_len <= 0.001:
		lift = 0.0

	# Forward/backward along character Z (-Z = forward, +Z = back)
	var fwd_z := move_dir.z * (swing * stride_len * 0.5)

	# Lateral side-step along character X (-X = left, +X = right) without crossing legs
	var lat_x := 0.0
	if absf(move_dir.x) > 0.05:
		var lat_phase := 0.5 + 0.5 * swing # 0..1
		var side_sign := -1.0 if is_left else 1.0
		var same_side := (move_dir.x * side_sign) > 0.0
		lat_x = move_dir.x * (lat_phase if same_side else (1.0 - lat_phase)) * (stride_len * 0.6)

	var target := rest_char + Vector3(lat_x, lift, fwd_z)
	if not is_grounded:
		target.y += 0.14

	return target

func _update_arms(speed: float, swing_amp: float, is_sprinting: bool, is_first_person: bool = false) -> void:
	var swing := sin(_gait_phase) * swing_amp if speed > 0.1 else 0.0
	var sprint_bend := 1.05 if is_sprinting else 0.30

	var l_arm_pitch := swing
	var r_arm_pitch := -swing
	var l_elbow_bend := sprint_bend
	var r_elbow_bend := sprint_bend

	if is_first_person:
		var bob := sin(_gait_phase) * (0.04 if speed > 0.1 else 0.012)
		l_arm_pitch = 0.95 + bob
		r_arm_pitch = 0.95 - bob
		l_elbow_bend = 0.68
		r_elbow_bend = 0.68

	if _carry_blend > 0.01:
		l_arm_pitch = lerpf(l_arm_pitch, 0.85, _carry_blend)
		r_arm_pitch = lerpf(r_arm_pitch, 0.85, _carry_blend)
		l_elbow_bend = lerpf(l_elbow_bend, 1.15, _carry_blend)
		r_elbow_bend = lerpf(r_elbow_bend, 1.15, _carry_blend)

	if _throw_timer > 0.0:
		var t := 1.0 - (_throw_timer / _throw_duration)
		if t < 0.38:
			var k := t / 0.38
			r_arm_pitch = lerpf(r_arm_pitch, -1.65, k)
			r_elbow_bend = lerpf(r_elbow_bend, 1.35, k)
		elif t < 0.75:
			var k := (t - 0.38) / 0.37
			r_arm_pitch = lerpf(-1.65, 1.45, k)
			r_elbow_bend = lerpf(1.35, 0.15, k)
		else:
			var k := (t - 0.75) / 0.25
			r_arm_pitch = lerpf(1.45, r_arm_pitch, k)
			r_elbow_bend = lerpf(0.15, r_elbow_bend, k)

	# In character space, rotating an arm forward (+pitch) is rotation around +X (Vector3.RIGHT)
	_apply_char_delta_rotation(BONE_L_ARM, Quaternion(Vector3.RIGHT, l_arm_pitch))
	_apply_char_delta_rotation(BONE_L_FOREARM, Quaternion(Vector3.RIGHT, l_elbow_bend))
	_apply_char_delta_rotation(BONE_R_ARM, Quaternion(Vector3.RIGHT, r_arm_pitch))
	_apply_char_delta_rotation(BONE_R_FOREARM, Quaternion(Vector3.RIGHT, r_elbow_bend))

func _solve_two_bone_ik_char(
	upper_name: StringName,
	lower_name: StringName,
	end_name: StringName,
	target_char: Vector3,
	pole_dir_char: Vector3
) -> void:
	var i_up := _idx(upper_name)
	var i_low := _idx(lower_name)
	var i_end := _idx(end_name)
	if i_up < 0 or i_low < 0 or i_end < 0:
		return

	var p_up := _skel_to_char(_skeleton.get_bone_global_pose(i_up).origin)
	var p_low := _skel_to_char(_skeleton.get_bone_global_pose(i_low).origin)
	var p_end := _skel_to_char(_skeleton.get_bone_global_pose(i_end).origin)

	var to_target := target_char - p_up
	var min_d := absf(_thigh_len_m - _shin_len_m) + 0.02
	var max_d := (_thigh_len_m + _shin_len_m) - 0.005
	var dist := clampf(to_target.length(), min_d, max_d)
	if dist < 0.001:
		return
	var dir := to_target.normalized()

	var cos_hip := clampf((_thigh_len_m * _thigh_len_m + dist * dist - _shin_len_m * _shin_len_m) / (2.0 * _thigh_len_m * dist), -1.0, 1.0)
	var hip_angle := acos(cos_hip)

	# Bend axis perpendicular to dir and knee pole (forward = -Z)
	var bend_axis := dir.cross(pole_dir_char)
	if bend_axis.length_squared() < 0.0001:
		bend_axis = Vector3.RIGHT
	else:
		bend_axis = bend_axis.normalized()

	# Right-hand rule around bend_axis = dir.cross(pole_dir_char):
	# +hip_angle rotates dir (-Y) toward pole_dir_char (-Z forward) so knees always bend forward.
	var thigh_dir := dir.rotated(bend_axis, hip_angle).normalized()
	var cur_thigh_dir := (p_low - p_up).normalized()
	if cur_thigh_dir.length_squared() > 0.0001:
		var q_up_char := Quaternion(cur_thigh_dir, thigh_dir)
		_apply_char_delta_rotation(upper_name, q_up_char)

	p_low = _skel_to_char(_skeleton.get_bone_global_pose(i_low).origin)
	p_end = _skel_to_char(_skeleton.get_bone_global_pose(i_end).origin)
	var cur_shin := (p_end - p_low).normalized()
	var want_shin := (target_char - p_low).normalized()
	if cur_shin.length_squared() > 0.0001 and want_shin.length_squared() > 0.0001:
		var q_low_char := Quaternion(cur_shin, want_shin)
		_apply_char_delta_rotation(lower_name, q_low_char)

func _skel_to_char(p_skel: Vector3) -> Vector3:
	return _character_body.to_local(_skeleton.to_global(p_skel))

func _char_vec_to_skel(v_char: Vector3) -> Vector3:
	var g_origin := _character_body.global_transform.basis * Vector3.ZERO
	var g_vec := _character_body.global_transform.basis * v_char
	return _skeleton.global_transform.basis.inverse() * (g_vec - g_origin)

func _apply_char_delta_rotation(bone_name: StringName, char_delta: Quaternion) -> void:
	var idx := _idx(bone_name)
	if idx < 0:
		return
	var char_basis_rot := _character_body.global_transform.basis.get_rotation_quaternion()
	var skel_basis_rot := _skeleton.global_transform.basis.get_rotation_quaternion()
	var skel_delta := skel_basis_rot.inverse() * (char_basis_rot * char_delta * char_basis_rot.inverse()) * skel_basis_rot

	var parent_idx := _skeleton.get_bone_parent(idx)
	var parent_global_rot := Quaternion.IDENTITY
	if parent_idx >= 0:
		parent_global_rot = _skeleton.get_bone_global_pose(parent_idx).basis.get_rotation_quaternion()
	var local_delta := parent_global_rot.inverse() * skel_delta * parent_global_rot
	var cur_rot := _skeleton.get_bone_pose_rotation(idx)
	_skeleton.set_bone_pose_rotation(idx, (local_delta * cur_rot).normalized())

func _idx(bone_name: StringName) -> int:
	return int(_bones.get(bone_name, -1))
