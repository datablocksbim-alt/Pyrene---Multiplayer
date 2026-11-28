class_name WeaponState
extends RefCounted

## Manages switchable primary/secondary Raider weapons:
## - Slot 1 (&"stitcher"): STITCHER BULLPUP (full-auto, 24 mag / 168 reserve, fast cadence)
## - Slot 2 (&"anvil"):    ANVIL CANNON (heavy semi-auto breacher, 6 mag / 48 reserve, high punch)

signal ammo_changed(mag: int, mag_max: int, reserve: int)
signal weapon_switched(weapon_title: String)
signal reload_started(duration: float)
signal reload_finished()

var active_slot: StringName = &"stitcher"
var weapon_name: String = "1: STITCHER BULLPUP"
var is_automatic: bool = true
var mag_capacity: int = 24
var mag_ammo: int = 24
var reserve_ammo: int = 168
var fire_interval: float = 0.095
var reload_duration: float = 1.60
var base_damage: float = 18.0
var voxel_shot_energy: float = 9.5

var is_reloading: bool = false
var shot_index: int = 0
var _cooldown: float = 0.0
var _reload_remaining: float = 0.0

var _saved_slots: Dictionary = {
	&"stitcher": {"mag": 24, "reserve": 168},
	&"anvil": {"mag": 6, "reserve": 48},
}

func switch_weapon(slot_id: StringName) -> bool:
	if slot_id == active_slot or not _saved_slots.has(slot_id):
		return false
	# Save current slot ammo
	_saved_slots[active_slot] = {"mag": mag_ammo, "reserve": reserve_ammo}
	cancel_reload()

	active_slot = slot_id
	if slot_id == &"anvil":
		weapon_name = "2: ANVIL CANNON"
		is_automatic = false
		mag_capacity = 6
		fire_interval = 0.34
		reload_duration = 1.45
		base_damage = 44.0
		voxel_shot_energy = 16.5
	else:
		weapon_name = "1: STITCHER BULLPUP"
		is_automatic = true
		mag_capacity = 24
		fire_interval = 0.095
		reload_duration = 1.60
		base_damage = 18.0
		voxel_shot_energy = 9.5

	var saved: Dictionary = _saved_slots[slot_id] as Dictionary
	mag_ammo = int(saved["mag"])
	reserve_ammo = int(saved["reserve"])
	_cooldown = 0.12
	weapon_switched.emit(weapon_name)
	ammo_changed.emit(mag_ammo, mag_capacity, reserve_ammo)
	return true

func tick(delta: float) -> void:
	if _cooldown > 0.0:
		_cooldown = maxf(0.0, _cooldown - delta)

	if is_reloading:
		_reload_remaining -= delta
		if _reload_remaining <= 0.0:
			_finish_reload()

func can_fire() -> bool:
	return not is_reloading and _cooldown <= 0.0 and mag_ammo > 0

func can_reload() -> bool:
	return not is_reloading and mag_ammo < mag_capacity and reserve_ammo > 0

func needs_reload_prompt() -> bool:
	var low_thresh: int = 2 if active_slot == &"anvil" else 6
	return not is_reloading and mag_ammo <= low_thresh and reserve_ammo > 0

func reload_progress() -> float:
	if not is_reloading or reload_duration <= 0.001:
		return 0.0
	return clampf(1.0 - (_reload_remaining / reload_duration), 0.0, 1.0)

func start_reload() -> bool:
	if not can_reload():
		return false
	is_reloading = true
	_reload_remaining = reload_duration
	reload_started.emit(reload_duration)
	return true

func cancel_reload() -> void:
	if not is_reloading:
		return
	is_reloading = false
	_reload_remaining = 0.0

func consume_round() -> int:
	if mag_ammo <= 0:
		return shot_index
	mag_ammo -= 1
	_cooldown = fire_interval
	shot_index += 1
	_saved_slots[active_slot] = {"mag": mag_ammo, "reserve": reserve_ammo}
	ammo_changed.emit(mag_ammo, mag_capacity, reserve_ammo)
	return shot_index

func refill_full() -> void:
	is_reloading = false
	_reload_remaining = 0.0
	_cooldown = 0.0
	_saved_slots[&"stitcher"] = {"mag": 24, "reserve": 168}
	_saved_slots[&"anvil"] = {"mag": 6, "reserve": 48}
	var cur: Dictionary = _saved_slots[active_slot] as Dictionary
	mag_ammo = int(cur["mag"])
	reserve_ammo = int(cur["reserve"])
	ammo_changed.emit(mag_ammo, mag_capacity, reserve_ammo)

func sync_authoritative(mag: int, reserve: int, reloading: bool) -> void:
	mag_ammo = clampi(mag, 0, mag_capacity)
	reserve_ammo = maxi(0, reserve)
	is_reloading = reloading
	ammo_changed.emit(mag_ammo, mag_capacity, reserve_ammo)

func _finish_reload() -> void:
	is_reloading = false
	_reload_remaining = 0.0
	var needed: int = mini(mag_capacity - mag_ammo, reserve_ammo)
	mag_ammo += needed
	reserve_ammo -= needed
	_saved_slots[active_slot] = {"mag": mag_ammo, "reserve": reserve_ammo}
	reload_finished.emit()
	ammo_changed.emit(mag_ammo, mag_capacity, reserve_ammo)
