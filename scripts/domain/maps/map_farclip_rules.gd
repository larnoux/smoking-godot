# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed portions retain notices from the Smokin' Guns 1.1 sources named below:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2005-2010 Smokin' Guns (far clipping and map LOD by Joe Kari)
extends RefCounted
## What `func_static`'s `farclip`, `closeclip` and `lod` keys do: the server's reading of
## them and the client's test, without a node, in Q3 source units. A map pairs a detailed
## `farclip` model with a plain `closeclip` one; the original draws one of each pair.
## `parse` is `SP_func_static` (g_mover.c:2398-2493) as the client holds its fields after
## the wire; `is_hidden` is `CG_Mover` (cg_ents.c:916-973). The quirks kept
## (8-bit wrap, truncating `abs`, the X/Y ellipse formula) are in the design document.

## The shipped defaults of cg_main.c:458-462; the port has no setting for them.
const CG_FARCLIP: int = 1
const CG_FARCLIP_VALUE: float = 1.0
const CG_FARCLIP_ZOOM_VALUE: float = 3.0
const CG_MAP_LOD: int = 2

## `farclip_t` (bg_public.h:234-260). The order is the tester table's
## (cg_sg_utils.c:2214-2240) and is also the numbering `s.powerups` carries.
enum Kind {
	NONE, ALWAYS, SPHERE, ELLIPSE_X, ELLIPSE_Y, ELLIPSE_Z, CYLINDER_X, CYLINDER_Y, CYLINDER_Z,
	CUBE, BOX_X, BOX_Y, BOX_Z, CONE_X, CONE_Y, CONE_Z, PYRAMID_X, PYRAMID_Y, PYRAMID_Z,
	CIRCLE_INFINITE_X, CIRCLE_INFINITE_Y, CIRCLE_INFINITE_Z,
	SQUARE_INFINITE_X, SQUARE_INFINITE_Y, SQUARE_INFINITE_Z,
}

## The words `SP_func_static` compares with `Q_stricmp`, by `Kind` (g_mover.c:2405-2429).
const WORDS: PackedStringArray = [
	"none", "always", "sphere", "ellipse_x", "ellipse_y", "ellipse_z", "cylinder_x", "cylinder_y",
	"cylinder_z", "cube", "box_x", "box_y", "box_z", "cone_x", "cone_y", "cone_z", "pyramid_x",
	"pyramid_y", "pyramid_z", "circle_infinite_x", "circle_infinite_y", "circle_infinite_z",
	"square_infinite_x", "square_infinite_y", "square_infinite_z",
]

## `CG_Farclip_Tester_Table_Size` (cg_sg_utils.c:2242).
const TABLE_SIZE: int = 25

## `s.powerups` (bg_public.h:262-271): the low 7 bits are the type, bit 7 marks a close clip,
## bits 8-9 are the LOD value, bit 10 says there is a LOD and bit 11 that it is a minimum.
const TYPE_MASK: int = 127
const CLOSECLIP_BINARY_MASK: int = 0x80
const MAPLOD_BINARY_MASK: int = 0x400
const MAPLOD_GTE_BINARY_MASK: int = 0x800
## msg.c:848 writes `powerups` in `MAX_POWERUPS` bits, 13 for the mod (q_shared.h:1133-1135).
const POWERUPS_MASK: int = (1 << 13) - 1
## msg.c:832, 834: `torsoAnim` and `legsAnim` are 8 bits.
const ANIM_MASK: int = 255


## `[powerups, legsAnim, torsoAnim]` after the wire, or empty when there is no clip type
## and no LOD.
static func parse(fields: Dictionary) -> PackedInt32Array:
	var legs := 0
	var torso := 0
	# `char tmp_char[32]` is shared by the three sscanf calls (g_mover.c:2360).
	var word := ""
	var powerups: int = Kind.NONE
	var scanned := _scan(_spawn_string(fields, "farclip", "none"), 31, legs, torso, word)
	word = str(scanned[0])
	legs = int(scanned[1])
	torso = int(scanned[2])
	powerups = _kind_of(word)
	# farclip has priority over closeclip; the second is tried only without a first
	# (g_mover.c:2433-2435). Its sscanf starts from what the first left in the two ints.
	if powerups == Kind.NONE:
		scanned = _scan(_spawn_string(fields, "closeclip", "none"), 31, legs, torso, word)
		word = str(scanned[0])
		legs = int(scanned[1])
		torso = int(scanned[2])
		powerups = _kind_of(word)
		if powerups != Kind.NONE:
			powerups |= CLOSECLIP_BINARY_MASK
	if powerups != Kind.NONE:
		# Rounded to a multiple of 64, at least 1 (g_mover.c:2470-2479); C division
		# truncates toward zero.
		legs = maxi(1, _c_div(legs + 32, 64))
		torso = maxi(1, _c_div(torso + 32, 64))
	# `sscanf(value, "%5s %i", tmp_char, &tmp_int)` (g_mover.c:2486-2490).
	scanned = _scan(_spawn_string(fields, "lod", "none"), 5, 0, 0, word)
	var lod_word := str(scanned[0]).to_lower()
	var lod_value := int(scanned[1])
	if lod_word == "min":
		powerups |= MAPLOD_BINARY_MASK | MAPLOD_GTE_BINARY_MASK | ((lod_value & 3) << 8)
	elif lod_word == "max":
		powerups |= MAPLOD_BINARY_MASK | ((lod_value & 3) << 8)
	powerups &= POWERUPS_MASK
	if powerups & (TYPE_MASK | MAPLOD_BINARY_MASK) == 0:
		return PackedInt32Array()
	return PackedInt32Array([powerups, legs & ANIM_MASK, torso & ANIM_MASK])


## Whether `CG_Mover` draws nothing for this entity from `eye`, source units. `origin` is
## `s.origin`: the `origin` key or the world origin, not the model's centre
## (g_spawn.c:96, 535-536; g_mover.c:2368).
static func is_hidden(powerups: int, legs: int, torso: int, origin: Vector3, eye: Vector3,
		zoomed: bool, map_lod: int = CG_MAP_LOD, farclip: int = CG_FARCLIP) -> bool:
	var farclip_type := powerups & TYPE_MASK
	var invert_clip := powerups & CLOSECLIP_BINARY_MASK
	var farclip_dist := float(legs << 6)
	var farclip_alt_dist := float(torso << 6)
	if farclip == 0 or farclip_dist < 1.0:
		farclip_type = Kind.NONE
	else:
		var farclip_factor := CG_FARCLIP_ZOOM_VALUE if zoomed else CG_FARCLIP_VALUE
		if farclip_factor < 1.0:
			farclip_factor = 1.0
		farclip_dist *= farclip_factor
		farclip_alt_dist *= farclip_factor
	# The LOD is tested before the clip (cg_ents.c:957-963).
	if powerups & MAPLOD_BINARY_MASK:
		var object_lod := (powerups >> 8) & 3
		if powerups & MAPLOD_GTE_BINARY_MASK:
			if map_lod < object_lod:
				return true
		elif map_lod > object_lod:
			return true
	if farclip_type + invert_clip > Kind.NONE and farclip_type < TABLE_SIZE:
		var clipped := tester(farclip_type, origin, eye, farclip_dist, farclip_alt_dist)
		if invert_clip == 0:
			return clipped
		return not clipped
	return false


## `CG_Farclip_Tester[type]` (cg_sg_utils.c:1995-2240): whether the entity is outside its clip.
static func tester(type: int, entity: Vector3, camera: Vector3, farclip_dist: float,
		farclip_alt_dist: float) -> bool:
	var dx := entity.x - camera.x
	var dy := entity.y - camera.y
	var dz := entity.z - camera.z
	var dist_squared := farclip_dist * farclip_dist
	match type:
		Kind.NONE:
			return false
		Kind.ALWAYS:
			return true
		Kind.SPHERE:
			return dx * dx + dy * dy + dz * dz > dist_squared
		Kind.CUBE:
			return _abs(dx) > farclip_dist or _abs(dy) > farclip_dist or _abs(dz) > farclip_dist
		Kind.ELLIPSE_Z:
			if farclip_alt_dist < 1.0 or farclip_dist < 1.0:
				return true
			dz = dz * farclip_dist / farclip_alt_dist
			return dx * dx + dy * dy + dz * dz > dist_squared
		Kind.CYLINDER_Z:
			if _abs(dz) > farclip_alt_dist:
				return true
			return dx * dx + dy * dy > dist_squared
		Kind.BOX_Z:
			return _abs(dx) > farclip_dist or _abs(dy) > farclip_dist or _abs(dz) > farclip_alt_dist
		Kind.CIRCLE_INFINITE_Z:
			return dx * dx + dy * dy > dist_squared
		Kind.SQUARE_INFINITE_Z:
			return _abs(dx) > farclip_dist or _abs(dy) > farclip_dist
		Kind.CONE_Z:
			var cone_z := _abs(dz) * farclip_alt_dist / farclip_dist + farclip_dist
			return dx * dx + dy * dy > cone_z * cone_z
		Kind.PYRAMID_Z:
			var pyramid_z := _abs(dz) * farclip_alt_dist / farclip_dist + farclip_dist
			return _abs(dx) > pyramid_z or _abs(dy) > pyramid_z
		Kind.ELLIPSE_X:
			if farclip_alt_dist < 1.0 or farclip_dist < 1.0:
				return true
			# `entite[0] - camera[0] * dist / alt`: the eye alone is scaled (cg_sg_utils.c:2089).
			dx = entity.x - camera.x * farclip_dist / farclip_alt_dist
			return dx * dx + dy * dy + dz * dz > dist_squared
		Kind.CYLINDER_X:
			if _abs(dx) > farclip_alt_dist:
				return true
			return dy * dy + dz * dz > dist_squared
		Kind.BOX_X:
			return _abs(dx) > farclip_alt_dist or _abs(dy) > farclip_dist or _abs(dz) > farclip_dist
		Kind.CIRCLE_INFINITE_X:
			return dy * dy + dz * dz > dist_squared
		Kind.SQUARE_INFINITE_X:
			return _abs(dy) > farclip_dist or _abs(dz) > farclip_dist
		Kind.CONE_X:
			var cone_x := _abs(dx) * farclip_alt_dist / farclip_dist + farclip_dist
			return dy * dy + dz * dz > cone_x * cone_x
		Kind.PYRAMID_X:
			var pyramid_x := _abs(dx) * farclip_alt_dist / farclip_dist + farclip_dist
			return _abs(dy) > pyramid_x or _abs(dz) > pyramid_x
		Kind.ELLIPSE_Y:
			if farclip_alt_dist < 1.0 or farclip_dist < 1.0:
				return true
			# As the X one: `entite[1] - camera[1] * dist / alt` (cg_sg_utils.c:2155).
			dy = entity.y - camera.y * farclip_dist / farclip_alt_dist
			return dx * dx + dy * dy + dz * dz > dist_squared
		Kind.CYLINDER_Y:
			if _abs(dy) > farclip_alt_dist:
				return true
			return dx * dx + dz * dz > dist_squared
		Kind.BOX_Y:
			return _abs(dx) > farclip_dist or _abs(dy) > farclip_alt_dist or _abs(dz) > farclip_dist
		Kind.CIRCLE_INFINITE_Y:
			return dx * dx + dz * dz > dist_squared
		Kind.SQUARE_INFINITE_Y:
			return _abs(dx) > farclip_dist or _abs(dz) > farclip_dist
		Kind.CONE_Y:
			var cone_y := _abs(dy) * farclip_alt_dist / farclip_dist + farclip_dist
			return dx * dx + dz * dz > cone_y * cone_y
		Kind.PYRAMID_Y:
			var pyramid_y := _abs(dy) * farclip_alt_dist / farclip_dist + farclip_dist
			return _abs(dx) > pyramid_y or _abs(dz) > pyramid_y
	return false


## C `abs()` on a float: the argument converts to `int`, truncating toward zero.
static func _abs(value: float) -> float:
	return float(absi(int(value)))


## C integer division, truncating toward zero.
static func _c_div(numerator: int, denominator: int) -> int:
	@warning_ignore("integer_division")
	var quotient := absi(numerator) / absi(denominator)
	return quotient if (numerator >= 0) == (denominator > 0) else -quotient


static func _kind_of(word: String) -> int:
	var found := WORDS.find(word.to_lower())
	return Kind.NONE if found < 0 else found


## `G_SpawnString` (g_spawn.c:28-45): `Q_stricmp` on the key, first match.
static func _spawn_string(fields: Dictionary, key: String, default_value: String) -> String:
	if fields.has(key):
		return str(fields[key])
	for raw: Variant in fields:
		if str(raw).to_lower() == key:
			return str(fields[raw])
	return default_value


## `sscanf(value, "%<width>s %i %i", word, &first, &second)`: returns `[word, first, second]`
## with whatever the format could not read left as it was. `%s` takes up to `width`
## characters of one blank-delimited word; `%i` takes a C integer (sign, `0x` hex, leading
## `0` octal, else decimal) after any blanks, and a failed one ends the scan.
static func _scan(value: String, width: int, first: int, second: int, word: String) -> Array:
	var length := value.length()
	var at := 0
	while at < length and _is_blank(value[at]):
		at += 1
	var start := at
	while at < length and not _is_blank(value[at]) and at - start < width:
		at += 1
	if at == start:
		return [word, first, second]
	word = value.substr(start, at - start)
	var numbers := [first, second]
	for slot in range(2):
		var read := _scan_int(value, at)
		if not bool(read[0]):
			break
		numbers[slot] = int(read[1])
		at = int(read[2])
	return [word, numbers[0], numbers[1]]


## `%i`: `[ok, value, position after]`.
static func _scan_int(value: String, from: int) -> Array:
	var length := value.length()
	var at := from
	while at < length and _is_blank(value[at]):
		at += 1
	var negative := false
	if at < length and (value[at] == "+" or value[at] == "-"):
		negative = value[at] == "-"
		at += 1
	var base := 10
	if at + 2 < length and value[at] == "0" and (value[at + 1] == "x" or value[at + 1] == "X") \
			and _digit(value[at + 2], 16) >= 0:
		base = 16
		at += 2
	elif at < length and value[at] == "0":
		base = 8
	var first_digit := at
	var total := 0
	while at < length and _digit(value[at], base) >= 0:
		total = total * base + _digit(value[at], base)
		at += 1
	if at == first_digit:
		return [false, 0, from]
	return [true, -total if negative else total, at]


static func _digit(character: String, base: int) -> int:
	var code := character.unicode_at(0)
	var digit := -1
	if code >= 48 and code <= 57:
		digit = code - 48
	elif code >= 97 and code <= 102:
		digit = code - 87
	elif code >= 65 and code <= 70:
		digit = code - 55
	return digit if digit < base else -1


static func _is_blank(character: String) -> bool:
	return character == " " or character == "\t" or character == "\n" or character == "\r" \
			or character == "\v" or character == "\f"
