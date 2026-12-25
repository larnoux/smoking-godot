extends RefCounted
## One death as the server decided it; every observer, late joiners included, builds the
## same presentation from it. Positions are in the port's world space, like a replica's
## `position`; the caller converts DeathAnimRule's source-space fall-off target.
## `to_wire()` is flat, so it merges into the `death` event at top level; the codec swaps
## `victim_id` and `killer_id` for slots and back (ACTOR_ID_KEYS).

const CAUSE_SHOT := 0
const CAUSE_MELEE := 1
const CAUSE_PROJECTILE := 2
const CAUSE_HURT := 3
const CAUSE_FALL := 4
const CAUSE_SUICIDE := 5
const CAUSE_DROWN := 6
const CAUSE_WORLD := 7
const CAUSE_NAMES: PackedStringArray = ["shot", "melee", "projectile", "hurt", "fall", "suicide", "drown", "world"]

## Of the killing blow relative to the victim (G_LocationDamage).
const DIRECTION_NONE := 0
const DIRECTION_FRONT := 1
const DIRECTION_BACK := 2

## `falloff`: none, BOTH_FALL (slides forward), BOTH_FALL_BACK (slides back).
const FALLOFF_NONE := 0
const FALLOFF_FORWARD := 1
const FALLOFF_BACK := -1

const SCRIPT_PATH := "res://scripts/domain/death/death_record.gd"

var victim_id: String = ""
## Empty for the world.
var killer_id: String = ""
var cause: int = CAUSE_WORLD
## Canonical `wp_*` id, empty when no weapon did it.
var weapon_id: String = ""
## -1 when not located.
var hit_location: int = -1
var direction: int = DIRECTION_NONE
## BOTH_DEATH_*, BOTH_FALL or BOTH_FALL_BACK.
var death_anim: int = 0
var time_ms: int = 0
var position: Vector3 = Vector3.ZERO
var yaw: float = 0.0
var falloff: int = FALLOFF_NONE
## Meaningless when `falloff` is none.
var falloff_target: Vector3 = Vector3.ZERO
## m/s, world space, at death: the killing shot's push included, which the source's body
## keeps under PM_DEAD. Not on the wire, so a network client's corpses fall straight down.
var velocity: Vector3 = Vector3.ZERO
## The standing body a medalled Duel winner leaves when they leave their session
## (`CopyToBodyQue` with `specwatch`, g_client.c:793, :836-838): idle pose, their living box,
## not the dead player's flattened one (g_client.c:843-846, g_combat.c:884).
## Clip, location and fall-off mean nothing for it. On the wire only when true.
var standing: bool = false


func has_falloff() -> bool:
	return falloff != FALLOFF_NONE


func to_wire() -> Dictionary:
	var wire := {
		"victim_id": victim_id,
		"killer_id": killer_id,
		"cause": cause,
		"weapon_id": weapon_id,
		"hit_loc": hit_location,
		"hit_dir": direction,
		"death_anim": death_anim,
		"time_ms": time_ms,
		"origin": position,
		"yaw": yaw,
	}
	if falloff != FALLOFF_NONE:
		wire["falloff"] = falloff
		wire["falloff_to"] = falloff_target
	if standing:
		wire["standing"] = true
	return wire


## Null when a required field is missing or mistyped. The ids may still be slot ints.
static func from_wire(wire: Dictionary) -> RefCounted:
	for key: String in ["cause", "hit_loc", "hit_dir", "death_anim", "time_ms"]:
		if not wire.get(key) is int:
			return null
	if not wire.get("origin") is Vector3:
		return null
	var yaw_value: Variant = wire.get("yaw")
	if not (yaw_value is float or yaw_value is int):
		return null
	var record: RefCounted = load(SCRIPT_PATH).new()
	record.victim_id = _id_text(wire.get("victim_id"))
	record.killer_id = _id_text(wire.get("killer_id"))
	record.cause = int(wire["cause"])
	record.weapon_id = str(wire.get("weapon_id", ""))
	record.hit_location = int(wire["hit_loc"])
	record.direction = int(wire["hit_dir"])
	record.death_anim = int(wire["death_anim"])
	record.time_ms = int(wire["time_ms"])
	record.position = wire["origin"]
	record.yaw = float(yaw_value)
	record.standing = wire.get("standing", false) == true
	var falloff_value: Variant = wire.get("falloff", FALLOFF_NONE)
	if falloff_value is int and int(falloff_value) != FALLOFF_NONE:
		var target: Variant = wire.get("falloff_to")
		if not target is Vector3:
			return null
		record.falloff = signi(int(falloff_value))
		record.falloff_target = target
	return record


func duplicate_record() -> RefCounted:
	return from_wire(to_wire())


static func _id_text(value: Variant) -> String:
	if value == null:
		return ""
	if value is int:
		return "" if int(value) < 0 else str(value)
	return str(value)
