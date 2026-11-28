extends RefCounted
class_name VoxelMaterialProperties

## PYR-VOXEL-PHYSICS-001: Independent physical properties for the four existing Pyrene materials.

const PROPERTIES: Dictionary = {
	VoxelPhysicsConfig.MaterialType.GRASS: {
		"name": "Grass",
		"mass": 1.5,
		"friction": 0.75,
		"restitution": 0.05,
		"impact_threshold": 2.0,
		"impulse_multiplier": 1.2,
		"texture_path": "res://assets/textures/voxels/grass_cube.png",
	},
	VoxelPhysicsConfig.MaterialType.SOIL: {
		"name": "Soil",
		"mass": 3.0,
		"friction": 0.85,
		"restitution": 0.05,
		"impact_threshold": 3.0,
		"impulse_multiplier": 1.0,
		"texture_path": "res://assets/textures/voxels/earth_cube.png",
	},
	VoxelPhysicsConfig.MaterialType.CONCRETE: {
		"name": "Concrete",
		"mass": 8.0,
		"friction": 0.80,
		"restitution": 0.12,
		"impact_threshold": 12.0,
		"impulse_multiplier": 0.85,
		"texture_path": "res://assets/textures/voxels/stone_cube.png",
	},
	VoxelPhysicsConfig.MaterialType.ORE: {
		"name": "Ore",
		"mass": 10.0,
		"friction": 0.70,
		"restitution": 0.18,
		"impact_threshold": 16.0,
		"impulse_multiplier": 0.75,
		"texture_path": "res://assets/textures/voxels/ore_cube.png",
	},
}

static func get_props(mat_type: int) -> Dictionary:
	return PROPERTIES.get(mat_type, PROPERTIES[VoxelPhysicsConfig.MaterialType.CONCRETE])

static func get_mass(block_type: int) -> float:
	var mat := VoxelPhysicsConfig.block_type_to_material(block_type)
	return float(get_props(mat).get("mass", 8.0))

static func get_friction(block_type: int) -> float:
	var mat := VoxelPhysicsConfig.block_type_to_material(block_type)
	return float(get_props(mat).get("friction", 0.8))

static func get_restitution(block_type: int) -> float:
	var mat := VoxelPhysicsConfig.block_type_to_material(block_type)
	return float(get_props(mat).get("restitution", 0.1))

static func get_impact_threshold(block_type: int) -> float:
	var mat := VoxelPhysicsConfig.block_type_to_material(block_type)
	return float(get_props(mat).get("impact_threshold", 12.0))

static func get_impulse_multiplier(block_type: int) -> float:
	var mat := VoxelPhysicsConfig.block_type_to_material(block_type)
	return float(get_props(mat).get("impulse_multiplier", 0.85))

static func get_texture_path(block_type: int) -> String:
	var mat := VoxelPhysicsConfig.block_type_to_material(block_type)
	return String(get_props(mat).get("texture_path", "res://assets/textures/voxels/stone_cube.png"))
