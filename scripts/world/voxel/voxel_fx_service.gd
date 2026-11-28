extends Node3D
class_name VoxelFXService

## PYR-VOXEL-FX: Procedural Particle & 3D Spatial Audio FX for Voxel Mining & Placement.
## Soft local recording clips, with original procedural sounds as a fallback.

const SAMPLE_RATE := 22050
const SOUND_LEVEL_DB := -11.0

const VOXEL_GLOW_SHADER := preload("res://assets/shaders/voxel_glow.gdshader")
var _impact_vfx_frames: SpriteFrames = null
var _glow_instances: Dictionary = {} # Vector3i -> MeshInstance3D
var _glow_data: Dictionary = {} # Vector3i -> { "mesh": MeshInstance3D, "mat": ShaderMaterial, "peak_strength": float, "timer": float }

func _get_impact_frames() -> SpriteFrames:
	if _impact_vfx_frames == null:
		var p := "res://assets/drafts/Animation/Downloads/vfx/vfx_sheet.tres"
		if ResourceLoader.exists(p):
			_impact_vfx_frames = load(p) as SpriteFrames
	return _impact_vfx_frames

var _audio_pool: Array[AudioStreamPlayer3D] = []
var _audio_pool_size := 4
var _current_audio_idx := 0
var _last_sound_time_ms := 0

var _sounds: Dictionary = {}
var _recorded_sounds: Dictionary = {}
var _particle_materials: Dictionary = {}

func _ready() -> void:
	_init_procedural_sounds()
	_init_recorded_sounds()
	_init_audio_pool()

func _init_audio_pool() -> void:
	for i in range(_audio_pool_size):
		var p := AudioStreamPlayer3D.new()
		p.name = "AudioPool_%d" % i
		p.max_distance = 30.0
		p.unit_size = 2.0
		p.volume_db = SOUND_LEVEL_DB
		p.bus = "Master"
		add_child(p)
		_audio_pool.append(p)

func _init_procedural_sounds() -> void:
	# Frequencies stay low and noise is filtered before the gentle attack/release.
	_sounds["break_earth"] = _synth_soft_cue(0.19, 85.0, 0.58, 0.18)
	_sounds["place_earth"] = _synth_soft_cue(0.13, 72.0, 0.32, 0.12)
	_sounds["break_grass"] = _synth_soft_cue(0.19, 85.0, 0.58, 0.18)
	_sounds["place_grass"] = _sounds["place_earth"]
	_sounds["break_wood"] = _synth_soft_cue(0.17, 150.0, 0.23, 0.11)
	_sounds["place_wood"] = _synth_soft_cue(0.12, 125.0, 0.12, 0.08)
	_sounds["break_stone"] = _synth_soft_cue(0.17, 115.0, 0.42, 0.12)
	_sounds["place_stone"] = _synth_soft_cue(0.12, 92.0, 0.20, 0.09)
	_sounds["break_ore"] = _synth_soft_cue(0.20, 260.0, 0.16, 0.07)
	_sounds["place_ore"] = _synth_soft_cue(0.14, 175.0, 0.10, 0.06)
	_sounds["break_water"] = _synth_water_cue(0.24, 0.24)
	_sounds["place_water"] = _synth_water_cue(0.18, 0.15)
	_sounds["break_metal"] = _sounds["break_ore"]
	_sounds["place_metal"] = _sounds["place_ore"]
	_sounds["explosion"] = _synth_soft_cue(0.38, 55.0, 0.85, 0.35)

func _init_recorded_sounds() -> void:
	_add_recorded("break_earth", ["break_earth_1", "break_earth_2"])
	_add_recorded("place_earth", ["place_earth"])
	_add_recorded("break_wood", ["break_wood_1", "break_wood_2"])
	_add_recorded("place_wood", ["place_wood"])
	_add_recorded("break_ore", ["break_ore_1", "break_ore_2"])
	_add_recorded("place_ore", ["place_ore"])
	_add_recorded("break_water", ["break_water_1", "break_water_2"])
	_add_recorded("place_water", ["place_water"])
	_recorded_sounds["break_grass"] = _recorded_sounds.get("break_earth", [])
	_recorded_sounds["place_grass"] = _recorded_sounds.get("place_earth", [])
	_recorded_sounds["break_metal"] = _recorded_sounds.get("break_ore", [])
	_recorded_sounds["place_metal"] = _recorded_sounds.get("place_ore", [])

func _add_recorded(key: String, filenames: Array[String]) -> void:
	var clips: Array[AudioStream] = []
	for filename in filenames:
		var path := "res://assets/audio/voxels/%s.wav" % filename
		if ResourceLoader.exists(path):
			var clip := load(path) as AudioStream
			if clip != null:
				clips.append(clip)
	if not clips.is_empty():
		_recorded_sounds[key] = clips

## Plays 3D spatial particle and audio feedback for a mined/broken block.
func play_block_break_fx(world_pos: Vector3, mat_name: String) -> void:
	_spawn_break_particles(world_pos, mat_name)
	play_impact_burst_fx(world_pos)
	var sound_key := "break_%s" % mat_name
	if not _sounds.has(sound_key):
		sound_key = "break_stone"
	_play_3d_sound(sound_key, world_pos)

## Smoothly decays ("glows down") damaged voxels back to original state if attacks stop.
func _process(delta: float) -> void:
	if _glow_data.is_empty():
		return
	var to_remove: Array[Vector3i] = []
	for cell in _glow_data.keys():
		var entry: Dictionary = _glow_data[cell]
		var t: float = float(entry["timer"]) - delta
		entry["timer"] = t
		var mat := entry.get("mat") as ShaderMaterial
		if is_instance_valid(mat):
			# During the last 1.2s of inactivity, smoothly interpolate glow down to 0
			if t < 1.2:
				var factor: float = clampf(t / 1.2, 0.0, 1.0)
				mat.set_shader_parameter("glow_strength", float(entry["peak_strength"]) * factor)
		if t <= 0.0:
			to_remove.append(cell)
	for cell in to_remove:
		hide_voxel_glow(cell)

## Displays a blueish contained glow effect around a damaged voxel cube.
## Glows up progressively with hits and resets decay timer.
func show_voxel_glow(cell: Vector3i, hits: int, max_hits: int = 5, world_pos: Vector3 = Vector3.ZERO) -> void:
	var pos := world_pos
	if pos.is_zero_approx():
		pos = VoxelChunkStore.grid_to_anchor(cell)
	
	var mesh_inst: MeshInstance3D = null
	if _glow_instances.has(cell):
		mesh_inst = _glow_instances[cell]
	else:
		mesh_inst = MeshInstance3D.new()
		mesh_inst.name = "VoxelGlow_%d_%d_%d" % [cell.x, cell.y, cell.z]
		var box := BoxMesh.new()
		box.size = Vector3(0.252, 0.252, 0.252) # Contained strictly within 25cm voxel with 1mm surface lift
		mesh_inst.mesh = box
		var mat := ShaderMaterial.new()
		mat.shader = VOXEL_GLOW_SHADER
		mesh_inst.material_override = mat
		add_child(mesh_inst)
		_glow_instances[cell] = mesh_inst
	
	mesh_inst.global_position = pos
	var mat := mesh_inst.material_override as ShaderMaterial
	var peak_strength: float = 1.2
	if mat != null:
		var ratio := clampf(float(hits) / float(max_hits), 0.2, 1.0)
		peak_strength = 1.0 + ratio * 2.5 # Glow up: stronger with each hit
		mat.set_shader_parameter("glow_strength", peak_strength)
		mat.set_shader_parameter("speed", 0.5 + ratio * 1.5)
		# Vibrant blueish glow
		mat.set_shader_parameter("color", Color(0.22, 0.68, 1.0, 1.0))
	
	# Register / reset decay timer (2.4s window; glows down over last 1.2s if no more hits land)
	_glow_data[cell] = {
		"mesh": mesh_inst,
		"mat": mat,
		"peak_strength": peak_strength,
		"timer": 2.4
	}

## Clears the contained voxel glow when broken, destroyed, or fully decayed.
func hide_voxel_glow(cell: Vector3i) -> void:
	_glow_data.erase(cell)
	if _glow_instances.has(cell):
		var inst := _glow_instances[cell] as Node3D
		if is_instance_valid(inst):
			inst.queue_free()
		_glow_instances.erase(cell)

## Triggers a minor explosion effect upon breaking a voxel with 5 ranged hits or tool destruction.
## Includes billboard explosion fireball, radial light flash, outward debris puff, and punchy audio cue.
func play_minor_explosion_fx(world_pos: Vector3, normal: Vector3 = Vector3.UP) -> void:
	var frames := _get_impact_frames()
	if frames != null:
		var sprite := AnimatedSprite3D.new()
		sprite.name = "MinorExplosionBurst"
		sprite.sprite_frames = frames
		sprite.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		sprite.pixel_size = 0.0036 # ~1.8m diameter explosion shockwave & fireball
		sprite.modulate = Color(1.6, 1.35, 0.9, 1.0) # Fiery explosive brightness
		add_child(sprite)
		sprite.global_position = world_pos + normal * 0.12
		sprite.play(&"default")
		sprite.animation_finished.connect(sprite.queue_free)
		var t := get_tree()
		if t != null:
			t.create_timer(1.8).timeout.connect(func(): if is_instance_valid(sprite): sprite.queue_free())

	# Dynamic radial light flash
	var flash := OmniLight3D.new()
	flash.position = world_pos + normal * 0.15
	flash.light_color = Color(1.0, 0.85, 0.5)
	flash.light_energy = 3.5
	flash.omni_range = 3.5
	add_child(flash)
	var tw := create_tween()
	if tw != null:
		tw.tween_property(flash, "light_energy", 0.0, 0.25).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
		tw.tween_callback(flash.queue_free)
	else:
		flash.queue_free()

	# Minor explosion debris particles & punchy audio
	_spawn_explosion_particles(world_pos)
	_play_3d_sound("explosion", world_pos)

## Spawns the 36-frame billboard impact VFX animation (shockwave/flare/sparks) at hit position.
func play_impact_burst_fx(world_pos: Vector3, normal: Vector3 = Vector3.UP) -> void:
	var frames := _get_impact_frames()
	if frames == null:
		return
	var sprite := AnimatedSprite3D.new()
	sprite.name = "ImpactBurst"
	sprite.sprite_frames = frames
	sprite.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	sprite.pixel_size = 0.0018 # ~0.9m billboard diameter
	sprite.modulate = Color(1.2, 1.1, 1.3, 0.95) # Vibrant brightness
	add_child(sprite)
	sprite.global_position = world_pos + normal * 0.08
	sprite.play(&"default")
	sprite.animation_finished.connect(sprite.queue_free)
	var t := get_tree()
	if t != null:
		t.create_timer(1.6).timeout.connect(func(): if is_instance_valid(sprite): sprite.queue_free())

## Plays 3D spatial particle and audio feedback for a placed block.
func play_block_place_fx(world_pos: Vector3, mat_name: String) -> void:
	_spawn_place_particles(world_pos, mat_name)
	var sound_key := "place_%s" % mat_name
	if not _sounds.has(sound_key):
		sound_key = "place_stone"
	_play_3d_sound(sound_key, world_pos)

func _play_3d_sound(sound_key: String, world_pos: Vector3) -> void:
	if not _sounds.has(sound_key) or _audio_pool.is_empty():
		return
	var now_ms := Time.get_ticks_msec()
	if now_ms - _last_sound_time_ms < 45:
		return
	_last_sound_time_ms = now_ms
	var player: AudioStreamPlayer3D = _audio_pool[_current_audio_idx]
	_current_audio_idx = (_current_audio_idx + 1) % _audio_pool.size()

	var variants: Array = _recorded_sounds.get(sound_key, [])
	player.stream = variants.pick_random() if not variants.is_empty() else _sounds[sound_key]
	player.global_position = world_pos
	player.pitch_scale = randf_range(0.97, 1.03)
	player.play()

func _spawn_break_particles(world_pos: Vector3, mat_name: String) -> void:
	var parts := CPUParticles3D.new()
	parts.name = "VoxelDebris"
	parts.one_shot = true
	parts.explosiveness = 1.0
	parts.amount = 16
	parts.lifetime = 0.45
	parts.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	parts.emission_box_extents = Vector3(0.10, 0.10, 0.10)

	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.04, 0.04, 0.04)
	mesh.material = _get_particle_material(mat_name)
	parts.mesh = mesh

	parts.direction = Vector3(0.0, 1.0, 0.0)
	parts.spread = 180.0
	parts.gravity = Vector3(0.0, -14.0, 0.0)
	parts.initial_velocity_min = 2.0
	parts.initial_velocity_max = 3.8
	parts.damping_min = 2.0
	parts.damping_max = 4.0

	add_child(parts)
	parts.global_position = world_pos
	parts.emitting = true

	var timer := get_tree().create_timer(0.55)
	timer.timeout.connect(func():
		if is_instance_valid(parts):
			parts.queue_free()
	)

func _spawn_place_particles(world_pos: Vector3, mat_name: String) -> void:
	var parts := CPUParticles3D.new()
	parts.name = "VoxelPlacePuff"
	parts.one_shot = true
	parts.explosiveness = 0.9
	parts.amount = 8
	parts.lifetime = 0.25
	parts.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	parts.emission_sphere_radius = 0.12

	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.025, 0.025, 0.025)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(1.0, 1.0, 1.0, 0.6)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh.material = mat
	parts.mesh = mesh

	parts.direction = Vector3(0.0, 0.5, 0.0)
	parts.spread = 90.0
	parts.gravity = Vector3(0.0, -2.0, 0.0)
	parts.initial_velocity_min = 0.6
	parts.initial_velocity_max = 1.2

	add_child(parts)
	parts.global_position = world_pos
	parts.emitting = true

	var timer := get_tree().create_timer(0.35)
	timer.timeout.connect(func():
		if is_instance_valid(parts):
			parts.queue_free()
	)

func _spawn_explosion_particles(world_pos: Vector3) -> void:
	var parts := CPUParticles3D.new()
	parts.name = "MinorExplosionPuff"
	parts.one_shot = true
	parts.explosiveness = 1.0
	parts.amount = 18
	parts.lifetime = 0.45
	parts.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	parts.emission_sphere_radius = 0.20

	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.04, 0.04, 0.04)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(1.0, 0.6, 0.2, 0.9)
	mat.emission_enabled = true
	mat.emission = Color(1.0, 0.5, 0.1)
	mat.emission_energy_multiplier = 3.0
	mesh.material = mat
	parts.mesh = mesh

	parts.direction = Vector3.UP
	parts.spread = 180.0
	parts.gravity = Vector3(0.0, -9.8, 0.0)
	parts.initial_velocity_min = 2.5
	parts.initial_velocity_max = 4.8
	parts.damping_min = 2.0
	parts.damping_max = 4.0

	add_child(parts)
	parts.global_position = world_pos
	parts.emitting = true

	var timer := get_tree().create_timer(0.55)
	timer.timeout.connect(func():
		if is_instance_valid(parts):
			parts.queue_free()
	)

func _get_particle_material(mat_name: String) -> StandardMaterial3D:
	if _particle_materials.has(mat_name):
		return _particle_materials[mat_name]
	var m := StandardMaterial3D.new()
	m.roughness = 0.9
	match mat_name:
		"earth":
			m.albedo_color = Color("6a4328")
		"stone":
			m.albedo_color = Color("737980")
		"wood":
			m.albedo_color = Color("8e5c35")
		"ore":
			m.albedo_color = Color("d4af37")
		"metal":
			m.albedo_color = Color("a0a8b0")
		_:
			m.albedo_color = Color("808080")
	_particle_materials[mat_name] = m
	return m

## Rounded impact with filtered grit. The envelope reaches zero at both ends,
## avoiding the clicks produced by starting or stopping a waveform abruptly.
func _synth_soft_cue(duration: float, tone_hz: float, grit: float, filter_amount: float) -> AudioStreamWAV:
	var count := int(duration * SAMPLE_RATE)
	var bytes := PackedByteArray()
	bytes.resize(count * 2)
	var filtered_noise := 0.0
	var phase := 0.0
	for i in count:
		var progress := float(i) / float(count - 1)
		var attack := minf(1.0, progress / 0.075)
		var release := minf(1.0, (1.0 - progress) / 0.24)
		var envelope := attack * release * pow(1.0 - progress, 1.25)
		filtered_noise = lerpf(filtered_noise, randf_range(-1.0, 1.0), filter_amount)
		phase += TAU * tone_hz * (1.0 - 0.22 * progress) / SAMPLE_RATE
		var rounded_tone := sin(phase) * 0.78 + sin(phase * 0.5) * 0.22
		var sample := (rounded_tone * (1.0 - grit) + filtered_noise * grit) * envelope * 0.48
		_write_pcm16(bytes, i, sample)
	return _make_pcm16_stream(bytes)

## A quiet, low splash: two rounded droplets and filtered flowing noise.
func _synth_water_cue(duration: float, noise_amount: float) -> AudioStreamWAV:
	var count := int(duration * SAMPLE_RATE)
	var bytes := PackedByteArray()
	bytes.resize(count * 2)
	var filtered_noise := 0.0
	var phase := 0.0
	for i in count:
		var progress := float(i) / float(count - 1)
		var attack := minf(1.0, progress / 0.06)
		var release := minf(1.0, (1.0 - progress) / 0.24)
		var envelope := attack * release * pow(1.0 - progress, 1.7)
		filtered_noise = lerpf(filtered_noise, randf_range(-1.0, 1.0), 0.08)
		phase += TAU * lerpf(310.0, 145.0, progress) / SAMPLE_RATE
		var droplet := sin(phase) + sin(phase * 0.63) * 0.28
		var sample := (droplet * (1.0 - noise_amount) + filtered_noise * noise_amount) * envelope * 0.34
		_write_pcm16(bytes, i, sample)
	return _make_pcm16_stream(bytes)

func _write_pcm16(bytes: PackedByteArray, index: int, sample: float) -> void:
	var encoded := int(roundi(clampf(sample, -1.0, 1.0) * 32767.0))
	if encoded < 0:
		encoded += 65536
	bytes[index * 2] = encoded & 255
	bytes[index * 2 + 1] = (encoded >> 8) & 255

func _make_pcm16_stream(bytes: PackedByteArray) -> AudioStreamWAV:
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = SAMPLE_RATE
	wav.stereo = false
	wav.data = bytes
	return wav
