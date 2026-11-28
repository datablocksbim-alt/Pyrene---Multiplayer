extends RefCounted
class_name VoxelPhysicsConfig

## PYR-VOXEL-PHYSICS-001: Core configuration and enums separating material from physics state.

const CELL_SIZE: float = 0.25

enum MaterialType {
	CONCRETE,
	GRASS,
	SOIL,
	ORE,
}

enum PhysicsState {
	TERRAIN_STATIC,
	STRUCTURE_STATIC,
	DEBRIS_DYNAMIC,
	DEBRIS_SETTLED,
}

static func block_type_to_material(block_type: int) -> int:
	match block_type:
		VoxelBlockTypes.STONE:
			return MaterialType.CONCRETE
		VoxelBlockTypes.GRASS:
			return MaterialType.GRASS
		VoxelBlockTypes.EARTH:
			return MaterialType.SOIL
		VoxelBlockTypes.ORE:
			return MaterialType.ORE
		_:
			return -1

static func material_to_block_type(mat: int) -> int:
	match mat:
		MaterialType.CONCRETE:
			return VoxelBlockTypes.STONE
		MaterialType.GRASS:
			return VoxelBlockTypes.GRASS
		MaterialType.SOIL:
			return VoxelBlockTypes.EARTH
		MaterialType.ORE:
			return VoxelBlockTypes.ORE
		_:
			return VoxelBlockTypes.AIR

static func is_supported_block_type(block_type: int) -> bool:
	return block_type_to_material(block_type) != -1
