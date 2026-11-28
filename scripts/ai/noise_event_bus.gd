class_name NoiseEventBus
extends Node

## Authoritative spatial acoustic bus for sound-sensitive stealth & drone escalation.
## Noise Tiers:
## - Tier 1 (Walking):                   ~13m radius -> Triggers Drone Alert Level 1 (Investigate/Search)
## - Tier 2 (Sprint / Door / Dodge):     ~22m radius -> Triggers Drone Alert Level 2 (Armed Search & Ready)
## - Tier 3 (Gunfire / Explosion / Hit): ~34m radius -> Triggers Drone Alert Level 3 (Hostile Destroy)

signal noise_emitted(origin: Vector3, radius: float, tier: int, source_peer: int, tag: StringName)

const TIER_WALK: int = 1
const TIER_MOVEMENT_LOUD: int = 2
const TIER_COMBAT_LETHAL: int = 3

const RADIUS_CROUCH_STEP: float = 3.2
const RADIUS_WALK_STEP: float = 13.5
const RADIUS_SPRINT_STEP: float = 22.0
const RADIUS_DOOR_BREACH: float = 24.0
const RADIUS_GUNSHOT: float = 34.0
const RADIUS_EXPLOSION: float = 40.0

var last_local_noise_ratio: float = 0.0
var last_local_noise_tag: String = "SILENT"
var silent_duration_sec: float = 0.0

func _process(delta: float) -> void:
	silent_duration_sec += delta
	last_local_noise_ratio = move_toward(last_local_noise_ratio, 0.0, delta * 1.35)
	if last_local_noise_ratio <= 0.02:
		last_local_noise_tag = "SILENT"

func emit_noise(
	origin: Vector3,
	radius: float,
	tier: int,
	source_peer: int = 1,
	tag: StringName = &"step"
) -> void:
	silent_duration_sec = 0.0
	var ratio: float = clampf(radius / RADIUS_GUNSHOT, 0.08, 1.0)
	if ratio >= last_local_noise_ratio:
		last_local_noise_ratio = ratio
		last_local_noise_tag = String(tag).to_upper()

	if not multiplayer.has_multiplayer_peer() or multiplayer.is_server():
		noise_emitted.emit(origin, radius, tier, source_peer, tag)
	else:
		_rpc_report_noise.rpc_id(1, origin, radius, tier, String(tag))

@rpc("any_peer", "call_remote", "unreliable_ordered")
func _rpc_report_noise(origin: Vector3, radius: float, tier: int, tag_str: String) -> void:
	if not multiplayer.is_server():
		return
	var sender: int = multiplayer.get_remote_sender_id()
	var clamped_r: float = clampf(radius, 0.0, RADIUS_EXPLOSION)
	var clamped_t: int = clampi(tier, 1, 3)
	noise_emitted.emit(origin, clamped_r, clamped_t, sender, StringName(tag_str))
