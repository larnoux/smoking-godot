extends "res://scripts/adapters/maps/navgraph_navigation.gd"

const MAX_SAMPLES := 131072

var _samples: Dictionary[Vector3, float] = {}
var _static_pass := true


func finish_static_pass() -> void:
	_static_pass = false
	_samples.clear()


func _walk_sample_floor(point: Vector3, previous_floor: float, ignore_dynamic: bool, pressed: bool = false) -> float:
	if not _static_pass or ignore_dynamic or pressed:
		return super._walk_sample_floor(point, previous_floor, ignore_dynamic, pressed)
	var floor_y: float = _samples.get(point, NAN)
	if is_nan(floor_y):
		floor_y = super._walk_sample_floor(point, NAN, false)
		if _samples.size() >= MAX_SAMPLES:
			_samples.clear()
		_samples[point] = floor_y
	if is_finite(previous_floor) and floor_y - previous_floor > max_step_y:
		return INF
	return floor_y
