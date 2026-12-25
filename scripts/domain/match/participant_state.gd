## Independent deterministic actor state used by the multi-participant local session.
## AI policy and navigation/follower data stay in gameplay composition.
extends RefCounted

const TargetState = preload("res://scripts/domain/damage/target_state.gd")
const RemingtonState = preload("res://scripts/domain/weapons/remington_state.gd")
const Command = preload("res://scripts/domain/participants/participant_command.gd")
const LoadoutState = preload("res://scripts/domain/loadouts/loadout_state.gd")
const ParticipantWeaponState = preload("res://scripts/domain/loadouts/participant_weapon_state.gd")

var id: String = ""
var is_bot: bool = false
var target: TargetState = TargetState.new()
var weapon: RefCounted = RemingtonState.new()
var loadout: RefCounted = null
var rng: RandomNumberGenerator = RandomNumberGenerator.new()
var rng_seed: int = 0
var sequence: int = -1
var pending_command: RefCounted = null


func _init(participant_id: String = "", participant_is_bot: bool = false, match_seed: int = 0, injected_recipes: Array[Dictionary] = []) -> void:
	initialize(participant_id, participant_is_bot, match_seed, injected_recipes)


func initialize(participant_id: String, participant_is_bot: bool, match_seed: int = 0, injected_recipes: Array[Dictionary] = []) -> void:
	id = participant_id
	is_bot = participant_is_bot
	if not injected_recipes.is_empty():
		loadout = LoadoutState.new(injected_recipes)
		weapon = ParticipantWeaponState.new(loadout)
	reset(match_seed)


func reset(match_seed: int = 0) -> void:
	target.reset()
	if loadout != null:
		loadout.reset()
	else:
		weapon.reset()
	sequence = -1
	pending_command = null
	rng_seed = _seed_for_identity(match_seed, id)
	rng.seed = rng_seed


func reset_life(reset_weapon: bool = true) -> void:
	target.reset()
	if not reset_weapon:
		pending_command = null
		return
	if loadout != null:
		loadout.on_respawn()
	else:
		weapon.reset()
	pending_command = null


func submit_command(command: Variant) -> bool:
	if not command is Command:
		return false
	var validation: Variant = command.call("validation_error")
	if typeof(validation) != TYPE_STRING or not String(validation).is_empty():
		return false
	var requested_sequence: Variant = command.get("sequence")
	if typeof(requested_sequence) != TYPE_INT or int(requested_sequence) <= sequence:
		return false
	var copy: Variant = command.call("duplicate_command")
	# Not validated again: `validation_error` reads only the fields `duplicate_command` copies.
	if not copy is Command or copy.sequence != requested_sequence:
		return false
	pending_command = copy
	sequence = int(requested_sequence)
	return true


func consume_pending_command() -> RefCounted:
	var command: RefCounted = pending_command
	pending_command = null
	return command


static func _seed_for_identity(match_seed: int, participant_id: String) -> int:
	var seed: int = posmod(match_seed, 2147483647)
	for value: int in participant_id.to_utf8_buffer():
		seed = posmod(seed * 31 + value, 2147483647)
	return seed
