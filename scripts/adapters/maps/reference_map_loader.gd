## A `map_arena.gd` pinned to the capture profile, for matched-view reference captures:
## the map drawn the way the original's renderer draws it. Generated per-map subclasses
## in the private lane set `map_id`, so the capture tool's `load_into(parent) -> String`
## contract holds without the tool learning about maps.
extends "res://scripts/adapters/maps/map_arena.gd"

## Tools and suites match on "reference_map_..." errors.
const ERROR_PREFIX := "reference_map"


func _init() -> void:
	_use_capture_profile()


## Pinned again because a generated per-map loader defines its own `_init`, and a capture
## on the play profile would fail silently. `collisions_only` is carried only so the
## signatures match; the base reads it only on the play profile.
func load_into(parent: Node3D, collisions_only: bool = false) -> String:
	_use_capture_profile()
	return super(parent, collisions_only)


func _use_capture_profile() -> void:
	profile = MapLoadProfile.CAPTURE
	error_prefix = ERROR_PREFIX
