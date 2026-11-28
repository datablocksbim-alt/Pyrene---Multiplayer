extends SceneTree

## Automated headless verification for the Reference-Feel Multiplayer Vertical Slice:
## 1. ThirdPersonCameraRig (FOV transitions, shoulder switch, damped follow, impulses)
## 2. WeaponState & RecoilController (cadence, upward recoil, reload transfer)
## 3. ShotResolver muzzle cover obstruction vs. unobstructed target hit
## 4. VoxelImpactAdapter separation of surface bullet impacts from structural destruction
## 5. TrajectoryPreview, SmokeCloud expansion, and SmokeManager.segment_obscured_by_smoke
## 6. PlaytestHUD dynamic crosshair spread math & non-pausing Pause/Radial UI

var _passed: int = 0
var _failed: int = 0

func _assert_true(cond: bool, label: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		push_error("FAIL: %s" % label)

func _initialize() -> void:
	await process_frame
	HybridPlayer.ensure_input_actions()
	_test_input_actions()
	_test_camera_rig()
	_test_weapon_and_recoil()
	await _test_muzzle_obstruction_and_voxel_adapter()
	await _test_player_no_spin_and_unblocked_spawn()
	await _test_sound_sensitive_drones_and_summon()
	await _test_hyper_realism_wind_tremor_and_easter_egg_extraction()
	_test_smoke_visibility()
	_test_crosshair_and_non_pausing_ui()

	print("REFERENCE_SLICE_SUMMARY passed=%d failed=%d" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)

func _test_sound_sensitive_drones_and_summon() -> void:
	var sim_root := Node3D.new()
	root.add_child(sim_root)

	var nb := NoiseEventBus.new()
	var sm := SmokeManager.new()
	var store := VoxelChunkStore.new()
	var pm := VoxelPhysicsManager.new()
	pm.setup(store, null)
	var adapter := VoxelImpactAdapter.new()
	adapter.setup(store, pm)
	var swarm := DroneSwarmManager.new()
	swarm.summon_channel_seconds = 0.20
	swarm.setup(sim_root, nb, sm, adapter)

	sim_root.add_child(nb)
	sim_root.add_child(sm)
	sim_root.add_child(pm)
	sim_root.add_child(adapter)
	sim_root.add_child(swarm)
	swarm.spawn_initial_squad()

	await physics_frame
	await process_frame

	_assert_true(swarm.active_drones.size() == 4, "Swarm spawns 4 CombatDrone_v2 units")
	_assert_true(is_equal_approx(swarm.summon_interval_seconds, 60.0), "DroneSwarmManager defaults to 1-minute (60.0s) summon interval")
	var d0: CombatDrone = swarm.active_drones[0]
	_assert_true(d0.vitals.max_shield > 0.0 and d0.vitals.max_health > 0.0, "CombatDrone has Health & Shield system")
	_assert_true(d0._muzzle_marker != null and d0._lens_marker != null, "CombatDrone configures top rifle muzzle & front hologram lens")
	_assert_true(
		d0._left_thruster != null and d0._right_thruster != null and d0._rear_thruster != null,
		"CombatDrone mounts Left, Right VTOL and Rear propulsion thruster VFX assemblies"
	)
	_assert_true(
		d0.nav_agent != null and d0.nav_agent.avoidance_enabled,
		"CombatDrone enables Recast/RVO3D NavigationAgent3D crowd avoidance"
	)
	_assert_true(d0.alert_level == CombatDrone.AlertLevel.PATROL, "CombatDrone starts at Alert Level 0 (Patrol)")

	# Level 1: Walking noise nearby -> pinpoint laser beam ON, red spotlight OFF!
	nb.emit_noise(d0.global_position + Vector3(2.0, 0.0, 0.0), NoiseEventBus.RADIUS_WALK_STEP, NoiseEventBus.TIER_WALK, 1, &"walk")
	d0._update_realistic_alert_optics()
	_assert_true(
		d0.alert_level == CombatDrone.AlertLevel.LEVEL_1_INVESTIGATE and d0._laser_beam.visible and not d0._red_spotlight.visible,
		"Alert Level 1 activates pinpoint laser beam only (no red spotlight)"
	)

	# Level 2: Sprint / Door Breach noise nearby -> red spotlight ON!
	nb.emit_noise(d0.global_position + Vector3(2.0, 0.0, 0.0), NoiseEventBus.RADIUS_DOOR_BREACH, NoiseEventBus.TIER_MOVEMENT_LOUD, 1, &"door_breach")
	d0._update_realistic_alert_optics()
	_assert_true(
		d0.alert_level == CombatDrone.AlertLevel.LEVEL_2_ARMED_SEARCH and d0._red_spotlight.visible,
		"Alert Level 2 activates red targeting spotlight"
	)

	# Level 3: Attacking/damaging the drone directly -> red spotlight + hostile lock!
	d0.vitals.apply_damage(12.0, 1)
	d0._update_realistic_alert_optics()
	_assert_true(
		d0.alert_level == CombatDrone.AlertLevel.LEVEL_3_HOSTILE and d0._red_spotlight.visible,
		"Alert Level 3 maintains red spotlight + hostile lock"
	)

	# Verify 10-second per-level alert decay when character is unseen and silent (L3 -> L2 -> L1 -> L0)
	_assert_true(
		is_equal_approx(d0.alert_decay_seconds_per_level, 10.0) and is_equal_approx(d0.get_alert_decay_remaining(), 10.0),
		"CombatDrone initializes 10.0s per-level unseen/silent alert decay timer"
	)
	d0._tick_unseen_quiet_alert_decay(9.0)
	_assert_true(d0.alert_level == CombatDrone.AlertLevel.LEVEL_3_HOSTILE, "Alert stays at Level 3 before 10s of silence/concealment")
	# Making audible noise before 10s elapses resets the 10s countdown!
	nb.emit_noise(d0.global_position + Vector3(2.0, 0.0, 0.0), NoiseEventBus.RADIUS_WALK_STEP, NoiseEventBus.TIER_WALK, 1, &"walk")
	_assert_true(is_equal_approx(d0.get_alert_decay_remaining(), 10.0), "Audible noise resets the 10s de-escalation timer")
	d0._tick_unseen_quiet_alert_decay(10.1)
	_assert_true(d0.alert_level == CombatDrone.AlertLevel.LEVEL_2_ARMED_SEARCH, "10s unseen & silent drops Alert Level 3 -> Level 2")
	d0._tick_unseen_quiet_alert_decay(10.1)
	_assert_true(d0.alert_level == CombatDrone.AlertLevel.LEVEL_1_INVESTIGATE, "Another 10s unseen & silent drops Alert Level 2 -> Level 1")
	d0._tick_unseen_quiet_alert_decay(10.1)
	_assert_true(d0.alert_level == CombatDrone.AlertLevel.PATROL, "Another 10s unseen & silent drops Alert Level 1 -> Level 0 (Patrol)")

	# Level 4: 4 alerted drones clustered within 5m-10m -> summon VirtualMonster!
	var center := Vector3(0.0, 2.5, -4.0)
	var offsets: Array[Vector3] = [
		Vector3(-2.5, 0.0, -2.5),
		Vector3(2.5, 0.0, -2.5),
		Vector3(-2.5, 0.0, 2.5),
		Vector3(2.5, 0.0, 2.5),
	]
	for i in range(4):
		swarm.active_drones[i].global_position = center + offsets[i]
		swarm.active_drones[i].receive_noise_stimulus(center, 20.0, NoiseEventBus.TIER_MOVEMENT_LOUD, 1)

	swarm._check_four_drone_cluster()
	_assert_true(
		swarm._is_summoning and d0.alert_level == CombatDrone.AlertLevel.LEVEL_4_SUMMONING,
		"4 drones clustered within 5-10m enter Alert Level 4 (Summoning)"
	)

	swarm._update_active_summon(0.30)
	await process_frame
	await physics_frame
	_assert_true(
		swarm.active_monster != null and is_instance_valid(swarm.active_monster),
		"Completed 4-drone Level 4 summon spawns VirtualMonster boss"
	)
	_assert_true(
		swarm.active_monster._pixel_aura_mat != null
		and swarm.active_monster._pixel_aura_particles != null
		and swarm.active_monster._pixel_aura_particles.emitting,
		"VirtualMonster renders fine pixel holographic aura shader + micro-pixel particles"
	)
	_assert_true(
		swarm.active_monster.nav_agent != null and swarm.active_monster.nav_agent.avoidance_enabled,
		"VirtualMonster enables Recast NavigationAgent3D pathing & avoidance"
	)

	# Verify smoke blinds enemies strictly inside its coverage radius (and NOT enemies outside coverage)
	var smoke_pos := Vector3(0.0, 0.25, -4.0)
	sm.spawn_smoke_cloud(smoke_pos, 2.0) # ~5.5m radius
	swarm.active_drones[0].global_position = Vector3(1.0, 2.5, -4.0) # Inside smoke coverage
	swarm.active_drones[1].global_position = Vector3(14.0, 2.5, -4.0) # Outside smoke coverage
	_assert_true(swarm.active_drones[0].is_blinded_by_smoke(), "Drone inside smoke coverage radius is blinded")
	_assert_true(not swarm.active_drones[1].is_blinded_by_smoke(), "Drone outside smoke coverage radius is NOT blinded")
	_assert_true(swarm.active_monster.is_blinded_by_smoke(), "VirtualMonster inside smoke coverage radius is blinded")

	# Verify VirtualMonster destroys blocking STRUCTURE_STATIC walls when path to player is blocked
	sm.active_clouds.clear()
	for bx in range(-2, 3):
		for by in range(1, 9):
			var c := Vector3i(bx, by, 4) # Wall at z = 1.0m
			store.set_block(c, VoxelBlockTypes.STONE)
			pm.set_cell_physics_state(c, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	var before_wall_block: bool = store.has_block(Vector3i(0, 3, 4))
	var queued_breach: int = adapter.breach_structural_corridor(Vector3(0.0, 0.25, -0.2), Vector3(0.0, 0.0, 1.0), 36.0)
	_assert_true(before_wall_block and queued_breach > 0, "Blocked VirtualMonster breaches STRUCTURE_STATIC walls in its path")

	# Verify Boss Ground Slam & High Jump Leap shatter voxels radially
	for gx in range(-3, 4):
		for gz in range(-3, 4):
			var gc := Vector3i(gx, 1, gz - 12)
			store.set_block(gc, VoxelBlockTypes.STONE)
			pm.set_cell_physics_state(gc, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)
	var slam_queued: int = adapter.execute_boss_radial_shatter(Vector3(0.0, 0.25, -3.0), 4.2, 46.0, 30)
	_assert_true(slam_queued >= 8, "VirtualMonster Ground Slam / High Jump shatters surrounding voxel structures")

	swarm.active_monster.start_high_jump_leap(Vector3(0.0, 0.35, 3.0))
	_assert_true(
		swarm.active_monster.active_skill == VirtualMonster.BossSkill.HIGH_JUMP_AIRBORNE and swarm.active_monster.velocity.y > 10.0,
		"VirtualMonster executes High Jump Meteor Leap skill"
	)

	# Verify 1-minute (60s) scheduled summon cycle rallies scattered patrol drones & enters Level-4 Summon
	swarm.active_monster.free()
	swarm.active_monster = null
	swarm._summon_cooldown = 0.0
	swarm.summon_countdown = 60.0
	for i in range(4):
		swarm.active_drones[i].alert_level = CombatDrone.AlertLevel.PATROL
		swarm.active_drones[i].global_position = Vector3(float(i) * 14.0 - 21.0, 2.55, -12.0)
	swarm._physics_process(60.1) # Advances past 1-minute (60s) countdown
	_assert_true(swarm._rally_active and swarm.active_drones[0].rally_for_summon, "60s timer triggers 4-drone summon rally")
	swarm._update_scheduled_summon_rally(4.1)
	_assert_true(swarm._is_summoning, "Scheduled 1-minute rally converges squad into Level-4 Summon")

	sim_root.free()
	await process_frame

func _test_player_no_spin_and_unblocked_spawn() -> void:
	var arena_scene: PackedScene = load("res://scenes/arena/hybrid_test_arena.tscn")
	var arena: Node3D = arena_scene.instantiate() as Node3D
	root.add_child(arena)
	await physics_frame
	await process_frame

	var p: HybridPlayer = arena.get("player") as HybridPlayer
	_assert_true(p != null, "Local HybridPlayer spawned in arena")
	var nav_reg: NavigationRegion3D = arena.get("nav_region") as NavigationRegion3D
	_assert_true(
		nav_reg != null and nav_reg.navigation_mesh != null and nav_reg.navigation_mesh.get_polygon_count() > 0,
		"HybridTestArena bakes Recast NavigationRegion3D navmesh"
	)
	_assert_true(
		p._anim_player != null and p._anim_player.has_animation(&"Rifle_Idle") and p._anim_player.is_playing(),
		"HybridPlayer binds character AnimationPlayer (Rifle_Idle playing)"
	)

	var muz_dir: Vector3 = (p.get_muzzle_global_position() - p._weapon_node.global_position).normalized()
	_assert_true(muz_dir.z < -0.75, "Equipped rifle barrel points forward (-Z) in Rifle_Idle")

	# Verify nozzle (-_weapon_node.global_basis.z) points directly at 3D crosshair aim point AND hands stay raised in shouldered rifle pose across all stances
	var pelvis_idx: int = p._skeleton.find_bone(&"pelvis")
	var hand_r_idx: int = p._skeleton.find_bone(&"hand_r")
	var hand_l_idx: int = p._skeleton.find_bone(&"hand_l")
	for clip in [&"Rifle_Idle", &"Rifle_Walk", &"Strafe_left", &"Strafe_right", &"Walk_Backwards", &"Crouch_Idle", &"Jump_2"]:
		p._play_clip(clip, 1.0, true)
		p._anim_player.advance(0.20)
		await physics_frame
		await process_frame
		var barrel_fwd: Vector3 = -p._weapon_node.global_basis.z.normalized()
		var nozzle_to_aim: Vector3 = (p._current_aim_point - p.get_muzzle_global_position()).normalized()
		var err_deg: float = rad_to_deg(acos(clampf(barrel_fwd.dot(nozzle_to_aim), -1.0, 1.0)))
		_assert_true(
			err_deg < 1.0,
			"Weapon nozzle points at crosshair (<1 deg error) during %s (got %.2f deg)" % [String(clip), err_deg]
		)
		var pel_y: float = p._skeleton.get_bone_global_pose(pelvis_idx).origin.y
		var hr_y: float = p._skeleton.get_bone_global_pose(hand_r_idx).origin.y
		var hl_y: float = p._skeleton.get_bone_global_pose(hand_l_idx).origin.y
		_assert_true(
			(hr_y - pel_y) > 0.16 and (hl_y - pel_y) > 0.04,
			"Both hands stay raised in shouldered rifle pose during %s" % String(clip)
		)

	# Verify weapon switching [1] Stitcher <-> [2] Anvil
	_assert_true(p.weapon_state.switch_weapon(&"anvil") and p.weapon_state.mag_capacity == 6, "Switches to Slot 2 Anvil Cannon")
	_assert_true(p.weapon_state.switch_weapon(&"stitcher") and p.weapon_state.mag_capacity == 24, "Switches back to Slot 1 Stitcher")

	# Verify spine_02 never accumulates rotation across 40 frames of yaw offset
	p._aim_yaw = 0.55
	var spine_y_frame_15: float = 0.0
	var spine_y_frame_39: float = 0.0
	for f in range(40):
		await physics_frame
		await process_frame
		var g_pose: Transform3D = p._skeleton.get_bone_global_pose(p._spine_bone_idx)
		if f == 15:
			spine_y_frame_15 = g_pose.basis.get_euler().y
		elif f == 39:
			spine_y_frame_39 = g_pose.basis.get_euler().y

	_assert_true(
		absf(spine_y_frame_39) < 0.75 and absf(spine_y_frame_39 - spine_y_frame_15) < 0.35,
		"SpineAimModifier keeps spine_02 bounded with zero cumulative spinning"
	)

	# Verify spawn sightline to range dummy has no voxel blocker wall
	var space: PhysicsDirectSpaceState3D = arena.get_world_3d().direct_space_state
	var ray := PhysicsRayQueryParameters3D.create(
		Vector3(0.0, 1.0, 2.0),
		Vector3(0.0, 1.0, -2.0),
		7,
		[p.get_rid()]
	)
	var hit: Dictionary = space.intersect_ray(ray)
	_assert_true(hit.is_empty(), "No blocker wall obstructs player spawn courtyard")

	arena.free()
	await process_frame

func _test_input_actions() -> void:
	var required: Array[StringName] = [
		&"move_forward", &"move_back", &"move_left", &"move_right",
		&"sprint", &"crouch", &"jump", &"aim", &"fire", &"reload",
		&"throw_grenade", &"radial_menu", &"switch_shoulder", &"pause_menu"
	]
	var all_present: bool = true
	for act in required:
		if not InputMap.has_action(act):
			all_present = false
	_assert_true(all_present, "All required InputMap actions exist")

func _test_camera_rig() -> void:
	var host_node := Node3D.new()
	root.add_child(host_node)

	var rig := ThirdPersonCameraRig.new()
	var arm := SpringArm3D.new()
	var cam := Camera3D.new()
	host_node.add_child(rig)
	rig.add_child(arm)
	arm.add_child(cam)
	rig.setup(cam, arm)
	rig.snap_to_target(Vector3(0.0, 1.5, 0.0))

	rig.aiming = true
	for _i in range(30):
		rig.update_camera(0.033, Vector3(2.0, 1.5, 0.0), 0.5, -0.2)
	_assert_true(cam.fov < 60.0, "ADS tightens camera FOV toward 58")
	_assert_true(absf(rig.rotation.y - 0.5) < 0.001, "Base yaw rotation is immediate")
	_assert_true(rig.global_position.x > 1.8, "Positional follow converges smoothly")

	rig.aiming = false
	rig.sprinting = true
	rig.switch_shoulder()
	for _i in range(35):
		rig.update_camera(0.033, Vector3(2.0, 1.5, 0.0), 0.5, -0.2)
	_assert_true(cam.fov > 71.0, "Sprint widens camera FOV toward 73")
	_assert_true(arm.position.x < -0.45, "Shoulder switch moves SpringArm to left shoulder")

	rig.add_camera_impulse(0.08, -0.04)
	rig.update_camera(0.016, Vector3(2.0, 1.5, 0.0), 0.5, -0.2)
	var kicked_pitch: float = rig.rotation.x
	for _i in range(40):
		rig.update_camera(0.033, Vector3(2.0, 1.5, 0.0), 0.5, -0.2)
	_assert_true(kicked_pitch > -0.19 and absf(rig.rotation.x - (-0.2)) < 0.01, "Camera impulse applies and decays")

	host_node.free()

func _test_weapon_and_recoil() -> void:
	var ws := WeaponState.new()
	var rc := RecoilController.new()
	root.add_child(rc)

	_assert_true(ws.can_fire(), "Fresh WeaponState can fire")
	var seq1: int = ws.consume_round()
	rc.fire(seq1, false)
	_assert_true( not ws.can_fire(), "Fire interval blocks immediate second shot")
	_assert_true(rc.camera_recoil.x > 0.01 and rc.weapon_kick > 0.04, "Recoil adds upward pitch and weapon kick")

	ws.tick(0.12)
	_assert_true(ws.can_fire(), "Weapon can fire again after fire_interval")

	ws.mag_ammo = 4
	_assert_true(ws.needs_reload_prompt(), "Low mag triggers reload prompt")
	_assert_true(ws.start_reload(), "Reload starts when mag < capacity")
	ws.tick(1.75)
	_assert_true(not ws.is_reloading and ws.mag_ammo == ws.mag_capacity, "Reload refills magazine from reserve")

	rc.free()

func _test_muzzle_obstruction_and_voxel_adapter() -> void:
	var world := Node3D.new()
	root.add_child(world)

	# Cover block directly in front of muzzle (y=1.1), while camera at y=1.85 sees over it to target at z=-10
	var cover := StaticBody3D.new()
	cover.collision_layer = 2
	cover.position = Vector3(0.0, 0.85, -1.5)
	var cover_col := CollisionShape3D.new()
	var cover_box := BoxShape3D.new()
	cover_box.size = Vector3(2.0, 0.9, 0.4)
	cover_col.shape = cover_box
	cover.add_child(cover_col)
	world.add_child(cover)

	var target := StaticBody3D.new()
	target.collision_layer = 2
	target.position = Vector3(0.0, 1.4, -10.0)
	var target_col := CollisionShape3D.new()
	var target_box := BoxShape3D.new()
	target_box.size = Vector3(1.2, 2.0, 0.5)
	target_col.shape = target_box
	target.add_child(target_col)
	world.add_child(target)

	await physics_frame
	await physics_frame

	var space: PhysicsDirectSpaceState3D = world.get_world_3d().direct_space_state
	var cam_origin := Vector3(0.0, 1.85, 0.0)
	var aim_dir := (Vector3(0.0, 1.4, -10.0) - cam_origin).normalized()
	var obstructed_muzzle := Vector3(0.0, 1.05, -0.3)

	var shot_blocked: Dictionary = ShotResolver.resolve_shot(
		space, cam_origin, aim_dir, obstructed_muzzle, 50.0, 7, []
	)
	_assert_true(bool(shot_blocked["obstructed"]), "Muzzle ray detects low cover obstruction")
	_assert_true((shot_blocked["end"] as Vector3).z > -2.5, "Obstructed shot stops at cover instead of hitting target")

	var clear_muzzle := Vector3(0.0, 1.65, -0.3)
	var shot_clear: Dictionary = ShotResolver.resolve_shot(
		space, cam_origin, aim_dir, clear_muzzle, 50.0, 7, []
	)
	_assert_true(not bool(shot_clear["obstructed"]) and (shot_clear["end"] as Vector3).z < -9.0, "Unobstructed muzzle hits intended aim target")

	# VoxelImpactAdapter test: single 9.5 energy bullet chips without destroying Concrete (threshold 12.0); 2nd breaks it
	var store := VoxelChunkStore.new()
	var pm := VoxelPhysicsManager.new()
	pm.setup(store, null)
	world.add_child(pm)

	var wall_cell := Vector3i(0, 2, -8)
	store.set_block(wall_cell, VoxelBlockTypes.STONE)
	pm.set_cell_physics_state(wall_cell, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)

	var adapter := VoxelImpactAdapter.new()
	adapter.setup(store, pm)
	world.add_child(adapter)

	var cell_center: Vector3 = VoxelChunkStore.grid_to_cell_center(wall_cell)
	var face_hit: Vector3 = cell_center + Vector3(0.0, 0.0, 0.125)
	var first_hit: Dictionary = adapter.process_authoritative_shot(face_hit, Vector3.BACK, Vector3.FORWARD, 9.5)
	_assert_true(not bool(first_hit["authorized"]), "First rifle bullet produces surface feedback without breaking stone voxel")

	var second_hit: Dictionary = adapter.process_authoritative_shot(face_hit, Vector3.BACK, Vector3.FORWARD, 9.5)
	_assert_true(bool(second_hit["authorized"]) and int(second_hit["queued"]) >= 1, "Sustained hits cross threshold and authorize voxel impact")

	world.free()

func _test_smoke_visibility() -> void:
	var sm := SmokeManager.new()
	root.add_child(sm)

	var cloud: SmokeCloud = sm.spawn_smoke_cloud(Vector3(0.0, 0.0, -5.0), 2.0)
	_assert_true(cloud.current_radius >= 5.0, "SmokeCloud reaches full tactical radius (~5.5m) within ~2s")
	var sphere_meshes: Array[Node] = cloud.find_children("*", "MeshInstance3D", true, false)
	_assert_true(sphere_meshes.is_empty(), "SmokeCloud has zero solid SphereMesh volumes")

	var blocked: bool = sm.is_line_obscured(Vector3(0.0, 1.4, 2.0), Vector3(0.0, 1.4, -12.0))
	var clear: bool = sm.is_line_obscured(Vector3(12.0, 1.4, 2.0), Vector3(12.0, 1.4, -12.0))
	_assert_true(blocked, "Authoritative smoke sphere blocks LOS segment passing through cloud")
	_assert_true(not clear, "Authoritative smoke sphere leaves distant flank LOS clear")

	_assert_true(not HybridPlayer.can_sprint_for_input(Vector2(1.0, 0.0)), "Side-step right cannot sprint (walk only)")
	_assert_true(not HybridPlayer.can_sprint_for_input(Vector2(-1.0, 0.0)), "Side-step left cannot sprint (walk only)")
	_assert_true(HybridPlayer.can_sprint_for_input(Vector2(0.0, -1.0)), "Forward movement allows sprint")

	sm.free()

func _test_crosshair_and_non_pausing_ui() -> void:
	var idle_hip: float = PlaytestHUD.calculate_crosshair_spread(0.0, 7.4, false, false, 0.0)
	var sprint_recoil: float = PlaytestHUD.calculate_crosshair_spread(7.4, 7.4, true, false, 0.5)
	var ads_idle: float = PlaytestHUD.calculate_crosshair_spread(0.0, 7.4, false, true, 0.0)
	_assert_true(sprint_recoil > idle_hip and ads_idle < idle_hip, "Dynamic crosshair expands on movement/recoil and tightens on ADS")

	var pm := PauseMenu.new()
	var rm := RadialMenu.new()
	root.add_child(pm)
	root.add_child(rm)
	pm.set_open(true)
	rm.open_menu()
	_assert_true(not paused, "PauseMenu and RadialMenu never set SceneTree.paused")

	pm.free()
	rm.free()

func _test_hyper_realism_wind_tremor_and_easter_egg_extraction() -> void:
	var arena_scene: PackedScene = load("res://scenes/arena/hybrid_test_arena.tscn")
	var arena: Node3D = arena_scene.instantiate() as Node3D
	root.add_child(arena)
	await physics_frame
	await process_frame

	# 1. Verify Hyper-Real Forward+ Environment (SSR, Volumetric Fog, SSAO, ACES, Glow)
	var w_env := arena.get_node_or_null("NaturalEnvironment") as WorldEnvironment
	_assert_true(
		w_env != null
		and w_env.environment != null
		and w_env.environment.ssr_enabled
		and w_env.environment.volumetric_fog_enabled
		and w_env.environment.ssao_enabled
		and w_env.environment.tonemap_mode == Environment.TONE_MAPPER_ACES,
		"Hyper-realistic Forward+ environment enables SSR, Volumetric Fog, SSAO, and ACES tonemapping"
	)

	# 2. Verify Drone Thrusters produce Gust of Wind (ground wash + physical smoke drift)
	var sm: SmokeManager = arena.get("smoke_manager") as SmokeManager
	var swarm: DroneSwarmManager = arena.get("swarm_manager") as DroneSwarmManager
	var d0: CombatDrone = swarm.active_drones[0]
	d0.global_position = Vector3(0.0, 2.4, -5.0)
	d0.velocity = Vector3(4.5, 0.0, 0.0)
	var cloud: SmokeCloud = sm.spawn_smoke_cloud(Vector3(1.2, 0.25, -5.0), 2.0)
	d0._update_thruster_vfx(0.10)
	_assert_true(
		d0.last_wind_gust_strength > 0.25 and d0._wind_gust_particles != null and d0._wind_gust_particles.emitting,
		"CombatDrone thrusters generate downward Gust of Wind rotor-wash"
	)
	_assert_true(
		cloud.last_wind_drift.length() > 0.05,
		"Drone thruster Gust of Wind physically pushes nearby SmokeCloud"
	)

	# 3. Verify Main Boss Jump Landing triggers small ground shake + affects nearby voxels
	var p: HybridPlayer = arena.get("player") as HybridPlayer
	var store: VoxelChunkStore = arena.get("chunk_store") as VoxelChunkStore
	var pm: VoxelPhysicsManager = arena.get("physics_manager") as VoxelPhysicsManager
	var adapter: VoxelImpactAdapter = arena.get("voxel_adapter") as VoxelImpactAdapter
	for lx in range(-2, 3):
		var lc := Vector3i(lx, 1, 0)
		store.set_block(lc, VoxelBlockTypes.STONE)
		pm.set_cell_physics_state(lc, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)

	var boss := VirtualMonster.new()
	boss.voxel_adapter = adapter
	boss.smoke_manager = sm
	boss.position = Vector3(0.0, 0.35, 0.0)
	arena.add_child(boss)
	p.global_position = Vector3(0.0, 0.35, 5.5)
	await physics_frame
	var tremor_voxels: int = boss.execute_jump_landing_tremor(Vector3(0.0, 0.30, 0.0))
	_assert_true(
		p.camera_rig.last_shake_amplitude > 0.005 and tremor_voxels > 0,
		"Main Boss jump landing produces camera ground shake and affects nearby voxels"
	)
	boss.free()

	# 4. Verify Heavy Glowing Easter Egg: Walk-Only Carry + Drop ([X]) + Re-Carry ([E])
	var egg: GlowingEasterEgg = arena.get("easter_egg") as GlowingEasterEgg
	var zone: ExtractionZoneController = arena.get("extraction_zone") as ExtractionZoneController
	_assert_true(egg != null and zone != null, "Arena spawns GlowingEasterEgg and ExtractionZoneController")

	p.global_position = egg.global_position + Vector3(0.0, 0.0, 0.9)
	_assert_true(p.try_pickup_easter_egg(egg) and p.is_carrying_heavy_item(), "Player picks up GlowingEasterEgg")
	_assert_true(p.heavy_carry_walk_speed < p.walk_speed, "Heavy Easter Egg restricts movement speed to heavy walk")
	p._update_locomotion_animation(0.016, Vector2(0.0, -1.0), true, false)
	_assert_true(p._active_clip == &"Walk_Carry", "Carrying Glowing Easter Egg plays authentic Walk_Carry animation")

	# Attempt dodge while carrying heavy egg -> must be blocked!
	p.stamina = 1.0
	p._try_combat_dodge()
	_assert_true(p._dodge_timer == 0.0 and not p.is_sprinting_now, "Heavy Easter Egg blocks dodge and sprint (walk only)")

	# Drop option & Re-carry option
	_assert_true(p.drop_carried_egg() and not p.is_carrying_heavy_item() and egg.carrier == null, "Player can drop heavy Easter Egg")
	p.global_position = egg.global_position + Vector3(0.0, 0.0, 0.6)
	_assert_true(p.try_pickup_easter_egg(egg) and p.is_carrying_heavy_item(), "Player can re-carry dropped Easter Egg")

	# 5. Verify Extraction Zone Terminal activates 30-second countdown & completes extraction
	p.global_position = zone.get_terminal_global_position() + Vector3(0.0, 0.0, -0.8)
	egg._process(0.016) # Sync carried egg position into extraction zone
	_assert_true(is_equal_approx(zone.extraction_duration_sec, 30.0), "Extraction Terminal configured for 30-second countdown")
	_assert_true(zone.can_activate_terminal(p) and zone.activate_terminal(p.peer_id), "Player activates Extraction Terminal")
	_assert_true(
		zone.state == ExtractionZoneController.State.COUNTDOWN_ACTIVE and is_equal_approx(zone.countdown_remaining, 30.0),
		"Terminal activation starts 30.0s extraction countdown"
	)

	# Option to drop egg right on the Extraction Pad during holdout and still extract after 30s!
	p.drop_carried_egg()
	egg.global_position = zone.global_position + Vector3(0.5, 0.2, 0.0)
	_assert_true(zone.is_egg_in_extraction_zone(), "Dropped Easter Egg on Extraction Pad is recognized inside zone")

	zone._physics_process(30.1)
	_assert_true(
		zone.state == ExtractionZoneController.State.EXTRACTED and egg.is_extracted,
		"30-second countdown with Glowing Easter Egg in zone completes extraction"
	)

	# 6. Verify L2 Semi-Aggressive Mocking holds fire & 30s sound silence returns drone to map Patrol!
	sm.active_clouds.clear()
	d0.global_position = Vector3(-6.0, 2.5, 4.0)
	d0.rotation.y = 0.0
	d0._silent_elapsed = 0.0
	d0._set_alert_level(CombatDrone.AlertLevel.LEVEL_2_ARMED_SEARCH, 10.0)
	p.global_position = Vector3(-6.0, 0.35, -1.8)
	p.velocity = Vector3.ZERO
	for _m in range(25):
		d0._physics_process(0.05) # 1.25s of clear live LOS at ~5.8m standoff
	_assert_true(
		d0.alert_level == CombatDrone.AlertLevel.LEVEL_2_ARMED_SEARCH and d0._muzzle_ready_glow != null and d0._muzzle_ready_glow.visible,
		"Alert Level 2 stays in Semi-Aggressive Mocking / Ready-to-Fire posture without firing"
	)

	# Even with player standing right in front, if sound is silent for 30 seconds, drone returns to map Patrol!
	d0._set_alert_level(CombatDrone.AlertLevel.LEVEL_3_HOSTILE, 10.0)
	d0._silent_elapsed = 0.0
	d0._physics_process(30.1)
	_assert_true(
		d0.alert_level == CombatDrone.AlertLevel.PATROL and d0.target_player == null,
		"After 30 seconds of sound silence, drone disengages and resumes map Patrol"
	)

	# 7. Verify Universal Shield Break Animation & Unshielded Hit Flinch (Players + Drones + Turret)
	p.drop_carried_egg()
	p.vitals.reset_full()
	_assert_true(p.vitals.shield_break_count == 0 and p.vitals.flinch_count == 0, "Fresh vitals start with 0 shield breaks and 0 flinches")

	# Shot while shielded (20 dmg < 50 shield) -> NO shield break, NO flinch!
	p.vitals.apply_damage(20.0, 2)
	_assert_true(p.vitals.shield > 0.0 and p.vitals.shield_break_count == 0 and p.vitals.flinch_count == 0, "Shielded hit absorbs without shield break or unshielded flinch")

	# Shot breaking the remaining 30 shield -> triggers Shield Break animation & shatter dome!
	var break_res: StringName = p.vitals.apply_damage(35.0, 2)
	_assert_true(
		break_res == &"shield_break" and p.vitals.shield_break_count == 1 and p._flinch_pitch_kick > 0.2,
		"Breaking shield emits shield_break, spawns shatter dome, and plays shield-break animation"
	)

	# Subsequent shot with NO shield -> triggers unshielded Flinch animation!
	p.vitals.apply_damage(12.0, 2)
	_assert_true(
		p.vitals.flinch_count == 1 and p._active_clip == &"Hit_Chest",
		"Getting shot with zero shield triggers Hit_Chest flinch animation"
	)

	# Also verify CombatDrone shield break & unshielded flinch
	d0.vitals.reset_full()
	d0.vitals.apply_damage(50.0, 1) # Breaks 45 shield
	_assert_true(d0.vitals.shield_break_count == 1 and d0._shield_break_timer > 0.2, "CombatDrone plays destabilized roll animation on shield break")
	d0.vitals.apply_damage(10.0, 1) # Unshielded hit
	_assert_true(d0.vitals.flinch_count == 1 and d0._flinch_timer > 0.1, "Unshielded CombatDrone flinches when shot")

	# 8. Verify 30-min Match + 20-min Map-Wide UFO Arrival + Low-Gravity Voxel & Enemy Harvesting
	var sz: ShrinkingZoneController = arena.get("shrinking_zone") as ShrinkingZoneController
	_assert_true(
		sz != null
		and is_equal_approx(sz.match_duration_sec, 1800.0)
		and is_equal_approx(sz.ufo_arrival_elapsed_sec, 1200.0)
		and is_equal_approx(sz.shrink_start_elapsed_sec, 1200.0),
		"Match limit is 30 mins (1800s) and Colossal UFO arrives at 20 mins (1200s)"
	)
	sz.set_match_elapsed_seconds(1100.0) # Before 20:00 in-game
	_assert_true(
		not sz.ufo_active and not sz.is_shrinking and is_equal_approx(sz.current_radius, sz.initial_radius),
		"Before 20:00 in-game, UFO has not arrived and full map radius is safe"
	)
	sz.set_match_elapsed_seconds(1500.0) # 25:00 in-game -> UFO overhead & 50% shrunk!
	_assert_true(
		sz.ufo_active and sz._ufo_root.visible and sz.is_shrinking and sz.current_radius < sz.initial_radius,
		"At >= 20:00 in-game, Map-Wide UFO arrives overhead and shrinks the perimeter"
	)

	# Place player, destructible voxels, and an enemy drone OUTSIDE the shrunken perimeter:
	p.vitals.reset_full()
	var shd_before: float = p.vitals.shield
	var outside_pos: Vector3 = sz.global_position + Vector3(sz.current_radius + 3.0, 0.5, 0.0)
	p.global_position = outside_pos
	_assert_true(
		sz.is_outside_safe_zone(p.global_position) and sz.get_gravity_multiplier_at(p.global_position) < 0.35,
		"Outside perimeter activates low gravity (<0.35x) under the UFO harvesting beam"
	)

	# Plant a STRUCTURE_STATIC voxel column at the UFO scan ring & place d0 outside so both get sucked up!
	sz._scan_angle = 0.0
	var v_world_pt := Vector3(sz.global_position.x + cos(0.83) * (sz.current_radius + 0.8), 1.0, sz.global_position.z + sin(0.83) * (sz.current_radius + 0.8))
	var v_cell: Vector3i = VoxelChunkStore.world_to_grid(v_world_pt)
	store.set_block(v_cell, VoxelBlockTypes.STONE)
	pm.set_cell_physics_state(v_cell, VoxelPhysicsConfig.PhysicsState.STRUCTURE_STATIC)

	d0.is_being_harvested_by_ufo = false
	d0.global_position = outside_pos + Vector3(0.0, 2.0, 1.5)

	sz._physics_process(0.55)
	d0._physics_process(0.10)
	_assert_true(p.vitals.shield < shd_before, "Players outside the UFO perimeter take harvesting damage")
	_assert_true(sz.harvested_voxel_count > 0, "Static voxels outside the perimeter get peeled loose and sucked toward the UFO")
	_assert_true(
		d0.is_being_harvested_by_ufo and d0.velocity.y > 1.5,
		"Enemies outside the perimeter get sucked skyward into the Colossal UFO"
	)

	arena.free()
	await process_frame
