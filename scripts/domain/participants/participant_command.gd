## One participant's intent for one tick. No Nodes, device polling, clocks or rule state.
extends RefCounted

## A command missing a later field (`lean`, `use_held`, `holdable_held`) is refused, not read
## as upright or unpressed: a leaning client's shots would come from the wrong eye, and a
## missing edge button would read as released every tick.
const SCHEMA_VERSION: int = 5
const MAX_SEQUENCE: int = 9007199254740991 # Exact integer range in JSON double readers.
const MAX_AIM_PITCH: float = 1.45
## A pitch held at the clamp passes through a 32-bit float on every path, and 1.45 rounds up
## to 1.45000004768; compared strictly, a player looking fully up or down would send no valid
## command and stand still.
const AIM_PITCH_TOLERANCE: float = 1.0e-6
const AIM_VANILLA: int = 0
const AIM_V2: int = 1
## Only this mode puts `stock_yaw` and `stock_pitch` in the dictionary, so the other modes'
## schema is unchanged.
const AIM_DYNAMIC: int = 2
## The shipped BoxedFreeAim limits; a larger box is a wire change.
const MAX_GUN_LEAD_YAW: float = PI * 8.0 / 180.0
const MAX_GUN_LEAD_PITCH: float = PI * 5.0 / 180.0
## The widest lead box in `dynamic_aim.json` (ads_bounds_deg 20, height 0.625), so the wire
## never refuses a lead the motion rule makes.
const MAX_DYNAMIC_LEAD_YAW: float = PI * 20.0 / 180.0
const MAX_DYNAMIC_LEAD_PITCH: float = PI * 12.5 / 180.0
## A lead held at the edge is a single-precision component that can round past the double
## edge; this slack keeps the edge inclusive.
const DYNAMIC_LEAD_SLACK: float = 1.0e-6
## A hard bound above any lag the data allows and inside the wire's i16; the tight bound is
## `WeaponAimRuntime.dynamic_stock_limit`.
const MAX_STOCK_ANGLE: float = PI * 30.0 / 180.0
const DYNAMIC_FIELDS: Array[String] = ["stock_yaw", "stock_pitch"]
## Hundredths of a degree, an i16 per axis. The client rounds to it before sending, so it poses
## with the angle its server decodes, to the bit.
const STOCK_WIRE_SCALE: float = 100.0 * 180.0 / PI
const SCRIPT_PATH: String = "res://scripts/domain/participants/participant_command.gd"
const NUMBER_FIELDS: Array[String] = ["move_x", "move_y", "aim_yaw", "aim_pitch", "lean", "gun_lead_yaw", "gun_lead_pitch"]
const BUTTON_FIELDS: Array[String] = [
	"jump_held", "crouch_held", "walk_held",
	"primary_held", "alternate_held", "reload_held", "ads_held", "use_held",
	"holdable_held",
]

var schema_version: int = SCHEMA_VERSION
var sequence: int = 0
var move: Vector2 = Vector2.ZERO # +X right; -Y forward.
var aim_yaw: float = 0.0 # Absolute radians; finite in engine vectors, including accumulated turns.
var aim_pitch: float = 0.0 # Absolute radians; same sign as the camera's X rotation.
var lean: float = 0.0 # -1 leaning left, +1 leaning right, 0 upright.
var aim_mode: int = AIM_VANILLA
var gun_lead: Vector2 = Vector2.ZERO # V2 yaw/pitch radians in the bounded box.
## AIM_DYNAMIC only: the stock inertia angle, yaw/pitch radians.
var stock: Vector2 = Vector2.ZERO
var ads_held: bool = false
var jump_held: bool = false
var crouch_held: bool = false
var walk_held: bool = false
var primary_held: bool = false
var alternate_held: bool = false
var reload_held: bool = false
var use_held: bool = false
## BUTTON_USE_HOLDABLE: the scope on and off the Sharps (bg_pmove.c:2684-2707).
var holdable_held: bool = false


func validation_error() -> String:
	return dictionary_validation_error(to_dictionary())


func duplicate_command() -> RefCounted:
	var copy: RefCounted = get_script().new()
	copy.schema_version = schema_version
	copy.sequence = sequence
	copy.move = move
	copy.aim_yaw = aim_yaw
	copy.aim_pitch = aim_pitch
	copy.lean = lean
	copy.aim_mode = aim_mode
	copy.gun_lead = gun_lead
	copy.stock = stock
	copy.ads_held = ads_held
	copy.jump_held = jump_held
	copy.crouch_held = crouch_held
	copy.walk_held = walk_held
	copy.primary_held = primary_held
	copy.alternate_held = alternate_held
	copy.reload_held = reload_held
	copy.use_held = use_held
	copy.holdable_held = holdable_held
	return copy


func to_dictionary() -> Dictionary:
	var data := _base_dictionary()
	if aim_mode == AIM_DYNAMIC:
		data["stock_yaw"] = stock.x
		data["stock_pitch"] = stock.y
	return data


func _base_dictionary() -> Dictionary:
	return {
		"schema_version": schema_version,
		"sequence": sequence,
		"move_x": move.x,
		"move_y": move.y,
		"aim_yaw": aim_yaw,
		"aim_pitch": aim_pitch,
		"lean": lean,
		"aim_mode": aim_mode,
		"gun_lead_yaw": gun_lead.x,
		"gun_lead_pitch": gun_lead.y,
		"ads_held": ads_held,
		"jump_held": jump_held,
		"crouch_held": crouch_held,
		"walk_held": walk_held,
		"primary_held": primary_held,
		"alternate_held": alternate_held,
		"reload_held": reload_held,
		"use_held": use_held,
		"holdable_held": holdable_held,
	}


## Reject malformed dictionaries atomically instead of coercing partial commands.
## JSON numbers are accepted as floats only when integer fields remain exact.
static func from_dictionary(data: Dictionary) -> RefCounted:
	if not dictionary_validation_error(data).is_empty():
		return null
	var command: RefCounted = load(SCRIPT_PATH).new()
	command.schema_version = int(data["schema_version"])
	command.sequence = int(data["sequence"])
	command.move = Vector2(float(data["move_x"]), float(data["move_y"]))
	command.aim_yaw = float(data["aim_yaw"])
	command.aim_pitch = float(data["aim_pitch"])
	command.lean = float(data["lean"])
	command.aim_mode = int(data["aim_mode"])
	command.gun_lead = Vector2(float(data["gun_lead_yaw"]), float(data["gun_lead_pitch"]))
	if command.aim_mode == AIM_DYNAMIC:
		command.stock = Vector2(float(data["stock_yaw"]), float(data["stock_pitch"]))
	command.ads_held = data["ads_held"]
	command.jump_held = data["jump_held"]
	command.crouch_held = data["crouch_held"]
	command.walk_held = data["walk_held"]
	command.primary_held = data["primary_held"]
	command.alternate_held = data["alternate_held"]
	command.reload_held = data["reload_held"]
	command.use_held = data["use_held"]
	command.holdable_held = data["holdable_held"]
	return command


static func dictionary_validation_error(data: Dictionary) -> String:
	# Exactly these fields: extra fields cannot inject rule authority.
	var expected_fields: Array[String] = ["schema_version", "sequence", "aim_mode"]
	expected_fields.append_array(NUMBER_FIELDS)
	expected_fields.append_array(BUTTON_FIELDS)
	var dynamic: bool = _is_exact_integer(data.get("aim_mode", null), AIM_DYNAMIC, AIM_DYNAMIC)
	if dynamic:
		expected_fields.append_array(DYNAMIC_FIELDS)
	for key: Variant in data:
		if typeof(key) != TYPE_STRING or not expected_fields.has(key):
			return "unknown_field"
	for key: String in expected_fields:
		if not data.has(key):
			return "missing_field:%s" % key
	if not _is_exact_integer(data["schema_version"], SCHEMA_VERSION, SCHEMA_VERSION):
		return "unsupported_schema_version"
	if not _is_exact_integer(data["sequence"], 0, MAX_SEQUENCE):
		return "invalid_sequence"
	if not _is_exact_integer(data["aim_mode"], AIM_VANILLA, AIM_DYNAMIC):
		return "invalid_aim_mode"
	for key: String in NUMBER_FIELDS:
		if not _is_finite_number(data[key]):
			return "invalid_number:%s" % key
	if dynamic:
		for key: String in DYNAMIC_FIELDS:
			if not _is_finite_number(data[key]) or not Vector2(float(data[key]), 0.0).is_finite():
				return "invalid_number:%s" % key
			if absf(float(data[key])) > MAX_STOCK_ANGLE:
				return "stock_out_of_range"
	# GDScript scalars may be wider than engine vector/rotation components. Reject
	# overflow at that boundary before an otherwise finite yaw poisons transforms.
	if not Vector2(float(data["aim_yaw"]), 0.0).is_finite():
		return "yaw_out_of_range"
	if absf(float(data["move_x"])) > 1.0 or absf(float(data["move_y"])) > 1.0:
		return "move_out_of_range"
	if pitch_out_of_range(float(data["aim_pitch"])):
		return "pitch_out_of_range"
	if absf(float(data["lean"])) > 1.0:
		return "lean_out_of_range"
	var mode: int = int(data["aim_mode"])
	if absf(float(data["gun_lead_yaw"])) > lead_limit_yaw(mode) or absf(float(data["gun_lead_pitch"])) > lead_limit_pitch(mode):
		return "gun_lead_out_of_range"
	if int(data["aim_mode"]) == AIM_VANILLA and (float(data["gun_lead_yaw"]) != 0.0 or float(data["gun_lead_pitch"]) != 0.0):
		return "vanilla_gun_lead"
	for key: String in BUTTON_FIELDS:
		if typeof(data[key]) != TYPE_BOOL:
			return "invalid_button:%s" % key
	return ""


## A stock angle as the decoder will read it back.
static func wire_stock(stock_angle: Vector2) -> Vector2:
	# Divided as doubles before the Vector2 stores them, as `from_dictionary` does: same bits.
	return Vector2(float(wire_stock_units(stock_angle.x)) / STOCK_WIRE_SCALE, float(wire_stock_units(stock_angle.y)) / STOCK_WIRE_SCALE)


static func wire_stock_units(radians: float) -> int:
	if not is_finite(radians):
		return 0
	return clampi(int(roundf(radians * STOCK_WIRE_SCALE)), -32767, 32767)


## A float, not a Vector2 component: the edge rounded to single precision can sit below the
## double bound and refuse an inclusive edge.
static func lead_limit_yaw(mode: int) -> float:
	return MAX_DYNAMIC_LEAD_YAW + DYNAMIC_LEAD_SLACK if mode == AIM_DYNAMIC else MAX_GUN_LEAD_YAW


static func lead_limit_pitch(mode: int) -> float:
	return MAX_DYNAMIC_LEAD_PITCH + DYNAMIC_LEAD_SLACK if mode == AIM_DYNAMIC else MAX_GUN_LEAD_PITCH


## Every validator asks this, never `absf(pitch) > MAX_AIM_PITCH`, which refuses the clamp's
## own value.
static func pitch_out_of_range(pitch: float) -> bool:
	return absf(pitch) > MAX_AIM_PITCH + AIM_PITCH_TOLERANCE


static func _is_finite_number(value: Variant) -> bool:
	return (typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT) and is_finite(float(value))


static func _is_exact_integer(value: Variant, minimum: int, maximum: int) -> bool:
	if not _is_finite_number(value):
		return false
	var numeric: float = float(value)
	return numeric >= float(minimum) and numeric <= float(maximum) and numeric == floorf(numeric)
