class_name ExtractionZoneController
extends Node3D

## Extraction Pad + Interactive Terminal for the Heavy Glowing Easter Egg Loop.
## - Press [E] at the Extraction Terminal to activate the 30-second extraction countdown.
## - Emits a high-priority acoustic Extraction Siren alerting nearby patrolling drones.
## - Completes extraction when the 30.0s countdown finishes with the GlowingEasterEgg inside the zone!

signal terminal_activated(activator_peer: int, duration_sec: float)
signal extraction_state_changed(state_id: int, seconds_left: float, egg_in_zone: bool)
signal extraction_completed()
signal deliverer_bonus_awarded(team_id: int, points: int)
signal cashout_payout_awarded(holder_team: int, points: int)

enum State {
	STANDBY = 0,
	COUNTDOWN_ACTIVE = 1,
	EXTRACTED = 2,
}

enum CyclePhase {
	PLACEMENT = 0,
	ACTIVATION = 1,
}

var cycle_phase: int = CyclePhase.PLACEMENT
var cycle_time_remaining: float = 300.0

@export var tuning: GoalTuning = preload("res://data/goal_tuning.tres")
@export var extraction_duration_sec: float = 60.0
@export var zone_radius: float = 4.4
@export var terminal_interact_radius: float = 2.65

var state: int = State.STANDBY
var countdown_remaining: float = 60.0
var tracked_egg: GlowingEasterEgg = null
var tracked_eggs: Array[GlowingEasterEgg] = []
var extracted_count: int = 0
var noise_bus: NoiseEventBus = null
var goal_manager: GoalManager = null
var session_manager: MatchSessionManager = null

var current_holder_team: int = -1
var pot_value: float = 0.0
var capture_progress: float = 0.0
var capturing_team: int = -1

var terminal_node: StaticBody3D
var _pad_ring_mat: StandardMaterial3D
var _sky_beam: MeshInstance3D
var _sky_beam_mat: StandardMaterial3D
var _terminal_screen_mat: StandardMaterial3D
var _terminal_label: Label3D
var _zone_banner: Label3D
var _siren_pulse_accum: float = 0.0
var _reset_timer: float = 0.0
var _ui_emit_accum: float = 0.0

func _ready() -> void:
	if tuning == null:
		tuning = load("res://data/goal_tuning.tres") as GoalTuning
	if tuning != null:
		extraction_duration_sec = tuning.cashout_duration_sec
	countdown_remaining = extraction_duration_sec
	_build_extraction_pad_and_terminal()
	_refresh_visuals(false)

func _build_extraction_pad_and_terminal() -> void:
	# 1. Heavy metallic octagonal/circular extraction helipad platform
	var pad_body := StaticBody3D.new()
	pad_body.name = "ExtractionPadBody"
	pad_body.collision_layer = 2
	pad_body.set_meta(&"surface_type", &"metal")

	var pad_col := CollisionShape3D.new()
	var cyl_shape := CylinderShape3D.new()
	cyl_shape.radius = zone_radius
	cyl_shape.height = 0.16
	pad_col.shape = cyl_shape
	pad_col.position = Vector3(0.0, 0.08, 0.0)
	pad_body.add_child(pad_col)

	var pad_mi := MeshInstance3D.new()
	var pad_cyl := CylinderMesh.new()
	pad_cyl.top_radius = zone_radius - 0.15
	pad_cyl.bottom_radius = zone_radius
	pad_cyl.height = 0.16
	pad_cyl.radial_segments = 24
	var deck_mat := StandardMaterial3D.new()
	deck_mat.albedo_color = Color(0.14, 0.17, 0.21)
	deck_mat.metallic = 0.78
	deck_mat.roughness = 0.30
	pad_cyl.material = deck_mat
	pad_mi.mesh = pad_cyl
	pad_mi.position = Vector3(0.0, 0.08, 0.0)
	pad_body.add_child(pad_mi)
	add_child(pad_body)

	# 2. Perimeter glowing beacon ring
	_pad_ring_mat = StandardMaterial3D.new()
	_pad_ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_pad_ring_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_pad_ring_mat.albedo_color = Color(0.22, 0.88, 1.0, 0.86)
	_pad_ring_mat.emission_enabled = true
	_pad_ring_mat.emission = Color(0.18, 0.84, 1.0)
	_pad_ring_mat.emission_energy_multiplier = 2.8

	var ring_mi := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = zone_radius - 0.30
	torus.outer_radius = zone_radius - 0.08
	torus.rings = 28
	torus.ring_segments = 12
	torus.material = _pad_ring_mat
	ring_mi.mesh = torus
	ring_mi.position = Vector3(0.0, 0.17, 0.0)
	ring_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ring_mi)

	# 3. Skyward Volumetric Extraction Light Column (visible during 30s countdown & completion)
	_sky_beam_mat = StandardMaterial3D.new()
	_sky_beam_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_sky_beam_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_sky_beam_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	_sky_beam_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_sky_beam_mat.albedo_color = Color(0.24, 0.92, 1.0, 0.14)

	_sky_beam = MeshInstance3D.new()
	var beam_cyl := CylinderMesh.new()
	beam_cyl.top_radius = zone_radius * 0.72
	beam_cyl.bottom_radius = zone_radius * 0.82
	beam_cyl.height = 18.0
	beam_cyl.radial_segments = 20
	beam_cyl.cap_top = false
	beam_cyl.cap_bottom = false
	beam_cyl.material = _sky_beam_mat
	_sky_beam.mesh = beam_cyl
	_sky_beam.position = Vector3(0.0, 9.1, 0.0)
	_sky_beam.visible = false
	_sky_beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_sky_beam)

	# 4. Interactive Extraction Terminal Console at pad edge
	terminal_node = StaticBody3D.new()
	terminal_node.name = "ExtractionTerminal"
	terminal_node.position = Vector3(0.0, 0.16, zone_radius - 0.85)
	terminal_node.collision_layer = 2
	terminal_node.set_meta(&"surface_type", &"metal")
	terminal_node.set_meta(&"zone_controller", self)
	terminal_node.add_to_group(&"extraction_terminal")

	var t_col := CollisionShape3D.new()
	var t_box := BoxShape3D.new()
	t_box.size = Vector3(0.86, 1.38, 0.56)
	t_col.shape = t_box
	t_col.position = Vector3(0.0, 0.69, 0.0)
	terminal_node.add_child(t_col)

	var pedestal := MeshInstance3D.new()
	var p_bm := BoxMesh.new()
	p_bm.size = Vector3(0.76, 1.18, 0.48)
	var p_mat := StandardMaterial3D.new()
	p_mat.albedo_color = Color(0.20, 0.24, 0.29)
	p_mat.metallic = 0.82
	p_mat.roughness = 0.25
	p_bm.material = p_mat
	pedestal.mesh = p_bm
	pedestal.position = Vector3(0.0, 0.59, 0.0)
	terminal_node.add_child(pedestal)

	_terminal_screen_mat = StandardMaterial3D.new()
	_terminal_screen_mat.albedo_color = Color(0.18, 0.90, 1.0)
	_terminal_screen_mat.emission_enabled = true
	_terminal_screen_mat.emission = Color(0.15, 0.85, 1.0)
	_terminal_screen_mat.emission_energy_multiplier = 2.8

	var screen := MeshInstance3D.new()
	var s_bm := BoxMesh.new()
	s_bm.size = Vector3(0.66, 0.42, 0.06)
	s_bm.material = _terminal_screen_mat
	screen.mesh = s_bm
	screen.position = Vector3(0.0, 1.24, -0.10)
	screen.rotation_degrees.x = -24.0
	terminal_node.add_child(screen)

	_terminal_label = Label3D.new()
	_terminal_label.font_size = 22
	_terminal_label.pixel_size = 0.0040
	_terminal_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_terminal_label.position = Vector3(0.0, 1.78, 0.0)
	terminal_node.add_child(_terminal_label)
	add_child(terminal_node)

	_zone_banner = Label3D.new()
	_zone_banner.font_size = 28
	_zone_banner.pixel_size = 0.0048
	_zone_banner.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_zone_banner.position = Vector3(0.0, 3.15, 0.0)
	add_child(_zone_banner)

func get_terminal_global_position() -> Vector3:
	return terminal_node.global_position if terminal_node != null else global_position

func is_player_in_zone(player: HybridPlayer) -> bool:
	if player == null or not is_instance_valid(player) or not player.vitals.is_alive():
		return false
	var flat_d: float = Vector2(
		player.global_position.x - global_position.x,
		player.global_position.z - global_position.z
	).length()
	return flat_d <= zone_radius

func can_deliver_egg(player: HybridPlayer) -> bool:
	if player == null or not is_instance_valid(player) or not player.is_carrying_heavy_item():
		return false
	if state != State.STANDBY and state != State.COUNTDOWN_ACTIVE:
		return false
	return is_player_in_zone(player) or player.global_position.distance_to(get_terminal_global_position()) <= terminal_interact_radius

func deliver_egg(player: HybridPlayer) -> bool:
	if not _is_authoritative() or not can_deliver_egg(player):
		return false
	var egg: GlowingEasterEgg = player.carried_egg
	if egg == null or not is_instance_valid(egg):
		return false

	var mult: float = 1.0
	if tuning != null and goal_manager != null and goal_manager.is_final_phase:
		mult = tuning.final_phase_multiplier
	var egg_val: float = egg.current_heat_value * mult
	var team_id: int = session_manager.get_team_id(player.peer_id) if session_manager != null else player.peer_id
	var deliv_share: float = tuning.deliverer_share if tuning != null else 0.20
	var deliverer_pts: int = int(round(egg_val * deliv_share))

	var respawn_delay: float = tuning.egg_respawn_delay_sec if tuning != null else 10.0
	egg.mark_extracted(respawn_delay)
	pot_value += egg_val

	if state == State.STANDBY:
		state = State.COUNTDOWN_ACTIVE
		countdown_remaining = tuning.cashout_duration_sec if tuning != null else extraction_duration_sec
		current_holder_team = team_id
		_siren_pulse_accum = 0.0
		if noise_bus != null:
			var n_rad: float = tuning.cashout_noise_radius if tuning != null else 38.0
			noise_bus.emit_noise(global_position, n_rad, NoiseEventBus.TIER_COMBAT_LETHAL, player.peer_id, &"cashout_start")
		terminal_activated.emit(player.peer_id, countdown_remaining)
	elif state == State.COUNTDOWN_ACTIVE:
		# Double Jeopardy: second egg adds to pot and resets timer to double_jeopardy_timer_sec
		countdown_remaining = tuning.double_jeopardy_timer_sec if tuning != null else 30.0

	ImpactEffect.play_procedural_3d(terminal_node, &"hit_marker", -1.5)
	if deliverer_pts > 0:
		deliverer_bonus_awarded.emit(team_id, deliverer_pts)
	_refresh_visuals(true)
	extraction_state_changed.emit(state, countdown_remaining, true)
	return true

func can_activate_terminal(player: HybridPlayer) -> bool:
	if state != State.STANDBY or player == null or not is_instance_valid(player) or not player.vitals.is_alive():
		return false
	return player.global_position.distance_to(get_terminal_global_position()) <= terminal_interact_radius

func activate_terminal(activator_peer: int = 1) -> bool:
	if not _is_authoritative() or state != State.STANDBY:
		return false
	state = State.COUNTDOWN_ACTIVE
	countdown_remaining = tuning.cashout_duration_sec if tuning != null else extraction_duration_sec
	current_holder_team = session_manager.get_team_id(activator_peer) if session_manager != null else activator_peer
	_siren_pulse_accum = 0.0
	ImpactEffect.play_procedural_3d(terminal_node, &"hit_marker", -1.5)
	if noise_bus != null:
		var n_rad: float = tuning.cashout_noise_radius if tuning != null else 38.0
		noise_bus.emit_noise(global_position, n_rad, NoiseEventBus.TIER_COMBAT_LETHAL, activator_peer, &"extraction_beacon")
	_refresh_visuals(is_egg_in_extraction_zone())
	terminal_activated.emit(activator_peer, countdown_remaining)
	extraction_state_changed.emit(state, countdown_remaining, is_egg_in_extraction_zone())
	return true

func _get_all_candidate_eggs() -> Array[GlowingEasterEgg]:
	var out: Array[GlowingEasterEgg] = []
	if tracked_egg != null and is_instance_valid(tracked_egg):
		out.append(tracked_egg)
	for e in tracked_eggs:
		if e != null and is_instance_valid(e) and not out.has(e):
			out.append(e)
	return out

func get_total_egg_count() -> int:
	return maxi(1, _get_all_candidate_eggs().size())

func is_egg_in_extraction_zone() -> bool:
	for egg in _get_all_candidate_eggs():
		if egg.is_extracted:
			continue
		var flat_d: float = Vector2(
			egg.global_position.x - global_position.x,
			egg.global_position.z - global_position.z
		).length()
		if flat_d <= zone_radius:
			return true
	return false

func update_cycle_phase(cycle_elapsed: float, cycle_rem: float) -> void:
	if not _is_authoritative():
		return
	cycle_time_remaining = cycle_rem
	var place_sec: float = tuning.placement_time_sec if tuning != null else 120.0
	var next_phase: int = CyclePhase.PLACEMENT if cycle_elapsed < place_sec else CyclePhase.ACTIVATION
	if next_phase != cycle_phase:
		cycle_phase = next_phase
		if cycle_phase == CyclePhase.ACTIVATION:
			ImpactEffect.play_procedural_3d(terminal_node, &"hit_marker", 0.0)
			if _sky_beam != null:
				_sky_beam.visible = true

func _is_authoritative() -> bool:
	return not multiplayer.has_multiplayer_peer() or multiplayer.is_server()

func apply_replicated_state(
	new_state: int,
	remaining_sec: float,
	new_extracted_count: int,
	new_holder_team: int = -1,
	new_pot_value: float = 0.0,
	new_capture_progress: float = 0.0,
	new_capturing_team: int = -1
) -> void:
	state = new_state
	countdown_remaining = remaining_sec
	extracted_count = new_extracted_count
	current_holder_team = new_holder_team
	pot_value = new_pot_value
	capture_progress = new_capture_progress
	capturing_team = new_capturing_team
	_refresh_visuals(is_egg_in_extraction_zone())
	extraction_state_changed.emit(state, countdown_remaining, is_egg_in_extraction_zone())

func _physics_process(delta: float) -> void:
	var egg_present: bool = is_egg_in_extraction_zone()

	if _is_authoritative():
		for egg in _get_all_candidate_eggs():
			if not egg.is_extracted and egg.carrier == null:
				var flat_d: float = Vector2(egg.global_position.x - global_position.x, egg.global_position.z - global_position.z).length()
				if flat_d <= zone_radius:
					egg.loose_timer = 0.0

		if state == State.COUNTDOWN_ACTIVE:
			countdown_remaining = maxf(0.0, countdown_remaining - delta)
			_siren_pulse_accum += delta
			var noise_interval: float = tuning.cashout_noise_interval_sec if tuning != null else 5.0
			if _siren_pulse_accum >= noise_interval:
				_siren_pulse_accum = 0.0
				if noise_bus != null:
					var n_rad: float = tuning.cashout_noise_radius if tuning != null else 38.0
					noise_bus.emit_noise(global_position, n_rad, NoiseEventBus.TIER_MOVEMENT_LOUD, 1, &"extraction_siren")

			_update_capture_channel(delta)

			if countdown_remaining <= 0.0:
				_complete_extraction()
				return
		elif state == State.EXTRACTED:
			_reset_timer -= delta
			if _reset_timer <= 0.0:
				state = State.STANDBY
				countdown_remaining = tuning.cashout_duration_sec if tuning != null else extraction_duration_sec

	_refresh_visuals(egg_present)
	_ui_emit_accum += delta
	if _ui_emit_accum >= 0.10:
		_ui_emit_accum = 0.0
		extraction_state_changed.emit(state, countdown_remaining, egg_present)

func _update_capture_channel(delta: float) -> void:
	var teams_inside: Dictionary = {}
	var channeling_teams: Dictionary = {}
	var candidates: Array = []
	if session_manager != null:
		candidates = session_manager.players.values()
	elif is_inside_tree():
		candidates = get_tree().get_nodes_in_group(&"player")

	for p_var in candidates:
		if p_var is HybridPlayer:
			var p := p_var as HybridPlayer
			if is_player_in_zone(p):
				var tid: int = session_manager.get_team_id(p.peer_id) if session_manager != null else p.peer_id
				teams_inside[tid] = true
				if p.is_holding_interact:
					channeling_teams[tid] = true

	if teams_inside.size() == 1 and channeling_teams.size() == 1:
		var solo_team: int = int(teams_inside.keys()[0])
		if solo_team != current_holder_team:
			capturing_team = solo_team
			var chan_sec: float = tuning.capture_channel_sec if tuning != null else 5.0
			capture_progress = minf(1.0, capture_progress + delta / maxf(chan_sec, 0.1))
			if capture_progress >= 1.0:
				current_holder_team = capturing_team
				capture_progress = 0.0
				capturing_team = -1
				ImpactEffect.play_procedural_3d(terminal_node, &"hit_marker", 0.0)
			return

	capture_progress = 0.0
	capturing_team = -1

func _complete_extraction() -> void:
	if not _is_authoritative():
		return
	state = State.EXTRACTED
	countdown_remaining = 0.0
	_reset_timer = 3.0
	extracted_count += 1
	var respawn_delay: float = tuning.egg_respawn_delay_sec if tuning != null else 10.0
	for egg in _get_all_candidate_eggs():
		if egg.is_extracted:
			continue
		var flat_d: float = Vector2(egg.global_position.x - global_position.x, egg.global_position.z - global_position.z).length()
		if flat_d <= zone_radius:
			egg.mark_extracted(respawn_delay)
	var h_share: float = tuning.holder_share if tuning != null else 0.80
	var holder_pts: int = int(round(pot_value * h_share))
	var winner_team: int = current_holder_team
	pot_value = 0.0
	current_holder_team = -1
	capture_progress = 0.0
	capturing_team = -1
	if winner_team > 0 and holder_pts > 0:
		cashout_payout_awarded.emit(winner_team, holder_pts)
	ImpactEffect.play_procedural_3d(self, &"hit_marker", 0.0)
	_refresh_visuals(true)
	extraction_completed.emit()
	extraction_state_changed.emit(state, 0.0, true)

func _refresh_visuals(egg_present: bool) -> void:
	match state:
		State.STANDBY:
			_sky_beam.visible = false
			var c_idle := Color(0.22, 0.88, 1.0)
			_pad_ring_mat.albedo_color = Color(c_idle.r, c_idle.g, c_idle.b, 0.85)
			_pad_ring_mat.emission = c_idle
			_terminal_screen_mat.emission = c_idle
			_terminal_label.text = "[E] ACTIVATE EXTRACTION TERMINAL\n(STARTS 30s COUNTDOWN)"
			_terminal_label.modulate = Color(0.45, 0.94, 1.0)
			_zone_banner.text = (
				"EXTRACTION ZONE [EGG READY — ACTIVATE TERMINAL!]"
				if egg_present
				else "EXTRACTION ZONE [STANDBY]"
			)
			_zone_banner.modulate = Color(1.0, 0.88, 0.32) if egg_present else Color(0.55, 0.90, 1.0)
		State.COUNTDOWN_ACTIVE:
			_sky_beam.visible = true
			var active_col: Color = Color(1.0, 0.78, 0.22) if egg_present else Color(1.0, 0.36, 0.22)
			_pad_ring_mat.albedo_color = Color(active_col.r, active_col.g, active_col.b, 0.95)
			_pad_ring_mat.emission = active_col
			_terminal_screen_mat.emission = active_col
			_sky_beam_mat.albedo_color = Color(active_col.r, active_col.g, active_col.b, 0.14)
			if countdown_remaining > 0.0:
				_terminal_label.text = "EXTRACTING IN %04.1fs" % countdown_remaining
			else:
				_terminal_label.text = "AWAITING EASTER EGG IN ZONE!"
			_terminal_label.modulate = active_col
			_zone_banner.text = (
				"EXTRACTION IN %04.1fs [EGG IN ZONE]" % countdown_remaining
				if egg_present
				else "EXTRACTION %04.1fs — BRING EASTER EGG HERE!" % countdown_remaining
			)
			_zone_banner.modulate = active_col
		State.EXTRACTED:
			_sky_beam.visible = true
			var win_col := Color(0.28, 1.0, 0.56)
			_pad_ring_mat.albedo_color = Color(win_col.r, win_col.g, win_col.b, 0.95)
			_pad_ring_mat.emission = win_col
			_terminal_screen_mat.emission = win_col
			_sky_beam_mat.albedo_color = Color(win_col.r, win_col.g, win_col.b, 0.18)
			_terminal_label.text = "EXTRACTION COMPLETE!"
			_terminal_label.modulate = win_col
			_zone_banner.text = "EASTER EGG EXTRACTED!"
			_zone_banner.modulate = win_col
