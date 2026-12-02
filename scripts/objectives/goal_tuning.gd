class_name GoalTuning
extends Resource

## Central tuning resource for Pyrene 20-Minute Terminal Cycles, Egg Tiers, Respawn, and Scoring.
## No magic numbers in gameplay scripts; load res://data/goal_tuning.tres.

@export_group("Match & Terminal Cycle")
@export var match_duration_sec: float = 1200.0
@export var cycle_length_sec: float = 300.0
@export var placement_time_sec: float = 120.0
@export var activation_time_sec: float = 180.0
@export var red_phase_time_sec: float = 30.0
@export var final_cycle_start_sec: float = 900.0
@export var final_phase_elapsed_sec: float = 1020.0
@export var final_phase_multiplier: float = 2.0
@export var capture_channel_sec: float = 5.0
@export var terminal_noise_radius: float = 38.0
@export var terminal_noise_interval_sec: float = 5.0

@export_group("Egg Tiers & Spawning")
@export var eggs_per_cycle: int = 4
@export var white_eggs_per_cycle: int = 2
@export var blue_eggs_per_cycle: int = 1
@export var gold_eggs_per_cycle: int = 1
@export var egg_value_white: int = 50
@export var egg_value_blue: int = 100
@export var egg_value_gold: int = 250
@export var egg_pulse_speed_white: float = 1.6
@export var egg_pulse_speed_blue: float = 3.2
@export var egg_pulse_speed_gold: float = 5.6
@export var gold_risky_spot_weight: float = 4.0
@export var gold_normal_spot_weight: float = 1.0
@export var final_cycle_egg_radius: float = 30.0
@export var egg_heat_start: float = 100.0
@export var egg_heat_cap: float = 100.0
@export var egg_heat_growth_sec: float = 0.0
@export var loose_egg_lifetime_sec: float = 20.0
@export var carrier_drone_damage_multiplier: float = 0.5

@export_group("Respawn & Spawn Ring")
@export var respawn_start_sec: float = 10.0
@export var respawn_mid_sec: float = 15.0
@export var respawn_cutoff_elapsed_sec: float = 1020.0
@export var spawn_protection_sec: float = 3.0
@export var spawn_ring_inner_radius: float = 18.0
@export var spawn_ring_outer_radius: float = 26.0

@export_group("Scoring & Bounties")
@export var bounty_share: float = 0.25
@export var boss_damage_health_chunk: float = 50.0
@export var boss_damage_points_per_chunk: int = 0
@export var boss_damage_cap_per_player: int = 0
@export var smoke_escape_bonus: int = 0

@export_group("Legacy Cashout (Removed in Step 4)")
@export var relocation_interval_sec: float = 300.0
@export var goal_relocation_times_sec: PackedFloat32Array = PackedFloat32Array([300.0, 600.0, 900.0])
@export var relocation_warning_sec: float = 30.0
@export var egg_respawn_delay_sec: float = 10.0
@export var cashout_duration_sec: float = 60.0
@export var double_jeopardy_timer_sec: float = 30.0
@export var deliverer_share: float = 0.20
@export var holder_share: float = 0.80
@export var cashout_noise_radius: float = 38.0
@export var cashout_noise_interval_sec: float = 5.0
