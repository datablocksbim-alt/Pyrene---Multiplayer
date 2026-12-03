class_name MatchSessionManager
extends Node

## 2-Player ENet session & authoritative combat coordinator.
## Runs seamlessly in standalone/host mode by default, and supports live LAN/localhost
## Host (:7777) and Join (127.0.0.1:7777) for 2 networked players.

signal session_status_changed(status_text: String)
signal local_player_spawned(player: HybridPlayer)

const DEFAULT_PORT: int = 7777
const MAX_CLIENTS: int = 3
const SYNC_INTERVAL: float = 0.05 # 20 Hz actor state replication
const MAX_EGG_DROP_DISTANCE: float = 2.0
const SPAWN_POINTS: Array[Vector3] = [
	Vector3(0.0, 0.35, 13.5),
	Vector3(2.4, 0.35, 13.5),
	Vector3(-2.4, 0.35, 13.5),
]

var arena_root: Node3D
var chunk_store: VoxelChunkStore
var chunk_renderer: VoxelChunkRenderer
var physics_manager: VoxelPhysicsManager
var voxel_adapter: VoxelImpactAdapter
var smoke_manager: SmokeManager
var noise_bus: NoiseEventBus

## peer_id (int) -> HybridPlayer
var players: Dictionary = {}
## team_id (int) -> int
var team_scores: Dictionary = {}
var goal_tuning: GoalTuning = preload("res://data/goal_tuning.tres")
var voice_enabled: bool = true
var voice_push_to_talk: bool = false # false = open mic (VAD), true = hold [V]
var _voice_mic_player: AudioStreamPlayer = null
var _voice_capture: AudioEffectCapture = null
var _throwable_seq: int = 0
var _sync_accum: float = 0.0
var _player_script: Script = preload("res://scripts/player/hybrid_player.gd")

func setup(
	p_arena: Node3D,
	p_store: VoxelChunkStore,
	p_renderer: VoxelChunkRenderer,
	p_physics: VoxelPhysicsManager,
	p_adapter: VoxelImpactAdapter,
	p_smoke: SmokeManager
) -> void:
	arena_root = p_arena
	chunk_store = p_store
	chunk_renderer = p_renderer
	physics_manager = p_physics
	voxel_adapter = p_adapter
	smoke_manager = p_smoke

func _ready() -> void:
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	_setup_voice_capture()

func _setup_voice_capture() -> void:
	if DisplayServer.get_name() == "headless":
		return
	var bus_idx: int = AudioServer.get_bus_index(&"VoiceCapture")
	if bus_idx < 0 or AudioServer.get_bus_effect_count(bus_idx) <= 0:
		return
	_voice_capture = AudioServer.get_bus_effect(bus_idx, 0) as AudioEffectCapture
	_voice_mic_player = AudioStreamPlayer.new()
	_voice_mic_player.name = "VoiceMicInput"
	_voice_mic_player.stream = AudioStreamMicrophone.new()
	_voice_mic_player.bus = &"VoiceCapture"
	add_child(_voice_mic_player)
	_voice_mic_player.play()

func _process(_delta: float) -> void:
	if _voice_capture == null or not voice_enabled or not _has_remote_peers():
		if _voice_capture != null:
			_voice_capture.clear_buffer()
		return
	if voice_push_to_talk and not Input.is_action_pressed(&"voice_ptt"):
		_voice_capture.clear_buffer()
		return
	var avail: int = _voice_capture.get_frames_available()
	if avail < 512:
		return
	var stereo: PackedVector2Array = _voice_capture.get_buffer(mini(avail, 2048))
	var mono := PackedFloat32Array()
	mono.resize(stereo.size())
	var peak: float = 0.0
	for i in range(stereo.size()):
		var v: float = (stereo[i].x + stereo[i].y) * 0.5
		mono[i] = v
		peak = maxf(peak, absf(v))
	if not voice_push_to_talk and peak < 0.012:
		return
	_rpc_voice_packet.rpc(mono)

@rpc("any_peer", "call_remote", "unreliable")
func _rpc_voice_packet(samples: PackedFloat32Array) -> void:
	var sender: int = multiplayer.get_remote_sender_id()
	var p: HybridPlayer = get_player(sender)
	if p != null and p.has_method("push_voice_samples"):
		p.push_voice_samples(samples)

func bootstrap_from_cmdline() -> void:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if args.is_empty():
		args = OS.get_cmdline_args()

	var want_host: bool = false
	var join_ip: String = ""
	var port: int = DEFAULT_PORT

	for arg in args:
		if arg == "--host":
			want_host = true
		elif arg.begins_with("--join="):
			join_ip = arg.trim_prefix("--join=").strip_edges()
		elif arg == "--join":
			join_ip = "127.0.0.1"
		elif arg.begins_with("--port="):
			port = int(arg.trim_prefix("--port="))

	if want_host:
		host_match(port)
	elif not join_ip.is_empty():
		join_match(join_ip, port)
	else:
		# Standalone authoritative local session (can promote to Host/Client anytime from Pause menu)
		_spawn_or_get_player(1, true)
		session_status_changed.emit("SOLO / READY TO HOST")

func host_match(port: int = DEFAULT_PORT) -> Error:
	_teardown_existing_session()
	var peer := ENetMultiplayerPeer.new()
	var err: Error = peer.create_server(port, MAX_CLIENTS)
	if err != OK:
		session_status_changed.emit("HOST FAILED (%d)" % err)
		_spawn_or_get_player(1, true)
		return err

	multiplayer.multiplayer_peer = peer
	_spawn_or_get_player(1, true)
	session_status_changed.emit("HOSTING PORT %d (1/2)" % port)
	return OK

func join_match(address: String = "127.0.0.1", port: int = DEFAULT_PORT) -> Error:
	_teardown_existing_session()
	var peer := ENetMultiplayerPeer.new()
	var err: Error = peer.create_client(address, port)
	if err != OK:
		session_status_changed.emit("JOIN FAILED (%d)" % err)
		_spawn_or_get_player(1, true)
		return err

	multiplayer.multiplayer_peer = peer
	session_status_changed.emit("CONNECTING %s:%d..." % [address, port])
	return OK

func get_player(peer_id: int) -> HybridPlayer:
	return players.get(peer_id, null) as HybridPlayer

func get_team_id(peer_id: int) -> int:
	# Step 0: each peer is its own team until a team system is added.
	return peer_id

func get_team_score(team_id: int) -> int:
	return int(team_scores.get(team_id, 0))

func get_respawn_delay_sec() -> float:
	if goal_tuning == null:
		return 10.0
	var elapsed: float = 0.0
	if arena_root != null and "_remaining_sec" in arena_root:
		elapsed = maxf(0.0, goal_tuning.match_duration_sec - float(arena_root.get("_remaining_sec")))
	if elapsed >= goal_tuning.respawn_cutoff_elapsed_sec:
		return -1.0
	var mid_t: float = maxf(goal_tuning.match_duration_sec * 0.5, 1.0)
	var t: float = clampf(elapsed / mid_t, 0.0, 1.0)
	return lerpf(goal_tuning.respawn_start_sec, goal_tuning.respawn_mid_sec, t)

func get_ring_spawn_position(for_peer_id: int) -> Vector3:
	var center: Vector3 = Vector3(0.0, 0.35, 17.0)
	if arena_root != null:
		var gm := arena_root.get_node_or_null("GoalManager") as GoalManager
		if gm != null:
			center = gm.get_active_goal_position()
	var inner_r: float = goal_tuning.spawn_ring_inner_radius if goal_tuning != null else 18.0
	var outer_r: float = goal_tuning.spawn_ring_outer_radius if goal_tuning != null else 26.0
	var my_team: int = get_team_id(for_peer_id)
	var best_pos: Vector3 = center + Vector3(outer_r, 0.35, 0.0)
	var best_min_enemy_dist: float = -1.0
	var space: PhysicsDirectSpaceState3D = arena_root.get_world_3d().direct_space_state if arena_root != null and arena_root.get_world_3d() != null else null
	var found_clear: bool = false
	for i in range(24):
		var ang: float = randf() * TAU
		var r: float = randf_range(inner_r, outer_r)
		var probe := Vector3(clampf(center.x + cos(ang) * r, -52.0, 52.0), center.y + 6.0, clampf(center.z + sin(ang) * r, -52.0, 52.0))
		var ground: Variant = _ground_below(space, probe, 16.0)
		if ground == null:
			continue
		var cand: Vector3 = (ground as Vector3) + Vector3(0.0, 0.05, 0.0)
		if not _spawn_is_clear(space, cand):
			continue
		found_clear = true
		var min_d: float = 9999.0
		for pid in players:
			var op := players[pid] as HybridPlayer
			if op != null and is_instance_valid(op) and op.vitals.is_alive() and get_team_id(int(pid)) != my_team:
				min_d = minf(min_d, cand.distance_to(op.global_position))
		if min_d > best_min_enemy_dist:
			best_min_enemy_dist = min_d
			best_pos = cand
	if not found_clear:
		push_warning("get_ring_spawn_position: no clear ring spawn found around %s" % str(center))
	return best_pos

func _ground_below(space: PhysicsDirectSpaceState3D, from: Vector3, depth: float) -> Variant:
	if space == null:
		return from + Vector3(0.0, -6.0, 0.0)
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3(0.0, -depth, 0.0), 2)
	var hit: Dictionary = space.intersect_ray(q)
	if hit.is_empty() or (hit["normal"] as Vector3).y < 0.7:
		return null
	return hit["position"]

func _spawn_is_clear(space: PhysicsDirectSpaceState3D, pos: Vector3) -> bool:
	if space == null:
		return true
	var cap := CapsuleShape3D.new()
	cap.radius = 0.4
	cap.height = 1.8
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = cap
	q.collision_mask = 2
	q.transform = Transform3D(Basis.IDENTITY, pos + Vector3(0.0, 1.0, 0.0))
	return space.intersect_shape(q, 1).is_empty()

func check_last_team_standing() -> void:
	if not _is_authoritative() or players.size() <= 1:
		return
	var alive_teams: Dictionary = {}
	for pid in players:
		var p := players[pid] as HybridPlayer
		if p != null and is_instance_valid(p) and p.vitals.is_alive():
			alive_teams[get_team_id(int(pid))] = true
	if alive_teams.size() <= 1 and arena_root != null and arena_root.has_method("_end_match"):
		arena_root.call("_end_match")

func award_points(team_id: int, points: int) -> void:
	if not _is_authoritative() or team_id <= 0 or points <= 0:
		return
	team_scores[team_id] = get_team_score(team_id) + points
	if _has_remote_peers():
		replicate_scores.rpc(team_scores)

func notify_carrier_killed(victim_peer: int, attacker_peer: int, egg_heat: float) -> void:
	if not _is_authoritative() or attacker_peer <= 0:
		return
	var victim_team: int = get_team_id(victim_peer)
	var attacker_team: int = get_team_id(attacker_peer)
	if victim_team == attacker_team:
		return
	var share: float = goal_tuning.bounty_share if goal_tuning != null else 0.25
	var bounty: int = int(round(egg_heat * share))
	award_points(attacker_team, bounty)

func get_local_player() -> HybridPlayer:
	var local_id: int = multiplayer.get_unique_id() if multiplayer.has_multiplayer_peer() else 1
	return get_player(local_id)

func submit_local_fire(
	combatant: HybridPlayer,
	shot_sequence: int,
	client_tick: int,
	aim_origin: Vector3,
	aim_direction: Vector3
) -> void:
	if _is_authoritative():
		_handle_fire_on_server(combatant.peer_id, shot_sequence, client_tick, aim_origin, aim_direction)
	else:
		request_fire.rpc_id(1, shot_sequence, client_tick, aim_origin, aim_direction)

func submit_local_reload(combatant: HybridPlayer) -> void:
	if _is_authoritative():
		combatant.weapon_state.start_reload()
	else:
		request_reload.rpc_id(1)

func submit_local_throw(
	combatant: HybridPlayer,
	aim_origin: Vector3,
	throw_direction: Vector3,
	grenade_kind: StringName = &"smoke"
) -> void:
	if _is_authoritative():
		_handle_throw_on_server(combatant.peer_id, aim_origin, throw_direction, String(grenade_kind))
	else:
		request_throw.rpc_id(1, aim_origin, throw_direction, String(grenade_kind))

func submit_egg_pickup(combatant: HybridPlayer, egg: GlowingEasterEgg) -> void:
	if _is_authoritative():
		_handle_egg_pickup_on_server(combatant.peer_id, egg)
	elif egg != null:
		request_egg_pickup.rpc_id(1, egg.egg_id)

func submit_egg_drop(combatant: HybridPlayer, egg: GlowingEasterEgg, drop_pos: Vector3) -> void:
	if _is_authoritative():
		_handle_egg_drop_on_server(combatant.peer_id, egg, drop_pos)
	elif egg != null:
		request_egg_drop.rpc_id(1, egg.egg_id, drop_pos)

func submit_terminal_activate(combatant: HybridPlayer, zone: ExtractionZoneController) -> void:
	if _is_authoritative():
		if zone != null and zone.activate_terminal(combatant.peer_id) and _has_remote_peers():
			replicate_terminal_state.rpc(
				zone.state, zone.countdown_remaining, zone.extracted_count,
				zone.current_holder_team, zone.pot_value, zone.capture_progress, zone.capturing_team
			)
	else:
		request_terminal_activate.rpc_id(1)

func submit_egg_deliver(combatant: HybridPlayer, egg: GlowingEasterEgg, zone: ExtractionZoneController) -> void:
	if _is_authoritative():
		if zone != null and zone.deliver_egg(combatant) and _has_remote_peers():
			if egg != null:
				replicate_egg_extracted.rpc(egg.egg_id, true, egg.current_heat_value)
			replicate_terminal_state.rpc(
				zone.state, zone.countdown_remaining, zone.extracted_count,
				zone.current_holder_team, zone.pot_value, zone.capture_progress, zone.capturing_team
			)
	elif egg != null:
		request_egg_deliver.rpc_id(1, egg.egg_id)

@rpc("any_peer", "call_remote", "reliable")
func request_egg_pickup(target_egg_id: int = 0) -> void:
	if not multiplayer.is_server():
		return
	var sender: int = multiplayer.get_remote_sender_id()
	var egg := _find_arena_egg(target_egg_id)
	_handle_egg_pickup_on_server(sender, egg)

@rpc("any_peer", "call_remote", "reliable")
func request_egg_drop(target_egg_id: int, drop_pos: Vector3) -> void:
	if not multiplayer.is_server():
		return
	var sender: int = multiplayer.get_remote_sender_id()
	var egg := _find_arena_egg(target_egg_id)
	_handle_egg_drop_on_server(sender, egg, drop_pos)

@rpc("any_peer", "call_remote", "reliable")
func request_terminal_activate() -> void:
	if not multiplayer.is_server():
		return
	var sender: int = multiplayer.get_remote_sender_id()
	var p: HybridPlayer = get_player(sender)
	var zone := _find_arena_extraction_zone()
	if p != null and zone != null and zone.can_activate_terminal(p):
		if zone.activate_terminal(sender) and _has_remote_peers():
			replicate_terminal_state.rpc(
				zone.state, zone.countdown_remaining, zone.extracted_count,
				zone.current_holder_team, zone.pot_value, zone.capture_progress, zone.capturing_team
			)

@rpc("any_peer", "call_remote", "reliable")
func request_egg_deliver(target_egg_id: int) -> void:
	if not multiplayer.is_server():
		return
	var sender: int = multiplayer.get_remote_sender_id()
	var p: HybridPlayer = get_player(sender)
	var egg := _find_arena_egg(target_egg_id)
	var zone := _find_arena_extraction_zone()
	if p == null or egg == null or zone == null or egg.carrier != p:
		return
	if zone.deliver_egg(p) and _has_remote_peers():
		replicate_egg_extracted.rpc(egg.egg_id, true, egg.current_heat_value)
		replicate_terminal_state.rpc(
			zone.state, zone.countdown_remaining, zone.extracted_count,
			zone.current_holder_team, zone.pot_value, zone.capture_progress, zone.capturing_team
		)

func _handle_egg_pickup_on_server(peer_id: int, egg: GlowingEasterEgg) -> void:
	var p: HybridPlayer = get_player(peer_id)
	if p == null or egg == null or not egg.can_be_picked_up_by(p):
		return
	if egg.attach_to_carrier(p):
		p.carried_egg = egg
		if _has_remote_peers():
			replicate_egg_state.rpc(egg.egg_id, peer_id, egg.global_position)

func _handle_egg_drop_on_server(peer_id: int, egg: GlowingEasterEgg, drop_pos: Vector3) -> void:
	if egg == null:
		return
	var p: HybridPlayer = get_player(peer_id)
	if p == null or egg.carrier != p:
		return
	var clamped_pos: Vector3 = drop_pos
	var offset: Vector3 = drop_pos - p.global_position
	if offset.length() > MAX_EGG_DROP_DISTANCE:
		clamped_pos = p.global_position + offset.normalized() * MAX_EGG_DROP_DISTANCE
	p.clear_carried_egg_reference()
	egg.drop_to_ground(clamped_pos)
	if _has_remote_peers():
		replicate_egg_state.rpc(egg.egg_id, -1, egg.global_position)

@rpc("authority", "call_remote", "reliable")
func replicate_egg_state(target_egg_id: int, carrier_peer: int, world_pos: Vector3) -> void:
	var egg := _find_arena_egg(target_egg_id)
	if egg == null:
		return
	if egg.carrier != null and is_instance_valid(egg.carrier):
		egg.carrier.clear_carried_egg_reference()
	if carrier_peer > 0:
		var cp: HybridPlayer = get_player(carrier_peer)
		if cp != null and egg.attach_to_carrier(cp):
			cp.carried_egg = egg
	else:
		egg.drop_to_ground(world_pos)

@rpc("authority", "call_remote", "reliable")
func replicate_terminal_state(
	new_state: int,
	remaining_sec: float,
	new_extracted_count: int = 0,
	new_holder_team: int = -1,
	new_pot_value: float = 0.0,
	new_capture_progress: float = 0.0,
	new_capturing_team: int = -1
) -> void:
	var zone := _find_arena_extraction_zone()
	if zone != null:
		zone.apply_replicated_state(
			new_state, remaining_sec, new_extracted_count,
			new_holder_team, new_pot_value, new_capture_progress, new_capturing_team
		)

@rpc("authority", "call_remote", "reliable")
func replicate_egg_spawn(target_egg_id: int, spot: Vector3, tier: int) -> void:
	var egg := _find_arena_egg(target_egg_id)
	if egg == null:
		return
	egg.home_spawn_position = spot
	egg.set_egg_tier(tier)
	egg.reset_to_shrine()

@rpc("authority", "call_remote", "reliable")
func replicate_egg_extracted(target_egg_id: int, extracted: bool, heat_val: float) -> void:
	var egg := _find_arena_egg(target_egg_id)
	if egg == null:
		return
	egg.current_heat_value = heat_val
	if extracted:
		egg.mark_placed()
	else:
		egg.reset_to_shrine()

@rpc("authority", "call_remote", "unreliable_ordered")
func replicate_goal_state(
	idx: int,
	goal_pos: Vector3,
	warn_active: bool,
	warn_idx: int,
	warn_pos: Vector3,
	warn_sec: float,
	final_phase: bool,
	cycle_idx: int = 0,
	final_cycle: bool = false
) -> void:
	if arena_root == null or multiplayer.is_server():
		return
	var gm := arena_root.get_node_or_null("GoalManager") as GoalManager
	if gm != null:
		gm.apply_replicated_goal_state(idx, goal_pos, warn_active, warn_idx, warn_pos, warn_sec, final_phase, cycle_idx, final_cycle)

@rpc("authority", "call_remote", "reliable")
func replicate_scores(new_scores: Dictionary) -> void:
	if multiplayer.is_server():
		return
	team_scores = new_scores.duplicate()

@rpc("authority", "call_remote", "reliable")
func broadcast_match_ended(winner_text: String, scores_text: String) -> void:
	if arena_root != null and not multiplayer.is_server() and arena_root.has_method("apply_replicated_match_end"):
		arena_root.call("apply_replicated_match_end", winner_text, scores_text)

func _find_arena_egg(target_egg_id: int = -1) -> GlowingEasterEgg:
	if arena_root == null:
		return null
	for n in arena_root.get_tree().get_nodes_in_group(&"easter_egg"):
		if n is GlowingEasterEgg:
			var ge := n as GlowingEasterEgg
			if target_egg_id < 0 or ge.egg_id == target_egg_id:
				return ge
	return null

func _find_arena_extraction_zone() -> ExtractionZoneController:
	if arena_root == null:
		return null
	return arena_root.get_node_or_null("ExtractionZone") as ExtractionZoneController

@rpc("any_peer", "call_remote", "reliable")
func request_fire(
	shot_sequence: int,
	client_tick: int,
	aim_origin: Vector3,
	aim_direction: Vector3
) -> void:
	if not multiplayer.is_server():
		return
	var sender: int = multiplayer.get_remote_sender_id()
	_handle_fire_on_server(sender, shot_sequence, client_tick, aim_origin, aim_direction)

@rpc("any_peer", "call_remote", "reliable")
func request_reload() -> void:
	if not multiplayer.is_server():
		return
	var sender: int = multiplayer.get_remote_sender_id()
	var combatant: HybridPlayer = get_player(sender)
	if combatant != null and combatant.vitals.is_alive():
		combatant.weapon_state.start_reload()

@rpc("any_peer", "call_remote", "reliable")
func request_throw(aim_origin: Vector3, throw_direction: Vector3, kind_str: String = "smoke") -> void:
	if not multiplayer.is_server():
		return
	var sender: int = multiplayer.get_remote_sender_id()
	_handle_throw_on_server(sender, aim_origin, throw_direction, kind_str)

func _handle_fire_on_server(
	sender_id: int,
	shot_sequence: int,
	_client_tick: int,
	aim_origin: Vector3,
	aim_direction: Vector3
) -> void:
	var combatant: HybridPlayer = get_player(sender_id)
	if combatant == null or not combatant.vitals.is_alive():
		return
	if sender_id != 1 and not combatant.weapon_state.can_fire():
		return
	if not _is_plausible_aim(combatant, aim_origin, aim_direction):
		return

	if sender_id != 1:
		combatant.weapon_state.consume_round()

	var muzzle_pos: Vector3 = combatant.get_muzzle_global_position()
	var space: PhysicsDirectSpaceState3D = arena_root.get_world_3d().direct_space_state
	var shot: Dictionary = ShotResolver.resolve_shot(
		space,
		aim_origin,
		aim_direction,
		muzzle_pos,
		combatant.shot_range,
		7,
		[combatant.get_rid()]
	)

	var hit: Dictionary = shot["hit"] as Dictionary
	var end_point: Vector3 = shot["end"] as Vector3
	var shot_dir: Vector3 = shot["direction"] as Vector3
	var show_tracer: bool = true
	var has_impact: bool = not hit.is_empty()
	var impact_normal: Vector3 = Vector3.UP
	var surface_type: StringName = &"none"

	if has_impact:
		impact_normal = hit["normal"] as Vector3
		var info: Dictionary = ShotResolver.classify_hit(hit, chunk_store)
		var category: StringName = info["category"] as StringName
		surface_type = info["surface_type"] as StringName

		if category == &"character":
			var target_vitals := info["vitals"] as HealthVitals
			if target_vitals != null and target_vitals != combatant.vitals:
				var hit_kind: StringName = target_vitals.apply_damage(
					combatant.weapon_state.base_damage,
					sender_id
				)
				if hit_kind != &"none":
					_notify_hit_marker(sender_id, hit_kind)
		elif category == &"voxel" and voxel_adapter != null:
			var v_res: Dictionary = voxel_adapter.process_authoritative_shot(
				end_point,
				impact_normal,
				shot_dir,
				combatant.weapon_state.voxel_shot_energy
			)
			if bool(v_res.get("authorized", false)) and _has_remote_peers():
				replicate_voxel_impact.rpc(
					v_res["target_pos"] as Vector3,
					v_res["hit_normal"] as Vector3,
					v_res["impulse"] as Vector3,
					float(v_res["energy"])
				)

	# Local host visual impact & tracer if sender is local or remote
	if sender_id == 1:
		if has_impact:
			ImpactEffect.spawn_impact_fx(arena_root, end_point, impact_normal, surface_type)
		if show_tracer:
			BulletTracer.spawn_tracer_in_scene(arena_root, muzzle_pos, end_point)
	else:
		combatant.play_remote_fire_fx()
		if show_tracer:
			BulletTracer.spawn_tracer_in_scene(arena_root, muzzle_pos, end_point)
		if has_impact:
			ImpactEffect.spawn_impact_fx(arena_root, end_point, impact_normal, surface_type)

	if _has_remote_peers():
		replicate_shot_fx.rpc(
			sender_id,
			muzzle_pos,
			end_point,
			has_impact,
			impact_normal,
			String(surface_type),
			show_tracer
		)

func _handle_throw_on_server(
	sender_id: int,
	aim_origin: Vector3,
	throw_direction: Vector3,
	kind_str: String = "smoke"
) -> void:
	var combatant: HybridPlayer = get_player(sender_id)
	if combatant == null or not combatant.vitals.is_alive():
		return
	var kind_sn := StringName(kind_str)
	if sender_id != 1 and not combatant.consume_grenade_charge(kind_sn):
		return
	if throw_direction.length_squared() < 0.01:
		return

	var clean_dir: Vector3 = throw_direction.normalized()
	var spawn_origin: Vector3 = combatant.get_throw_origin()
	if aim_origin.distance_to(spawn_origin) <= 2.5:
		spawn_origin = spawn_origin.lerp(aim_origin, 0.35)

	_throwable_seq += 1
	var proj_name: String = "Grenade_%d" % _throwable_seq
	var inherited: Vector3 = combatant.velocity

	var proj := _create_throwable_node(proj_name, spawn_origin, kind_sn)
	proj.launch(clean_dir, inherited)

	if sender_id != 1:
		combatant.play_remote_throw_anim()

	if _has_remote_peers():
		replicate_throw_spawn.rpc(sender_id, proj_name, spawn_origin, clean_dir, inherited, kind_str)

func _create_throwable_node(
	proj_name: String,
	spawn_origin: Vector3,
	kind_sn: StringName = &"smoke"
) -> ThrowableProjectile:
	var proj := ThrowableProjectile.new()
	proj.name = proj_name
	proj.grenade_kind = kind_sn
	proj.smoke_manager = smoke_manager
	proj.voxel_adapter = voxel_adapter
	proj.noise_bus = noise_bus
	proj.set_multiplayer_authority(1)
	arena_root.add_child(proj)
	proj.global_position = spawn_origin
	return proj

func _notify_hit_marker(attacker_peer: int, hit_kind: StringName) -> void:
	if attacker_peer == 1 or not _has_remote_peers():
		var local_p: HybridPlayer = get_player(1)
		if local_p != null:
			local_p.notify_confirmed_hit(hit_kind)
	else:
		confirm_hit_marker.rpc_id(attacker_peer, String(hit_kind))

@rpc("authority", "call_remote", "reliable")
func confirm_hit_marker(hit_kind_str: String) -> void:
	var local_p: HybridPlayer = get_local_player()
	if local_p != null:
		local_p.notify_confirmed_hit(StringName(hit_kind_str))

@rpc("authority", "call_remote", "unreliable_ordered")
func replicate_shot_fx(
	shooter_id: int,
	muzzle_pos: Vector3,
	end_point: Vector3,
	has_impact: bool,
	impact_normal: Vector3,
	surface_str: String,
	show_tracer: bool
) -> void:
	var my_id: int = multiplayer.get_unique_id()
	if shooter_id != my_id:
		var remote_p: HybridPlayer = get_player(shooter_id)
		if remote_p != null:
			remote_p.play_remote_fire_fx()
		if show_tracer:
			BulletTracer.spawn_tracer_in_scene(arena_root, muzzle_pos, end_point)
	if has_impact:
		ImpactEffect.spawn_impact_fx(arena_root, end_point, impact_normal, StringName(surface_str))

@rpc("authority", "call_remote", "reliable")
func replicate_voxel_impact(
	target_pos: Vector3,
	hit_normal: Vector3,
	impulse: Vector3,
	energy: float
) -> void:
	if voxel_adapter != null:
		voxel_adapter.apply_replicated_impact(target_pos, hit_normal, impulse, energy)

func broadcast_boss_carve_cylinder(center: Vector3, radius: float, height: float, max_voxels: int, launch_speed: float) -> void:
	if _is_authoritative() and _has_remote_peers():
		replicate_boss_carve_cylinder.rpc(center, radius, height, max_voxels, launch_speed)

@rpc("authority", "call_remote", "reliable")
func replicate_boss_carve_cylinder(center: Vector3, radius: float, height: float, max_voxels: int, launch_speed: float) -> void:
	if multiplayer.is_server() or voxel_adapter == null:
		return
	voxel_adapter.carve_cylinder(center, radius, height, 0.05, null, max_voxels, launch_speed)

@rpc("authority", "call_remote", "reliable")
func replicate_throw_spawn(
	thrower_id: int,
	proj_name: String,
	spawn_origin: Vector3,
	clean_dir: Vector3,
	inherited_vel: Vector3,
	kind_str: String = "smoke"
) -> void:
	var my_id: int = multiplayer.get_unique_id()
	if thrower_id != my_id:
		var remote_p: HybridPlayer = get_player(thrower_id)
		if remote_p != null:
			remote_p.play_remote_throw_anim()
	if arena_root.get_node_or_null(proj_name) == null:
		var proj := _create_throwable_node(proj_name, spawn_origin, StringName(kind_str))
		proj.launch_visual_replica(clean_dir, inherited_vel)

func _physics_process(delta: float) -> void:
	if not multiplayer.has_multiplayer_peer():
		return
	_sync_accum += delta
	if _sync_accum < SYNC_INTERVAL:
		return
	_sync_accum = 0.0

	if multiplayer.is_server():
		if arena_root != null and "_remaining_sec" in arena_root:
			broadcast_match_clock.rpc(float(arena_root.get("_remaining_sec")))
		var zone := _find_arena_extraction_zone()
		if zone != null:
			replicate_terminal_state.rpc(
				zone.state, zone.countdown_remaining, zone.extracted_count,
				zone.current_holder_team, zone.pot_value, zone.capture_progress, zone.capturing_team
			)
		if arena_root != null:
			var gm := arena_root.get_node_or_null("GoalManager") as GoalManager
			if gm != null:
				var w_pos: Vector3 = gm.goal_markers[gm.warning_target_index].global_position if (gm.warning_active and gm.warning_target_index >= 0 and gm.warning_target_index < gm.goal_markers.size()) else Vector3.ZERO
				replicate_goal_state.rpc(
					gm.active_goal_index, gm.get_active_goal_position(),
					gm.warning_active, gm.warning_target_index, w_pos,
					gm.seconds_until_relocation, gm.is_final_phase,
					gm.current_cycle_index, gm.is_final_cycle()
				)
			for n in arena_root.get_tree().get_nodes_in_group(&"easter_egg"):
				if n is GlowingEasterEgg:
					var ge := n as GlowingEasterEgg
					if not ge.is_extracted and ge.carrier != null:
						replicate_egg_heat.rpc(ge.egg_id, ge.current_heat_value)
		for pid: int in players:
			var p := players[pid] as HybridPlayer
			if p == null:
				continue
			broadcast_actor_state.rpc(
				pid,
				p.global_position,
				p.velocity,
				p.rotation.y,
				p.get_pitch(),
				p.pack_motion_flags(),
				p.vitals.shield,
				p.vitals.health,
				p.weapon_state.mag_ammo,
				p.weapon_state.reserve_ammo
			)
	else:
		var local_p: HybridPlayer = get_local_player()
		if local_p != null:
			report_client_kinematics.rpc_id(
				1,
				local_p.global_position,
				local_p.velocity,
				local_p.rotation.y,
				local_p.get_pitch(),
				local_p.pack_motion_flags()
			)

@rpc("any_peer", "call_remote", "unreliable_ordered")
func report_client_kinematics(
	pos: Vector3,
	vel: Vector3,
	yaw: float,
	pitch: float,
	flags: int
) -> void:
	if not multiplayer.is_server():
		return
	var sender: int = multiplayer.get_remote_sender_id()
	var p: HybridPlayer = get_player(sender)
	if p == null or sender == 1:
		return
	# Plausibility clamp on movement step
	if pos.distance_to(p.global_position) <= 12.0:
		p.apply_remote_snapshot(pos, vel, yaw, pitch, flags)

@rpc("authority", "call_remote", "unreliable_ordered")
func replicate_egg_heat(target_egg_id: int, heat_val: float) -> void:
	if multiplayer.is_server():
		return
	var egg := _find_arena_egg(target_egg_id)
	if egg != null:
		egg.current_heat_value = heat_val

@rpc("authority", "call_remote", "unreliable_ordered")
func broadcast_match_clock(remaining_sec: float) -> void:
	if arena_root != null and not multiplayer.is_server() and "_remaining_sec" in arena_root:
		arena_root.set("_remaining_sec", remaining_sec)

@rpc("authority", "call_remote", "unreliable_ordered")
func broadcast_actor_state(
	peer_id: int,
	pos: Vector3,
	vel: Vector3,
	yaw: float,
	pitch: float,
	flags: int,
	shield: float,
	health: float,
	mag: int,
	reserve: int
) -> void:
	var p: HybridPlayer = get_player(peer_id)
	if p == null:
		return
	var my_id: int = multiplayer.get_unique_id()
	if peer_id == my_id:
		p.vitals.sync_authoritative(shield, health)
		p.weapon_state.sync_authoritative(mag, reserve, p.weapon_state.is_reloading)
	else:
		p.apply_remote_snapshot(pos, vel, yaw, pitch, flags)
		p.vitals.sync_authoritative(shield, health)

@rpc("authority", "call_remote", "reliable")
func spawn_peer_actor(peer_id: int, spawn_pos: Vector3) -> void:
	var is_local: bool = (peer_id == multiplayer.get_unique_id())
	var p: HybridPlayer = _spawn_or_get_player(peer_id, is_local, spawn_pos)
	if is_local:
		local_player_spawned.emit(p)

@rpc("authority", "call_remote", "reliable")
func despawn_peer_actor(peer_id: int) -> void:
	if players.has(peer_id):
		var p := players[peer_id] as HybridPlayer
		players.erase(peer_id)
		if is_instance_valid(p):
			p.queue_free()

func _is_plausible_aim(combatant: HybridPlayer, aim_origin: Vector3, aim_direction: Vector3) -> bool:
	if aim_direction.length_squared() < 0.25 or aim_direction.length_squared() > 1.75:
		return false
	var head_center: Vector3 = combatant.global_position + Vector3(0.0, 1.5, 0.0)
	return aim_origin.distance_to(head_center) <= 4.5

func _spawn_or_get_player(
	peer_id: int,
	is_local: bool,
	override_pos: Vector3 = Vector3.INF
) -> HybridPlayer:
	if players.has(peer_id) and is_instance_valid(players[peer_id]):
		return players[peer_id] as HybridPlayer

	var p: HybridPlayer = _player_script.new() as HybridPlayer
	p.name = "Player_%d" % peer_id
	p.peer_id = peer_id
	p.is_local_player = is_local
	p.session_manager = self
	p.noise_bus = noise_bus
	p.chunk_store = chunk_store
	p.chunk_renderer = chunk_renderer
	p.physics_manager = physics_manager

	var idx: int = absi(peer_id) % SPAWN_POINTS.size()
	var spawn_pos: Vector3 = SPAWN_POINTS[0] if peer_id == 1 else SPAWN_POINTS[maxi(1, idx)]
	if override_pos != Vector3.INF:
		spawn_pos = override_pos

	p.position = spawn_pos
	arena_root.add_child(p)
	players[peer_id] = p

	if is_local:
		local_player_spawned.emit(p)
	return p

func _teardown_existing_session() -> void:
	if multiplayer.has_multiplayer_peer():
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	for pid: int in players.keys():
		var p := players[pid] as HybridPlayer
		if is_instance_valid(p):
			p.queue_free()
	players.clear()

func _on_peer_connected(id: int) -> void:
	if not multiplayer.is_server():
		return
	var new_pos: Vector3 = SPAWN_POINTS[1]
	_spawn_or_get_player(id, false, new_pos)
	# Send all existing players (including host + new client) to the newly connected client
	for existing_id: int in players:
		var ep := players[existing_id] as HybridPlayer
		if ep != null:
			spawn_peer_actor.rpc_id(id, existing_id, ep.global_position)
	# Notify any other connected peers
	for other_id: int in multiplayer.get_peers():
		if other_id != id:
			spawn_peer_actor.rpc_id(other_id, id, new_pos)
	session_status_changed.emit("HOSTING (%d/2 ONLINE)" % players.size())

func _on_peer_disconnected(id: int) -> void:
	if players.has(id):
		var p := players[id] as HybridPlayer
		players.erase(id)
		if is_instance_valid(p):
			p.queue_free()
	if multiplayer.is_server():
		despawn_peer_actor.rpc(id)
		session_status_changed.emit("HOSTING (%d/2 ONLINE)" % players.size())

func _on_connected_to_server() -> void:
	session_status_changed.emit("CONNECTED (PEER %d)" % multiplayer.get_unique_id())

func _on_connection_failed() -> void:
	_teardown_existing_session()
	_spawn_or_get_player(1, true)
	session_status_changed.emit("CONNECT FAILED -> SOLO")

func _on_server_disconnected() -> void:
	_teardown_existing_session()
	_spawn_or_get_player(1, true)
	session_status_changed.emit("HOST LEFT -> SOLO")

func _is_authoritative() -> bool:
	if not multiplayer.has_multiplayer_peer():
		return true
	return multiplayer.is_server()

func _has_remote_peers() -> bool:
	return multiplayer.has_multiplayer_peer() and multiplayer.get_peers().size() > 0
