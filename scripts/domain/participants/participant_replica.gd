## The complete observer view of one participant for one tick, built fresh each call.
## A feature visible in multiplayer adds a field here, not a key to a host's dictionary.
extends RefCounted

## A codec writes these only for the participant itself.
const OWNER_FIELDS: Array[String] = [
	"health", "ammo", "reserve", "air_remaining_ms", "inventory", "dual",
	"money", "armor", "belt", "aim_poses",
]

## Public first, in declaration order.
const FIELDS: Array[String] = [
	"slot", "id", "life", "alive", "spawned", "vacant", "is_bot", "character_id",
	"position", "velocity", "yaw", "pitch", "crouched", "grounded", "walking",
	"lean", "water_level", "swimming", "ladder", "weapon_id", "instance_id",
	"dual_wield", "reloading", "reload_phase", "reload_progress",
	"gatling_deployed", "gatling_firing", "gatling_placed", "gatling_origin",
	"gatling_yaw",
	"score", "deaths", "death_anim", "death_time_ms",
	"health", "ammo", "reserve", "air_remaining_ms", "inventory", "dual",
	"money", "armor", "belt", "aim_poses",
]

const SCRIPT_PATH: String = "res://scripts/domain/participants/participant_replica.gd"

# Public: every observer sees these.
## Stable for the whole match; -1 when unknown.
var slot: int = -1
var id: String = ""
## Every spawn and slot change increments it, a death does not: a corpse keeps its life, and
## observers treat a new life as a teleport, never a slide.
var life: int = 0
var alive: bool = false
## A body stands in the world, corpse included. Not derivable from `alive`, `life` and
## `vacant`: a player taking over a used slot has a life and no vacancy but no body until the
## session finds them a spawn, which it never does while the match is over or paused.
var spawned: bool = false
## A human slot nobody occupies. It never spawns and takes no turn.
var vacant: bool = false
var is_bot: bool = false
## From `CharacterRoster.character_for_slot`, alike on session and server.
var character_id: String = ""
var position: Vector3 = Vector3.ZERO
var velocity: Vector3 = Vector3.ZERO
var yaw: float = 0.0
var pitch: float = 0.0
var crouched: bool = false
var grounded: bool = false
## The accepted command held walk this tick, not a speed measurement.
var walking: bool = false
## -1 leaning left, +1 leaning right, 0 upright.
var lean: float = 0.0
var water_level: int = 0
var swimming: bool = false
var ladder: bool = false
## Source weapon id (`wp_*`); empty when the player carries none.
var weapon_id: String = ""
var instance_id: String = ""
var dual_wield: bool = false
var reloading: bool = false
var reload_phase: String = ""
var reload_progress: float = 0.0
var gatling_deployed: bool = false
var gatling_firing: bool = false
## A mount never put down and one at the world origin are the same Vector3; the view would
## raise the assembly at the origin.
var gatling_placed: bool = false
var gatling_origin: Vector3 = Vector3.ZERO
var gatling_yaw: float = 0.0
var score: int = 0
var deaths: int = 0
## AnimationConfig BOTH_DEATH_*, BOTH_FALL or BOTH_FALL_BACK, -1 while the player stands. With
## `death_time_ms` a late observer can pose the corpse where its clip has got to.
var death_anim: int = -1
var death_time_ms: int = 0

# Owner only: a codec zeroes these for every observer but the participant.
var health: int = 0
var ammo: int = 0
var reserve: int = 0
var air_remaining_ms: int = 0
var inventory: Dictionary = {}
## Empty unless a pair is equipped.
var dual: Dictionary = {}
var money: int = 0
var armor: int = 0
var belt: int = 0
## The owner's post-recoil authoritative V2 poses, one per equipped hand; observers get bore
## results from shot events instead.
var aim_poses: Array = []
## The same poses as the state behind them, for an owner who solves their own:
## {hand, ads_blend, shot_sequence, revision_digest, life, tick} per hand. A snapshot carries
## this or `aim_poses`, never both; the client chooses at MSG_WORLD_BUILT.
var aim_states: Array = []


static func public_fields() -> Array[String]:
	var result: Array[String] = []
	for field: String in FIELDS:
		if not OWNER_FIELDS.has(field):
			result.append(field)
	return result


func duplicate_replica() -> RefCounted:
	var copy: RefCounted = load(SCRIPT_PATH).new()
	for field: String in FIELDS:
		var value: Variant = get(field)
		copy.set(field, (value as Dictionary).duplicate(true) if value is Dictionary else (value as Array).duplicate(true) if value is Array else value)
	return copy


func clear_owner_fields() -> void:
	var blank: RefCounted = load(SCRIPT_PATH).new()
	for field: String in OWNER_FIELDS:
		set(field, blank.get(field))


func to_dictionary() -> Dictionary:
	var result: Dictionary = {}
	for field: String in FIELDS:
		var value: Variant = get(field)
		result[field] = (value as Dictionary).duplicate(true) if value is Dictionary else (value as Array).duplicate(true) if value is Array else value
	return result


## A missing field keeps its default; a field of the wrong type is refused, not coerced.
static func from_dictionary(data: Dictionary) -> RefCounted:
	var replica: RefCounted = load(SCRIPT_PATH).new()
	for field: String in FIELDS:
		if not data.has(field):
			continue
		var value: Variant = data[field]
		var expected: int = typeof(replica.get(field))
		if typeof(value) == expected:
			replica.set(field, (value as Dictionary).duplicate(true) if value is Dictionary else (value as Array).duplicate(true) if value is Array else value)
		elif expected == TYPE_FLOAT and typeof(value) == TYPE_INT:
			replica.set(field, float(value))
	return replica
