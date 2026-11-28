class_name HealthVitals
extends Node

## Authoritative shield + health pool for all shielded entities (Players, Drones, Boss, Turret, Dummies).
## Emits:
## - shield_broken(attacker_peer): exact moment shield drops from > 0 to 0 (auto-spawns shattering hex-dome VFX!)
## - unshielded_flinch(amount, attacker_peer): whenever hit while shield is 0 and entity is still alive!

signal vitals_changed(shield: float, max_shield: float, health: float, max_health: float)
signal damaged(amount: float, hit_kind: StringName, attacker_peer: int)
signal shield_broken(attacker_peer: int)
signal unshielded_flinch(amount: float, attacker_peer: int)
signal depleted(attacker_peer: int)

@export var max_shield: float = 50.0
@export var max_health: float = 100.0
@export var shield_regen_delay: float = 5.0
@export var shield_regen_rate: float = 14.0
@export var shield_fx_scale: float = 1.0
@export var shield_fx_height_offset: float = 0.95

var shield: float = 50.0
var health: float = 100.0
var shield_break_count: int = 0
var flinch_count: int = 0
var _time_since_hit: float = 99.0

static var _shield_dome_shader: Shader = null
static var _shield_dome_mesh: SphereMesh = null
static var _shield_shard_mesh: BoxMesh = null

static func _ensure_shield_fx_resources() -> void:
	if _shield_dome_shader == null:
		_shield_dome_shader = Shader.new()
		_shield_dome_shader.code = """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never;
uniform float break_progress = 0.0;
varying vec3 v_pos;
void vertex() {
	v_pos = VERTEX;
}
void fragment() {
	vec3 n = normalize(v_pos);
	float hex_a = abs(sin(n.x * 22.0 + n.y * 14.0));
	float hex_b = abs(sin(n.z * 22.0 - n.y * 14.0));
	float grid = step(0.82, max(hex_a, hex_b));
	float cell_noise = fract(sin(dot(floor(n * 14.0), vec3(12.9898, 78.233, 37.719))) * 43758.5453);
	float alive_cell = step(break_progress, cell_noise * 0.95 + 0.05);
	float fresnel = pow(1.0 - clamp(abs(dot(NORMAL, VIEW)), 0.0, 1.0), 1.6);
	float flash = (1.0 - break_progress);
	vec3 col = mix(vec3(0.18, 0.88, 1.0), vec3(0.95, 1.0, 1.0), flash * 0.65);
	ALBEDO = col * (2.6 * flash + 1.2);
	ALPHA = clamp((fresnel * 0.75 + grid * 0.65) * alive_cell * flash, 0.0, 0.95);
}
"""
	if _shield_dome_mesh == null:
		_shield_dome_mesh = SphereMesh.new()
		_shield_dome_mesh.radius = 0.68
		_shield_dome_mesh.height = 1.65
		_shield_dome_mesh.radial_segments = 20
		_shield_dome_mesh.rings = 12
	if _shield_shard_mesh == null:
		_shield_shard_mesh = BoxMesh.new()
		_shield_shard_mesh.size = Vector3(0.065, 0.065, 0.014)
		var smat := StandardMaterial3D.new()
		smat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		smat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		smat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		smat.albedo_color = Color(0.32, 0.94, 1.0, 0.95)
		_shield_shard_mesh.material = smat

static func spawn_shield_break_fx(host_node: Node3D, scale_mult: float = 1.0, y_offset: float = 0.95) -> void:
	if host_node == null or not is_instance_valid(host_node) or not host_node.is_inside_tree():
		return
	var scene_parent: Node = host_node.get_parent()
	if scene_parent == null:
		return
	_ensure_shield_fx_resources()

	var fx_root := Node3D.new()
	fx_root.name = "ShieldBreakShatterFX"
	scene_parent.add_child(fx_root)
	fx_root.global_position = host_node.global_position + Vector3(0.0, y_offset, 0.0)

	var dome := MeshInstance3D.new()
	dome.mesh = _shield_dome_mesh
	var dmat := ShaderMaterial.new()
	dmat.shader = _shield_dome_shader
	dmat.set_shader_parameter("break_progress", 0.0)
	dome.material_override = dmat
	dome.scale = Vector3.ONE * scale_mult
	dome.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	fx_root.add_child(dome)

	var shards := CPUParticles3D.new()
	shards.one_shot = true
	shards.explosiveness = 0.95
	shards.amount = 20
	shards.lifetime = 0.48
	shards.mesh = _shield_shard_mesh
	shards.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	shards.emission_sphere_radius = 0.48 * scale_mult
	shards.spread = 180.0
	shards.gravity = Vector3(0.0, -5.5, 0.0)
	shards.initial_velocity_min = 2.8 * scale_mult
	shards.initial_velocity_max = 5.6 * scale_mult
	shards.angular_velocity_min = -360.0
	shards.angular_velocity_max = 360.0
	shards.scale_amount_min = 0.7 * scale_mult
	shards.scale_amount_max = 1.4 * scale_mult
	fx_root.add_child(shards)
	shards.emitting = true

	ImpactEffect.play_procedural_3d(host_node, &"hit_marker", 0.5)

	var tw: Tween = fx_root.create_tween()
	tw.set_parallel(true)
	tw.tween_property(dome, "scale", Vector3.ONE * (scale_mult * 1.42), 0.38).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_method(func(v: float) -> void: dmat.set_shader_parameter("break_progress", v), 0.0, 1.0, 0.38)
	tw.chain().tween_interval(0.15)
	tw.chain().tween_callback(fx_root.queue_free)

func _ready() -> void:
	shield = max_shield
	health = max_health

func is_alive() -> bool:
	return health > 0.0

func apply_damage(amount: float, attacker_peer: int = 1) -> StringName:
	if amount <= 0.0 or health <= 0.0:
		return &"none"

	_time_since_hit = 0.0
	var prev_shield: float = shield
	var remaining: float = amount
	var absorbed_by_shield: bool = false

	if shield > 0.0:
		absorbed_by_shield = true
		var shield_take: float = minf(shield, remaining)
		shield -= shield_take
		remaining -= shield_take

	if remaining > 0.0:
		health = maxf(0.0, health - remaining)

	var broke_now: bool = (prev_shield > 0.0 and shield <= 0.0)
	var unshielded_hit_now: bool = (prev_shield <= 0.0 and health > 0.0)

	var hit_kind: StringName = &"shield" if absorbed_by_shield and health > 0.0 else &"health"
	if broke_now and health > 0.0:
		hit_kind = &"shield_break"
	if health <= 0.0:
		hit_kind = &"kill"

	vitals_changed.emit(shield, max_shield, health, max_health)
	damaged.emit(amount, hit_kind, attacker_peer)

	if broke_now:
		shield_break_count += 1
		if get_parent() is Node3D:
			spawn_shield_break_fx(get_parent() as Node3D, shield_fx_scale, shield_fx_height_offset)
		shield_broken.emit(attacker_peer)
	elif unshielded_hit_now:
		flinch_count += 1
		unshielded_flinch.emit(amount, attacker_peer)

	if health <= 0.0:
		depleted.emit(attacker_peer)
	return hit_kind

func recharge_shield(amount: float) -> void:
	if health <= 0.0:
		return
	shield = minf(max_shield, shield + amount)
	vitals_changed.emit(shield, max_shield, health, max_health)

func reset_full() -> void:
	shield = max_shield
	health = max_health
	_time_since_hit = 99.0
	vitals_changed.emit(shield, max_shield, health, max_health)

func sync_authoritative(p_shield: float, p_health: float) -> void:
	var prev_s: float = shield
	var prev_h: float = health
	shield = clampf(p_shield, 0.0, max_shield)
	health = clampf(p_health, 0.0, max_health)
	vitals_changed.emit(shield, max_shield, health, max_health)
	if prev_s > 0.0 and shield <= 0.0:
		shield_break_count += 1
		if get_parent() is Node3D:
			spawn_shield_break_fx(get_parent() as Node3D, shield_fx_scale, shield_fx_height_offset)
		shield_broken.emit(0)
	elif prev_s <= 0.0 and health < prev_h and health > 0.0:
		flinch_count += 1
		unshielded_flinch.emit(prev_h - health, 0)

func _process(delta: float) -> void:
	if health <= 0.0:
		return
	_time_since_hit += delta
	if _time_since_hit >= shield_regen_delay and shield < max_shield:
		shield = minf(max_shield, shield + shield_regen_rate * delta)
		vitals_changed.emit(shield, max_shield, health, max_health)
