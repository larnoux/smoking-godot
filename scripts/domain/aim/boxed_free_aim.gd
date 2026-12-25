extends RefCounted
## Continuous camera turn and bounded held gun lead. No time-based recentering.

var half_width: float = deg_to_rad(8.0)
var half_height: float = deg_to_rad(5.0)
var lead_ratio: float = 0.5
var weapon_offset: Vector2 = Vector2.ZERO


func advance(turn: Vector2) -> Vector2:
	var wanted: Vector2 = weapon_offset + turn * lead_ratio
	weapon_offset = Vector2(
		clampf(wanted.x, -half_width, half_width),
		clampf(wanted.y, -half_height, half_height)
	)
	return turn


func reset() -> void:
	weapon_offset = Vector2.ZERO
