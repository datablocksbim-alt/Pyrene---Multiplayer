class_name SentryTurret
extends StaticBody3D

## Automated scanning sentry turret inspired by Review gameplay (070920.mp4 01:16-02:21).
## Sweeps a visible blue detection cone, shifts to amber alert -> red lock-on tracer bursts,
## loses sightline immediately when blocked by cover or SmokeManager tactical smoke,
## and explodes into sparks/smoke when its HealthVitals is depleted (auto-rebuilding after 12s).

enum State {
	SCANNING,
	ALERT,
	ENGAGING,
	DESTROYED,
}

const SCAN_RANGE: float = 19.0
const SCAN_HALF_ANGLE_DEG: float = 34.0
const ALERT_WINDUP_SEC: float = 0.60
const REPAIR_DELAY_SEC: float = 12.0

var smoke_manager: SmokeManager
var vitals := HealthVitals.new()
var state: int = State.SCANNING

var _head_pivot: Node3D
var _spot_light: SpotLight3D
var _cone_mesh: MeshInstance3D
var _cone_mat: StandardMaterial3D
var _status_label: Label3D
var _base_yaw: float = 0.0
var _sweep_time: float = 0.0
var _alert_timer: float = 0.0
var _fire_cooldown: float = 0.0
var _burst_shots_left: int = 4
var _burst_pause: float = 0.0
var _repair_timer: float = 0.0
var _stagger_timer: float = 0.0
var _flinch_timer: float = 0.0
var _locked_target: Node3D = null

func _ready() -> void:
	collision_layer = 2
	_base_yaw = rotation.y

	vitals.name = "HealthVitals"
	vitals.max_shield = 40.0
	vitals.max_health = 110.0
	vitals.shield_fx_scale = 0.95
	vitals.shield_fx_height_offset = 0.85
	add_child(vitals)
	vitals.damaged.connect(_on_damaged)
	vitals.shield_broken.connect(_on_shield_broken)
	vitals.unshielded_flinch.connect(_on_unshielded_flinch)
	vitals.depleted.connect(_on_depleted)

	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(0.95, 1.35, 0.95)
	col.shape = box
	col.position = Vector3(0.0, 0.68, 0.0)
	add_child(col)

	_build_visuals()
	_apply_beam_color(Color(0.25, 0.68, 1.0), 0.16)

func _build_visuals() -> void:
	var dark_metal := StandardMaterial3D.new()
	dark_metal.albedo_color = Color(0.18, 0.20, 0.23)
	dark_metal.metallic = 0.75
	dark_metal.roughness = 0.35

	var hazard_mat := StandardMaterial3D.new()
	hazard_mat.albedo_color = Color(0.86, 0.64, 0.14)
	hazard_mat.roughness = 0.55

	var plinth := MeshInstance3D.new()
	var pm := BoxMesh.new()
	pm.size = Vector3(0.92, 0.36, 0.92)
	pm.material = hazard_mat
	plinth.mesh = pm
	plinth.position = Vector3(0.0, 0.18, 0.0)
	add_child(plinth)

	var mast := MeshInstance3D.new()
	var mm := CylinderMesh.new()
	mm.top_radius = 0.14
	mm.bottom_radius = 0.20
	mm.height = 0.68
	mm.material = dark_metal
	mast.mesh = mm
	mast.position = Vector3(0.0, 0.68, 0.0)
	add_child(mast)

	_head_pivot = Node3D.new()
	_head_pivot.name = "TurretHead"
	_head_pivot.position = Vector3(0.0, 1.08, 0.0)
	add_child(_head_pivot)

	var pod := MeshInstance3D.new()
	var pod_m := BoxMesh.new()
	pod_m.size = Vector3(0.46, 0.30, 0.58)
	pod_m.material = dark_metal
	pod.mesh = pod_m
	_head_pivot.add_child(pod)

	var barrel := MeshInstance3D.new()
	var bm := CylinderMesh.new()
	bm.top_radius = 0.045
	bm.bottom_radius = 0.055
	bm.height = 0.48
	bm.material = dark_metal
	barrel.mesh = bm
	barrel.rotation_degrees.x = 90.0
	barrel.position = Vector3(0.0, -0.02, -0.42)
	_head_pivot.add_child(barrel)

	_spot_light = SpotLight3D.new()
	_spot_light.spot_range = SCAN_RANGE
	_spot_light.spot_angle = SCAN_HALF_ANGLE_DEG
	_spot_light.light_energy = 3.2
	_spot_light.position = Vector3(0.0, 0.05, -0.32)
	_head_pivot.add_child(_spot_light)

	# Translucent scanner beam cone so sightline reads clearly even in daylight
	_cone_mat = StandardMaterial3D.new()
	_cone_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_cone_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_cone_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_cone_mat.albedo_color = Color(0.25, 0.68, 1.0, 0.15)

	_cone_mesh = MeshInstance3D.new()
	var cone := CylinderMesh.new()
	cone.top_radius = 0.08
	cone.bottom_radius = 2.6
	cone.height = 9.5
	cone.material = _cone_mat
	_cone_mesh.mesh = cone
	_cone_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_cone_mesh.rotation_degrees.x = 90.0
	_cone_mesh.position = Vector3(0.0, 0.04, -5.05)
	_head_pivot.add_child(_cone_mesh)

	_status_label = Label3D.new()
	_status_label.text = "SENTRY [SCANNING]"
	_status_label.font_size = 24
	_status_label.pixel_size = 0.0042
	_status_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_status_label.modulate = Color(0.42, 0.85, 1.0, 0.92)
	_status_label.position = Vector3(0.0, 1.65, 0.0)
	add_child(_status_label)

func _physics_process(delta: float) -> void:
	if state == State.DESTROYED:
		_repair_timer -= delta
		if _repair_timer <= 0.0:
			_restore_turret()
		return

	if _stagger_timer > 0.0:
		_stagger_timer = maxf(0.0, _stagger_timer - delta)
		_head_pivot.rotation.x = deg_to_rad(-24.0) * (_stagger_timer / 0.45)
		_head_pivot.rotation.z = sin(_stagger_timer * 38.0) * 0.16
		return
	elif _flinch_timer > 0.0:
		_flinch_timer = maxf(0.0, _flinch_timer - delta)
		_head_pivot.rotation.z = sin(_flinch_timer * 45.0) * 0.12
	else:
		_head_pivot.rotation.z = 0.0

	var authoritative: bool = (not multiplayer.has_multiplayer_peer()) or multiplayer.is_server()

	# Smoke grenades blind enemies strictly inside the smoke's coverage radius!
	if smoke_manager != null and smoke_manager.is_position_in_smoke(_head_pivot.global_position):
		state = State.SCANNING
		_locked_target = null
		_apply_beam_color(Color(0.55, 0.60, 0.65), 0.05)
		_status_label.text = "SENTRY [BLINDED BY SMOKE]"
		_status_label.modulate = Color(0.75, 0.80, 0.85, 0.90)
		return

	var candidate: Node3D = _acquire_visible_player()

	match state:
		State.SCANNING:
			_sweep_time += delta * 1.15
			_head_pivot.rotation.y = sin(_sweep_time) * deg_to_rad(48.0)
			_head_pivot.rotation.x = deg_to_rad(-4.0)
			if candidate != null:
				_locked_target = candidate
				state = State.ALERT
				_alert_timer = ALERT_WINDUP_SEC
				_apply_beam_color(Color(1.0, 0.58, 0.14), 0.22)
				_status_label.text = "SENTRY [ALERT!]"
				_status_label.modulate = Color(1.0, 0.65, 0.20)
				ImpactEffect.play_procedural_3d(self, &"hit_marker", -3.0)

		State.ALERT:
			if candidate == null:
				_drop_to_scan()
				return
			_locked_target = candidate
			_aim_head_at(_locked_target, delta * 8.0)
			_alert_timer -= delta
			if _alert_timer <= 0.0:
				state = State.ENGAGING
				_burst_shots_left = 4
				_fire_cooldown = 0.08
				_apply_beam_color(Color(1.0, 0.18, 0.14), 0.26)
				_status_label.text = "SENTRY [LOCKED]"
				_status_label.modulate = Color(1.0, 0.28, 0.22)

		State.ENGAGING:
			if candidate == null:
				_drop_to_scan()
				return
			_locked_target = candidate
			_aim_head_at(_locked_target, delta * 10.0)

			if _burst_pause > 0.0:
				_burst_pause -= delta
				return

			_fire_cooldown -= delta
			if _fire_cooldown <= 0.0 and authoritative:
				_fire_turret_round()
				_burst_shots_left -= 1
				if _burst_shots_left <= 0:
					_burst_shots_left = 4
					_burst_pause = 1.05
				else:
					_fire_cooldown = 0.16

func _acquire_visible_player() -> Node3D:
	var best: Node3D = null
	var best_dist: float = SCAN_RANGE
	var muzzle_eye: Vector3 = _head_pivot.global_position + Vector3(0.0, 0.05, 0.0)
	var head_fwd: Vector3 = -_head_pivot.global_basis.z.normalized()
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state

	for child in get_parent().get_children():
		if not (child is HybridPlayer):
			continue
		var hp := child as HybridPlayer
		if not hp.vitals.is_alive():
			continue
		var target_eye: Vector3 = hp.global_position + Vector3(0.0, 1.25, 0.0)
		var to_p: Vector3 = target_eye - muzzle_eye
		var dist: float = to_p.length()
		if dist > best_dist or dist < 0.8:
			continue

		var max_ang: float = SCAN_HALF_ANGLE_DEG if state == State.SCANNING else 68.0
		var ang_deg: float = rad_to_deg(acos(clampf(head_fwd.dot(to_p / dist), -1.0, 1.0)))
		if ang_deg > max_ang:
			continue

		# Physical cover raycast
		if space != null:
			var rq := PhysicsRayQueryParameters3D.create(muzzle_eye, target_eye, 7, [get_rid()])
			var hit: Dictionary = space.intersect_ray(rq)
			if not hit.is_empty() and hit.get("collider", null) != hp:
				continue

		best = hp
		best_dist = dist

	return best

func _aim_head_at(target_node: Node3D, t: float) -> void:
	var target_pt: Vector3 = target_node.global_position + Vector3(0.0, 1.22, 0.0)
	var local_pt: Vector3 = to_local(target_pt) - _head_pivot.position
	if local_pt.length_squared() < 0.01:
		return
	var want_yaw: float = atan2(-local_pt.x, -local_pt.z)
	var horiz: float = Vector2(local_pt.x, local_pt.z).length()
	var want_pitch: float = atan2(local_pt.y, maxf(0.1, horiz))
	_head_pivot.rotation.y = lerp_angle(_head_pivot.rotation.y, want_yaw, clampf(t, 0.0, 1.0))
	_head_pivot.rotation.x = lerpf(_head_pivot.rotation.x, clampf(want_pitch, -0.5, 0.5), clampf(t, 0.0, 1.0))

func _fire_turret_round() -> void:
	var muzzle_pos: Vector3 = _head_pivot.global_position - _head_pivot.global_basis.z * 0.65
	var fwd: Vector3 = -_head_pivot.global_basis.z.normalized()
	# Slight inaccuracy so moving/dodging players can evade
	var spread_vec := Vector3(randf_range(-0.025, 0.025), randf_range(-0.02, 0.02), randf_range(-0.025, 0.025))
	var dir: Vector3 = (fwd + spread_vec).normalized()
	var end_pt: Vector3 = muzzle_pos + dir * (SCAN_RANGE + 4.0)

	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space != null:
		var q := PhysicsRayQueryParameters3D.create(muzzle_pos, end_pt, 7, [get_rid()])
		var hit: Dictionary = space.intersect_ray(q)
		if not hit.is_empty():
			end_pt = hit["position"] as Vector3
			var col: Object = hit.get("collider", null)
			if col is HybridPlayer:
				(col as HybridPlayer).vitals.apply_damage(7.0, 0)
				ImpactEffect.spawn_impact_fx(get_parent(), end_pt, hit["normal"] as Vector3, &"character")
			else:
				ImpactEffect.spawn_impact_fx(get_parent(), end_pt, hit["normal"] as Vector3, &"stone")

	BulletTracer.spawn_muzzle_puff(get_parent(), muzzle_pos, dir)
	BulletTracer.spawn_tracer_in_scene(get_parent(), muzzle_pos, end_pt)
	ImpactEffect.play_procedural_3d(self, &"gunshot", -6.0)

func _drop_to_scan() -> void:
	state = State.SCANNING
	_locked_target = null
	_apply_beam_color(Color(0.25, 0.68, 1.0), 0.15)
	_status_label.text = "SENTRY [SCANNING]"
	_status_label.modulate = Color(0.42, 0.85, 1.0, 0.92)

func _apply_beam_color(col: Color, cone_alpha: float) -> void:
	if _spot_light != null:
		_spot_light.light_color = col
	if _cone_mat != null:
		_cone_mat.albedo_color = Color(col.r, col.g, col.b, cone_alpha)

func _on_damaged(_amount: float, _kind: StringName, _attacker: int) -> void:
	if state == State.SCANNING:
		state = State.ALERT
		_alert_timer = 0.35
		_apply_beam_color(Color(1.0, 0.58, 0.14), 0.22)
	if state != State.DESTROYED:
		_status_label.text = "SENTRY [%d SHD / %d HP]" % [int(round(vitals.shield)), int(round(vitals.health))]

func _on_shield_broken(_attacker: int) -> void:
	_stagger_timer = 0.45
	if state != State.DESTROYED and _status_label != null:
		_status_label.text = "SENTRY [SHIELD BROKEN!]"
		_status_label.modulate = Color(0.45, 0.96, 1.0)

func _on_unshielded_flinch(_amount: float, _attacker: int) -> void:
	_flinch_timer = 0.18
	_fire_cooldown = maxf(_fire_cooldown, 0.14)

func _on_depleted(_attacker: int) -> void:
	state = State.DESTROYED
	_repair_timer = REPAIR_DELAY_SEC
	if _spot_light != null:
		_spot_light.visible = false
	if _cone_mesh != null:
		_cone_mesh.visible = false
	_head_pivot.rotation.x = deg_to_rad(-28.0)
	_status_label.text = "SENTRY [DISABLED]"
	_status_label.modulate = Color(0.65, 0.68, 0.72)
	ImpactEffect.spawn_impact_fx(get_parent(), _head_pivot.global_position, Vector3.UP, &"metal")
	ImpactEffect.play_procedural_3d(self, &"smoke_pop", -2.0)

func _restore_turret() -> void:
	vitals.reset_full()
	if _spot_light != null:
		_spot_light.visible = true
	if _cone_mesh != null:
		_cone_mesh.visible = true
	_drop_to_scan()
