extends RigidBody3D
class_name VoxelDebrisBody

## PYR-VOXEL-PHYSICS-001: Dynamic voxel debris body.
## Shares mesh, collision shape, and material resources across instances.
## Verifies mechanical support (active contacts) before freezing.

signal debris_settled(body: VoxelDebrisBody)
signal impact_propagated(body: VoxelDebrisBody, collider: Node, hit_pos: Vector3, hit_normal: Vector3, impact_energy: float)

const CELL_SIZE: float = 0.25

var material_id: int = VoxelBlockTypes.STONE
var settled_time: float = 0.0
var settle_speed: float = 0.06
var settle_duration: float = 1.5
var _last_velocity: Vector3 = Vector3.ZERO
var _impact_cooldown: float = 0.0

var _visual: MeshInstance3D
var _collision: CollisionShape3D

static var _shared_mesh: BoxMesh = null
static var _shared_shape: BoxShape3D = null
static var _shared_materials: Dictionary = {} # int -> StandardMaterial3D
static var _shared_physics_materials: Dictionary = {} # int -> PhysicsMaterial

static func _get_shared_mesh() -> BoxMesh:
	if _shared_mesh == null:
		_shared_mesh = BoxMesh.new()
		_shared_mesh.size = Vector3.ONE * CELL_SIZE
	return _shared_mesh

static func _get_shared_shape() -> BoxShape3D:
	if _shared_shape == null:
		_shared_shape = BoxShape3D.new()
		_shared_shape.size = Vector3.ONE * CELL_SIZE
	return _shared_shape

static func _get_shared_material(block_type: int) -> StandardMaterial3D:
	if _shared_materials.has(block_type):
		return _shared_materials[block_type]
	var mat := StandardMaterial3D.new()
	var tex_path := VoxelMaterialProperties.get_texture_path(block_type)
	if ResourceLoader.exists(tex_path):
		mat.albedo_texture = load(tex_path) as Texture2D
	else:
		mat.albedo_color = Color(0.54, 0.55, 0.57)
	mat.roughness = 0.78 if (block_type == VoxelBlockTypes.STONE or block_type == VoxelBlockTypes.ORE) else 0.88
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	_shared_materials[block_type] = mat
	return mat

static func _get_shared_physics_material(block_type: int) -> PhysicsMaterial:
	if _shared_physics_materials.has(block_type):
		return _shared_physics_materials[block_type]
	var pm := PhysicsMaterial.new()
	pm.friction = VoxelMaterialProperties.get_friction(block_type)
	pm.bounce = VoxelMaterialProperties.get_restitution(block_type)
	_shared_physics_materials[block_type] = pm
	return pm

func _ready() -> void:
	collision_layer = 4
	collision_mask = 7
	can_sleep = true
	contact_monitor = true
	max_contacts_reported = 4
	continuous_cd = false
	body_entered.connect(_on_body_entered)

func configure(block_type: int) -> void:
	material_id = block_type
	mass = maxf(VoxelMaterialProperties.get_mass(block_type), 0.01)
	physics_material_override = _get_shared_physics_material(block_type)
	settled_time = 0.0
	freeze = false
	sleeping = false
	_impact_cooldown = 0.05

	if _visual == null:
		_visual = MeshInstance3D.new()
		_visual.mesh = _get_shared_mesh()
		add_child(_visual)
	_visual.material_override = _get_shared_material(block_type)

	if _collision == null:
		_collision = CollisionShape3D.new()
		_collision.shape = _get_shared_shape()
		add_child(_collision)

func _physics_process(delta: float) -> void:
	if freeze:
		return

	if _impact_cooldown > 0.0:
		_impact_cooldown = maxf(0.0, _impact_cooldown - delta)

	_last_velocity = linear_velocity

	var is_stationary := (
		linear_velocity.length() < settle_speed
		and angular_velocity.length() < settle_speed
	)
	var has_support := get_contact_count() > 0

	if (is_stationary or sleeping) and has_support:
		settled_time += delta
	else:
		settled_time = 0.0

	if settled_time >= settle_duration:
		freeze = true
		debris_settled.emit(self)

func reactivate(impulse: Vector3) -> void:
	settled_time = 0.0
	freeze = false
	sleeping = false
	_impact_cooldown = 0.05
	apply_central_impulse(impulse)

func _on_body_entered(body: Node) -> void:
	if freeze or _impact_cooldown > 0.0:
		return
	var speed := _last_velocity.length()
	if speed < 1.5:
		return
	var energy := mass * speed
	if body is VoxelDebrisBody:
		var other := body as VoxelDebrisBody
		if other.freeze and energy >= 4.0:
			other.reactivate(_last_velocity.normalized() * minf(energy * 0.35, 12.0))
	elif body is StaticBody3D:
		var dir := _last_velocity.normalized()
		if dir.length_squared() > 0.001:
			_impact_cooldown = 0.15
			impact_propagated.emit(self, body, global_position + dir * (CELL_SIZE * 0.5), -dir, energy)
