extends RefCounted
## File boundary for the weapon registry: fixed for a build, so parsed once and kept.
## `reload()` is for suites that write their own file.

const Registry = preload("res://scripts/domain/weapons/weapon_registry.gd")

static var _loaded: Dictionary = {}


## Uncached, the shape of `registry()`. An absent file is an error entry, not a crash.
static func load_registry(path: String = Registry.PATH) -> Dictionary:
	if not FileAccess.file_exists(path):
		return Registry.absent_registry(path)
	return Registry.parse_registry(FileAccess.get_file_as_string(path), path)


## The whole registry: {"ok", "entries", "by_id", "by_short_id", "errors"}.
static func registry() -> Dictionary:
	if _loaded.is_empty():
		_loaded = load_registry()
		if not bool(_loaded.get("ok", false)):
			push_error("Weapon registry is unavailable or malformed: %s" % [_loaded.get("errors", [])])
	return _loaded


static func entries() -> Array:
	return registry().get("entries", [])


## The entry for a canonical `wp_*` id or a short id, or null.
static func entry_for(weapon_id: String) -> Registry.Entry:
	var loaded := registry()
	var by_id: Dictionary = loaded.get("by_id", {})
	if by_id.has(weapon_id):
		return by_id[weapon_id]
	return (loaded.get("by_short_id", {}) as Dictionary).get(weapon_id, null)


## "" for an undeclared id. The one alias resolver: a view keyed by `wp_*` asks this rather
## than keeping its own short-id map.
static func canonical(weapon_id: String) -> String:
	var entry := entry_for(weapon_id)
	return "" if entry == null else entry.id


## Short ids only, so a `wp_*` id falls through to the caller's default.
static func entry_for_short_id(short_id: String) -> Registry.Entry:
	return (registry().get("by_short_id", {}) as Dictionary).get(short_id, null)


## The row `WeaponTraits.from_rows` reads; empty for an undeclared weapon.
static func trait_row(weapon_id: String) -> Dictionary:
	return row_of(entry_for(weapon_id))


## For an entry from this registry or another one; empty for null.
static func row_of(entry: Registry.Entry) -> Dictionary:
	if entry == null:
		return {}
	return {
		"id": entry.id, "short_id": entry.short_id, "family": entry.family, "kind": entry.kind, "akimbo": entry.akimbo,
		"ammo_family": entry.ammo_family, "stance": entry.stance, "loadout_index": entry.loadout_index, "source_index": entry.source_index,
		"state_kind": entry.state_kind,
		"reload_continuation_frames": entry.reload_continuation_frames, "double_barrel": entry.double_barrel,
		"scope": entry.scope, "empty_fire_animation": entry.empty_fire_animation,
		"ballistics": entry.ballistics, "duel_penalty": entry.duel_penalty, "throw_kind": entry.throw_kind,
		"idle_animation": entry.idle_animation,
	}


static func reload() -> Dictionary:
	_loaded = {}
	return registry()
