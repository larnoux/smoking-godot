extends RefCounted
## Provisional local tuning. These presets never alter weapon or movement rules.

const IDS: Array[String] = ["easy", "normal", "hard"]
var id: String = "normal"
var reaction_ms: int = 350
## Additional delay after reaction before a bot may press the trigger.
var aim_time_ms: int = 0
## Minimum time between trigger press attempts. Weapon cooldown remains authoritative.
var shot_interval_ms: int = 0
## Radians per second. Human-like for every difficulty: the handicap lives in the aim error and the tracking lag, not
## in how slowly the bot can turn.
var yaw_rate: float = 4.0
var pitch_rate: float = 3.0
var aim_error: float = 0.025
var memory_ms: int = 10000
var search_ms: int = 2500
## Above 1.0 a Set shot's aim error narrows more slowly. A stance multiplies it into its own `settle_ms`.
var settle_scale: float = 1.0
## The first trigger of each engagement is a deliberate near miss off the target's body
## (`FightStance.first_shot_offset`). It never hits through the aim error.
var first_shot_miss: bool = false
## Perception lag: how long ago the target was where the bot aims. A mover is hard because the bot aims at the past.
var track_lag_ms: int = 120
## The fraction of that lag the bot leads back at the target's windowed mean velocity: 0 aims at the past, 1 at the
## present. The decision-to-shot latency is led on top, the same for every difficulty (`latency_lead`).
var track_lead: float = 0.6
## Rad/s while searching or walking a route. 0.0 means the per-id table in `Steering.search_yaw_rate`, which every
## preset keeps; a stance session sets them to the fight rates (`search_with_fight_rates`).
var search_yaw_rate: float = 0.0
var search_pitch_rate: float = 0.0
## The turn flick (`Steering.flick_rate`). A scale of 0 is off, and every preset keeps it off so the stream without
## stances is unchanged; a stance session turns it on from the stance table (`search_with_fight_rates`).
var turn_flick_scale: float = 0.0
var turn_flick_from_rad: float = 0.0
var turn_flick_full_rad: float = 0.0

## Makes searching and route walking turn at the fight rates as now set (call it after any override of them). Given
## the stance table, also turns the flick on from its `turn_flick_*` globals; a bare call leaves the flick off.
func search_with_fight_rates(table: RefCounted = null) -> void:
	search_yaw_rate = yaw_rate
	search_pitch_rate = pitch_rate
	if table != null:
		turn_flick_scale = table.turn_flick_scale()
		turn_flick_from_rad = table.turn_flick_from_rad()
		turn_flick_full_rad = table.turn_flick_full_rad()


static func preset(name: String) -> RefCounted:
	if not IDS.has(name):
		return null
	var value: RefCounted = load("res://scripts/domain/ai/bot_difficulty.gd").new()
	value.id = name
	if name == "easy":
		value.reaction_ms = 1200
		value.aim_time_ms = 800
		value.shot_interval_ms = 1400
		value.yaw_rate = 2.5
		value.pitch_rate = 2.0
		value.aim_error = 0.09
		value.settle_scale = 1.6
		value.first_shot_miss = true
		value.track_lag_ms = 250
		value.track_lead = 0.3
	elif name == "hard":
		value.reaction_ms = 180
		value.yaw_rate = 6.0
		value.pitch_rate = 5.0
		value.aim_error = 0.008
		value.settle_scale = 0.7
		value.track_lag_ms = 50
		value.track_lead = 0.9
	return value
