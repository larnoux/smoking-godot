# SPDX-License-Identifier: GPL-2.0-or-later
## The map half of the line the dedicated server prints when it listens and when it is rebuilt.
extends RefCounted

const SpawnProvenance = preload("res://scripts/domain/maps/spawn_provenance.gd")


## Canyon's manifest keys the map `map_id` and the staged reference-map manifest keys it `id`;
## with neither, the id the server was asked for, which is the one on the wire.
static func arena_map_id(metadata: Dictionary, requested: String) -> String:
	for key: String in ["map_id", "id"]:
		var value: String = str(metadata.get(key, ""))
		if not value.is_empty():
			return value
	return requested


static func summary(arena: RefCounted, is_map: bool, requested: String, entity_count: int) -> String:
	if arena == null or not is_map:
		return ""
	var raw: Variant = arena.get("map_metadata")
	var metadata: Dictionary = raw as Dictionary if raw is Dictionary else {}
	# The spawn filter is server-side and nothing on the wire carries it; this line is where
	# an operator sees which populations bodies are seated on.
	var report: Dictionary = arena.get("spawn_report") as Dictionary
	var permitted: Array = arena.call("usable_records", false) as Array
	var populations: Array[String] = []
	var census: Dictionary = SpawnProvenance.census(permitted)
	for kind: String in SpawnProvenance.KINDS:
		if int(census.get(kind, 0)) > 0:
			populations.append("%s %d" % [kind, int(census[kind])])
	return " map=%s collision_only=%s loaded_in=%dms navigation=%dms entities=%d spawns=%d/%d filter=%s pool=%s" % [
		arena_map_id(metadata, requested),
		str(arena.get("collision_only")), int(arena.get("load_us")) / 1000,
		int(arena.navigation_startup_us) / 1000, entity_count,
		permitted.size(), int(report.get("usable", (arena.get("spawn_points") as Array).size())),
		SpawnProvenance.describe(), "+".join(populations) if not populations.is_empty() else "empty",
	]
