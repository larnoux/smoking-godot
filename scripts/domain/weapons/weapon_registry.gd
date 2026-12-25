extends RefCounted
## The one list of weapons: identity, classification, and the behaviour traits the original
## keys on the weapon itself (`bg_pmove.c` switches, `g_weapon.c` cases), which `arsenal.json`
## cannot carry; each trait is named for what it does. Prices, damage, timing and view models
## stay in `arsenal.json` and the economy tables. Only `weapon_catalogue.gd` reads the file.

const PATH := "res://scripts/domain/weapons/data/weapon_registry.json"
const FAMILIES: Array[String] = ["pistol", "rifle", "shotgun", "automatic", "melee", "throwable"]
## Which inventory slot a weapon occupies, as the economy counts them.
const KINDS: Array[String] = ["pistol", "special", "consumable"]
const STANCES: Array[String] = ["pistol", "rifle", "knife", "thrown", "gatling"]
const AMMO_FAMILIES: Array[String] = ["", "bullets", "cartridges", "shells", "sharps", "gatling"]
## Each is one arm of `weapon_state_factory.gd`'s `build`; this is the one list of them.
const STATE_KINDS: Array[String] = ["remington", "winchester", "peacemaker", "registered_firearm", "throwable", "gatling"]
## One line spread by FireWeapon's factors, a shotgun's pellet pattern (which rereads the raw
## table spread), a line from a gun standing in the world, or no line (thrown or swung).
const BALLISTICS: Array[String] = ["bullet", "pellets", "mounted", "thrown"]
## What a duel takes from the weapon: 0.8 of its spread, or (the Peacemaker) 0.9 of its
## damage instead (g_weapon.c:1955-1959).
const DUEL_PENALTIES: Array[String] = ["spread", "damage"]
## "" for a non-throwable. A blade stabs and is thrown, a fuse leaves the hand once burnt, an
## incendiary burns in the hand.
const THROW_KINDS: Array[String] = ["", "blade", "fuse", "incendiary"]
## The view-weapon clips a trait may name ("" for none).
const WEAPON_ANIMATIONS: Array[String] = ["", "FIRE", "ALT_FIRE", "RELOAD", "SPECIAL", "SPECIAL2", "IDLE", "DROP", "CHANGE"]


## One weapon. Every field is required; the loader refuses a partial row.
class Entry:
	extends RefCounted
	## Canonical source id, `wp_*`: what a replica, definition or profile speaks.
	var id: String = ""
	## The short id the loadout, economy and range keys use.
	var short_id: String = ""
	var display_name: String = ""
	var family: String = ""
	var kind: String = ""
	var akimbo: bool = false
	## The wire format: never reorder, only append.
	var wire_index: int = -1
	## Loadout listing order (starting instances, `snapshot()` rows, `supported_ids()`): neither
	## the source enum nor the wire order. Dense from 0 and unique.
	var loadout_index: int = -1
	## The original's `weapon_t` (bg_public.h:593-615): WP_KNIFE 1 to WP_MOLOTOV 13, dense and
	## unique. The original's scans over weapon numbers walk it (LetGoOfGatling, g_sg_utils.c:269).
	var source_index: int = -1
	## Which state class handles the weapon; it does not change what that class does.
	var state_kind: String = ""
	var ammo_family: String = ""
	var stance: String = ""
	var hud_icon: String = ""
	## RELOAD frames before a clip's end in which a held reload goes on to the next round
	## (bg_pmove.c:2596-2606: 6 Winchester 1866 and Lightning, 7 the 1897, 16 the Peacemaker).
	## Above 0 the reload is staged, one round per insert (bg_pmove.c:2288-2289).
	var reload_continuation_frames: int = 0
	## Two barrels: the alternate fires both and needs two shells, and a reload with one
	## shell left plays SPECIAL2 (bg_pmove.c:2309, 2885-2886, 2906-2908).
	var double_barrel: bool = false
	## Takes the carried scope (PW_SCOPE): the holdable fits it, the alternate puts the eye to
	## it, a reload takes the eye off it, and the shot spreads by it (bg_pmove.c:2617-2707,
	## 3033-3036, 3110-3124; g_weapon.c:2053-2058).
	var scope: bool = false
	## The clip the last round of a primary shot plays instead of FIRE, "" for FIRE
	## (bg_pmove.c:2930-2931).
	var empty_fire_animation: String = ""
	var ballistics: String = ""
	var duel_penalty: String = ""
	## "" exactly when `state_kind` is not "throwable".
	var throw_kind: String = ""
	## False for the three guns PM_WeaponIdle returns early for (bg_pmove.c:2464-2467): they
	## hold the last frame of their last clip until the next one starts.
	var idle_animation: bool = true


## {"ok": bool, "entries": Array[Entry], "by_id": {id: Entry},
##  "by_short_id": {short_id: Entry}, "errors": Array[String]}
static func absent_registry(path: String) -> Dictionary:
	var result := _empty_result()
	(result["errors"] as Array[String]).append("registry file is absent: " + path)
	return result


## `path` only names the source in a refusal. Same result shape as `absent_registry`.
static func parse_registry(text: String, path: String = PATH) -> Dictionary:
	var result := _empty_result()
	var errors: Array[String] = result["errors"]
	var entries: Array[Entry] = result["entries"]
	var by_id: Dictionary = result["by_id"]
	var by_short_id: Dictionary = result["by_short_id"]
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary) or (parsed as Dictionary).get("schema_version", null) != 1 or not ((parsed as Dictionary).get("weapons", null) is Array):
		errors.append("unsupported weapon registry schema: " + path)
		return result
	var seen_wire: Dictionary = {}
	var seen_loadout: Dictionary = {}
	var seen_source: Dictionary = {}
	for raw: Variant in (parsed as Dictionary)["weapons"]:
		var entry := _decode(raw, errors)
		if entry == null:
			continue
		if by_id.has(entry.id) or by_short_id.has(entry.short_id):
			errors.append(entry.id + ": duplicate id or short id")
			continue
		if seen_wire.has(entry.wire_index):
			errors.append(entry.id + ": wire index %d is already taken" % entry.wire_index)
			continue
		if seen_loadout.has(entry.loadout_index):
			errors.append(entry.id + ": loadout index %d is already taken" % entry.loadout_index)
			continue
		if seen_source.has(entry.source_index):
			errors.append(entry.id + ": source index %d is already taken" % entry.source_index)
			continue
		seen_wire[entry.wire_index] = true
		seen_loadout[entry.loadout_index] = true
		seen_source[entry.source_index] = true
		entries.append(entry)
		by_id[entry.id] = entry
		by_short_id[entry.short_id] = entry
	# The wire order is one byte per actor with no gaps: an index nobody
	# enumerated must stay unknown rather than become another weapon.
	for index: int in entries.size():
		if not seen_wire.has(index):
			errors.append("wire index %d is missing; the order must be dense" % index)
		if not seen_loadout.has(index):
			errors.append("loadout index %d is missing; the order must be dense" % index)
		if not seen_source.has(index + 1):
			errors.append("source index %d is missing; the enum is dense from 1" % (index + 1))
	entries.sort_custom(func(a: Entry, b: Entry) -> bool: return a.wire_index < b.wire_index)
	result["ok"] = errors.is_empty()
	return result


static func _empty_result() -> Dictionary:
	var errors: Array[String] = []
	var entries: Array[Entry] = []
	var by_id: Dictionary = {}
	var by_short_id: Dictionary = {}
	return {"ok": false, "entries": entries, "by_id": by_id, "by_short_id": by_short_id, "errors": errors}


static func _decode(raw: Variant, errors: Array[String]) -> Entry:
	if not (raw is Dictionary):
		errors.append("weapon row is not an object")
		return null
	var row: Dictionary = raw
	var entry := Entry.new()
	entry.id = str(row.get("id", ""))
	entry.short_id = str(row.get("short_id", ""))
	entry.display_name = str(row.get("display_name", ""))
	entry.family = str(row.get("family", ""))
	entry.kind = str(row.get("kind", ""))
	entry.state_kind = str(row.get("state_kind", ""))
	entry.ammo_family = str(row.get("ammo_family", ""))
	entry.stance = str(row.get("stance", ""))
	entry.hud_icon = str(row.get("hud_icon", ""))
	var empty_fire_animation: Variant = row.get("empty_fire_animation", null)
	var ballistics: Variant = row.get("ballistics", null)
	var duel_penalty: Variant = row.get("duel_penalty", null)
	var throw_kind: Variant = row.get("throw_kind", null)
	var idle_animation: Variant = row.get("idle_animation", null)
	var continuation_frames: Variant = row.get("reload_continuation_frames", null)
	var double_barrel: Variant = row.get("double_barrel", null)
	var scope: Variant = row.get("scope", null)
	var akimbo: Variant = row.get("akimbo", null)
	var wire_index: Variant = row.get("wire_index", null)
	var loadout_index: Variant = row.get("loadout_index", null)
	var source_index: Variant = row.get("source_index", null)
	var label := entry.id if not entry.id.is_empty() else "unnamed weapon"
	if not entry.id.begins_with("wp_") or entry.short_id.is_empty() or entry.display_name.is_empty():
		errors.append(label + ": invalid identity")
		return null
	if not FAMILIES.has(entry.family) or not KINDS.has(entry.kind) or not STANCES.has(entry.stance):
		errors.append(label + ": invalid family, kind or stance")
		return null
	if not STATE_KINDS.has(entry.state_kind):
		errors.append(label + ": invalid state kind")
		return null
	if not AMMO_FAMILIES.has(entry.ammo_family) or entry.hud_icon.is_empty():
		errors.append(label + ": invalid ammo family or HUD icon")
		return null
	# JSON gives every number as a float, so a whole one counts as the index.
	if not (akimbo is bool) or not _whole(wire_index) or int(wire_index) < 0:
		errors.append(label + ": invalid akimbo flag or wire index")
		return null
	if not _whole(loadout_index) or int(loadout_index) < 0:
		errors.append(label + ": invalid loadout index")
		return null
	# WP_NONE (0) is no weapon.
	if not _whole(source_index) or int(source_index) < 1:
		errors.append(label + ": invalid source index")
		return null
	# The traits are required like the rest: a row without one would play the default silently.
	if not (ballistics is String) or not BALLISTICS.has(ballistics) or not (duel_penalty is String) or not DUEL_PENALTIES.has(duel_penalty):
		errors.append(label + ": invalid ballistics or duel penalty")
		return null
	if not _whole(continuation_frames) or int(continuation_frames) < 0 or not (double_barrel is bool) or not (scope is bool):
		errors.append(label + ": invalid reload continuation frames, double barrel or scope flag")
		return null
	if not (empty_fire_animation is String) or not WEAPON_ANIMATIONS.has(empty_fire_animation):
		errors.append(label + ": invalid empty-fire animation")
		return null
	if not (throw_kind is String) or not THROW_KINDS.has(throw_kind) or (str(throw_kind).is_empty() != (entry.state_kind != "throwable")):
		errors.append(label + ": invalid throw kind (a throwable names one, any other weapon \"\")")
		return null
	if not (idle_animation is bool):
		errors.append(label + ": invalid idle animation flag")
		return null
	entry.ballistics = str(ballistics)
	entry.duel_penalty = str(duel_penalty)
	entry.throw_kind = str(throw_kind)
	entry.idle_animation = bool(idle_animation)
	entry.reload_continuation_frames = int(continuation_frames)
	entry.double_barrel = bool(double_barrel)
	entry.scope = bool(scope)
	entry.empty_fire_animation = str(empty_fire_animation)
	entry.akimbo = bool(akimbo)
	entry.wire_index = int(wire_index)
	entry.loadout_index = int(loadout_index)
	entry.source_index = int(source_index)
	return entry


static func _whole(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floorf(float(value))
