extends CharacterBody3D
class_name HybridPlayer

## Reference-feel third-person (and optional 1P) networked Raider controller for Pyrene World.
## Locks upper-body arms/hands in the shouldered two-handed rifle hold across all stances/directions
## (never dropping hands when strafing, crouching, backing up, jumping, or dodging),
## and integrates 2 weapon slots ([1]/[2]), Smoke & Frag grenades, Flashlight ([F]),
## Combat Dodge ([Alt]), Ledge Mantle ([Space]), Supply Crates, and Hold-[E] Door Breaching.

signal state_changed(view_name: String, stance_name: String, carrying: bool)
signal confirmed_hit(hit_kind: StringName)
signal shot_fired_local(recoil_amount: float)
signal tactical_counts_changed(smoke_count: int, shield_cells: int, frag_count: int, active_grenade: StringName)
signal context_prompt_changed(prompt_text: String)

const CHARACTER_SCENE_PATH: String = "res://assets/characters/Mesh2motion Character.glb"
const WEAPON_SCENE_PATH: String = "res://assets/weapons/scifi_bullpup.tscn"

const THIRD_PERSON_HEAD_HEIGHT: float = 1.52
const THIRD_PERSON_CROUCH_HEIGHT: float = 1.06
const FIRST_PERSON_HEAD_HEIGHT: float = 1.62
const FIRST_PERSON_CROUCH_HEIGHT: float = 1.08
const MAX_STEP_HEIGHT: float = 0.45

const FLAG_CROUCH: int = 1 << 0
const FLAG_SPRINT: int = 1 << 1
const FLAG_AIM: int = 1 << 2
const FLAG_RIGHT_SHOULDER: int = 1 << 3
const FLAG_AIRBORNE: int = 1 << 4
const FLAG_RELOADING: int = 1 << 5
const FLAG_CARRYING_HEAVY: int = 1 << 6
const FLAG_CAPTURING_GOAL: int = 1 << 7

@export_group("Movement Timing")
@export var slow_walk_speed: float = 2.4
@export var heavy_carry_walk_speed: float = 3.10
@export var aim_walk_speed: float = 3.3
@export var walk_speed: float = 4.9
@export var sprint_speed: float = 7.4
@export var crouch_speed: float = 2.7
@export var accel_rate: float = 48.0
@export var decel_rate: float = 58.0
@export var pivot_multiplier: float = 1.65
@export var air_control: float = 0.35
@export var jump_velocity: float = 5.7
@export var gravity_force: float = 15.0

@export_group("Smoothness & Damping")
@export var body_yaw_lag_sharpness: float = 16.0
@export var spine_twist_sharpness: float = 16.0
@export var leg_turn_sharpness: float = 12.0
@export var lean_angle_deg: float = 5.0

@export_group("Camera & Combat")
@export var mouse_sensitivity: float = 0.0022
@export var aim_sensitivity_scale: float = 0.72
@export var shot_range: float = 75.0

var peer_id: int = 1
var is_local_player: bool = true
var session_manager: Node = null
var noise_bus: NoiseEventBus = null
var chunk_store: VoxelChunkStore
var chunk_renderer: VoxelChunkRenderer
var physics_manager: VoxelPhysicsManager

var weapon_state := WeaponState.new()
var vitals := HealthVitals.new()
var camera_rig: ThirdPersonCameraRig
var recoil_controller: RecoilController
var trajectory_preview: TrajectoryPreview

var smoke_grenades: int = 3
var frag_grenades: int = 2
var shield_cells: int = 2
var active_grenade_kind: StringName = &"smoke"
var stamina: float = 1.0
var is_sprinting_now: bool = false
var flashlight_on: bool = false

var _pause_suppressed: bool = false
var _radial_suppressed: bool = false
var _first_person: bool = false
var _is_crouching: bool = false
var _is_aiming: bool = false
var _preparing_throw: bool = false
var _throw_cooldown: float = 0.0
var _smoke_regen_accum: float = 0.0
var _dodge_timer: float = 0.0
var _dodge_cooldown: float = 0.0
var _dodge_vel: Vector3 = Vector3.ZERO
var _mantle_timer: float = 0.0
var _mantle_vel: Vector3 = Vector3.ZERO
var _step_visual_offset_y: float = 0.0
var _breach_progress: float = 0.0
var _step_noise_accum: float = 0.0

var _aim_yaw: float = 0.0
var _pitch: float = -0.12
var _smoothed_head_y: float = THIRD_PERSON_HEAD_HEIGHT

var _spring_arm: SpringArm3D
var _camera: Camera3D
var _voice_player_3d: AudioStreamPlayer3D = null
var _voice_playback: AudioStreamGeneratorPlayback = null

var _visual_root: Node3D
var _skeleton: Skeleton3D
var _neck_bone_idx: int = -1
var _spine01_bone_idx: int = -1
var _spine_bone_idx: int = -1
var _hand_l_bone_idx: int = -1
var _hand_r_bone_idx: int = -1
var _upper_bone_indices: PackedInt32Array = PackedInt32Array()
var _upper_rifle_rots: Array[Quaternion] = []
var _upper_rifle_positions: Array[Vector3] = []
var _upper_carry_rots: Array[Quaternion] = []
var _upper_carry_positions: Array[Vector3] = []
var _anim_player: AnimationPlayer
var _active_clip: StringName = &""
var _upper_overlay_timer: float = 0.0
var _arm_lock_blend: float = 1.0
var _carry_pose_blend: float = 0.0

var _weapon_attach: BoneAttachment3D
var _weapon_node: Node3D
var _weapon_grip_local_offset: Vector3 = Vector3(0.0, 0.02, 0.0)
var _sprint_lower_blend: float = 0.0
var _current_aim_point: Vector3 = Vector3(0.0, 1.4, -25.0)
var _muzzle_marker: Marker3D
var _muzzle_flash: OmniLight3D
var _flashlight_spot: SpotLight3D
var _current_spine_yaw: float = 0.0
var _current_lean: float = 0.0
var _flinch_pitch_kick: float = 0.0
var _flinch_anim_cooldown: float = 0.0

var _col_shape: CollisionShape3D
var _capsule: CapsuleShape3D
var _last_hud_key: String = ""
var _last_prompt: String = ""
var _nearby_pickup: Area3D = null
var _nearby_breach_door: Node3D = null
var _nearby_swing_door: Node3D = null
var _nearby_egg: GlowingEasterEgg = null
var _nearby_extraction_zone: ExtractionZoneController = null
var carried_egg: GlowingEasterEgg = null
var is_holding_interact: bool = false
var selected_primary_weapon: StringName = &"stitcher"
var selected_trap: StringName = &"none"

var _remote_target_pos: Vector3 = Vector3.ZERO
var _remote_target_vel: Vector3 = Vector3.ZERO
var _remote_target_yaw: float = 0.0
var _remote_target_pitch: float = -0.10
var _remote_flags: int = FLAG_RIGHT_SHOULDER

const LOOP_CLIPS: Array[StringName] = [
	&"Idle_A", &"Walk", &"Walk_Backwards", &"Strafe_left", &"Strafe_right",
	&"Run_Anime", &"Run_Stealth", &"Crouch_Idle", &"Crouch_Walk", &"Walk_Carry",
	&"Rifle_Idle", &"Rifle_Walk", &"Rifle_Run"
]

static func can_sprint_for_input(input_vec: Vector2) -> bool:
	# Sprint only when moving forward (never side-sprint; pure A/D side-step is strictly walk speed)
	return input_vec.y < -0.55 and absf(input_vec.x) <= 0.68

static func ensure_input_actions() -> void:
	var key_bindings: Dictionary = {
		&"move_forward": [KEY_W],
		&"move_back": [KEY_S],
		&"move_left": [KEY_A],
		&"move_right": [KEY_D],
		&"sprint": [KEY_SHIFT],
		&"crouch": [KEY_C],
		&"jump": [KEY_SPACE],
		&"reload": [KEY_R],
		&"throw_grenade": [KEY_G],
		&"radial_menu": [KEY_TAB],
		&"switch_shoulder": [KEY_Q, KEY_H],
		&"voice_ptt": [KEY_V],
		&"interact": [KEY_E],
		&"drop_carried": [KEY_X],
		&"toggle_view": [KEY_V],
		&"flashlight": [KEY_F],
		&"dodge": [KEY_ALT],
		&"weapon_1": [KEY_1],
		&"weapon_2": [KEY_2],
		&"cycle_grenade": [KEY_4],
		&"quick_heal": [KEY_3],
		&"pause_menu": [KEY_ESCAPE],
	}
	for action_name: StringName in key_bindings:
		if not InputMap.has_action(action_name):
			InputMap.add_action(action_name, 0.2)
			var codes: Array = key_bindings[action_name] as Array
			for code in codes:
				var ev := InputEventKey.new()
				ev.physical_keycode = int(code) as Key
				InputMap.action_add_event(action_name, ev)

	if not InputMap.has_action(&"fire"):
		InputMap.add_action(&"fire", 0.2)
		var lmb := InputEventMouseButton.new()
		lmb.button_index = MOUSE_BUTTON_LEFT
		InputMap.action_add_event(&"fire", lmb)

	if not InputMap.has_action(&"aim"):
		InputMap.add_action(&"aim", 0.2)
		var rmb := InputEventMouseButton.new()
		rmb.button_index = MOUSE_BUTTON_RIGHT
		InputMap.action_add_event(&"aim", rmb)

func _ready() -> void:
	ensure_input_actions()
	collision_layer = 1
	collision_mask = 7
	floor_snap_length = 0.30
	floor_constant_speed = true
	_aim_yaw = rotation.y
	_remote_target_pos = global_position
	_remote_target_yaw = rotation.y

	vitals.name = "HealthVitals"
	vitals.shield_fx_scale = 1.0
	vitals.shield_fx_height_offset = 0.95
	add_child(vitals)
	vitals.depleted.connect(_on_vitals_depleted)
	vitals.damaged.connect(_on_vitals_damaged)
	vitals.shield_broken.connect(_on_shield_broken)
	vitals.unshielded_flinch.connect(_on_unshielded_flinch)

	weapon_state.reload_started.connect(_on_reload_started)

	_col_shape = CollisionShape3D.new()
	_capsule = CapsuleShape3D.new()
	_capsule.radius = 0.35
	_capsule.height = 1.80
	_col_shape.shape = _capsule
	_col_shape.position = Vector3(0.0, 0.90, 0.0)
	add_child(_col_shape)

	_setup_character_visual()

	if is_local_player:
		_setup_local_camera_and_combat()
	else:
		_setup_remote_badge()

func _setup_local_camera_and_combat() -> void:
	recoil_controller = RecoilController.new()
	recoil_controller.name = "RecoilController"
	add_child(recoil_controller)

	camera_rig = ThirdPersonCameraRig.new()
	camera_rig.name = "ThirdPersonCameraRig"
	camera_rig.top_level = true
	add_child(camera_rig)
	camera_rig.snap_to_target(global_position + Vector3(0.0, THIRD_PERSON_HEAD_HEIGHT, 0.0))

	_spring_arm = SpringArm3D.new()
	_spring_arm.collision_mask = 6
	_spring_arm.add_excluded_object(get_rid())
	_spring_arm.margin = 0.06
	var arm_shape := SphereShape3D.new()
	arm_shape.radius = 0.20
	_spring_arm.shape = arm_shape
	camera_rig.add_child(_spring_arm)

	_camera = Camera3D.new()
	_camera.current = true
	_camera.fov = 68.0
	_camera.near = 0.05
	_spring_arm.add_child(_camera)

	camera_rig.setup(_camera, _spring_arm)

	trajectory_preview = TrajectoryPreview.new()
	trajectory_preview.name = "TrajectoryPreview"
	trajectory_preview.top_level = true
	add_child(trajectory_preview)
	trajectory_preview.hide_preview()

	if DisplayServer.get_name() != "headless":
		Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func _setup_remote_badge() -> void:
	var tag := Label3D.new()
	tag.text = "RAIDER_%02d" % peer_id
	tag.font_size = 28
	tag.pixel_size = 0.0045
	tag.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	tag.modulate = Color(0.42, 0.88, 1.0, 0.92)
	tag.outline_modulate = Color(0.0, 0.0, 0.0, 0.85)
	tag.position = Vector3(0.0, 2.02, 0.0)
	add_child(tag)

	_voice_player_3d = AudioStreamPlayer3D.new()
	_voice_player_3d.name = "ProximityVoice3D"
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = AudioServer.get_mix_rate()
	gen.buffer_length = 0.25
	_voice_player_3d.stream = gen
	_voice_player_3d.max_distance = 38.0
	_voice_player_3d.unit_size = 6.0
	_voice_player_3d.position = Vector3(0.0, 1.55, 0.0)
	add_child(_voice_player_3d)
	_voice_player_3d.play()
	_voice_playback = _voice_player_3d.get_stream_playback() as AudioStreamGeneratorPlayback

func push_voice_samples(samples: PackedFloat32Array) -> void:
	if _voice_playback == null or samples.is_empty():
		return
	var avail: int = _voice_playback.get_frames_available()
	var count: int = mini(avail, samples.size())
	for i in range(count):
		var s: float = samples[i]
		_voice_playback.push_frame(Vector2(s, s))

func _setup_character_visual() -> void:
	_visual_root = Node3D.new()
	_visual_root.name = "Visual"
	add_child(_visual_root)

	if ResourceLoader.exists(CHARACTER_SCENE_PATH):
		var scene: PackedScene = load(CHARACTER_SCENE_PATH) as PackedScene
		if scene != null:
			var model := scene.instantiate()
			if model is Node3D:
				(model as Node3D).rotation_degrees.y = 180.0
			_visual_root.add_child(model)
			_anim_player = model.get_node_or_null("AnimationPlayer") as AnimationPlayer
			if _anim_player == null:
				_anim_player = _find_animation_player(model)
			_skeleton = _find_skeleton(model)
			if _anim_player != null:
				_configure_looping_clips()
			if _skeleton != null:
				_neck_bone_idx = _skeleton.find_bone(&"neck_01")
				_spine01_bone_idx = _skeleton.find_bone(&"spine_01")
				_spine_bone_idx = _skeleton.find_bone(&"spine_02")
				_cache_shouldered_rifle_upper_pose(_skeleton)
				_attach_weapon_to_hand(_skeleton)
			if _anim_player != null:
				if not _anim_player.mixer_applied.is_connected(_on_mixer_applied):
					_anim_player.mixer_applied.connect(_on_mixer_applied)
				_play_clip(&"Rifle_Idle", 1.0)
			return

	var fallback := MeshInstance3D.new()
	var mesh := CapsuleMesh.new()
	mesh.radius = 0.32
	mesh.height = 1.75
	fallback.mesh = mesh
	fallback.position = Vector3(0.0, 0.875, 0.0)
	_visual_root.add_child(fallback)

func _cache_shouldered_rifle_upper_pose(skel: Skeleton3D) -> void:
	if _anim_player == null or not _anim_player.has_animation(&"Rifle_Idle"):
		return
	_hand_l_bone_idx = skel.find_bone(&"hand_l")
	_hand_r_bone_idx = skel.find_bone(&"hand_r")

	var leg_roots: Array[StringName] = [
		&"root", &"pelvis",
		&"thigh_l", &"calf_l", &"foot_l", &"ball_l", &"ball_leaf_l",
		&"thigh_r", &"calf_r", &"foot_r", &"ball_r", &"ball_leaf_r"
	]
	_upper_bone_indices.clear()
	_upper_rifle_rots.clear()
	_upper_rifle_positions.clear()
	_upper_carry_rots.clear()
	_upper_carry_positions.clear()

	# 1. Sample two-handed Walk_Carry cradle pose for heavy Easter Egg carrying
	if _anim_player.has_animation(&"Walk_Carry"):
		_anim_player.play(&"Walk_Carry")
		_anim_player.advance(0.05)
		for b_idx in range(skel.get_bone_count()):
			var bname_c: StringName = StringName(skel.get_bone_name(b_idx))
			if bname_c in leg_roots:
				continue
			_upper_carry_rots.append(skel.get_bone_pose_rotation(b_idx))
			_upper_carry_positions.append(skel.get_bone_pose_position(b_idx))

	# 2. Sample exact shouldered two-handed Rifle_Idle pose onto Skeleton3D
	_anim_player.play(&"Rifle_Idle")
	_anim_player.advance(0.01)

	for b_idx in range(skel.get_bone_count()):
		var bname: StringName = StringName(skel.get_bone_name(b_idx))
		if bname in leg_roots:
			continue
		_upper_bone_indices.append(b_idx)
		_upper_rifle_rots.append(skel.get_bone_pose_rotation(b_idx))
		_upper_rifle_positions.append(skel.get_bone_pose_position(b_idx))

func _on_mixer_applied() -> void:
	if _skeleton == null:
		return

	if _carry_pose_blend > 0.001 and _upper_bone_indices.size() == _upper_carry_rots.size():
		# When actively playing Walk_Carry at full blend, let the clip's natural two-handed carry sway drive upper body;
		# when idle/crouching/transitioning while carrying, lock upper body to the sampled two-handed carry cradle!
		if not (_active_clip == &"Walk_Carry" and _carry_pose_blend >= 0.98):
			var cw: float = clampf(_carry_pose_blend, 0.0, 1.0)
			for i in range(_upper_bone_indices.size()):
				var b_idx_c: int = _upper_bone_indices[i]
				var cur_rc: Quaternion = _skeleton.get_bone_pose_rotation(b_idx_c)
				var cur_pc: Vector3 = _skeleton.get_bone_pose_position(b_idx_c)
				_skeleton.set_bone_pose_rotation(b_idx_c, cur_rc.slerp(_upper_carry_rots[i], cw))
				_skeleton.set_bone_pose_position(b_idx_c, cur_pc.lerp(_upper_carry_positions[i], cw))
		if (_is_crouching or _active_clip in [&"Crouch_Idle", &"Crouch_Walk"]) and _spine01_bone_idx >= 0:
			var sp1_c: Quaternion = _skeleton.get_bone_pose_rotation(_spine01_bone_idx)
			_skeleton.set_bone_pose_rotation(_spine01_bone_idx, (sp1_c * Quaternion(Vector3.RIGHT, -0.30 * _carry_pose_blend)).normalized())
	else:
		var w: float = clampf(_arm_lock_blend, 0.0, 1.0)
		if w > 0.001 and _upper_bone_indices.size() == _upper_rifle_rots.size():
			for i in range(_upper_bone_indices.size()):
				var b_idx: int = _upper_bone_indices[i]
				if w >= 0.999:
					_skeleton.set_bone_pose_rotation(b_idx, _upper_rifle_rots[i])
					_skeleton.set_bone_pose_position(b_idx, _upper_rifle_positions[i])
				else:
					var cur_r: Quaternion = _skeleton.get_bone_pose_rotation(b_idx)
					var cur_p: Vector3 = _skeleton.get_bone_pose_position(b_idx)
					_skeleton.set_bone_pose_rotation(b_idx, cur_r.slerp(_upper_rifle_rots[i], w))
					_skeleton.set_bone_pose_position(b_idx, cur_p.lerp(_upper_rifle_positions[i], w))

		# Counter-level crouch pelvis forward tilt so hands stay chest-high even in deep crouch
		if (_is_crouching or _active_clip in [&"Crouch_Idle", &"Crouch_Walk"]) and _spine01_bone_idx >= 0 and w > 0.2:
			var sp1_base: Quaternion = _skeleton.get_bone_pose_rotation(_spine01_bone_idx)
			var upright_comp := Quaternion(Vector3.RIGHT, -0.34 * w)
			_skeleton.set_bone_pose_rotation(_spine01_bone_idx, (sp1_base * upright_comp).normalized())

	# Apply bounded upper-torso aim yaw, pitch & unshielded hit-flinch recoil on spine_02
	if _spine_bone_idx >= 0 and not _first_person:
		var yaw_val: float = _current_spine_yaw
		var pitch_val: float = clampf(-_pitch * 0.42 - _flinch_pitch_kick, -0.58, 0.45)
		if absf(yaw_val) > 0.0005 or absf(pitch_val) > 0.0005:
			var base_rot: Quaternion = _skeleton.get_bone_pose_rotation(_spine_bone_idx)
			var twist_y := Quaternion(Vector3.UP, yaw_val)
			var twist_x := Quaternion(Vector3.RIGHT, pitch_val)
			_skeleton.set_bone_pose_rotation(_spine_bone_idx, (base_rot * twist_y * twist_x).normalized())

	if _neck_bone_idx >= 0:
		_skeleton.set_bone_pose_scale(
			_neck_bone_idx,
			Vector3(0.001, 0.001, 0.001) if (_first_person and is_local_player) else Vector3.ONE
		)

func _attach_weapon_to_hand(skel: Skeleton3D) -> void:
	if not ResourceLoader.exists(WEAPON_SCENE_PATH):
		return
	var hand_idx: int = skel.find_bone(&"hand_r")
	if hand_idx < 0:
		return
	_weapon_attach = BoneAttachment3D.new()
	_weapon_attach.name = "RightHandWeapon"
	_weapon_attach.bone_name = &"hand_r"
	skel.add_child(_weapon_attach)

	var weapon_scene: PackedScene = load(WEAPON_SCENE_PATH) as PackedScene
	if weapon_scene != null:
		_weapon_node = weapon_scene.instantiate() as Node3D
		if _weapon_node != null:
			_weapon_node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
			_weapon_attach.add_child(_weapon_node)
			_muzzle_marker = _weapon_node.get_node_or_null("Muzzle") as Marker3D
			_muzzle_flash = _weapon_node.get_node_or_null("Muzzle/MuzzleFlash") as OmniLight3D
			if _muzzle_flash != null:
				_muzzle_flash.visible = false

			# Tactical barrel flashlight ([F] key, inspired by 070920.mp4 bunker exploration)
			_flashlight_spot = SpotLight3D.new()
			_flashlight_spot.name = "TacticalFlashlight"
			_flashlight_spot.visible = false
			_flashlight_spot.light_color = Color(0.95, 0.97, 1.0)
			_flashlight_spot.light_energy = 3.8
			_flashlight_spot.spot_range = 24.0
			_flashlight_spot.spot_angle = 26.0
			_flashlight_spot.position = Vector3(0.0, 0.06, -0.48)
			_weapon_node.add_child(_flashlight_spot)

	if not skel.skeleton_updated.is_connected(_on_skeleton_updated):
		skel.skeleton_updated.connect(_on_skeleton_updated)

func set_pause_suppressed(suppressed: bool) -> void:
	_pause_suppressed = suppressed
	if suppressed:
		_is_aiming = false
		_breach_progress = 0.0
		if _preparing_throw:
			_cancel_throw_preview()
	_refresh_mouse_capture()

func set_radial_suppressed(suppressed: bool) -> void:
	_radial_suppressed = suppressed
	if suppressed:
		_is_aiming = false
	_refresh_mouse_capture()

func is_combat_input_suppressed() -> bool:
	return _pause_suppressed or _radial_suppressed

func _refresh_mouse_capture() -> void:
	if not is_local_player or DisplayServer.get_name() == "headless":
		return
	if _pause_suppressed or _radial_suppressed:
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	else:
		Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func handle_radial_selection(slot_id: StringName) -> void:
	match slot_id:
		&"stitcher":
			_cancel_throw_preview()
			weapon_state.switch_weapon(&"stitcher")
		&"anvil":
			_cancel_throw_preview()
			weapon_state.switch_weapon(&"anvil")
		&"smoke_grenade":
			active_grenade_kind = &"smoke"
			_emit_tactical_counts()
			if smoke_grenades > 0 and _throw_cooldown <= 0.0:
				_preparing_throw = true
		&"frag_grenade":
			active_grenade_kind = &"frag"
			_emit_tactical_counts()
			if frag_grenades > 0 and _throw_cooldown <= 0.0:
				_preparing_throw = true
		&"shield_cell":
			_use_shield_cell()
		&"toggle_flashlight":
			_toggle_flashlight()

func _use_shield_cell() -> void:
	if shield_cells > 0 and vitals.shield < vitals.max_shield:
		shield_cells -= 1
		vitals.recharge_shield(25.0)
		ImpactEffect.play_procedural_2d(self, &"reload", -6.0)
		_emit_tactical_counts()

func _toggle_flashlight() -> void:
	flashlight_on = not flashlight_on
	if _flashlight_spot != null:
		_flashlight_spot.visible = flashlight_on
	ImpactEffect.play_procedural_2d(self, &"reload", -9.0)

func _emit_tactical_counts() -> void:
	tactical_counts_changed.emit(smoke_grenades, shield_cells, frag_grenades, active_grenade_kind)

func _unhandled_input(event: InputEvent) -> void:
	if not is_local_player or _pause_suppressed:
		return

	if event is InputEventMouseMotion and not _radial_suppressed:
		if Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
			var mm := event as InputEventMouseMotion
			var sens: float = mouse_sensitivity * (aim_sensitivity_scale if _is_aiming else 1.0)
			_aim_yaw -= mm.relative.x * sens
			_pitch = clampf(_pitch - mm.relative.y * sens, deg_to_rad(-78.0), deg_to_rad(78.0))
			return

	if event is InputEventMouseButton and not _radial_suppressed:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			if DisplayServer.get_name() != "headless" and Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED:
				Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
				return
			if _preparing_throw:
				_release_throw()
				return

	if event.is_action_pressed(&"switch_shoulder"):
		if camera_rig != null:
			camera_rig.switch_shoulder()
	elif event.is_action_pressed(&"toggle_view"):
		_toggle_view_mode()
	elif event.is_action_pressed(&"flashlight") and not _radial_suppressed:
		_toggle_flashlight()
	elif event.is_action_pressed(&"weapon_1") and not _radial_suppressed:
		_cancel_throw_preview()
		if weapon_state.switch_weapon(&"stitcher"):
			ImpactEffect.play_procedural_2d(self, &"reload", -7.0)
	elif event.is_action_pressed(&"weapon_2") and not _radial_suppressed:
		_cancel_throw_preview()
		if weapon_state.switch_weapon(&"anvil"):
			ImpactEffect.play_procedural_2d(self, &"reload", -7.0)
	elif event.is_action_pressed(&"quick_heal") and not _radial_suppressed:
		_use_shield_cell()
	elif event.is_action_pressed(&"cycle_grenade") and not _radial_suppressed:
		active_grenade_kind = &"frag" if active_grenade_kind == &"smoke" else &"smoke"
		_emit_tactical_counts()
	elif event.is_action_pressed(&"crouch"):
		_is_crouching = not _is_crouching
	elif event.is_action_pressed(&"dodge") and not _radial_suppressed:
		_try_combat_dodge()
	elif event.is_action_pressed(&"reload") and not _radial_suppressed:
		_try_start_reload()
	elif event.is_action_pressed(&"drop_carried") and not _radial_suppressed:
		if is_carrying_heavy_item():
			drop_carried_egg()
	elif event.is_action_pressed(&"interact") and not _radial_suppressed:
		_handle_interact_pressed()
	elif event.is_action_pressed(&"throw_grenade") and not _radial_suppressed:
		if not is_carrying_heavy_item() and _get_active_grenade_count() > 0 and _throw_cooldown <= 0.0 and vitals.is_alive():
			_preparing_throw = true
	elif event.is_action_released(&"throw_grenade"):
		if _preparing_throw:
			_release_throw()
	elif event.is_action_pressed(&"aim") and _preparing_throw:
		_cancel_throw_preview()

func _try_combat_dodge() -> void:
	if is_carrying_heavy_item():
		return
	if _dodge_cooldown > 0.0 or not is_on_floor() or stamina < 0.25 or not vitals.is_alive():
		return
	stamina = maxf(0.0, stamina - 0.28)
	_dodge_cooldown = 0.72
	_dodge_timer = 0.26
	_is_crouching = false
	if noise_bus != null:
		noise_bus.emit_noise(global_position, NoiseEventBus.RADIUS_SPRINT_STEP, NoiseEventBus.TIER_MOVEMENT_LOUD, peer_id, &"dodge")

	var in_vec: Vector2 = Input.get_vector(&"move_left", &"move_right", &"move_forward", &"move_back")
	var aim_b := Basis(Vector3.UP, _aim_yaw)
	if in_vec.length_squared() < 0.05:
		_dodge_vel = (aim_b * Vector3.BACK) * 9.8
		_play_clip(&"Dodge_back", 1.25, true)
	elif absf(in_vec.x) >= absf(in_vec.y):
		_dodge_vel = (aim_b * Vector3(signf(in_vec.x), 0.0, 0.0)) * 10.2
		_play_clip(&"Dodge_left" if in_vec.x < 0.0 else &"Dodge_right", 1.25, true)
	else:
		_dodge_vel = (aim_b * Vector3(in_vec.x, 0.0, in_vec.y).normalized()) * 10.2
		_play_clip(&"Dodge_back" if in_vec.y > 0.0 else &"Rifle_Run", 1.25, true)

func _can_ledge_mantle() -> bool:
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space == null:
		return false
	var fwd: Vector3 = -(Basis(Vector3.UP, _aim_yaw).z).normalized()
	var low_from: Vector3 = global_position + Vector3(0.0, 0.75, 0.0)
	var low_to: Vector3 = low_from + fwd * 1.05
	var mid_from: Vector3 = global_position + Vector3(0.0, 1.55, 0.0)
	var mid_to: Vector3 = mid_from + fwd * 1.15
	var high_from: Vector3 = global_position + Vector3(0.0, 2.05, 0.0)
	var high_to: Vector3 = high_from + fwd * 1.05

	var hit_low: Dictionary = space.intersect_ray(PhysicsRayQueryParameters3D.create(low_from, low_to, 6, [get_rid()]))
	if hit_low.is_empty():
		return false
	var hit_mid: Dictionary = space.intersect_ray(PhysicsRayQueryParameters3D.create(mid_from, mid_to, 6, [get_rid()]))
	var hit_high: Dictionary = space.intersect_ray(PhysicsRayQueryParameters3D.create(high_from, high_to, 6, [get_rid()]))
	# Allow climbing over a small wall (high clear) OR through a window opening (mid clear)
	return hit_high.is_empty() or hit_mid.is_empty()

func _try_ledge_mantle() -> bool:
	if not _can_ledge_mantle():
		return false
	var fwd: Vector3 = -(Basis(Vector3.UP, _aim_yaw).z).normalized()
	velocity.y = jump_velocity * 1.25
	_mantle_vel = fwd * 4.8
	_mantle_timer = 0.28
	_play_upper_action(&"Jump_Start", 0.30, 1.35)
	return true

func _physics_process(delta: float) -> void:
	if not is_local_player:
		_physics_process_remote(delta)
		return

	weapon_state.tick(delta)
	if _throw_cooldown > 0.0:
		_throw_cooldown = maxf(0.0, _throw_cooldown - delta)
	if _dodge_cooldown > 0.0:
		_dodge_cooldown = maxf(0.0, _dodge_cooldown - delta)
	if _mantle_timer > 0.0:
		_mantle_timer = maxf(0.0, _mantle_timer - delta)
	if _flinch_anim_cooldown > 0.0:
		_flinch_anim_cooldown = maxf(0.0, _flinch_anim_cooldown - delta)
	if _flinch_pitch_kick > 0.0:
		_flinch_pitch_kick = move_toward(_flinch_pitch_kick, 0.0, delta * 1.45)

	if smoke_grenades < 3:
		_smoke_regen_accum += delta
		if _smoke_regen_accum >= 18.0:
			_smoke_regen_accum = 0.0
			smoke_grenades += 1
			_emit_tactical_counts()

	var grav_mult: float = _resolve_local_gravity_multiplier()
	if grav_mult < 0.5:
		# Outside the UFO's shrinking perimeter: low gravity + upward tractor-beam suction!
		velocity.y = move_toward(velocity.y, 3.2, 4.8 * delta)
	elif not is_on_floor():
		velocity.y -= gravity_force * grav_mult * delta

	var allow_move: bool = not _pause_suppressed and vitals.is_alive()
	var allow_combat: bool = allow_move and not _radial_suppressed
	var heavy_carry: bool = is_carrying_heavy_item()

	if allow_move and not heavy_carry and Input.is_action_just_pressed(&"jump") and not _is_crouching:
		if _try_ledge_mantle():
			if noise_bus != null:
				noise_bus.emit_noise(global_position, NoiseEventBus.RADIUS_SPRINT_STEP, NoiseEventBus.TIER_MOVEMENT_LOUD, peer_id, &"mantle")
		elif is_on_floor():
			velocity.y = jump_velocity
			if noise_bus != null:
				noise_bus.emit_noise(global_position, 18.0, NoiseEventBus.TIER_MOVEMENT_LOUD, peer_id, &"jump")

	var input_vec := Vector2.ZERO
	if allow_move:
		input_vec = Input.get_vector(&"move_left", &"move_right", &"move_forward", &"move_back")

	_is_aiming = allow_combat and Input.is_action_pressed(&"aim") and not _preparing_throw

	var is_moving: bool = input_vec.length_squared() > 0.01
	var wants_sprint: bool = (
		allow_move
		and not heavy_carry
		and _dodge_timer <= 0.0
		and Input.is_action_pressed(&"sprint")
		and is_moving
		and can_sprint_for_input(input_vec)
		and not _is_crouching
		and not _is_aiming
		and stamina > 0.05
	)
	is_sprinting_now = wants_sprint

	if is_sprinting_now:
		stamina = maxf(0.0, stamina - delta * 0.20)
	elif _dodge_timer <= 0.0:
		stamina = minf(1.0, stamina + delta * 0.36)

	var target_speed: float = heavy_carry_walk_speed if heavy_carry else walk_speed
	var stance_label: String = "CARRY" if heavy_carry else "IDLE"
	if _dodge_timer > 0.0:
		_dodge_timer = maxf(0.0, _dodge_timer - delta)
		stance_label = "EVADE"
	elif heavy_carry:
		target_speed = minf(crouch_speed, heavy_carry_walk_speed) if _is_crouching else heavy_carry_walk_speed
		stance_label = "HEAVY WALK" if is_moving else "CARRY"
	elif _is_crouching:
		target_speed = crouch_speed
		stance_label = "CROUCH"
	elif _is_aiming:
		target_speed = aim_walk_speed
		stance_label = "ADS"
	elif is_moving:
		if is_sprinting_now:
			target_speed = sprint_speed
			stance_label = "SPRINT"
		else:
			target_speed = walk_speed
			stance_label = "WALK"

	var yaw_rate: float = body_yaw_lag_sharpness * (1.55 if (_is_aiming or Input.is_action_pressed(&"fire")) else 1.0)
	rotation.y = lerp_angle(rotation.y, _aim_yaw, 1.0 - exp(-yaw_rate * delta))

	var aim_basis := Basis(Vector3.UP, _aim_yaw)
	var wish_dir: Vector3 = (aim_basis * Vector3(input_vec.x, 0.0, input_vec.y)).normalized()

	if _dodge_timer > 0.0:
		velocity.x = _dodge_vel.x
		velocity.z = _dodge_vel.z
	elif _mantle_timer > 0.0:
		velocity.x = _mantle_vel.x
		velocity.z = _mantle_vel.z
	else:
		_apply_movement_timing(wish_dir, target_speed, delta)
	if is_on_floor() and wish_dir.length_squared() > 0.01 and velocity.y <= 0.1:
		_try_step_up(delta)
	move_and_slide()
	if _visual_root != null:
		_step_visual_offset_y = lerpf(_step_visual_offset_y, 0.0, 1.0 - exp(-18.0 * delta))
		if absf(_step_visual_offset_y) < 0.002:
			_step_visual_offset_y = 0.0
		_visual_root.position.y = _step_visual_offset_y

	var want_cap_h: float = 1.05 if (_is_crouching or _mantle_timer > 0.0) else 1.80
	_capsule.height = move_toward(_capsule.height, want_cap_h, delta * 12.0 if _mantle_timer > 0.0 else delta * 5.5)
	_col_shape.position.y = _capsule.height * 0.5

	# Automatic vs semi-auto trigger handling
	var trigger_wanted: bool = (
		Input.is_action_pressed(&"fire")
		if weapon_state.is_automatic
		else Input.is_action_just_pressed(&"fire")
	)
	if allow_combat and not heavy_carry and not _preparing_throw and trigger_wanted:
		if weapon_state.can_fire():
			_perform_local_fire()
		elif weapon_state.mag_ammo == 0 and weapon_state.can_reload():
			_try_start_reload()

	is_holding_interact = allow_combat and Input.is_action_pressed(&"interact")
	_update_footstep_noise(delta, is_moving)
	_update_breach_interaction(delta, allow_combat)
	_update_body_dynamics(input_vec, wish_dir, delta)
	_update_locomotion_animation(delta, input_vec, is_moving, is_sprinting_now)
	_scan_nearby_interactables()
	_emit_hud_state(stance_label)

func _physics_process_remote(delta: float) -> void:
	var interp_t: float = 1.0 - exp(-16.0 * delta)
	global_position = global_position.lerp(_remote_target_pos, interp_t)
	velocity = _remote_target_vel
	rotation.y = lerp_angle(rotation.y, _remote_target_yaw, interp_t)
	_pitch = lerpf(_pitch, _remote_target_pitch, interp_t)

	_is_crouching = (_remote_flags & FLAG_CROUCH) != 0
	var rem_sprint: bool = (_remote_flags & FLAG_SPRINT) != 0
	var horiz_speed: float = Vector2(velocity.x, velocity.z).length()
	var rem_moving: bool = horiz_speed > 0.25
	var local_vel: Vector3 = global_basis.inverse() * velocity
	var rem_input := Vector2(local_vel.x, local_vel.z).normalized() if rem_moving else Vector2.ZERO

	_update_body_dynamics(rem_input, velocity.normalized() if rem_moving else Vector3.ZERO, delta)
	_update_locomotion_animation(delta, rem_input, rem_moving, rem_sprint)

func _process(delta: float) -> void:
	if is_local_player:
		if recoil_controller != null:
			recoil_controller.update(delta)

		var want_head_y: float = (
			(FIRST_PERSON_CROUCH_HEIGHT if _is_crouching else FIRST_PERSON_HEAD_HEIGHT)
			if _first_person
			else (THIRD_PERSON_CROUCH_HEIGHT if _is_crouching else THIRD_PERSON_HEAD_HEIGHT)
		)
		var head_t: float = 1.0 - exp(-18.0 * delta)
		_smoothed_head_y = lerpf(_smoothed_head_y, want_head_y, head_t)

		if camera_rig != null:
			camera_rig.first_person = _first_person
			camera_rig.aiming = _is_aiming
			camera_rig.sprinting = is_sprinting_now
			var recoil_vec: Vector2 = recoil_controller.camera_recoil if recoil_controller != null else Vector2.ZERO
			camera_rig.update_camera(
				delta,
				global_position + Vector3(0.0, _smoothed_head_y, 0.0),
				_aim_yaw,
				_pitch,
				recoil_vec
			)

		_refresh_crosshair_aim_point()
		_update_weapon_presentation(delta)
		_update_throw_trajectory_preview()
	else:
		_refresh_remote_aim_point()
		_align_weapon_nozzle_to_crosshair()

	# Keep upper-body arms locked in shouldered rifle state except during Reload / Throw / Heavy Carry
	var carrying_now_vis: bool = is_carrying_heavy_item() if is_local_player else ((_remote_flags & FLAG_CARRYING_HEAVY) != 0)
	_carry_pose_blend = lerpf(_carry_pose_blend, 1.0 if carrying_now_vis else 0.0, 1.0 - exp(-14.0 * delta))
	var want_arm_lock: float = 0.0 if (_upper_overlay_timer > 0.0 or carrying_now_vis) else 1.0
	_arm_lock_blend = lerpf(_arm_lock_blend, want_arm_lock, 1.0 - exp(-14.0 * delta))

func _refresh_crosshair_aim_point() -> void:
	if _camera == null or not _camera.is_inside_tree():
		return
	var cam_origin: Vector3 = _camera.global_position
	var cam_fwd: Vector3 = -_camera.global_basis.z
	var aim_end: Vector3 = cam_origin + cam_fwd * shot_range
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space != null:
		var q := PhysicsRayQueryParameters3D.create(cam_origin, aim_end, 7, [get_rid()])
		var hit: Dictionary = space.intersect_ray(q)
		if not hit.is_empty():
			_current_aim_point = hit["position"] as Vector3
			return
	_current_aim_point = aim_end

func _refresh_remote_aim_point() -> void:
	var eye_origin: Vector3 = global_position + Vector3(0.0, THIRD_PERSON_HEAD_HEIGHT, 0.0)
	var aim_basis: Basis = Basis(Vector3.UP, rotation.y) * Basis(Vector3.RIGHT, _pitch)
	var fwd: Vector3 = -aim_basis.z
	_current_aim_point = eye_origin + fwd * 35.0

func _on_skeleton_updated() -> void:
	_align_weapon_nozzle_to_crosshair()

func _update_weapon_presentation(delta: float) -> void:
	var want_sprint_lower: float = 1.0 if (is_sprinting_now and not _is_aiming) else 0.0
	_sprint_lower_blend = lerpf(_sprint_lower_blend, want_sprint_lower, 1.0 - exp(-12.0 * delta))
	_align_weapon_nozzle_to_crosshair()

func _align_weapon_nozzle_to_crosshair() -> void:
	if _weapon_node == null or _weapon_attach == null or not _weapon_node.is_inside_tree():
		return

	# While carrying the heavy Easter Egg in both hands, sling the rifle diagonally across the Raider's back
	if _carry_pose_blend > 0.5 and _skeleton != null and _spine_bone_idx >= 0:
		var spine_world: Transform3D = _skeleton.global_transform * _skeleton.get_bone_global_pose(_spine_bone_idx)
		var sling_basis: Basis = spine_world.basis * Basis.from_euler(Vector3(deg_to_rad(52.0), deg_to_rad(94.0), deg_to_rad(-18.0)))
		var sling_pos: Vector3 = spine_world.origin - global_basis.z * -0.18 + Vector3(0.0, 0.08, 0.0)
		_weapon_node.global_transform = Transform3D(sling_basis, sling_pos)
		return

	var grip_pos: Vector3 = _weapon_attach.global_position + _weapon_grip_local_offset
	var ref_fwd: Vector3 = -_camera.global_basis.z if (_camera != null and is_local_player) else -global_basis.z
	if ref_fwd.length_squared() < 0.0001:
		ref_fwd = Vector3.FORWARD
	else:
		ref_fwd = ref_fwd.normalized()

	var target_pt: Vector3 = _current_aim_point
	var to_target: Vector3 = target_pt - grip_pos
	if to_target.dot(ref_fwd) < 1.25:
		target_pt = grip_pos + ref_fwd * 15.0
		to_target = target_pt - grip_pos

	var dir0: Vector3 = to_target.normalized()
	var up_hint: Vector3 = Vector3.FORWARD if absf(dir0.dot(Vector3.UP)) > 0.98 else Vector3.UP
	var right0: Vector3 = dir0.cross(up_hint).normalized()
	var up0: Vector3 = right0.cross(dir0).normalized()
	var bore_origin: Vector3 = grip_pos + up0 * 0.08
	var barrel_dir: Vector3 = (target_pt - bore_origin).normalized()

	var final_up: Vector3 = Vector3.FORWARD if absf(barrel_dir.dot(Vector3.UP)) > 0.98 else Vector3.UP
	var aim_basis := Basis.looking_at(barrel_dir, final_up)

	var final_basis: Basis = aim_basis
	if _sprint_lower_blend > 0.002:
		var sprint_basis: Basis = Basis(Vector3.UP, rotation.y) * Basis.from_euler(
			Vector3(deg_to_rad(-16.0), deg_to_rad(30.0), deg_to_rad(10.0))
		)
		var q_aim: Quaternion = aim_basis.get_rotation_quaternion()
		var q_sprint: Quaternion = sprint_basis.get_rotation_quaternion()
		final_basis = Basis(q_aim.slerp(q_sprint, _sprint_lower_blend))

	var kick_back: float = recoil_controller.weapon_kick if recoil_controller != null else 0.0
	var final_pos: Vector3 = grip_pos + final_basis.z * (kick_back * 0.72) - Vector3(0.0, _sprint_lower_blend * 0.04, 0.0)
	_weapon_node.global_transform = Transform3D(final_basis, final_pos)

func _perform_local_fire() -> void:
	if _camera == null:
		return
	is_sprinting_now = false
	_sprint_lower_blend = 0.0

	var shot_seq: int = weapon_state.consume_round()
	var recoil_mult: float = 1.65 if weapon_state.active_slot == &"anvil" else 1.0
	if recoil_controller != null:
		recoil_controller.fire(shot_seq, _is_aiming)
		if recoil_mult > 1.0:
			recoil_controller.camera_recoil *= 1.35
			recoil_controller.weapon_kick = minf(recoil_controller.weapon_kick * 1.45, 0.14)
	if camera_rig != null:
		var yaw_kick: float = (-0.0025 if shot_seq % 2 == 0 else 0.0025) * recoil_mult
		camera_rig.add_camera_impulse(0.005 * recoil_mult, yaw_kick)

	_refresh_crosshair_aim_point()
	_align_weapon_nozzle_to_crosshair()

	_trigger_muzzle_fx()
	if noise_bus != null:
		noise_bus.emit_noise(global_position, NoiseEventBus.RADIUS_GUNSHOT, NoiseEventBus.TIER_COMBAT_LETHAL, peer_id, &"gunfire")
	shot_fired_local.emit(recoil_controller.crosshair_recoil if recoil_controller != null else 0.35)

	var aim_origin: Vector3 = _camera.global_position
	var aim_dir: Vector3 = -_camera.global_basis.z
	var muzzle_pos: Vector3 = get_muzzle_global_position()

	if multiplayer.has_multiplayer_peer() and not multiplayer.is_server():
		var pred: Dictionary = ShotResolver.resolve_shot(
			get_world_3d().direct_space_state,
			aim_origin,
			aim_dir,
			muzzle_pos,
			shot_range,
			7,
			[get_rid()]
		)
		BulletTracer.spawn_tracer_in_scene(get_parent(), muzzle_pos, pred["end"] as Vector3)

	if session_manager != null and session_manager.has_method("submit_local_fire"):
		session_manager.call(
			"submit_local_fire",
			self,
			shot_seq,
			Time.get_ticks_msec(),
			aim_origin,
			aim_dir
		)

func _try_start_reload() -> void:
	if not weapon_state.can_reload():
		return
	if session_manager != null and session_manager.has_method("submit_local_reload"):
		if multiplayer.has_multiplayer_peer() and not multiplayer.is_server():
			weapon_state.start_reload()
		session_manager.call("submit_local_reload", self)
	else:
		weapon_state.start_reload()

func _on_reload_started(_duration: float) -> void:
	if is_local_player:
		ImpactEffect.play_procedural_2d(self, &"reload", -5.0)
	_play_upper_action(&"Rifle_Reload", 0.90, 1.25)

func _get_active_grenade_count() -> int:
	return frag_grenades if active_grenade_kind == &"frag" else smoke_grenades

func _update_throw_trajectory_preview() -> void:
	if trajectory_preview == null:
		return
	if not _preparing_throw or _camera == null or _get_active_grenade_count() <= 0:
		if trajectory_preview.visible:
			trajectory_preview.hide_preview()
		return

	var throw_dir: Vector3 = -_camera.global_basis.z
	var start_pos: Vector3 = get_throw_origin()
	var init_vel: Vector3 = ThrowableProjectile.compute_launch_velocity(throw_dir, velocity)
	trajectory_preview.update_preview(
		get_world_3d().direct_space_state,
		start_pos,
		init_vel,
		Vector3(0.0, -9.81, 0.0),
		[get_rid()]
	)

func _cancel_throw_preview() -> void:
	_preparing_throw = false
	if trajectory_preview != null:
		trajectory_preview.hide_preview()

func _release_throw() -> void:
	_preparing_throw = false
	if trajectory_preview != null:
		trajectory_preview.hide_preview()
	if _camera == null or not consume_grenade_charge(active_grenade_kind):
		return

	_throw_cooldown = 0.70
	_play_upper_action(&"Grenade_Throw", 0.38, 1.30)
	var aim_origin: Vector3 = _camera.global_position
	var throw_dir: Vector3 = -_camera.global_basis.z
	if session_manager != null and session_manager.has_method("submit_local_throw"):
		session_manager.call("submit_local_throw", self, aim_origin, throw_dir, active_grenade_kind)

func consume_smoke_charge() -> bool:
	return consume_grenade_charge(&"smoke")

func consume_grenade_charge(kind: StringName) -> bool:
	if kind == &"frag":
		if frag_grenades <= 0:
			return false
		frag_grenades -= 1
	else:
		if smoke_grenades <= 0:
			return false
		smoke_grenades -= 1
	_emit_tactical_counts()
	return true

func refill_loadout() -> void:
	weapon_state.refill_full()
	smoke_grenades = 3
	frag_grenades = 2
	shield_cells = 2
	vitals.reset_full()
	_emit_tactical_counts()

func _update_footstep_noise(delta: float, is_moving: bool) -> void:
	if noise_bus == null or not is_moving or not is_on_floor():
		_step_noise_accum = 0.0
		return
	var step_interval: float = 0.28 if is_sprinting_now else (0.55 if _is_crouching else 0.42)
	_step_noise_accum += delta
	if _step_noise_accum < step_interval:
		return
	_step_noise_accum = 0.0
	if is_sprinting_now:
		noise_bus.emit_noise(global_position, NoiseEventBus.RADIUS_SPRINT_STEP, NoiseEventBus.TIER_MOVEMENT_LOUD, peer_id, &"sprint")
	elif _is_crouching:
		noise_bus.emit_noise(global_position, NoiseEventBus.RADIUS_CROUCH_STEP, NoiseEventBus.TIER_WALK, peer_id, &"crouch")
	else:
		noise_bus.emit_noise(global_position, NoiseEventBus.RADIUS_WALK_STEP, NoiseEventBus.TIER_WALK, peer_id, &"walk")

func _update_breach_interaction(delta: float, allow_combat: bool) -> void:
	if _nearby_breach_door == null or not allow_combat:
		_breach_progress = 0.0
		return
	var is_locked: bool = bool(_nearby_breach_door.get_meta(&"locked", false))
	if not is_locked:
		_breach_progress = 0.0
		return
	if Input.is_action_pressed(&"interact"):
		var prev_step: int = int(_breach_progress * 3.0)
		_breach_progress = minf(1.0, _breach_progress + delta / 1.25)
		if int(_breach_progress * 3.0) > prev_step:
			ImpactEffect.play_procedural_3d(_nearby_breach_door, &"metal", -5.0)
			if noise_bus != null:
				noise_bus.emit_noise(_nearby_breach_door.global_position, NoiseEventBus.RADIUS_DOOR_BREACH, NoiseEventBus.TIER_MOVEMENT_LOUD, peer_id, &"door_breach")
		if _breach_progress >= 1.0:
			_breach_progress = 0.0
			if noise_bus != null:
				noise_bus.emit_noise(_nearby_breach_door.global_position, NoiseEventBus.RADIUS_DOOR_BREACH, NoiseEventBus.TIER_MOVEMENT_LOUD, peer_id, &"door_open")
			if _nearby_breach_door.get_parent().has_method("complete_door_breach"):
				_nearby_breach_door.get_parent().call("complete_door_breach", _nearby_breach_door)
	else:
		_breach_progress = maxf(0.0, _breach_progress - delta * 2.0)

func is_carrying_heavy_item() -> bool:
	return carried_egg != null and is_instance_valid(carried_egg) and not carried_egg.is_extracted

func get_carry_cradle_global_position() -> Vector3:
	if _skeleton != null and _hand_l_bone_idx >= 0 and _hand_r_bone_idx >= 0:
		var hl_w: Vector3 = (_skeleton.global_transform * _skeleton.get_bone_global_pose(_hand_l_bone_idx)).origin
		var hr_w: Vector3 = (_skeleton.global_transform * _skeleton.get_bone_global_pose(_hand_r_bone_idx)).origin
		return (hl_w + hr_w) * 0.5 - global_basis.z * 0.11 + Vector3(0.0, 0.05, 0.0)
	return global_position + Vector3(0.0, 1.05, 0.0) - global_basis.z * 0.36

func clear_carried_egg_reference() -> void:
	carried_egg = null

func try_pickup_easter_egg(egg: GlowingEasterEgg) -> bool:
	if egg == null or not is_instance_valid(egg) or is_carrying_heavy_item():
		return false
	if not egg.can_be_picked_up_by(self):
		return false
	is_sprinting_now = false
	if session_manager != null and session_manager.has_method("submit_egg_pickup"):
		session_manager.call("submit_egg_pickup", self, egg)
	else:
		if egg.attach_to_carrier(self):
			carried_egg = egg
	if noise_bus != null:
		noise_bus.emit_noise(global_position, NoiseEventBus.RADIUS_WALK_STEP, NoiseEventBus.TIER_WALK, peer_id, &"egg_pickup")
	return is_carrying_heavy_item()

func drop_carried_egg() -> bool:
	if not is_carrying_heavy_item():
		return false
	var egg: GlowingEasterEgg = carried_egg
	var drop_pt: Vector3 = global_position - global_basis.z * 0.78 + Vector3(0.0, 0.05, 0.0)
	carried_egg = null
	if session_manager != null and session_manager.has_method("submit_egg_drop"):
		session_manager.call("submit_egg_drop", self, egg, drop_pt)
	else:
		egg.drop_to_ground(drop_pt)
	if noise_bus != null:
		noise_bus.emit_noise(drop_pt, NoiseEventBus.RADIUS_WALK_STEP * 1.25, NoiseEventBus.TIER_WALK, peer_id, &"egg_drop")
	return true

func _handle_interact_pressed() -> void:
	if _nearby_extraction_zone != null:
		if _nearby_extraction_zone.can_deliver_egg(self):
			if session_manager != null and session_manager.has_method("submit_egg_deliver"):
				session_manager.call("submit_egg_deliver", self, carried_egg, _nearby_extraction_zone)
			else:
				_nearby_extraction_zone.deliver_egg(self)
			return
		if _nearby_extraction_zone.can_activate_terminal(self):
			if session_manager != null and session_manager.has_method("submit_terminal_activate"):
				session_manager.call("submit_terminal_activate", self, _nearby_extraction_zone)
			else:
				_nearby_extraction_zone.activate_terminal(peer_id)
			return
	if _nearby_egg != null and not is_carrying_heavy_item():
		try_pickup_easter_egg(_nearby_egg)
		return
	if _nearby_swing_door != null:
		if _nearby_swing_door.get_parent().has_method("toggle_swing_door"):
			_nearby_swing_door.get_parent().call("toggle_swing_door", _nearby_swing_door, peer_id)
		return
	if _nearby_pickup != null:
		_try_interact_pickup()
		return
	if is_carrying_heavy_item() and _nearby_breach_door == null:
		drop_carried_egg()
		return
	if not _is_crouching and _try_ledge_mantle():
		if noise_bus != null:
			noise_bus.emit_noise(global_position, NoiseEventBus.RADIUS_SPRINT_STEP, NoiseEventBus.TIER_MOVEMENT_LOUD, peer_id, &"mantle")

func _scan_nearby_interactables() -> void:
	_nearby_pickup = null
	var pickups: Array[Node] = get_tree().get_nodes_in_group(&"weapon_pickup")
	for node in pickups:
		if node is Area3D and is_instance_valid(node):
			var area := node as Area3D
			if area.global_position.distance_to(global_position) <= 2.3:
				_nearby_pickup = area
				break

	_nearby_breach_door = null
	var doors: Array[Node] = get_tree().get_nodes_in_group(&"breach_door")
	for dnode in doors:
		if dnode is Node3D and is_instance_valid(dnode):
			var dn := dnode as Node3D
			if dn.global_position.distance_to(global_position) <= 2.4 and bool(dn.get_meta(&"locked", false)):
				_nearby_breach_door = dn
				break

	_nearby_swing_door = null
	for snode in get_tree().get_nodes_in_group(&"swing_door"):
		if snode is Node3D and is_instance_valid(snode):
			var sn := snode as Node3D
			if sn.global_position.distance_to(global_position) <= 2.3:
				_nearby_swing_door = sn
				break

	_nearby_egg = null
	if not is_carrying_heavy_item():
		for enode in get_tree().get_nodes_in_group(&"easter_egg"):
			if enode is GlowingEasterEgg and is_instance_valid(enode):
				var egg := enode as GlowingEasterEgg
				if egg.can_be_picked_up_by(self):
					_nearby_egg = egg
					break

	_nearby_extraction_zone = null
	for tnode in get_tree().get_nodes_in_group(&"extraction_terminal"):
		if tnode is Node3D and is_instance_valid(tnode):
			var zone := tnode.get_meta(&"zone_controller", null) as ExtractionZoneController
			if zone != null and (zone.can_deliver_egg(self) or zone.can_activate_terminal(self) or (zone.state == ExtractionZoneController.State.COUNTDOWN_ACTIVE and zone.is_player_in_zone(self))):
				_nearby_extraction_zone = zone
				break

	var prompt: String = ""
	if _nearby_extraction_zone != null:
		if _nearby_extraction_zone.can_deliver_egg(self):
			prompt = "[E] DELIVER EGG TO GOAL (CASHOUT)  |  [X] DROP EGG"
		elif _nearby_extraction_zone.state == ExtractionZoneController.State.COUNTDOWN_ACTIVE:
			var my_team: int = session_manager.get_team_id(peer_id) if (session_manager != null and session_manager.has_method("get_team_id")) else peer_id
			if _nearby_extraction_zone.current_holder_team != my_team:
				if _nearby_extraction_zone.capturing_team == my_team and _nearby_extraction_zone.capture_progress > 0.01:
					prompt = "STEALING CASHOUT... %d%%" % int(round(_nearby_extraction_zone.capture_progress * 100.0))
				else:
					prompt = "HOLD [E] STEAL CASHOUT (5s UNCONTESTED)"
			else:
				prompt = "HOLDING CASHOUT (%04.1fs)" % _nearby_extraction_zone.countdown_remaining
		else:
			prompt = "[E] ACTIVATE GOAL TERMINAL"
	elif _nearby_egg != null:
		prompt = "[E] PICK UP GLOWING EASTER EGG (HEAVY — WALK ONLY)"
	elif _nearby_breach_door != null:
		if _breach_progress > 0.02:
			prompt = "BREACHING BUNKER... %d%%" % int(round(_breach_progress * 100.0))
		else:
			prompt = "HOLD [E] BREACH BUNKER DOOR"
	elif _nearby_swing_door != null:
		var is_open_d: bool = bool(_nearby_swing_door.get_meta(&"is_open", false))
		prompt = "[E] CLOSE HOUSE DOOR" if is_open_d else "[E] OPEN HOUSE DOOR"
	elif _nearby_pickup != null:
		prompt = "[E] SEARCH SUPPLY CRATE (FULL AMMO + GADGETS)"
	elif _preparing_throw:
		var g_lbl: String = "FRAG" if active_grenade_kind == &"frag" else "SMOKE"
		prompt = "RELEASE [G]/LMB THROW %s  |  [RMB] CANCEL" % g_lbl
	elif is_carrying_heavy_item():
		prompt = "CARRYING HEAVY EASTER EGG (WALK ONLY)  |  [X] DROP EGG"
	elif not _is_crouching and _can_ledge_mantle():
		prompt = "[E] CLIMB OVER"
	if prompt != _last_prompt:
		_last_prompt = prompt
		context_prompt_changed.emit(prompt)

func _try_interact_pickup() -> void:
	if _nearby_pickup == null:
		return
	refill_loadout()
	ImpactEffect.play_procedural_2d(self, &"reload", -4.0)

func get_muzzle_global_position() -> Vector3:
	if _muzzle_marker != null and _muzzle_marker.is_inside_tree():
		return _muzzle_marker.global_position
	var right_sign: float = 0.28
	if camera_rig != null and not camera_rig.right_shoulder:
		right_sign = -0.28
	return global_position + Vector3(0.0, 1.38, 0.0) + global_basis.x * right_sign - global_basis.z * 0.55

func get_throw_origin() -> Vector3:
	var side_sign: float = 0.30
	if camera_rig != null and not camera_rig.right_shoulder:
		side_sign = -0.30
	return global_position + Vector3(0.0, 1.48, 0.0) + global_basis.x * side_sign - global_basis.z * 0.35

func get_camera() -> Camera3D:
	return _camera

func get_aim_yaw_deg() -> float:
	return fposmod(-rad_to_deg(_aim_yaw), 360.0)

func get_pitch() -> float:
	return _pitch

func is_aiming() -> bool:
	return _is_aiming

func get_recoil_amount() -> float:
	return recoil_controller.crosshair_recoil if recoil_controller != null else 0.0

func notify_confirmed_hit(hit_kind: StringName) -> void:
	confirmed_hit.emit(hit_kind)

func play_remote_fire_fx() -> void:
	_trigger_muzzle_fx()

func play_remote_throw_anim() -> void:
	_play_upper_action(&"Grenade_Throw", 0.38, 1.30)

func _trigger_muzzle_fx() -> void:
	if _muzzle_flash != null and _muzzle_flash.visible:
		_muzzle_flash.visible = false
	var m_pos: Vector3 = get_muzzle_global_position()
	var m_dir: Vector3 = -_camera.global_basis.z if _camera != null else -global_basis.z
	BulletTracer.spawn_muzzle_puff(get_parent(), m_pos, m_dir)
	ImpactEffect.play_procedural_3d(self, &"gunshot", -4.5)

func pack_motion_flags() -> int:
	var flags: int = 0
	if _is_crouching:
		flags |= FLAG_CROUCH
	if is_sprinting_now:
		flags |= FLAG_SPRINT
	if _is_aiming:
		flags |= FLAG_AIM
	if camera_rig == null or camera_rig.right_shoulder:
		flags |= FLAG_RIGHT_SHOULDER
	if not is_on_floor():
		flags |= FLAG_AIRBORNE
	if weapon_state.is_reloading:
		flags |= FLAG_RELOADING
	if is_carrying_heavy_item():
		flags |= FLAG_CARRYING_HEAVY
	if is_holding_interact:
		flags |= FLAG_CAPTURING_GOAL
	return flags

func apply_remote_snapshot(
	pos: Vector3,
	vel: Vector3,
	yaw: float,
	pitch: float,
	flags: int
) -> void:
	_remote_target_pos = pos
	_remote_target_vel = vel
	_remote_target_yaw = yaw
	_remote_target_pitch = pitch
	_remote_flags = flags
	is_holding_interact = (flags & FLAG_CAPTURING_GOAL) != 0

func _resolve_local_gravity_multiplier() -> float:
	var arena: Node = get_parent()
	if arena != null:
		var sz := arena.get("shrinking_zone") as ShrinkingZoneController
		if sz != null:
			return sz.get_gravity_multiplier_at(global_position)
	return 1.0

func _on_vitals_damaged(_amount: float, _hit_kind: StringName, _attacker: int) -> void:
	if is_local_player and camera_rig != null:
		camera_rig.add_camera_impulse(0.010, 0.005)

func _on_shield_broken(_attacker: int) -> void:
	_flinch_pitch_kick = 0.28
	if not is_carrying_heavy_item():
		_play_upper_action(&"Idle_Shield_Break", 0.48, 1.35)
	if is_local_player and camera_rig != null:
		camera_rig.add_ground_tremor(0.026, 0.30)

func _on_unshielded_flinch(_amount: float, _attacker: int) -> void:
	_flinch_pitch_kick = 0.24
	if not is_carrying_heavy_item() and _flinch_anim_cooldown <= 0.0:
		_flinch_anim_cooldown = 0.24
		_play_upper_action(&"Hit_Chest", 0.26, 1.55)
	if is_local_player and camera_rig != null:
		var yaw_sign: float = -1.0 if (vitals.flinch_count % 2 == 0) else 1.0
		camera_rig.add_camera_impulse(0.028, 0.016 * yaw_sign)

func apply_selected_loadout() -> void:
	if weapon_state != null:
		if selected_primary_weapon == &"anvil":
			weapon_state.weapon_name = "ANVIL"
			weapon_state.is_automatic = false
		else:
			weapon_state.weapon_name = "STITCHER BULLPUP"
			weapon_state.is_automatic = true
		weapon_state.ammo_changed.emit(weapon_state.mag_ammo, weapon_state.reserve_ammo, weapon_state.is_reloading)
	_emit_tactical_counts()

func _on_vitals_depleted(attacker: int) -> void:
	if is_carrying_heavy_item():
		if session_manager != null and session_manager.has_method("notify_carrier_killed"):
			session_manager.call("notify_carrier_killed", peer_id, attacker, carried_egg.current_heat_value)
		drop_carried_egg()
	var delay: float = 10.0
	if session_manager != null and session_manager.has_method("get_respawn_delay_sec"):
		delay = float(session_manager.call("get_respawn_delay_sec"))
	if is_local_player and get_parent() != null:
		var hud_node := get_parent().get_node_or_null("PlaytestHUD")
		if hud_node != null and hud_node.has_method("show_respawn_loadout"):
			hud_node.call("show_respawn_loadout", delay)
	if delay < 0.0:
		# Respawns disabled from 17:00 (1020s): dead player spectates until 20:00
		return
	var timer := get_tree().create_timer(delay)
	timer.timeout.connect(func() -> void:
		if is_instance_valid(self):
			if is_local_player and get_parent() != null:
				var hud_node := get_parent().get_node_or_null("PlaytestHUD")
				if hud_node != null and hud_node.has_method("hide_respawn_loadout"):
					hud_node.call("hide_respawn_loadout")
			var spawn_pt: Vector3 = Vector3(0.0 if peer_id == 1 else 2.6, 0.40, 17.0)
			if session_manager != null and session_manager.has_method("get_ring_spawn_position"):
				spawn_pt = session_manager.call("get_ring_spawn_position", peer_id)
			global_position = spawn_pt
			velocity = Vector3.ZERO
			refill_loadout()
			apply_selected_loadout()
			if vitals != null:
				vitals.invulnerable_timer = 3.0
	)

func _try_step_up(delta: float) -> void:
	var horiz_vel := Vector3(velocity.x, 0.0, velocity.z)
	var motion: Vector3 = horiz_vel * delta
	if motion.length_squared() < 0.0001:
		return
	var wall_col := KinematicCollision3D.new()
	if not test_move(global_transform, motion, wall_col):
		return
	# Only step up against vertical risers/debris (never gentle slopes, which move_and_slide handles natively)
	if absf(wall_col.get_normal().y) >= 0.35:
		return
	var up_xform: Transform3D = global_transform
	if test_move(up_xform, Vector3(0.0, MAX_STEP_HEIGHT, 0.0)):
		return
	up_xform.origin.y += MAX_STEP_HEIGHT
	var horiz_probe: Vector3 = horiz_vel.normalized() * maxf(motion.length(), 0.14)
	if test_move(up_xform, horiz_probe):
		return
	up_xform.origin += horiz_probe
	var down_col := KinematicCollision3D.new()
	if test_move(up_xform, Vector3(0.0, -MAX_STEP_HEIGHT, 0.0), down_col):
		if down_col.get_normal().y >= 0.75:
			var target_y: float = up_xform.origin.y + down_col.get_travel().y
			var step_delta: float = target_y - global_position.y
			if step_delta > 0.03 and step_delta <= MAX_STEP_HEIGHT:
				global_position.y = target_y
				velocity.y = maxf(velocity.y, 0.0)
				_step_visual_offset_y = clampf(_step_visual_offset_y - step_delta, -MAX_STEP_HEIGHT, 0.0)
				if _visual_root != null:
					_visual_root.position.y = _step_visual_offset_y

func _apply_movement_timing(wish_dir: Vector3, max_spd: float, delta: float) -> void:
	var horiz_vel := Vector3(velocity.x, 0.0, velocity.z)
	var target_vel: Vector3 = wish_dir * max_spd
	var control: float = 1.0 if is_on_floor() else air_control

	if wish_dir.length_squared() > 0.01:
		var dot: float = horiz_vel.normalized().dot(wish_dir) if horiz_vel.length() > 0.2 else 1.0
		var rate: float = accel_rate * (pivot_multiplier if dot < -0.1 else 1.0)
		horiz_vel = horiz_vel.move_toward(target_vel, rate * control * delta)
	else:
		horiz_vel = horiz_vel.move_toward(Vector3.ZERO, decel_rate * control * delta)

	velocity.x = horiz_vel.x
	velocity.z = horiz_vel.z

func _update_body_dynamics(input_dir: Vector2, wish_dir: Vector3, delta: float) -> void:
	var leg_t: float = 1.0 - exp(-leg_turn_sharpness * delta)
	var spine_t: float = 1.0 - exp(-spine_twist_sharpness * delta)

	var target_leg_yaw: float = 0.0
	if wish_dir.length_squared() > 0.01 and not _first_person:
		var local_move: Vector3 = global_basis.inverse() * wish_dir
		target_leg_yaw = clampf(-atan2(local_move.x, absf(local_move.z)), deg_to_rad(-28.0), deg_to_rad(28.0))
		if local_move.z > 0.1:
			target_leg_yaw = -target_leg_yaw

	_visual_root.rotation.y = lerp_angle(_visual_root.rotation.y, target_leg_yaw, leg_t)

	var target_lean: float = -input_dir.x * deg_to_rad(lean_angle_deg) if not _first_person else 0.0
	_current_lean = lerpf(_current_lean, target_lean, leg_t)
	_visual_root.rotation.z = _current_lean

	var aim_lag_diff: float = wrapf(_aim_yaw - rotation.y, -PI, PI) if is_local_player else 0.0
	var target_spine_yaw: float = clampf(
		-_visual_root.rotation.y + aim_lag_diff * 0.65,
		deg_to_rad(-36.0),
		deg_to_rad(36.0)
	) if not _first_person else 0.0
	_current_spine_yaw = lerp_angle(_current_spine_yaw, target_spine_yaw, spine_t)

func _play_upper_action(clip_name: StringName, duration: float, speed_scale: float = 1.0) -> void:
	if _anim_player == null:
		return
	var resolved: StringName = clip_name
	if not _anim_player.has_animation(resolved) and clip_name == &"Grenade_Throw":
		resolved = &"OverhandThrow"
	if not _anim_player.has_animation(resolved):
		return
	_upper_overlay_timer = duration
	_play_clip(resolved, speed_scale, true)

func _update_locomotion_animation(
	delta: float,
	input_vec: Vector2,
	is_moving: bool,
	is_sprint: bool
) -> void:
	if _anim_player == null:
		return

	if _dodge_timer > 0.0:
		return

	if _upper_overlay_timer > 0.0:
		_upper_overlay_timer = maxf(0.0, _upper_overlay_timer - delta)
		if not is_sprint and is_on_floor():
			return
		_upper_overlay_timer = 0.0

	var carrying_clip_mode: bool = is_carrying_heavy_item() if is_local_player else ((_remote_flags & FLAG_CARRYING_HEAVY) != 0)
	if carrying_clip_mode:
		if _is_crouching:
			_play_clip(&"Crouch_Walk" if is_moving else &"Crouch_Idle", 0.90)
		elif is_moving:
			_play_clip(&"Walk_Carry", 1.0)
		else:
			_play_clip(&"Idle_A", 0.90)
		return

	if not is_on_floor():
		_play_clip(&"Run_Jump" if is_moving else &"Jump_2", 1.0)
		return

	if _is_crouching:
		_play_clip(&"Crouch_Walk" if is_moving else &"Crouch_Idle", 1.0)
		return

	if not is_moving:
		_play_clip(&"Rifle_Idle", 1.0)
		return

	var lat_dominant: bool = absf(input_vec.x) > absf(input_vec.y)
	if lat_dominant:
		_play_clip(&"Strafe_left" if input_vec.x < 0.0 else &"Strafe_right", 1.0)
	elif input_vec.y > 0.25:
		_play_clip(&"Walk_Backwards", 1.0)
	elif is_sprint:
		_play_clip(&"Rifle_Run", 1.06)
	else:
		_play_clip(&"Rifle_Walk", 1.05)

func _find_animation_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		return node as AnimationPlayer
	for child in node.get_children():
		var found: AnimationPlayer = _find_animation_player(child)
		if found != null:
			return found
	return null

func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node as Skeleton3D
	for child in node.get_children():
		var found: Skeleton3D = _find_skeleton(child)
		if found != null:
			return found
	return null

func _configure_looping_clips() -> void:
	if _anim_player == null:
		return
	for clip_name in LOOP_CLIPS:
		if _anim_player.has_animation(clip_name):
			var anim: Animation = _anim_player.get_animation(clip_name)
			if anim != null:
				anim.loop_mode = Animation.LOOP_LINEAR

func _play_clip(clip_name: StringName, speed_scale: float = 1.0, force: bool = false) -> void:
	if _anim_player == null or not _anim_player.has_animation(clip_name):
		return
	var blend_time: float = 0.06 if clip_name in [&"Jump_2", &"Run_Jump", &"Dodge_left", &"Dodge_right", &"Dodge_back"] else 0.14
	if force or _active_clip != clip_name or not _anim_player.is_playing():
		_active_clip = clip_name
		_anim_player.play(clip_name, blend_time, speed_scale)
	else:
		_anim_player.speed_scale = speed_scale

func _emit_hud_state(stance_label: String) -> void:
	var shoulder_txt: String = "R"
	if camera_rig != null and not camera_rig.right_shoulder:
		shoulder_txt = "L"
	var view_label: String = "1P" if _first_person else ("3P-%s" % shoulder_txt)
	var carrying_now: bool = is_carrying_heavy_item()
	var key: String = "%s|%s|%s" % [view_label, stance_label, str(carrying_now)]
	if key != _last_hud_key:
		_last_hud_key = key
		state_changed.emit(view_label, stance_label, carrying_now)

func _toggle_view_mode() -> void:
	_first_person = not _first_person
	_visual_root.position = Vector3(0.0, _step_visual_offset_y, 0.14) if _first_person else Vector3(0.0, _step_visual_offset_y, 0.0)
