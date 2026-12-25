extends "res://scripts/adapters/movement/player_body.gd"
## Only playable hosts need command-driven sight motion. Map spawn probes use
## the base body so view changes cannot invalidate baked collision data.

var _iron_sight_motion := preload("res://scripts/domain/aim/iron_sight_motion.gd").new()


func reset_player(spawn: Vector3) -> void:
	super.reset_player(spawn)
	_iron_sight_motion.reset()


func advance_command(command: RefCounted, delta: float) -> void:
	super.advance_command(command, delta)
	# The movement step clears its split scratch state on completion.
	var split_steps: int = _split.steps_for(_original_rules, int(command.sequence), delta)
	_iron_sight_motion.advance(int(command.sequence), delta, split_steps, _split.step_msec, velocity,
		_state.grounded, _ladder.active, not (command.move as Vector2).is_zero_approx(),
		_state.crouched, bool(command.walk_held), _state.water_level, _last_land_delta)


## Last movement-command sample; never driven by the presentation bob setting.
func iron_sight_motion() -> Dictionary:
	var result: Dictionary = _iron_sight_motion.sample.duplicate(true)
	if not result.is_empty():
		# Use command angles directly. Rebuilding them from the scene tree
		# reintroduces tiny body-physics differences into the eye-space solve.
		result.eye_basis = Basis.from_euler(Vector3(_pitch, _yaw, 0.0))
	return result


func iron_sight_motion_snapshot() -> Dictionary:
	return _iron_sight_motion.snapshot()


func restore_iron_sight_motion(state: Dictionary) -> void:
	_iron_sight_motion.restore(state)
