class_name RadialMenu
extends Control

## 6-slot ARC-style translucent tactical wheel (Tab) that selects weapons, smoke/frag throwables,
## shield recharge, or flashlight/shoulder without pausing SceneTree.

signal slot_selected(slot_id: StringName)
signal menu_visibility_changed(is_open: bool)

const SLOTS: Array[Dictionary] = [
	{"id": &"stitcher", "label": "STITCHER RIFLE", "sub": "[1] FULL-AUTO", "angle_deg": -90.0},
	{"id": &"smoke_grenade", "label": "SMOKE GRENADE", "sub": "LOS COVER [G]", "angle_deg": -30.0},
	{"id": &"frag_grenade", "label": "FRAG GRENADE", "sub": "BREACH / BLAST [G]", "angle_deg": 30.0},
	{"id": &"shield_cell", "label": "SHIELD RECHARGE", "sub": "+25 SHIELD", "angle_deg": 90.0},
	{"id": &"anvil", "label": "ANVIL CANNON", "sub": "[2] HEAVY BREACH", "angle_deg": 150.0},
	{"id": &"toggle_flashlight", "label": "FLASHLIGHT", "sub": "TOGGLE [F]", "angle_deg": -150.0},
]

var is_open: bool = false
var hovered_index: int = -1
var smoke_count: int = 3
var frag_count: int = 2
var shield_cells: int = 2

var _center_title: Label
var _center_sub: Label
var _slot_labels: Array[Label] = []

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = false

	_center_title = Label.new()
	_center_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_center_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_center_title.add_theme_font_size_override("font_size", 16)
	_center_title.add_theme_color_override("font_color", Color(0.95, 0.98, 1.0))
	add_child(_center_title)

	_center_sub = Label.new()
	_center_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_center_sub.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_center_sub.add_theme_font_size_override("font_size", 12)
	_center_sub.add_theme_color_override("font_color", Color(0.62, 0.85, 0.98))
	add_child(_center_sub)

	for _i in range(SLOTS.size()):
		var lbl := Label.new()
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lbl.add_theme_font_size_override("font_size", 12)
		lbl.add_theme_color_override("font_color", Color(0.90, 0.94, 0.98))
		lbl.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.85))
		lbl.add_theme_constant_override("shadow_offset_x", 1)
		lbl.add_theme_constant_override("shadow_offset_y", 1)
		add_child(lbl)
		_slot_labels.append(lbl)

func set_counts(p_smoke: int, p_cells: int, p_frags: int = 2) -> void:
	smoke_count = p_smoke
	shield_cells = p_cells
	frag_count = p_frags
	if is_open:
		_refresh_labels()
		queue_redraw()

func open_menu() -> void:
	if is_open:
		return
	is_open = true
	hovered_index = -1
	visible = true
	if DisplayServer.get_name() != "headless":
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
		var vp_rect: Rect2 = get_viewport_rect()
		get_viewport().warp_mouse(vp_rect.size * 0.5)
	_refresh_labels()
	queue_redraw()
	menu_visibility_changed.emit(true)

func close_menu(commit_selection: bool = true) -> void:
	if not is_open:
		return
	var chosen_idx: int = hovered_index
	is_open = false
	visible = false
	hovered_index = -1
	menu_visibility_changed.emit(false)
	if commit_selection and chosen_idx >= 0 and chosen_idx < SLOTS.size():
		var slot_id: StringName = SLOTS[chosen_idx]["id"] as StringName
		slot_selected.emit(slot_id)

func _process(_delta: float) -> void:
	if not is_open:
		return
	var center: Vector2 = get_viewport_rect().size * 0.5
	var offset: Vector2 = get_viewport().get_mouse_position() - center
	var new_hover: int = -1
	if offset.length() > 36.0:
		var deg: float = rad_to_deg(atan2(offset.y, offset.x))
		var best_diff: float = 999.0
		for i in range(SLOTS.size()):
			var s_deg: float = float(SLOTS[i]["angle_deg"])
			var diff: float = absf(rad_to_deg(angle_difference(deg_to_rad(deg), deg_to_rad(s_deg))))
			if diff < best_diff:
				best_diff = diff
				new_hover = i
	if new_hover != hovered_index:
		hovered_index = new_hover
		_refresh_labels()
		queue_redraw()

func _refresh_labels() -> void:
	var center: Vector2 = get_viewport_rect().size * 0.5
	_center_title.size = Vector2(210.0, 26.0)
	_center_title.position = center - Vector2(105.0, 22.0)
	_center_sub.size = Vector2(210.0, 22.0)
	_center_sub.position = center - Vector2(105.0, -2.0)

	if hovered_index >= 0 and hovered_index < SLOTS.size():
		_center_title.text = String(SLOTS[hovered_index]["label"])
		_center_sub.text = _slot_subtext(hovered_index)
	else:
		_center_title.text = "QUICK USE WHEEL"
		_center_sub.text = "SELECT WEAPON / GADGET"

	var label_radius: float = 138.0
	for i in range(SLOTS.size()):
		var rad: float = deg_to_rad(float(SLOTS[i]["angle_deg"]))
		var pos: Vector2 = center + Vector2(cos(rad), sin(rad)) * label_radius
		_slot_labels[i].size = Vector2(156.0, 34.0)
		_slot_labels[i].position = pos - Vector2(78.0, 17.0)
		_slot_labels[i].text = "%s\n(%s)" % [String(SLOTS[i]["label"]), _slot_subtext(i)]
		var highlight: bool = (i == hovered_index)
		_slot_labels[i].add_theme_color_override(
			"font_color",
			Color(1.0, 0.80, 0.32) if highlight else Color(0.88, 0.93, 0.97)
		)

func _slot_subtext(index: int) -> String:
	match index:
		1:
			return "x%d READY" % smoke_count
		2:
			return "x%d BLAST" % frag_count
		3:
			return "x%d CELLS" % shield_cells
		_:
			return String(SLOTS[index]["sub"])

func _draw() -> void:
	if not is_open:
		return
	var center: Vector2 = get_viewport_rect().size * 0.5
	draw_circle(center, 206.0, Color(0.03, 0.05, 0.08, 0.66))
	draw_arc(center, 206.0, 0.0, TAU, 72, Color(0.75, 0.85, 0.95, 0.42), 2.0)
	draw_circle(center, 72.0, Color(0.05, 0.08, 0.12, 0.88))
	draw_arc(center, 72.0, 0.0, TAU, 48, Color(0.75, 0.85, 0.95, 0.48), 1.5)

	for i in range(SLOTS.size()):
		var mid_rad: float = deg_to_rad(float(SLOTS[i]["angle_deg"]))
		var start_a: float = mid_rad - deg_to_rad(27.5)
		var end_a: float = mid_rad + deg_to_rad(27.5)
		var active: bool = (i == hovered_index)
		var ring_col: Color = Color(0.95, 0.95, 0.96, 0.72) if active else Color(0.18, 0.26, 0.34, 0.38)
		draw_arc(center, 138.0, start_a, end_a, 20, ring_col, 54.0)
		if active:
			draw_arc(center, 168.0, start_a, end_a, 20, Color(1.0, 0.78, 0.28, 0.96), 3.0)
