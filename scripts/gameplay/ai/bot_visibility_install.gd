# SPDX-License-Identifier: GPL-2.0-or-later
## Which visibility provider the bots perceive through: the kinds a session may ask for, the kind
## the environment names, and the provider a kind builds over the map's data.
extends RefCounted

const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")
const VisibilityProvider = preload("res://scripts/domain/ai/visibility_provider.gd")
const PvsVisibility = preload("res://scripts/adapters/maps/visibility_provider_pvs.gd")
const MapVisSource = preload("res://scripts/adapters/maps/map_vis_source.gd")

const VISIBILITY_MAP: String = "map_pvs"
const VISIBILITY_NONE: String = "none"
const VISIBILITY_KINDS: Array[String] = [VISIBILITY_MAP, VISIBILITY_NONE]
const VISIBILITY_DEFAULT: String = VISIBILITY_MAP
const VISIBILITY_ENVIRONMENT: String = DevSwitches.VISIBILITY


static func checked_kind(value: String, origin: String) -> String:
	if value in VISIBILITY_KINDS:
		return value
	push_error("unknown visibility kind '%s' from %s; using %s" % [value, origin, VISIBILITY_DEFAULT])
	print("VISIBILITY unknown kind '%s' from %s; using %s (known: %s)" % [value, origin, VISIBILITY_DEFAULT, ", ".join(VISIBILITY_KINDS)])
	return VISIBILITY_DEFAULT


static func kind_from_environment() -> String:
	var value: String = DevSwitches.text(DevSwitches.VISIBILITY)
	if value.is_empty():
		return VISIBILITY_DEFAULT
	return checked_kind(value, "the environment variable " + VISIBILITY_ENVIRONMENT)


## `{"provider": a provider, "error": String}`; `source` is a `map_vis_source.gd`.
static func install(kind: String, source: RefCounted, arena: RefCounted) -> Dictionary:
	if kind == VISIBILITY_NONE:
		return {"provider": VisibilityProvider.new(), "error": ""}
	var from_map: RefCounted = PvsVisibility.new()
	from_map.configure(source.hull_of(arena))
	if not bool(from_map.built):
		if str(source.last_reason) == MapVisSource.REASON_NO_MAP_ID:
			return {"provider": VisibilityProvider.new(), "error": ""}
		var map_name: String = arena.map_name() if arena != null else ""
		print("VISIBILITY map_pvs: map '%s' offers no visibility data (%s); nothing is ruled out" % [
			map_name, str(source.last_reason)])
		return {"provider": VisibilityProvider.new(), "error": "visibility_no_map_data"}
	print("VISIBILITY map_pvs: map '%s' answers from its %s, %d clusters" % [
		arena.map_name(), str(source.last_source), int(from_map.clusters)])
	return {"provider": from_map, "error": ""}
