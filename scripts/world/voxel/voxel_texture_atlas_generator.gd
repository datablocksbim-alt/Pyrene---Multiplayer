extends RefCounted
class_name VoxelTextureAtlasGenerator

## Generates pixel-art 16x16 textures and a unified Texture Atlas PNG for all Pyrene elements.
## Following Minecraft / Eaglercraft lightweight rendering principles.

const TEXTURE_DIR := "res://assets/textures/voxels/"
const ATLAS_PATH := "res://assets/textures/voxels/voxel_atlas.png"
const ATLAS_GRID_SIZE := 4 # 4x4 tiles of 16x16 = 64x64 atlas
const TILE_PIXELS := 16

# Atlas tile coordinates (X, Y in [0..3])
const TILE_COORDS := {
	"earth": Vector2i(0, 0),
	"stone": Vector2i(1, 0),
	"wood": Vector2i(2, 0),
	"grass": Vector2i(3, 0),
	"water": Vector2i(0, 1),
	"fire": Vector2i(1, 1),
	"foundation": Vector2i(2, 1),
	"glass": Vector2i(3, 1),
	"ore": Vector2i(0, 2),
	"metal": Vector2i(1, 2),
	"light": Vector2i(2, 2),
}

static func get_uv_rect(material_name: String) -> Rect2:
	var coord: Vector2i = TILE_COORDS.get(material_name, Vector2i.ZERO)
	var step := 1.0 / float(ATLAS_GRID_SIZE)
	return Rect2(float(coord.x) * step, float(coord.y) * step, step, step)

static func generate_all_textures() -> Dictionary:
	var images: Dictionary = {}
	images["earth"] = _create_earth_texture()
	images["stone"] = _create_stone_texture()
	images["wood"] = _create_wood_texture()
	images["grass"] = _create_grass_texture()
	images["water"] = _create_water_texture()
	images["fire"] = _create_fire_texture()
	images["foundation"] = _create_foundation_texture()
	images["ore"] = _create_ore_texture()
	images["metal"] = _create_metal_texture()
	images["light"] = _create_light_texture()

	# Save individual PNGs
	for name_key in images:
		var img: Image = images[name_key]
		var save_p := "%s%s_cube.png" % [TEXTURE_DIR, name_key]
		img.save_png(save_p)

	# Build composite Atlas (64x64)
	var atlas := Image.create(ATLAS_GRID_SIZE * TILE_PIXELS, ATLAS_GRID_SIZE * TILE_PIXELS, false, Image.FORMAT_RGBA8)
	atlas.fill(Color(0, 0, 0, 0))

	for name_key in images:
		var img: Image = images[name_key]
		var tile_coord: Vector2i = TILE_COORDS.get(name_key, Vector2i.ZERO)
		var dest_pos := tile_coord * TILE_PIXELS
		atlas.blit_rect(img, Rect2i(0, 0, TILE_PIXELS, TILE_PIXELS), dest_pos)

	atlas.save_png(ATLAS_PATH)
	return {"atlas_path": ATLAS_PATH, "tile_count": images.size()}

static func _create_earth_texture() -> Image:
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	var c_base := Color("6a4328")
	var c_dark := Color("52331d")
	var c_mid := Color("784d2f")
	var c_light := Color("8a5b39")
	var rng := RandomNumberGenerator.new()
	rng.seed = 101

	for y in 16:
		for x in 16:
			var r := rng.randf()
			var c := c_base
			if r < 0.25:
				c = c_dark
			elif r < 0.60:
				c = c_mid
			elif r < 0.85:
				c = c_base
			else:
				c = c_light
			# subtle dirt pebble specs
			if (x + y * 3) % 7 == 0:
				c = c_dark
			img.set_pixel(x, y, c)
	return img

static func _create_stone_texture() -> Image:
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	var c_base := Color("737980")
	var c_dark := Color("575c63")
	var c_mid := Color("6a7076")
	var c_light := Color("8c9299")
	var rng := RandomNumberGenerator.new()
	rng.seed = 202

	for y in 16:
		for x in 16:
			var r := rng.randf()
			var c := c_base
			if r < 0.25:
				c = c_dark
			elif r < 0.55:
				c = c_mid
			elif r < 0.82:
				c = c_base
			else:
				c = c_light
			# Chiselled stone brick seam lines
			if y == 0 or y == 8 or y == 15:
				c = c_dark.lerp(Color.BLACK, 0.25)
			elif (y < 8 and x == 7) or (y >= 8 and (x == 3 or x == 11)):
				c = c_dark.lerp(Color.BLACK, 0.25)
			img.set_pixel(x, y, c)
	return img

static func _create_wood_texture() -> Image:
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	var c_base := Color("8e5c35")
	var c_dark := Color("6e4324")
	var c_line := Color("543219")
	var c_light := Color("a56e43")
	var rng := RandomNumberGenerator.new()
	rng.seed = 303

	for y in 16:
		for x in 16:
			var c := c_base
			# Horizontal timber planks (4 planks of 4 pixels)
			if y % 4 == 0:
				c = c_line
			else:
				var grain := rng.randf()
				if grain < 0.3:
					c = c_dark
				elif grain < 0.7:
					c = c_base
				else:
					c = c_light
			# Subtle plank nail/peg
			if (x == 1 or x == 14) and (y % 4 == 2):
				c = c_line
			img.set_pixel(x, y, c)
	return img

static func _create_grass_texture() -> Image:
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	var c_base := Color("489c42")
	var c_dark := Color("337a2d")
	var c_light := Color("62b85a")
	var c_tip := Color("7ed674")
	var rng := RandomNumberGenerator.new()
	rng.seed = 404

	for y in 16:
		for x in 16:
			var r := rng.randf()
			var c := c_base
			if r < 0.28:
				c = c_dark
			elif r < 0.65:
				c = c_base
			elif r < 0.88:
				c = c_light
			else:
				c = c_tip
			img.set_pixel(x, y, c)
	return img

static func _create_water_texture() -> Image:
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	var c_deep := Color(0.10, 0.38, 0.75, 0.82)
	var c_mid := Color(0.18, 0.52, 0.88, 0.78)
	var c_crest := Color(0.42, 0.74, 0.98, 0.88)
	var rng := RandomNumberGenerator.new()
	rng.seed = 505

	for y in 16:
		for x in 16:
			var wave := sin(float(x) * 0.8 + float(y) * 0.5)
			var c := c_mid
			if wave > 0.4:
				c = c_crest
			elif wave < -0.3:
				c = c_deep
			img.set_pixel(x, y, c)
	return img

static func _create_fire_texture() -> Image:
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	var c_ember := Color("bf360c")
	var c_flame := Color("ff6f00")
	var c_core := Color("ffca28")
	var c_spark := Color("fff9c4")
	var rng := RandomNumberGenerator.new()
	rng.seed = 606

	for y in 16:
		for x in 16:
			# Gradient from bottom core to top flame
			var h := float(y) / 16.0
			var c := c_flame
			var noise := rng.randf()
			if h > 0.65:
				c = c_core if noise > 0.3 else c_spark
			elif h > 0.30:
				c = c_flame if noise > 0.4 else c_core
			else:
				c = c_ember if noise > 0.25 else c_flame
			img.set_pixel(x, y, c)
	return img

static func _create_foundation_texture() -> Image:
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	var c_base := Color("374151")
	var c_dark := Color("1f2937")
	var c_light := Color("4b5563")
	var rng := RandomNumberGenerator.new()
	rng.seed = 707

	for y in 16:
		for x in 16:
			var c := c_base
			var r := rng.randf()
			if r < 0.3:
				c = c_dark
			elif r < 0.7:
				c = c_base
			else:
				c = c_light
			# Reinforced border bevel
			if x == 0 or x == 15 or y == 0 or y == 15:
				c = c_dark.lerp(Color.BLACK, 0.4)
			img.set_pixel(x, y, c)
	return img

static func _create_ore_texture() -> Image:
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	var c_base := Color("737980")
	var c_dark := Color("575c63")
	var c_mid := Color("6a7076")
	var c_light := Color("8c9299")
	var c_ore_gold := Color("f5c842")
	var c_ore_bright := Color("fff099")
	var c_ore_deep := Color("b8860b")
	var rng := RandomNumberGenerator.new()
	rng.seed = 808

	for y in 16:
		for x in 16:
			var r := rng.randf()
			var c := c_base
			if r < 0.25:
				c = c_dark
			elif r < 0.55:
				c = c_mid
			elif r < 0.82:
				c = c_base
			else:
				c = c_light
			img.set_pixel(x, y, c)

	# Metallic ore vein clusters (distinctive golden/iron flecks on stone)
	var vein_pixels := [
		Vector2i(3, 4), Vector2i(4, 4), Vector2i(3, 5), Vector2i(4, 5),
		Vector2i(9, 3), Vector2i(10, 3), Vector2i(10, 4),
		Vector2i(6, 10), Vector2i(7, 10), Vector2i(7, 11), Vector2i(8, 11),
		Vector2i(12, 12), Vector2i(13, 12), Vector2i(13, 13),
	]
	for p in vein_pixels:
		img.set_pixel(p.x, p.y, c_ore_gold)
	img.set_pixel(3, 4, c_ore_bright)
	img.set_pixel(9, 3, c_ore_bright)
	img.set_pixel(7, 10, c_ore_bright)
	img.set_pixel(13, 12, c_ore_bright)
	img.set_pixel(4, 5, c_ore_deep)
	img.set_pixel(8, 11, c_ore_deep)
	return img

static func _create_metal_texture() -> Image:
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	var c_base := Color("a0a8b0")
	var c_dark := Color("707880")
	var c_light := Color("c8d0d8")
	var c_rivet := Color("4a5058")
	var rng := RandomNumberGenerator.new()
	rng.seed = 909

	for y in 16:
		for x in 16:
			var r := rng.randf()
			var c := c_base
			if r < 0.2:
				c = c_dark
			elif r > 0.8:
				c = c_light
			if x == 0 or y == 0:
				c = c_light
			elif x == 15 or y == 15:
				c = c_dark
			img.set_pixel(x, y, c)

	img.set_pixel(2, 2, c_rivet)
	img.set_pixel(13, 2, c_rivet)
	img.set_pixel(2, 13, c_rivet)
	img.set_pixel(13, 13, c_rivet)
	return img

static func _create_light_texture() -> Image:
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	for y in 16:
		for x in 16:
			var edge: int = mini(mini(x, 15 - x), mini(y, 15 - y))
			var glow: float = clampf(1.0 - float(edge) * 0.08, 0.45, 1.0)
			img.set_pixel(x, y, Color(1.0, 0.88, 0.38, glow))
	return img
