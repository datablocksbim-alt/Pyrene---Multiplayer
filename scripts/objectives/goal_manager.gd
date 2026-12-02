class_name GoalManager
extends Node3D

## Host-authoritative Goal relocation manager.
## Moves the single ExtractionZoneController between 5 Marker3D positions (Goal A..E)
## according to GoalTuning, locks relocation during an active cashout, and shows a
## 30-second warning marker at the upcoming goal location.

signal goal_relocated(goal_index: int, goal_name: String, world_pos: Vector3)

const GOAL_NAMES: Array[String] = ["GOAL A", "GOAL B", "GOAL C", "GOAL D", "GOAL E (FINAL)"]

@export var tuning: GoalTuning = preload("res://data/goal_tuning.tres")

var extraction_zone: ExtractionZoneController = null
var shrinking_zone: ShrinkingZoneController = null
var goal_markers: Array[Marker3D] = []

var active_goal_index: int = 0
var current_cycle_index: int = 0
var cycle_elapsed_sec: float = 0.0
var cycle_remaining_sec: float = 300.0
var warning_active: bool = false
var warning_target_index: int = -1
var seconds_until_relocation: float = -1.0
var is_final_phase: bool = false

var _elapsed_sec: float = 0.0
var _cycle_sequence: Array[int] = []
var _goal_locked: bool = false
var _warning_beacon: Node3D = null
var _warning_label: Label3D = null

func _ready() -> void:
	if tuning == null:
		tuning = load("res://data/goal_tuning.tres") as GoalTuning
	_build_warning_beacon()

func _build_warning_beacon() -> void:
	_warning_beacon = Node3D.new()
	_warning_beacon.name = "GoalWarningBeacon"
	_warning_beacon.visible = false

	var ring := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 2.0
	torus.outer_radius = 2.25
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(1.0, 0.72, 0.18, 0.85)
	torus.material = mat
	ring.mesh = torus
	ring.position = Vector3(0.0, 0.25, 0.0)
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_warning_beacon.add_child(ring)

	_warning_label = Label3D.new()
	_warning_label.font_size = 28
	_warning_label.pixel_size = 0.005
	_warning_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_warning_label.modulate = Color(1.0, 0.82, 0.28, 0.98)
	_warning_label.position = Vector3(0.0, 3.2, 0.0)
	_warning_beacon.add_child(_warning_label)
	add_child(_warning_beacon)

func setup(p_zone: ExtractionZoneController, p_shrink: ShrinkingZoneController, p_markers: Array[Marker3D]) -> void:
	extraction_zone = p_zone
	shrinking_zone = p_shrink
	goal_markers = p_markers
	_goal_locked = false
	current_cycle_index = 0
	_cycle_sequence.clear()
	var indices: Array[int] = []
	for i in range(goal_markers.size()):
		indices.append(i)
	indices.shuffle()
	for i in range(mini(4, indices.size())):
		_cycle_sequence.append(indices[i])
	if not _cycle_sequence.is_empty() and extraction_zone != null:
		active_goal_index = _cycle_sequence[0]
		extraction_zone.global_position = goal_markers[active_goal_index].global_position

func get_active_goal_name() -> String:
	return GOAL_NAMES[clampi(active_goal_index, 0, GOAL_NAMES.size() - 1)]

func get_next_goal_name() -> String:
	var idx: int = clampi(warning_target_index, 0, GOAL_NAMES.size() - 1)
	return GOAL_NAMES[idx]

func get_active_goal_position() -> Vector3:
	if extraction_zone != null:
		return extraction_zone.global_position
	if not goal_markers.is_empty():
		return goal_markers[clampi(active_goal_index, 0, goal_markers.size() - 1)].global_position
	return Vector3.ZERO

func update_match_elapsed(elapsed_sec: float) -> void:
	_elapsed_sec = elapsed_sec
	if tuning == null or goal_markers.is_empty() or extraction_zone == null:
		return
	if multiplayer.has_multiplayer_peer() and not multiplayer.is_server():
		return

	var cycle_len: float = tuning.cycle_length_sec if tuning.cycle_length_sec > 0.0 else 300.0
	var target_cycle: int = clampi(int(_elapsed_sec / cycle_len), 0, maxi(0, _cycle_sequence.size() - 1))
	cycle_elapsed_sec = _elapsed_sec - float(target_cycle) * cycle_len
	cycle_remaining_sec = maxf(0.0, cycle_len - cycle_elapsed_sec)
	is_final_phase = _elapsed_sec >= tuning.final_phase_elapsed_sec

	if target_cycle != current_cycle_index and target_cycle < _cycle_sequence.size():
		if extraction_zone != null and extraction_zone.has_method("resolve_cycle_payout"):
			extraction_zone.resolve_cycle_payout(current_cycle_index == _cycle_sequence.size() - 1)
		current_cycle_index = target_cycle
		_relocate_to(_cycle_sequence[current_cycle_index])

	if extraction_zone != null and extraction_zone.has_method("update_cycle_phase"):
		extraction_zone.update_cycle_phase(cycle_elapsed_sec, cycle_remaining_sec)

	if is_final_phase and not _goal_locked:
		_goal_locked = true
		if shrinking_zone != null and extraction_zone != null:
			var gpos: Vector3 = extraction_zone.global_position
			shrinking_zone.global_position = Vector3(gpos.x, shrinking_zone.global_position.y, gpos.z)

	if current_cycle_index < _cycle_sequence.size() - 1:
		seconds_until_relocation = cycle_remaining_sec
		if seconds_until_relocation <= tuning.red_phase_time_sec:
			var next_marker_idx: int = _cycle_sequence[current_cycle_index + 1]
			warning_active = true
			warning_target_index = next_marker_idx
			_update_warning_beacon(goal_markers[next_marker_idx].global_position, seconds_until_relocation, false)
		else:
			warning_active = false
			warning_target_index = -1
			_warning_beacon.visible = false
	else:
		seconds_until_relocation = -1.0
		warning_active = false
		warning_target_index = -1
		_warning_beacon.visible = false

func _relocate_to(idx: int) -> void:
	if idx < 0 or idx >= goal_markers.size():
		return
	active_goal_index = idx
	warning_active = false
	warning_target_index = -1
	_warning_beacon.visible = false
	var pos: Vector3 = goal_markers[idx].global_position
	if extraction_zone != null:
		extraction_zone.global_position = pos
	goal_relocated.emit(active_goal_index, get_active_goal_name(), pos)

func _update_warning_beacon(pos: Vector3, secs_left: float, locked: bool) -> void:
	if _warning_beacon == null:
		return
	_warning_beacon.visible = true
	_warning_beacon.global_position = pos
	if _warning_label != null:
		if locked:
			_warning_label.text = "%s PENDING (CASHOUT LOCKED)" % get_next_goal_name()
		else:
			_warning_label.text = "NEXT: %s IN %ds" % [get_next_goal_name(), int(ceil(secs_left))]

func apply_replicated_goal_state(
	idx: int,
	goal_pos: Vector3,
	warn_active: bool,
	warn_idx: int,
	warn_pos: Vector3,
	warn_sec: float,
	final_phase: bool
) -> void:
	active_goal_index = idx
	warning_active = warn_active
	warning_target_index = warn_idx
	seconds_until_relocation = warn_sec
	is_final_phase = final_phase
	if extraction_zone != null:
		extraction_zone.global_position = goal_pos
	if warn_active:
		_update_warning_beacon(warn_pos, maxf(0.0, warn_sec), warn_sec <= 0.0)
	elif _warning_beacon != null:
		_warning_beacon.visible = false
