## Serializable player intent at the adapter/domain boundary. The values are semantic,
## not a translation of the legacy usercmd axes.
extends RefCounted


var move: Vector2 = Vector2.ZERO
var jump_held: bool = false
var crouch_held: bool = false
var walk_held: bool = false
## Held lean: -1 left, +1 right, 0 upright, which a host without leaning leaves alone.
var lean: float = 0.0
var reload_active: bool = false
var sequence: int = 0


## Copies without allocating: the tick copies a command per actor, and the allocation
## costs more than the copy.
func copy_from(other: RefCounted) -> void:
	move = other.move
	jump_held = other.jump_held
	crouch_held = other.crouch_held
	walk_held = other.walk_held
	lean = other.lean
	reload_active = other.reload_active
	sequence = other.sequence


func duplicate_command() -> RefCounted:
	var copy := preload("res://scripts/domain/movement/movement_command.gd").new()
	copy.move = move
	copy.jump_held = jump_held
	copy.crouch_held = crouch_held
	copy.walk_held = walk_held
	copy.lean = lean
	copy.reload_active = reload_active
	copy.sequence = sequence
	return copy


func to_dictionary() -> Dictionary:
	return {
		"move_x": move.x,
		"move_y": move.y,
		"jump_held": jump_held,
		"crouch_held": crouch_held,
		"walk_held": walk_held,
		"lean": lean,
		"reload_active": reload_active,
		"sequence": sequence,
	}
