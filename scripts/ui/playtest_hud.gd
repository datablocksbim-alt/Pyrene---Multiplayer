extends CanvasLayer
class_name PlaytestHUD

## Peripheral extraction-shooter combat HUD:
## - Dynamic 4-prong crosshair + confirmed shield/health/kill hit markers (never on terrain)
## - Top-center minimal compass + 5:00 playtest timer + session status
## - Bottom-left Raider callsign + stacked Shield (cyan) & Health (white) bars
## - Bottom-center contextual stamina bar (only prominent when draining/recovering)
## - Bottom-right compact weapon ammo card + tactical smoke/wheel badges
## - Contextual center prompts ([R] RELOAD, [E] RESUPPLY, SMOKE LOS indicator)

class CrosshairWidget extends Control:
	var spread: float = 6.0
	var is_aiming: bool = false
	var hit_timer: float = 0.0
	var hit_color: Color = Color.WHITE

	func _draw() -> void:
		var center: Vector2 = size * 0.5
		var base_col := Color(1.0, 1.0, 1.0, 0.92 if is_aiming else 0.80)
		var shadow_col := Color(0.0, 0.0, 0.0, 0.65)

		# Center dot
		var dot_r: float = 1.8 if is_aiming else 2.2
		draw_circle(center, dot_r + 1.0, shadow_col)
		draw_circle(center, dot_r, base_col)

		# 4 dynamic outer prongs
		var tick_len: float = 6.5 if is_aiming else 8.0
		var dirs: Array[Vector2] = [Vector2.UP, Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT]
		for d in dirs:
			var p0: Vector2 = center + d * spread
			var p1: Vector2 = center + d * (spread + tick_len)
			draw_line(p0, p1, shadow_col, 3.2)
			draw_line(p0, p1, base_col, 1.8)

		# Confirmed hit marker diagonals
		if hit_timer > 0.0:
			var alpha: float = clampf(hit_timer / 0.18, 0.0, 1.0)
			var hc := Color(hit_color.r, hit_color.g, hit_color.b, alpha)
			var diag_dirs: Array[Vector2] = [
				Vector2(-1.0, -1.0).normalized(),
				Vector2(1.0, -1.0).normalized(),
				Vector2(-1.0, 1.0).normalized(),
				Vector2(1.0, 1.0).normalized(),
			]
			for dd in diag_dirs:
				var h0: Vector2 = center + dd * 5.5
				var h1: Vector2 = center + dd * 13.5
				draw_line(h0, h1, Color(0.0, 0.0, 0.0, alpha * 0.7), 3.4)
				draw_line(h0, h1, hc, 2.2)

var _player: HybridPlayer
var _crosshair: CrosshairWidget
var _compass_label: Label
var _timer_label: Label
var _swarm_alert_label: Label
var _objective_label: Label
var _goal_status_label: Label
var _scoreboard_label: Label
var _session_label: Label

var _callsign_label: Label
var _shield_fill: ColorRect
var _health_fill: ColorRect
var _vitals_text: Label

var _stamina_panel: Control
var _stamina_fill: ColorRect

var _weapon_title: Label
var _ammo_mag_label: Label
var _ammo_res_label: Label
var _tactical_label: Label

var _prompt_label: Label
var _smoke_los_badge: Label
var _zone_warning_badge: Label
var _zone_vignette: ColorRect
var _match_end_panel: PanelContainer
var _match_end_winner_label: Label
var _match_end_scores_label: Label
var _respawn_panel: PanelContainer
var _respawn_timer_label: Label
var _respawn_countdown: float = -1.0
var _custom_prompt: String = ""
var _current_spread: float = 6.0

static func calculate_crosshair_spread(
	speed: float,
	max_speed: float,
	is_airborne: bool,
	is_aiming: bool,
	recoil_amount: float
) -> float:
	var movement_ratio: float = clampf(speed / maxf(max_speed, 0.01), 0.0, 1.0)
	var spread: float = 5.0
	spread += movement_ratio * 10.0
	spread += recoil_amount * 18.0
	if is_airborne:
		spread += 12.0
	if is_aiming:
		spread *= 0.45
	return spread

func _ready() -> void:
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# Fullscreen subtle perimeter damage warning tint (only visible when outside PUBG circle)
	_zone_vignette = ColorRect.new()
	_zone_vignette.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_zone_vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_zone_vignette.color = Color(0.12, 0.45, 1.0, 0.0)
	_zone_vignette.visible = false
	root.add_child(_zone_vignette)

	# 1. Center Dynamic Crosshair
	_crosshair = CrosshairWidget.new()
	_crosshair.set_anchors_preset(Control.PRESET_CENTER)
	_crosshair.size = Vector2(96, 96)
	_crosshair.position = Vector2(-48, -48)
	_crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_crosshair)

	# Contextual prompt just below reticle
	_prompt_label = _make_label("", 14, Color(1.0, 0.86, 0.42))
	_prompt_label.set_anchors_preset(Control.PRESET_CENTER)
	_prompt_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_prompt_label.size = Vector2(360, 26)
	_prompt_label.position = Vector2(-180, 38)
	root.add_child(_prompt_label)

	_smoke_los_badge = _make_label("", 12, Color(0.75, 0.92, 1.0, 0.92))
	_smoke_los_badge.set_anchors_preset(Control.PRESET_CENTER)
	_smoke_los_badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_smoke_los_badge.size = Vector2(280, 22)
	_smoke_los_badge.position = Vector2(-140, 62)
	root.add_child(_smoke_los_badge)

	_zone_warning_badge = _make_label("", 14, Color(1.0, 0.28, 0.26, 0.98))
	_zone_warning_badge.set_anchors_preset(Control.PRESET_CENTER)
	_zone_warning_badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_zone_warning_badge.size = Vector2(460, 24)
	_zone_warning_badge.position = Vector2(-230, -76)
	root.add_child(_zone_warning_badge)

	_match_end_panel = PanelContainer.new()
	_match_end_panel.set_anchors_preset(Control.PRESET_CENTER)
	_match_end_panel.custom_minimum_size = Vector2(440, 220)
	_match_end_panel.position = Vector2(-220, -110)
	_match_end_panel.visible = false
	_match_end_panel.add_theme_stylebox_override("panel", _make_card_style())
	var me_vbox := VBoxContainer.new()
	me_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	me_vbox.add_theme_constant_override("separation", 12)
	_match_end_winner_label = _make_label("MATCH COMPLETE", 24, Color(1.0, 0.86, 0.32))
	_match_end_winner_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_match_end_scores_label = _make_label("", 16, Color(0.92, 0.96, 1.0))
	_match_end_scores_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	me_vbox.add_child(_match_end_winner_label)
	me_vbox.add_child(_match_end_scores_label)
	_match_end_panel.add_child(me_vbox)
	root.add_child(_match_end_panel)

	_respawn_panel = PanelContainer.new()
	_respawn_panel.set_anchors_preset(Control.PRESET_CENTER)
	_respawn_panel.custom_minimum_size = Vector2(460, 260)
	_respawn_panel.position = Vector2(-230, -130)
	_respawn_panel.visible = false
	_respawn_panel.add_theme_stylebox_override("panel", _make_card_style())
	var rp_vbox := VBoxContainer.new()
	rp_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	rp_vbox.add_theme_constant_override("separation", 10)
	_respawn_timer_label = _make_label("RESPAWNING IN 10s", 20, Color(1.0, 0.86, 0.32))
	_respawn_timer_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rp_vbox.add_child(_respawn_timer_label)

	var gun_row := HBoxContainer.new()
	gun_row.alignment = BoxContainer.ALIGNMENT_CENTER
	gun_row.add_child(_make_label("GUN: ", 14, Color.WHITE))
	for g_name in ["STITCHER", "ANVIL"]:
		var btn := Button.new()
		btn.text = g_name
		btn.pressed.connect(func() -> void:
			if _player != null:
				_player.selected_primary_weapon = &"anvil" if g_name == "ANVIL" else &"stitcher"
				_player.apply_selected_loadout()
		)
		gun_row.add_child(btn)
	rp_vbox.add_child(gun_row)

	var throw_row := HBoxContainer.new()
	throw_row.alignment = BoxContainer.ALIGNMENT_CENTER
	throw_row.add_child(_make_label("THROWABLE: ", 14, Color.WHITE))
	for t_name in ["SMOKE", "FRAG", "VACUUM", "NOISE"]:
		var btn := Button.new()
		btn.text = t_name
		btn.pressed.connect(func() -> void:
			if _player != null:
				_player.active_grenade_kind = StringName(t_name.to_lower())
				_player.apply_selected_loadout()
		)
		throw_row.add_child(btn)
	rp_vbox.add_child(throw_row)

	var trap_row := HBoxContainer.new()
	trap_row.alignment = BoxContainer.ALIGNMENT_CENTER
	trap_row.add_child(_make_label("TRAP: ", 14, Color.WHITE))
	for tr_name in ["NONE", "MINE", "TRIPWIRE"]:
		var btn := Button.new()
		btn.text = tr_name
		btn.pressed.connect(func() -> void:
			if _player != null:
				_player.selected_trap = StringName(tr_name.to_lower())
		)
		trap_row.add_child(btn)
	rp_vbox.add_child(trap_row)

	_respawn_panel.add_child(rp_vbox)
	root.add_child(_respawn_panel)

	# 2. Top-Center Minimal Compass, Timer, Swarm Alert & Extraction Objective
	var top_box := VBoxContainer.new()
	top_box.set_anchors_preset(Control.PRESET_CENTER_TOP)
	top_box.size = Vector2(560, 82)
	top_box.position = Vector2(-280, 8)
	top_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(top_box)

	_compass_label = _make_label("W  |  N  000°  |  E", 14, Color(0.92, 0.96, 0.99, 0.90))
	_compass_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	top_box.add_child(_compass_label)

	_timer_label = _make_label("TEST SLICE  05:00", 13, Color(0.72, 0.88, 0.98, 0.88))
	_timer_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	top_box.add_child(_timer_label)

	_swarm_alert_label = _make_label("DRONES [L0: PATROL]  |  SOUND: SILENT", 13, Color(0.35, 0.88, 1.0, 0.94))
	_swarm_alert_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	top_box.add_child(_swarm_alert_label)

	_objective_label = _make_label("OBJECTIVE: CARRY GLOWING EASTER EGG TO ACTIVE GOAL", 13, Color(1.0, 0.86, 0.36, 0.96))
	_objective_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	top_box.add_child(_objective_label)

	_goal_status_label = _make_label("GOAL A  |  NEXT RELOCATION IN 05:00", 12, Color(0.75, 0.92, 1.0, 0.92))
	_goal_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	top_box.add_child(_goal_status_label)

	_scoreboard_label = _make_label("SCORES: --", 13, Color(0.95, 0.96, 1.0, 0.92))
	_scoreboard_label.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_scoreboard_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_scoreboard_label.size = Vector2(320, 48)
	_scoreboard_label.position = Vector2(-338, 12)
	root.add_child(_scoreboard_label)

	_session_label = _make_label("SOLO / READY TO HOST  [ESC: MP MENU]", 12, Color(0.78, 0.86, 0.92, 0.78))
	_session_label.position = Vector2(18, 12)
	root.add_child(_session_label)

	# 3. Bottom-Left Shield + Health Card
	var vitals_card := Panel.new()
	vitals_card.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	vitals_card.size = Vector2(246, 70)
	vitals_card.position = Vector2(20, -88)
	vitals_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vitals_card.add_theme_stylebox_override("panel", _make_card_style())
	root.add_child(vitals_card)

	_callsign_label = _make_label("RAIDER_01  |  3P-R  |  IDLE", 12, Color(0.84, 0.92, 0.98))
	_callsign_label.position = Vector2(12, 7)
	vitals_card.add_child(_callsign_label)

	var shield_bg := ColorRect.new()
	shield_bg.color = Color(0.08, 0.16, 0.22, 0.85)
	shield_bg.position = Vector2(12, 30)
	shield_bg.size = Vector2(168, 7)
	vitals_card.add_child(shield_bg)

	_shield_fill = ColorRect.new()
	_shield_fill.color = Color(0.24, 0.82, 1.0, 0.96)
	_shield_fill.size = Vector2(168, 7)
	shield_bg.add_child(_shield_fill)

	var hp_bg := ColorRect.new()
	hp_bg.color = Color(0.16, 0.16, 0.18, 0.85)
	hp_bg.position = Vector2(12, 42)
	hp_bg.size = Vector2(168, 11)
	vitals_card.add_child(hp_bg)

	_health_fill = ColorRect.new()
	_health_fill.color = Color(0.96, 0.97, 0.98, 0.96)
	_health_fill.size = Vector2(168, 11)
	hp_bg.add_child(_health_fill)

	_vitals_text = _make_label("50\n100", 11, Color(0.88, 0.95, 1.0))
	_vitals_text.position = Vector2(188, 26)
	vitals_card.add_child(_vitals_text)

	# 4. Bottom-Center Contextual Stamina Bar
	_stamina_panel = Control.new()
	_stamina_panel.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_stamina_panel.size = Vector2(180, 8)
	_stamina_panel.position = Vector2(-90, -34)
	_stamina_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stamina_panel.visible = false
	root.add_child(_stamina_panel)

	var stam_bg := ColorRect.new()
	stam_bg.color = Color(0.06, 0.08, 0.10, 0.68)
	stam_bg.size = Vector2(180, 5)
	_stamina_panel.add_child(stam_bg)

	_stamina_fill = ColorRect.new()
	_stamina_fill.color = Color(1.0, 0.84, 0.36, 0.92)
	_stamina_fill.size = Vector2(180, 5)
	stam_bg.add_child(_stamina_fill)

	# 5. Bottom-Right Compact Weapon & Tactical Card
	var weapon_card := Panel.new()
	weapon_card.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	weapon_card.size = Vector2(292, 82)
	weapon_card.position = Vector2(-312, -100)
	weapon_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	weapon_card.add_theme_stylebox_override("panel", _make_card_style())
	root.add_child(weapon_card)

	_weapon_title = _make_label("1: STITCHER BULLPUP  [2: ANVIL]", 12, Color(0.76, 0.88, 0.96))
	_weapon_title.position = Vector2(12, 7)
	weapon_card.add_child(_weapon_title)

	_ammo_mag_label = _make_label("024", 24, Color(0.98, 0.99, 1.0))
	_ammo_mag_label.position = Vector2(12, 22)
	weapon_card.add_child(_ammo_mag_label)

	_ammo_res_label = _make_label("/ 168", 15, Color(0.68, 0.76, 0.84))
	_ammo_res_label.position = Vector2(64, 30)
	weapon_card.add_child(_ammo_res_label)

	_tactical_label = _make_label("[G] SMOKE x3 | [4] FRAG x2 | [TAB] WHEEL | [F] LIGHT", 10, Color(0.84, 0.91, 0.96, 0.90))
	_tactical_label.position = Vector2(12, 57)
	weapon_card.add_child(_tactical_label)

func bind_player(player: HybridPlayer) -> void:
	if player == null:
		return
	_player = player
	player.state_changed.connect(_on_player_state_changed)
	player.confirmed_hit.connect(_on_confirmed_hit)
	player.tactical_counts_changed.connect(_on_tactical_counts_changed)
	player.context_prompt_changed.connect(_on_context_prompt_changed)
	player.vitals.vitals_changed.connect(_on_vitals_changed)
	player.weapon_state.ammo_changed.connect(_on_ammo_changed)
	player.weapon_state.weapon_switched.connect(_on_weapon_switched)

	_on_weapon_switched(player.weapon_state.weapon_name)
	_on_vitals_changed(
		player.vitals.shield,
		player.vitals.max_shield,
		player.vitals.health,
		player.vitals.max_health
	)
	_on_ammo_changed(
		player.weapon_state.mag_ammo,
		player.weapon_state.mag_capacity,
		player.weapon_state.reserve_ammo
	)
	_on_tactical_counts_changed(
		player.smoke_grenades,
		player.shield_cells,
		player.frag_grenades,
		player.active_grenade_kind
	)

func set_session_status(status_text: String) -> void:
	if _session_label != null:
		_session_label.text = "%s   [ESC: MP MENU]" % status_text

func set_remaining_time(
	seconds_left: float,
	zone_shrinking: bool = false,
	seconds_until_shrink: float = -1.0,
	zone_radius: float = -1.0,
	outside_zone: bool = false
) -> void:
	if _timer_label != null:
		var clamped: int = maxi(0, int(ceil(seconds_left)))
		var mins: int = clamped / 60
		var secs: int = clamped % 60
		var zone_txt: String = ""
		if zone_shrinking and zone_radius >= 0.0:
			zone_txt = "   |   !! UFO HARVESTING PERIMETER (R: %.1fm) !!" % zone_radius
			_timer_label.add_theme_color_override("font_color", Color(0.32, 0.92, 1.0, 0.98))
		elif seconds_until_shrink >= 0.0:
			var s_clamp: int = maxi(0, int(ceil(seconds_until_shrink)))
			zone_txt = "   |   UFO ARRIVAL IN %02d:%02d" % [s_clamp / 60, s_clamp % 60]
			_timer_label.add_theme_color_override("font_color", Color(0.72, 0.88, 0.98, 0.90))
		_timer_label.text = "MATCH  %02d:%02d%s" % [mins, secs, zone_txt]

	if _zone_warning_badge != null:
		_zone_warning_badge.text = "[ !! LOW-GRAVITY UFO HARVEST BEAM — GET INSIDE PERIMETER !! ]" if outside_zone else ""
	if _zone_vignette != null:
		_zone_vignette.visible = outside_zone
		if outside_zone:
			var pulse_a: float = 0.14 + 0.06 * sin(float(Time.get_ticks_msec()) * 0.008)
			_zone_vignette.color = Color(0.14, 0.52, 1.0, pulse_a)

func set_smoke_los_obscured(obscured: bool) -> void:
	if _smoke_los_badge != null:
		_smoke_los_badge.text = "[ ENEMY BLINDED IN SMOKE ]" if obscured else ""

func set_swarm_and_noise_state(
	highest_alert: int,
	summoning: bool,
	summon_pct: float,
	monster_active: bool,
	noise_tag: String,
	next_summon_sec: float = -1.0
) -> void:
	if _swarm_alert_label == null:
		return
	var col := Color(0.35, 0.88, 1.0)
	var alert_txt: String = "DRONES [L0: PATROL]"
	if monster_active:
		col = Color(0.95, 0.25, 1.0)
		alert_txt = "!! BOSS ACTIVE: VIRTUAL GUARDIAN !!"
	elif summoning or highest_alert >= 4:
		col = Color(0.86, 0.28, 1.0)
		alert_txt = "DRONES [L4: SUMMONING MONSTER %d%%]" % int(round(summon_pct * 100.0))
	elif highest_alert == 3:
		col = Color(1.0, 0.20, 0.16)
		alert_txt = "DRONES [L3: SHOOT TO KILL]"
	elif highest_alert == 2:
		col = Color(1.0, 0.56, 0.14)
		alert_txt = "DRONES [L2: MOCKING / READY TO FIRE]"
	elif highest_alert == 1:
		col = Color(1.0, 0.88, 0.24)
		alert_txt = "DRONES [L1: PASSIVE SCAN]"

	var summon_tag: String = ""
	if not monster_active and not summoning and next_summon_sec >= 0.0:
		var secs_rem: int = maxi(0, int(ceil(next_summon_sec)))
		summon_tag = "   |   SUMMON: %02ds" % secs_rem

	_swarm_alert_label.text = "%s%s   |   SOUND: %s" % [alert_txt, summon_tag, noise_tag]
	_swarm_alert_label.add_theme_color_override("font_color", col)

func set_objective_and_extraction_state(
	carrying_egg: bool,
	egg_in_zone: bool,
	extract_state: int,
	extract_sec_left: float,
	secured_eggs: int = 0,
	total_eggs: int = 5
) -> void:
	if _objective_label == null:
		return
	var col := Color(1.0, 0.86, 0.36)
	var prog_tag: String = "[%d/%d SECURED]" % [secured_eggs, maxi(1, total_eggs)]
	var txt: String = "HIDDEN EASTER EGGS %s  |  SEARCH ZONE 1 (MARKET) & ZONE 2 (GARRISON) -> EXTRACTION PAD" % prog_tag
	if extract_state == 2:
		col = Color(0.30, 1.0, 0.58)
		txt = ">> EXTRACTION COMPLETE! %s — TERMINAL RESETTING FOR REMAINING EGGS <<" % prog_tag
	elif extract_state == 1:
		if egg_in_zone:
			col = Color(1.0, 0.82, 0.24)
			txt = "EXTRACTION COUNTDOWN: %04.1fs  |  EGG IN ZONE — DEFEND PAD! %s" % [extract_sec_left, prog_tag]
		else:
			col = Color(1.0, 0.38, 0.24)
			txt = "EXTRACTION: %04.1fs  |  BRING A GLOWING EASTER EGG INTO ZONE! %s" % [extract_sec_left, prog_tag]
	elif egg_in_zone:
		col = Color(0.45, 0.96, 1.0)
		txt = "EASTER EGG AT PAD %s  |  PRESS [E] ON TERMINAL FOR 30s EXTRACTION" % prog_tag
	elif carrying_egg:
		col = Color(1.0, 0.90, 0.42)
		txt = "CARRYING HEAVY EASTER EGG (WALK ONLY) %s  |  [X] DROP  |  GO TO ZONE 2 EXTRACTION PAD" % prog_tag

	_objective_label.text = txt
	_objective_label.add_theme_color_override("font_color", col)

func set_goal_and_cashout_state(
	goal_name: String,
	dist_m: float,
	reloc_sec: float,
	warn_active: bool,
	next_goal_name: String,
	final_phase: bool,
	holder_team: int,
	pot_value: float,
	cashout_sec: float,
	extract_state: int,
	scores: Dictionary
) -> void:
	if _goal_status_label != null:
		var parts: Array[String] = ["%s (%.0fm)" % [goal_name, dist_m]]
		if final_phase:
			parts.append("2X VALUE")
		var phase_txt: String = "PLACEMENT" if extract_state == 0 else "ACTIVATION OPEN"
		parts.append("%s %d:%02d" % [phase_txt, int(cashout_sec) / 60, int(cashout_sec) % 60])
		parts.append("POT %d" % int(round(pot_value)))
		parts.append("OWNER: " + ("TEAM %d" % holder_team if holder_team > 0 else "NONE"))
		if warn_active:
			parts.append("NEXT: %s" % next_goal_name)
		_goal_status_label.text = "  |  ".join(parts)

	if _scoreboard_label != null:
		if scores.is_empty():
			_scoreboard_label.text = "SCORE: 0"
		else:
			var keys: Array = scores.keys()
			keys.sort()
			var s_parts: Array[String] = []
			for tid_v in keys:
				var tid: int = int(tid_v)
				s_parts.append("T%d: %d" % [tid, int(scores[tid_v])])
			_scoreboard_label.text = "SCORE  |  " + "  |  ".join(s_parts)

func _on_player_state_changed(view_name: String, stance_name: String, _carrying: bool) -> void:
	if _callsign_label != null and _player != null:
		_callsign_label.text = "RAIDER_%02d  |  %s  |  %s" % [_player.peer_id, view_name, stance_name]

func _on_vitals_changed(shield: float, max_shield: float, health: float, max_health: float) -> void:
	if _shield_fill != null:
		_shield_fill.size.x = 168.0 * clampf(shield / maxf(max_shield, 1.0), 0.0, 1.0)
	if _health_fill != null:
		_health_fill.size.x = 168.0 * clampf(health / maxf(max_health, 1.0), 0.0, 1.0)
	if _vitals_text != null:
		_vitals_text.text = "%d\n%d" % [int(round(shield)), int(round(health))]

func _on_ammo_changed(mag: int, _mag_max: int, reserve: int) -> void:
	if _ammo_mag_label != null:
		_ammo_mag_label.text = "%03d" % mag
		_ammo_mag_label.add_theme_color_override(
			"font_color",
			Color(1.0, 0.42, 0.28) if mag <= 6 else Color(0.98, 0.99, 1.0)
		)
	if _ammo_res_label != null:
		_ammo_res_label.text = "/ %03d" % reserve

func _on_weapon_switched(w_title: String) -> void:
	if _weapon_title != null:
		var other: String = "[1: RIFLE]" if "ANVIL" in w_title else "[2: ANVIL]"
		_weapon_title.text = "%s   %s" % [w_title, other]

func _on_tactical_counts_changed(
	smoke_count: int,
	cells: int,
	frag_count: int = 2,
	active_grenade: StringName = &"smoke"
) -> void:
	if _tactical_label != null:
		var g_txt: String = (
			"[G] *FRAG x%d* | SMK x%d" % [frag_count, smoke_count]
			if active_grenade == &"frag"
			else "[G] *SMK x%d* | FRG x%d" % [smoke_count, frag_count]
		)
		_tactical_label.text = "%s | [3] SHD x%d | [TAB] WHEEL" % [g_txt, cells]

func _on_context_prompt_changed(prompt_text: String) -> void:
	_custom_prompt = prompt_text

func _on_confirmed_hit(hit_kind: StringName) -> void:
	if _crosshair == null:
		return
	_crosshair.hit_timer = 0.20
	match hit_kind:
		&"shield":
			_crosshair.hit_color = Color(0.24, 0.88, 1.0)
		&"shield_break":
			_crosshair.hit_color = Color(0.62, 0.98, 1.0)
			_crosshair.hit_timer = 0.28
		&"kill":
			_crosshair.hit_color = Color(1.0, 0.18, 0.16)
			_crosshair.hit_timer = 0.30
		_:
			_crosshair.hit_color = Color(1.0, 0.42, 0.18)
	ImpactEffect.play_procedural_2d(self, &"hit_marker", -7.0)
	_crosshair.queue_redraw()

func _process(delta: float) -> void:
	if _respawn_panel != null and _respawn_panel.visible:
		if _respawn_countdown > 0.0:
			_respawn_countdown = maxf(0.0, _respawn_countdown - delta)
			_respawn_timer_label.text = "RESPAWNING IN %ds — EDIT LOADOUT" % int(ceil(_respawn_countdown))
		elif _respawn_countdown < 0.0:
			_respawn_timer_label.text = "SPECTATING (RESPAWNS DISABLED)"
	if _player == null or not is_instance_valid(_player):
		return

	var horiz_spd: float = Vector2(_player.velocity.x, _player.velocity.z).length()
	var target_spread: float = calculate_crosshair_spread(
		horiz_spd,
		_player.sprint_speed,
		not _player.is_on_floor(),
		_player.is_aiming(),
		_player.get_recoil_amount()
	)
	_current_spread = lerpf(_current_spread, target_spread, 1.0 - exp(-20.0 * delta))

	if _crosshair != null:
		_crosshair.spread = _current_spread
		_crosshair.is_aiming = _player.is_aiming()
		if _crosshair.hit_timer > 0.0:
			_crosshair.hit_timer = maxf(0.0, _crosshair.hit_timer - delta)
		_crosshair.queue_redraw()

	# Contextual prompt priority: reload progress > custom interact/throw > low ammo reload
	if _prompt_label != null:
		if _player.weapon_state.is_reloading:
			var pct: int = int(round(_player.weapon_state.reload_progress() * 100.0))
			_prompt_label.text = "RELOADING... %d%%" % pct
		elif not _custom_prompt.is_empty():
			_prompt_label.text = _custom_prompt
		elif _player.weapon_state.needs_reload_prompt():
			_prompt_label.text = "[R] RELOAD"
		elif _player.weapon_state.mag_ammo == 0 and _player.weapon_state.reserve_ammo == 0:
			_prompt_label.text = "NO AMMO — FIND RESUPPLY [E]"
		else:
			_prompt_label.text = ""

	# Contextual stamina bar
	if _stamina_panel != null:
		var show_stam: bool = _player.stamina < 0.985 or _player.is_sprinting_now
		_stamina_panel.visible = show_stam
		if show_stam and _stamina_fill != null:
			_stamina_fill.size.x = 180.0 * clampf(_player.stamina, 0.0, 1.0)

	# Compass heading
	if _compass_label != null:
		var deg: int = int(round(_player.get_aim_yaw_deg())) % 360
		var card: String = _cardinal_for_deg(deg)
		_compass_label.text = "<   %s  %03d°   >" % [card, deg]

func show_respawn_loadout(delay_sec: float) -> void:
	if _respawn_panel == null:
		return
	_respawn_countdown = delay_sec
	_respawn_panel.visible = true
	if DisplayServer.get_name() != "headless":
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

func hide_respawn_loadout() -> void:
	if _respawn_panel == null:
		return
	_respawn_countdown = -1.0
	_respawn_panel.visible = false
	if DisplayServer.get_name() != "headless":
		Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func show_match_end_overlay(winner_text: String, scores_text: String) -> void:
	if _match_end_panel == null:
		return
	_match_end_winner_label.text = winner_text
	_match_end_scores_label.text = scores_text
	_match_end_panel.visible = true

func _cardinal_for_deg(deg: int) -> String:
	var dirs: Array[String] = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
	var idx: int = int(round(float(deg) / 45.0)) % 8
	return dirs[idx]

func _make_card_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.03, 0.05, 0.08, 0.58)
	sb.border_width_left = 2
	sb.border_color = Color(0.38, 0.78, 0.98, 0.65)
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_right = 4
	return sb

func _make_label(txt: String, font_sz: int, col: Color) -> Label:
	var lbl := Label.new()
	lbl.text = txt
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_font_size_override("font_size", font_sz)
	lbl.add_theme_color_override("font_color", col)
	lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.80))
	lbl.add_theme_constant_override("shadow_offset_x", 1)
	lbl.add_theme_constant_override("shadow_offset_y", 1)
	return lbl
