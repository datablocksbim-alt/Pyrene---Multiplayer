extends Control
class_name PauseMenu

## Multiplayer-safe SYSTEM overlay (Esc).
## Suppresses local combat/camera/movement input WITHOUT setting SceneTree.paused,
## keeping smoke, physics, and ENet sessions running live in the background.

signal pause_toggled(is_open: bool)
signal host_requested()
signal join_requested(address: String)
signal resupply_requested()

var is_open: bool = false
var _status_label: Label
var _ip_input: LineEdit

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = false

	var backdrop := ColorRect.new()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color(0.03, 0.05, 0.08, 0.54)
	add_child(backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.08, 0.12, 0.88)
	sb.border_width_left = 2
	sb.border_width_top = 2
	sb.border_width_right = 2
	sb.border_width_bottom = 2
	sb.border_color = Color(0.35, 0.72, 0.95, 0.65)
	sb.content_margin_left = 28
	sb.content_margin_right = 28
	sb.content_margin_top = 22
	sb.content_margin_bottom = 22
	panel.add_theme_stylebox_override("panel", sb)
	center.add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 10)
	panel.add_child(vbox)

	var title := Label.new()
	title.text = "SYSTEM // LIVE WORLD"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 24)
	title.add_theme_color_override("font_color", Color(0.95, 0.98, 1.0))
	vbox.add_child(title)

	_status_label = Label.new()
	_status_label.text = "WORLD ACTIVE (MULTIPLAYER-SAFE)"
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status_label.add_theme_font_size_override("font_size", 12)
	_status_label.add_theme_color_override("font_color", Color(0.58, 0.84, 0.98))
	vbox.add_child(_status_label)

	var resume_btn := _make_btn("RESUME PLAYTEST [ESC]")
	resume_btn.pressed.connect(toggle_pause)
	vbox.add_child(resume_btn)

	var host_btn := _make_btn("HOST 2P SESSION (PORT 7777)")
	host_btn.pressed.connect(func() -> void:
		host_requested.emit()
		set_open(false)
	)
	vbox.add_child(host_btn)

	_ip_input = LineEdit.new()
	_ip_input.text = "127.0.0.1"
	_ip_input.placeholder_text = "Host IP (e.g. 127.0.0.1)"
	_ip_input.custom_minimum_size = Vector2(260, 34)
	vbox.add_child(_ip_input)

	var join_btn := _make_btn("JOIN 2P SESSION")
	join_btn.pressed.connect(func() -> void:
		var ip: String = _ip_input.text.strip_edges()
		if ip.is_empty():
			ip = "127.0.0.1"
		join_requested.emit(ip)
		set_open(false)
	)
	vbox.add_child(join_btn)

	var refill_btn := _make_btn("RESUPPLY AMMO & SMOKE")
	refill_btn.pressed.connect(func() -> void:
		resupply_requested.emit()
		set_open(false)
	)
	vbox.add_child(refill_btn)

	var leave_btn := _make_btn("QUIT PLAYTEST")
	leave_btn.pressed.connect(_on_leave_pressed)
	vbox.add_child(leave_btn)

func set_status_text(txt: String) -> void:
	if _status_label != null:
		_status_label.text = txt

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"pause_menu") or event.is_action_pressed(&"ui_cancel"):
		toggle_pause()
		get_viewport().set_input_as_handled()

func toggle_pause() -> void:
	set_open(not is_open)

func set_open(open_state: bool) -> void:
	if is_open == open_state:
		return
	is_open = open_state
	visible = is_open
	# Crucial multiplayer rule: never set get_tree().paused!
	pause_toggled.emit(is_open)

func _make_btn(label_txt: String) -> Button:
	var btn := Button.new()
	btn.text = label_txt
	btn.custom_minimum_size = Vector2(260, 38)
	return btn

func _on_leave_pressed() -> void:
	get_tree().quit()
