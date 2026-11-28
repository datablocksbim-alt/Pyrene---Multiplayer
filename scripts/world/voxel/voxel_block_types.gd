extends RefCounted
class_name VoxelBlockTypes

## PYR-VOXEL-001: material registry for chunk-meshed blocks.
## Only static, opaque, solid 25 cm material cubes (Earth, Stone, Wood) are mapped
## to chunk geometry in the live game. GLASS_TEST exists so that transparency
## culling rules can be verified by automated tests; it is never spawned in-game.

const AIR: int = 0
const EARTH: int = 1
const STONE: int = 2
const WOOD: int = 3
const GLASS_TEST: int = 4
const ORE: int = 5
const GRASS: int = 6
const WATER: int = 7
const FIRE: int = 8
const LIGHT: int = 9

const DEFINITIONS: Dictionary = {
	EARTH: {"material_id": "earth", "asset_id": "earth_cube_25cm", "opaque": true, "solid": true},
	STONE: {"material_id": "stone", "asset_id": "stone_cube_25cm", "opaque": true, "solid": true},
	WOOD: {"material_id": "wood", "asset_id": "wood_cube_25cm", "opaque": true, "solid": true},
	GLASS_TEST: {"material_id": "glass_test", "asset_id": "", "opaque": false, "solid": true},
	ORE: {"material_id": "ore", "asset_id": "ore_cube_25cm", "opaque": true, "solid": true},
	GRASS: {"material_id": "grass", "asset_id": "earth_cube_25cm", "opaque": true, "solid": true},
	WATER: {"material_id": "water", "asset_id": "water_cube_25cm", "opaque": false, "solid": false},
	FIRE: {"material_id": "fire", "asset_id": "fire_cube_25cm", "opaque": false, "solid": false},
	LIGHT: {"material_id": "light", "asset_id": "", "opaque": false, "solid": false},
}

## Asset IDs whose placed, grid-aligned instances are rendered through chunks.
const CHUNK_MESHED_ASSETS: Dictionary = {
	"earth_cube_25cm": EARTH,
	"stone_cube_25cm": STONE,
	"wood_cube_25cm": WOOD,
	"ore_cube_25cm": ORE,
	"grass_cube_25cm": GRASS,
	"glass_test_cube_25cm": GLASS_TEST,
	"glass_cube_25cm": GLASS_TEST,
}

static var _test_materials: Dictionary = {}

static func from_asset_id(asset_id: String) -> int:
	return int(CHUNK_MESHED_ASSETS.get(asset_id, AIR))

static func is_chunk_meshed_asset(asset_id: String) -> bool:
	return CHUNK_MESHED_ASSETS.has(asset_id)

static func is_opaque(material: int) -> bool:
	if material == AIR:
		return false
	return bool(DEFINITIONS.get(material, {}).get("opaque", false))

static func is_solid(material: int) -> bool:
	if material == AIR:
		return false
	return bool(DEFINITIONS.get(material, {}).get("solid", false))

static func material_name(material: int) -> String:
	return String(DEFINITIONS.get(material, {}).get("material_id", "air"))

static func is_flammable(material: int) -> bool:
	return material == WOOD or material == GRASS

static func get_debris_color(material: int) -> Color:
	match material:
		GRASS: return Color(0.28, 0.56, 0.22)
		EARTH: return Color(0.45, 0.31, 0.20)
		STONE: return Color(0.52, 0.53, 0.55)
		WOOD: return Color(0.55, 0.36, 0.18)
		ORE: return Color(0.42, 0.45, 0.52)
		_: return Color(0.48, 0.46, 0.42)

## Face-visibility rule (see voxel.wiki "Culling"):
## - faces towards air are visible;
## - faces towards an opaque block are hidden (regardless of material);
## - opaque block next to a transparent block keeps its face;
## - two transparent blocks of the same material hide the shared face,
##   different transparent materials keep it.
static func face_visible(self_material: int, neighbor_material: int) -> bool:
	if self_material == AIR:
		return false
	if neighbor_material == AIR:
		return true
	if is_opaque(neighbor_material):
		return false
	if is_opaque(self_material):
		return true
	return neighbor_material != self_material

static var _atlas_material: ShaderMaterial = null
static var _tile_array: Texture2DArray = null

static func build_tile_array(atlas: Image) -> Texture2DArray:
	var tile_size := maxi(atlas.get_width() / 4, 1)
	var layers: Array[Image] = []
	for ty in 4:
		for tx in 4:
			var t := atlas.get_region(Rect2i(tx * tile_size, ty * tile_size, tile_size, tile_size))
			t.convert(Image.FORMAT_RGBA8)
			t.generate_mipmaps()
			layers.append(t)
	var arr := Texture2DArray.new()
	arr.create_from_images(layers)
	return arr

static func get_tile_array() -> Texture2DArray:
	if _tile_array != null:
		return _tile_array
	var atlas_p := "res://assets/textures/voxels/voxel_atlas.png"
	var img: Image = null
	if ResourceLoader.exists(atlas_p):
		var tex := load(atlas_p) as Texture2D
		if tex != null:
			img = tex.get_image()
	if img == null:
		img = Image.create(64, 64, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.5, 0.5, 0.5, 1.0))
	if img.is_compressed():
		img.decompress()
	_tile_array = build_tile_array(img)
	return _tile_array

## Returns the unified Texture2DArray material used for single-draw-call chunk rendering.
static func get_atlas_material() -> ShaderMaterial:
	if _atlas_material != null:
		return _atlas_material
	_atlas_material = ShaderMaterial.new()
	_atlas_material.shader = load("res://assets/shaders/voxel_atlas.gdshader")
	_atlas_material.set_shader_parameter("tiles", get_tile_array())
	return _atlas_material

## Returns the shared visual material used for a block material. Earth/Stone/Wood
## reuse CubeAssetLibrary materials so chunk rendering looks identical to the
## legacy per-cube rendering.
static func get_render_material(material: int) -> Material:
	var mat_name := material_name(material)
	if material == LIGHT:
		if not _test_materials.has(mat_name):
			var light_mat := StandardMaterial3D.new()
			light_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			light_mat.albedo_color = Color(1.0, 0.9, 0.38, 0.92)
			light_mat.emission_enabled = true
			light_mat.emission = Color(1.0, 0.72, 0.16)
			light_mat.emission_energy_multiplier = 4.0
			_test_materials[mat_name] = light_mat
		return _test_materials[mat_name]
	if material == GLASS_TEST:
		if not _test_materials.has(mat_name):
			var m := StandardMaterial3D.new()
			m.albedo_color = Color(0.7, 0.9, 1.0, 0.35)
			m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			_test_materials[mat_name] = m
		return _test_materials[mat_name]
	if not _test_materials.has(mat_name):
		var fallback := StandardMaterial3D.new()
		fallback.albedo_color = Color(0.7, 0.7, 0.7)
		_test_materials[mat_name] = fallback
	return _test_materials[mat_name]
