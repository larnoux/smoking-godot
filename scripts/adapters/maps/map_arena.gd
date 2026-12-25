# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/arenas/arena_definition.gd"
## One loader for any staged map and load profile, from a baked bundle or live from the BSP.
## It builds nothing that is drawn or heard. A host that draws sets a `load_extension`.

const MapLoadProfile = preload("res://scripts/adapters/maps/map_load_profile.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")
const MapLoadExtension = preload("res://scripts/adapters/maps/map_load_extension.gd")
const MapEntityItems = preload("res://scripts/adapters/maps/map_entity_items.gd")
const MapBrushHulls = preload("res://scripts/adapters/maps/map_brush_hulls.gd")
const NavgraphNavigation = preload("res://scripts/adapters/maps/navgraph_navigation.gd")
const EscapeZones = preload("res://scripts/domain/maps/escape_zones.gd")
const SpawnSelection = preload("res://scripts/domain/maps/spawn_selection.gd")
const SpawnProvenance = preload("res://scripts/domain/maps/spawn_provenance.gd")
const MapSpawnProbe = preload("res://scripts/adapters/maps/map_spawn_probe.gd")
const MapVisibility = preload("res://scripts/adapters/maps/map_visibility.gd")
const SpawnMovementLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const WaterVolume = preload("res://scripts/adapters/maps/water_volume.gd")
const UnroutedNavigation = preload("res://scripts/adapters/maps/unrouted_navigation.gd")
const MapBundleFormat = preload("res://scripts/adapters/maps/map_bundle_format.gd")
const MapBundleReader = preload("res://scripts/adapters/maps/map_bundle_reader.gd")

const RUNTIME_ROOT := "res://assets/_restricted_derivatives/reference_maps"
const MANIFEST_PATH := RUNTIME_ROOT + "/manifest.json"
const BUNDLE_ROOT := "res://assets/_restricted_derivatives/map_bundles"
## `0` forces the live path, which an exported build refuses because it has no BSP to import.
const BUNDLE_DISABLE_ENV := DevSwitches.MAP_BUNDLES
const EXPECTED_TOOL_COMMIT := "7adf74b7821db7c7c944343c65ae526ceed764f7"
const SOURCE_UNITS_PER_METRE: float = MapLoadProfile.SOURCE_UNITS_PER_METRE
const ORIGINAL_PICMIP := 1
## The nearest filter to `r_textureMode GL_LINEAR_MIPMAP_NEAREST`. The part that matters, no anisotropy, is the same.
const ORIGINAL_TEXTURE_FILTER := "filter_linear_mipmap"

## Authored origin (the player's centre) to feet, 21.44 source units. Not the `origin[2] += 9`
## lift Smokin' Guns compiles out (g_client.c:355-361, 583-585); the port must not add it.
const PLAYER_FOOT_OFFSET: float = 0.67

## Used instead of the manifest's addon templates, whose water has no content bits, so nobody would swim.
const WATER_VOLUME_SCENE := "res://scenes/maps/water_volume.tscn"
const SLIME_VOLUME_SCENE := "res://scenes/maps/slime_volume.tscn"
const LAVA_VOLUME_SCENE := "res://scenes/maps/lava_volume.tscn"

## One pool: `SP_info_player_start` renames itself `info_player_deathmatch` (g_client.c:54-60),
## so every later `G_Find` sees both.
const AUTHORED_CLASSES: Array[String] = ["info_player_deathmatch", "info_player_start"]
## Spectator cameras, not starts; `g_spawn.c:117-119` maps `part`, `trio` and `name`.
const INTERMISSION_CLASS := "info_player_intermission"
## Used as deathmatch starts only where a map authors none. The original falls back the other way (g_team.c:1210-1215).
const TEAM_CLASSES: Array[String] = [
	"team_ctf_redplayer", "team_ctf_blueplayer",
	"team_ctf_redspawn", "team_ctf_bluespawn",
]
## `G_SpawnInt("nobots", ...)` ignores these misspellings and so does the port. A record lists them as `nobots_misspelled`.
const NOBOTS_MISSPELLINGS: Array[String] = ["nobot", "notbot"]

## The most a full roster measurably needed to deploy without part of it stuck retrying.
const ROSTER_START_TARGET: int = 32
## Consecutive probe failures that end a derivation pass. Each probe costs 210 physics ticks.
const DERIVE_FAILURE_BUDGET: int = 48
## Farthest-point sampling is O(n·k), so it is re-run per batch over the survivors.
const DERIVE_BATCH: int = 16
## A standing body is 0.875 m across, so two starts this close still hold two bodies.
const MINIMUM_DERIVED_SEPARATION: float = 2.0
const DERIVE_FLOOR_EPSILON: float = 0.02
## How far below one floor hit the next ray resumes, so a column reports each storey.
const DERIVE_FLOOR_STEP: float = 0.1

var map_id: String = ""
var profile: StringName = MapLoadProfile.PLAY
var error_prefix: String = "map_arena"

var reader: Node
var environment: WorldEnvironment
var map_metadata: Dictionary = {}
var runtime_metadata: Dictionary = {}
var sky_shader: String = ""
var sky_status: String = ""
var entity_count: int = 0
var surface_count: int = 0
## Pickups that start inside solid, which the original frees outright.
var items_dropped_in_solid: int = 0
## Game-type-free drop traces, so a bundle bakes them; empty when `place_items` is off.
var map_item_drops: Array[Dictionary] = []
var model_lighting: Node = null
var light_grid_status: String = ""
var speakers: Node3D = null
var speaker_summary: Dictionary = {}
## Exists for a cost measurement only and is not a fourth profile. A host must not set it.
var allow_speakers: bool = true
var world_bounds: AABB = AABB()
var load_us: int = 0
var hull_repair: Dictionary = {}
## Under this name because the dedicated server's map summary prints it.
var collision_only: bool = false
var spawn_records: Array[Dictionary] = []
## Entity order matters because `FindIntermissionPoint` takes the first, whatever its `part` (g_main.c:1474-1486).
var intermission_records: Array[Dictionary]:
	get:
		_read_authored_entity_tables()
		return _intermission_records
## Searched as `G_PickTarget` (g_utils.c) searches, but where it picks at random among matches this keeps the first.
var target_origins: Dictionary:
	get:
		_read_authored_entity_tables()
		return _target_origins
## Lazy, read from `reader.entity_records`, so a bundle load answers as a live one does.
var _intermission_records: Array[Dictionary] = []
var _target_origins: Dictionary = {}
var _authored_entity_tables_read: bool = false
var connectivity: StringName = &"unproven"
var navigation_status: String = ""
var spawn_route_check_us: int = 0
var spawn_report: Dictionary = {}
## Until set, no record's `proven` may be read as a claim.
var spawns_prepared: bool = false
var spawn_rng := RandomNumberGenerator.new()
var allow_excluded_bot_starts: bool = true
## Lazy, so a bundle load, which never prepares spawns, answers as a live one does.
var world_hull: RefCounted:
	get:
		return _world_hull()
var _parsed_world_hull: RefCounted = null
var _world_hull_attempted: bool = false
## Proves the pool in `load_into`, so its verdicts follow the frame the load ran in. The match
## builder clears it and calls `prove_spawns` after its settle. A capture never prepares.
var prepare_spawns_on_load: bool = false

var allow_bundle: bool = true
var load_source: StringName = &"live"
## The named refusal from `read_header`, or empty. The name says which hash moved.
var bundle_refusal: String = ""
## Why the bundle's geometry was served but its spawn pool was not. Never set on a live load.
var bundle_spawn_refusal: String = ""
## The spawn-only rebake sets it false to prove the pool again; a host never does.
var serve_baked_spawns: bool = true
var _baked_prepared: Array = []
var _baked_report: Dictionary = {}
var load_extension: MapLoadExtension = null
## Remembers the extension that was started, so `released` always goes to it, and only once.
var _extension_started: MapLoadExtension = null

var escape_zones: RefCounted = EscapeZones.new()
var _escape_nodes: Array[Node3D] = []
## A round mode draws from a named class (`SelectRandomTeamSpawnPoint`, g_team.c:1038-1194).
var team_spawn_records: Array[Dictionary] = []


## Never extracts, converts or modifies source data. An explicitly set non-play profile wins
## over `collisions_only`.
func load_into(parent: Node3D, collisions_only: bool = false) -> String:
	if collisions_only and profile == MapLoadProfile.PLAY:
		profile = MapLoadProfile.COLLISION
	if not is_instance_valid(parent):
		return _error("parent_missing")
	if map_id.is_empty():
		return _error("id_missing")
	if not MapLoadProfile.known(profile):
		return _error("profile_unknown_%s" % profile)
	collision_only = not MapLoadProfile.policy(profile, "draw_world")
	var started_us := Time.get_ticks_usec()
	var manifest_error := _load_manifest()
	if not manifest_error.is_empty():
		return manifest_error
	# Without its extension a capture would draw no pickup and place no mover, silently.
	if profile == MapLoadProfile.CAPTURE and load_extension == null:
		return _error("capture_driver_missing")
	# A silent fallback would be a many-fold slower load that nobody can explain, while a refusal names itself.
	var not_tried := _bundle_not_tried_reason()
	if not_tried.is_empty():
		if _load_from_bundle(parent):
			if prepare_spawns_on_load and profile != MapLoadProfile.CAPTURE:
				var bundle_starved := prove_spawns(parent)
				if not bundle_starved.is_empty():
					return bundle_starved
			load_us = Time.get_ticks_usec() - started_us
			return ""
		var complaint := "map_arena bundle refused for %s (%s): %s" % [map_id, profile,
			bundle_refusal]
		# An unbaked checkout is the ordinary state; warning on it would bury real refusals.
		if bundle_refusal != "mapbundle_absent":
			push_warning(complaint)
			printerr("MAP_ARENA_BUNDLE_FALLBACK map=%s profile=%s reason=%s"
				% [map_id, profile, bundle_refusal])
	# An exported build has no BSP. This sits outside the `if` so that an untried bundle also names why.
	if not OS.has_feature("editor"):
		var why := bundle_refusal if not_tried.is_empty() else not_tried
		return _error("bundle_required_in_build_%s" % why)
	var reader_script := load(str(runtime_metadata.get("reader_resource", ""))) as Script
	if reader_script == null:
		return _error("reader_unavailable")
	if not MapLoadProfile.policy(profile, "draw_world"):
		reader_script = _collision_only_reader(reader_script)
		if reader_script == null:
			return _error("collision_reader_uncompilable")
	reader = reader_script.new() as Node
	if reader == null:
		return _error("reader_instantiation_failed")
	reader.name = "MapBSPReader"
	parent.add_child(reader)
	var material_script := load(str(runtime_metadata.get("material_resource", ""))) as Script
	if material_script == null:
		_release()
		return _error("material_bridge_unavailable")
	var roots: Array[String] = []
	for root: Variant in map_metadata.get("material_roots", []):
		roots.append(str(root))
	var materials: Object = material_script.new(roots)
	# A capture loads textures as the original's config does. No variable may give a match those settings.
	var original_textures := MapLoadProfile.policy(profile, "reads_player_textures") \
		and not DevSwitches.flag(DevSwitches.PLAYER_TEXTURES)
	if original_textures:
		materials.set("picmip", ORIGINAL_PICMIP)
		materials.set("texture_filter", ORIGINAL_TEXTURE_FILTER)
	if load_extension != null:
		_extension_started = load_extension
		load_extension.will_read_bsp(self, materials)
	reader.set("resolver", materials)
	reader.set("material_roots", roots)
	var options := MapLoadProfile.reader_options(profile)
	options["entity_map"] = RUNTIME_ROOT + "/entities.cfg"
	options["water_scene"] = _liquid_scene(WATER_VOLUME_SCENE, "water_scene")
	options["slime_scene"] = _liquid_scene(SLIME_VOLUME_SCENE, "slime_scene")
	options["lava_scene"] = _liquid_scene(LAVA_VOLUME_SCENE, "lava_scene")
	reader.set("options", options)
	geometry = reader.call("read_bsp", str(map_metadata.get("bsp_path", ""))) as Node3D
	if not is_instance_valid(geometry):
		_release()
		return _error("bsp_load_failed_%s" % map_id)
	geometry.name = "MapGeometry"
	hull_repair = MapBrushHulls.surface_scene(geometry)
	parent.add_child(geometry)
	var bounds_error := _read_world_bounds()
	if not bounds_error.is_empty():
		_release()
		return bounds_error
	entity_count = (reader.get("entities") as Array).size()
	var shader_table: Variant = reader.get("textures")
	if shader_table is Array:
		surface_count = (shader_table as Array).size()
	_index_escapes()
	_index_team_spawns()
	var drops_read := false
	if MapLoadProfile.policy(profile, "place_items"):
		drops_read = _read_item_drops()
	if load_extension != null:
		load_extension.entities_read(self, materials, drops_read)
	if load_extension != null:
		load_extension.build_views(self, parent, _view_request(material_script, roots))
	_import_spawns()
	if prepare_spawns_on_load and profile != MapLoadProfile.CAPTURE:
		var starved := prove_spawns(parent)
		if not starved.is_empty():
			return starved
	load_us = Time.get_ticks_usec() - started_us
	return ""


func _bundle_not_tried_reason() -> String:
	if not allow_bundle:
		return "allow_bundle_off"
	if not MapLoadProfile.policy(profile, "bundle"):
		return "profile_has_no_bundle"
	if not DevSwitches.flag(DevSwitches.MAP_BUNDLES):
		return "bundles_disabled_by_environment"
	return ""


func _bundle_path() -> String:
	return "%s/%s.%s.mapbundle" % [BUNDLE_ROOT, map_id, profile]


## Hashes the files on disk rather than trusting the manifest row. The engine and solver are keys because they made the spawn verdict.
func _bundle_keys() -> Dictionary:
	var keys := {
		"map_id": map_id,
		"profile": String(profile),
		"godot": str(Engine.get_version_info()["string"]),
		"physics": str(ProjectSettings.get_setting("physics/3d/physics_engine", "")),
	}
	# A build has none of these sources and its bundles cannot go stale; `payload_sha256` still holds.
	if OS.has_feature("editor"):
		keys["bsp_sha256"] = FileAccess.get_sha256(str(map_metadata.get("bsp_path", "")))
		keys["tex_sha256"] = FileAccess.get_sha256(str(map_metadata.get("tex_path", "")))
		keys["pipeline_sha256"] = MapBundleFormat.structure_key(runtime_metadata)
		keys["spawn_sha256"] = MapBundleFormat.spawn_key()
	return keys


## False when refused, in which case `bundle_refusal` names why and nothing is left behind.
func _load_from_bundle(parent: Node3D) -> bool:
	var result := MapBundleFormat.load_bundle(_bundle_path(), _bundle_keys())
	bundle_spawn_refusal = ""
	bundle_refusal = str(result["error"])
	if not bundle_refusal.is_empty():
		return false
	var scene := result["scene"] as Node3D
	if scene == null:
		bundle_refusal = "mapbundle_no_scene"
		return false
	var derived: Dictionary = result.get("derived", {})
	if derived.is_empty():
		scene.queue_free()
		bundle_refusal = "mapbundle_no_derived_facts"
		return false
	var bounds: Array = derived.get("world_bounds", [])
	if bounds.size() != 6:
		scene.queue_free()
		bundle_refusal = "mapbundle_world_bounds_invalid"
		return false
	geometry = scene
	geometry.name = "MapGeometry"
	parent.add_child(geometry)
	# Interactions, navigation and the indexers degrade silently without a reader, so refuse instead.
	var stand_in := MapBundleReader.new()
	var roots: Array[String] = []
	for root: Variant in map_metadata.get("material_roots", []):
		roots.append(str(root))
	var original_textures := MapLoadProfile.policy(profile, "reads_player_textures") \
		and not DevSwitches.flag(DevSwitches.PLAYER_TEXTURES)
	# A bundle load runs no script of the private lane, so the bridge comes from the extension.
	var adopt_error := stand_in.adopt(derived, geometry, {
		"bsp_path": str(map_metadata.get("bsp_path", "")),
		"material_bridge": load_extension.material_bridge() if load_extension != null else null,
		"material_roots": roots,
		"picmip": ORIGINAL_PICMIP if original_textures else -1,
		"texture_filter": ORIGINAL_TEXTURE_FILTER if original_textures else "",
	})
	if not adopt_error.is_empty():
		geometry.queue_free()
		geometry = null
		stand_in.free()
		bundle_refusal = adopt_error
		return false
	reader = stand_in
	parent.add_child(reader)

	world_bounds = AABB(Vector3(bounds[0], bounds[1], bounds[2]),
		Vector3(bounds[3], bounds[4], bounds[5]))
	spawn_bounds = world_bounds
	world_min_y = world_bounds.position.y - 5.0
	entity_count = int(derived.get("entity_count", 0))
	surface_count = int(derived.get("surface_count", 0))
	hull_repair = derived.get("hull_repair", {}) as Dictionary
	spawn_records.clear()
	for raw: Variant in derived.get("raw_spawn_records", []):
		spawn_records.append(raw as Dictionary)
	_baked_prepared = derived.get("spawn_records", []) as Array
	_baked_report = derived.get("spawn_report", {}) as Dictionary
	# Say so loudly, because until a respawn bake every load pays the probe's time.
	bundle_spawn_refusal = str(result.get("spawn_error", ""))
	if not bundle_spawn_refusal.is_empty():
		_baked_prepared = []
		_baked_report = {}
		push_warning("map_arena bundle spawn pool refused for %s (%s): %s; it is proven again on the bundle's geometry"
			% [map_id, profile, bundle_spawn_refusal])
		printerr("MAP_ARENA_BUNDLE_SPAWNS_STALE map=%s profile=%s reason=%s action=reprobe"
			% [map_id, profile, bundle_spawn_refusal])
	elif not serve_baked_spawns:
		_baked_prepared = []
		_baked_report = {}
	spawns_prepared = false
	_rebuild_spawn_points()

	_index_escapes()
	_index_team_spawns()
	# Their scripts are in the pipeline key, so a rule change refuses the bundle.
	if MapLoadProfile.policy(profile, "place_items"):
		map_item_drops.assign(derived.get("map_item_drops", []) as Array)
		items_dropped_in_solid = int(derived.get("items_dropped_in_solid", 0))
	if load_extension != null:
		_extension_started = load_extension
		# The bridge is handed over for the sky alone; a load that wants none gets none.
		var material_script: Script = null
		if MapLoadProfile.policy(profile, "sky"):
			material_script = load_extension.material_bridge()
		load_extension.build_views(self, parent, _view_request(material_script, roots))
	load_source = &"bundle"
	return true


## Must be called between two loads in one process, because a capture writes the process-wide
## colour output and `NOTIFICATION_PREDELETE` cannot call script methods to put it back.
func release() -> void:
	_release()


## Provenance rides on each record; a folded team point records `team`, never `authored`.
func _import_spawns() -> void:
	spawn_records.clear()
	spawn_points.clear()
	var entities: Variant = reader.get("entities")
	if not entities is Array:
		return
	var authored: Array[Dictionary] = []
	var team: Array[Dictionary] = []
	for raw_entity: Variant in entities as Array:
		var entity := raw_entity as Dictionary
		if entity == null:
			continue
		var classname := str(entity.get("classname", "")).to_lower()
		if classname in AUTHORED_CLASSES:
			authored.append(_spawn_record(entity, classname, "authored"))
		elif classname in TEAM_CLASSES:
			team.append(_spawn_record(entity, classname, "team"))
	# Team starts fill in only where the map authors no deathmatch start, unlike the original. The
	# original drops the server there (`G_Error`, g_client.c:341-347).
	var pool: Array[Dictionary] = []
	pool.append_array(authored)
	if pool.is_empty():
		pool.append_array(team)
	for record: Dictionary in pool:
		spawn_records.append(record)
		spawn_points.append(record["feet"] as Vector3)


func _spawn_record(entity: Dictionary, classname: String, tier: String) -> Dictionary:
	var fields: Dictionary = entity.get("_raw_fields", {}) as Dictionary
	var entity_index := int(entity.get("_source_index", -1))
	var authored_origin := entity.get("origin", Vector3.ZERO) as Vector3
	var feet := authored_origin - Vector3.UP * PLAYER_FOOT_OFFSET
	var angle_degrees := float(entity.get("angle", 0.0))
	var nobots := fields.has("nobots")
	var misspelled := PackedStringArray()
	for spelling: String in NOBOTS_MISSPELLINGS:
		if fields.has(spelling):
			misspelled.append(spelling)
	var team_side := ""
	if classname.begins_with("team_ctf_red"):
		team_side = "red"
	elif classname.begins_with("team_ctf_blue"):
		team_side = "blue"
	return {
		"origin": "authored_nobots" if nobots else "authored",
		"entity_index": entity_index,
		"classname": classname,
		"nobots": nobots,
		"nobots_misspelled": misspelled,
		"nohumans": fields.has("nohumans"),
		"proven": false,
		"probed": false,
		"routes": null,
		"tier": tier,
		"team": team_side,
		"spawn_id": "%s:%d" % [map_id, entity_index],
		"source_origin": _to_source(authored_origin),
		"feet": feet,
		"source_feet": _to_source(feet),
		"angle_degrees": angle_degrees,
		"aim": Vector2(deg_to_rad(angle_degrees + 90.0), 0.0),
		"part": int(fields.get("part", -1)) if fields.has("part") else -1,
		"trio": int(fields.get("trio", -1)) if fields.has("trio") else -1,
		# The original aims the spot at `G_PickTarget(spot->target)` (g_client.c:276-289).
		"target": str(fields.get("target", "")),
		# SelectInitialSpawnPoint prefers spawnflags & 1 for a local first life (g_client.c:562-596).
		"spawnflags": int(fields.get("spawnflags", 0)) if fields.has("spawnflags") else 0,
	}


## `entity_records`, not `entities`, which a bundle load's stand-in leaves empty.
func _read_authored_entity_tables() -> void:
	if _authored_entity_tables_read:
		return
	_intermission_records = []
	_target_origins = {}
	# Not latched without a reader, or an arena asked too early would stay empty.
	if not is_instance_valid(reader):
		return
	var records: Variant = reader.get("entity_records")
	if not records is Array:
		return
	_authored_entity_tables_read = true
	for raw: Variant in records as Array:
		var record := raw as Dictionary
		if record == null:
			continue
		var fields := record.get("fields", {}) as Dictionary
		if fields == null:
			continue
		var origin: Vector3 = _source_vector(str(fields.get("origin", "")))
		var targetname := str(fields.get("targetname", ""))
		if not targetname.is_empty() and not _target_origins.has(targetname):
			_target_origins[targetname] = origin
		if str(fields.get("classname", "")).to_lower() != INTERMISSION_CLASS:
			continue
		_intermission_records.append({
			"entity_index": int(record.get("index", -1)),
			"classname": INTERMISSION_CLASS,
			"part": int(fields.get("part", -1)) if fields.has("part") else -1,
			# Kept whole, because the original's 19-character `Q_strncpyz` cut is the display's job.
			"name": str(fields.get("name", "")),
			"target": str(fields.get("target", "")),
			# `F_ANGLEHACK` (g_spawn.c:111): `angle` is a yaw, absent means 0.
			"angle_degrees": float(fields.get("angle", 0.0)) if fields.has("angle") else 0.0,
			"source_origin": origin,
			"position": _from_source(origin),
		})


## Tabs count as separators, so a tab-separated triple is not read as one number.
static func _source_vector(text: String) -> Vector3:
	var components := text.replace("\t", " ").split_floats(" ", false)
	if components.size() < 3:
		return Vector3.ZERO
	return Vector3(components[0], components[1], components[2])


func prove_spawns(world_parent: Node3D) -> String:
	prepare_spawns(world_parent)
	var starved := _spawn_filter_refusal()
	if not starved.is_empty():
		_release()
	return starved


## Valid only inside a physics frame after the world's bodies have ticked (`probe_in_physics_frame`
## records the first half). A start that fails stays on `spawn_records` with `proven` false.
func prepare_spawns(world_parent: Node3D, target: int = ROSTER_START_TARGET) -> Dictionary:
	if not _baked_prepared.is_empty() and target == ROSTER_START_TARGET:
		spawn_records.clear()
		for raw: Variant in _baked_prepared:
			spawn_records.append(raw as Dictionary)
		spawns_prepared = true
		_rebuild_spawn_points()
		spawn_report = _baked_report.duplicate(true)
		spawn_report["source"] = "bundle"
		_report_spawn_filter()
		return spawn_report
	var started_us := Time.get_ticks_usec()
	spawn_report = {
		"map_id": map_id,
		"authored": 0, "authored_nobots": 0, "derived": 0,
		"authored_proven": 0, "derived_proven": 0,
		"authored_rejected": [], "derived_rejected": {},
		"derived_candidates": 0, "nobots_used": 0,
		"tier": "", "target": target,
		"probe_us": 0, "derive_us": 0, "total_us": 0,
	}
	if not is_instance_valid(world_parent):
		spawn_report["error"] = "world_parent_missing"
		return spawn_report
	for record: Dictionary in spawn_records:
		spawn_report["tier"] = str(record.get("tier", ""))
		break
	var before_probe: Array[Node] = world_parent.get_children()
	var probe := MapSpawnProbe.new()
	probe.name = "MapSpawnProbe"
	probe.set("world_hull", _world_hull())
	spawn_report["hull"] = "vis" if world_hull != null else "none"
	world_parent.add_child(probe)
	spawn_report["probe_in_physics_frame"] = Engine.is_in_physics_frame()
	var authored_summary: Dictionary = probe.run(spawn_records, world_parent)
	spawn_report["probe_us"] = int(authored_summary.get("microseconds", 0))
	for record: Dictionary in spawn_records:
		if str(record.get("origin", "")) == "authored_nobots":
			spawn_report["authored_nobots"] = int(spawn_report["authored_nobots"]) + 1
		spawn_report["authored"] = int(spawn_report["authored"]) + 1
		if bool(record.get("proven", false)):
			spawn_report["authored_proven"] = int(spawn_report["authored_proven"]) + 1
		else:
			(spawn_report["authored_rejected"] as Array).append({
				"spawn_id": str(record.get("spawn_id", "")),
				"entity_index": int(record.get("entity_index", -1)),
				"classname": str(record.get("classname", "")),
				"reason": str((record.get("probe", {}) as Dictionary).get("reason", "unprobed")),
			})
	# Take them out of the tree now, because a host reads its world in the frame the probe ran in, before a free lands.
	for child: Node in world_parent.get_children():
		if not before_probe.has(child):
			world_parent.remove_child(child)
			child.queue_free()
	spawns_prepared = true
	_rebuild_spawn_points()
	spawn_report["total_us"] = Time.get_ticks_usec() - started_us
	spawn_report["usable"] = spawn_points.size()
	var bot_pool := usable_records(true)
	spawn_report["bot_usable"] = bot_pool.size()
	spawn_report["human_usable"] = usable_records(false).size()
	var excluded_in_pool := 0
	for record: Dictionary in bot_pool:
		if bool(record.get("nobots", false)):
			excluded_in_pool += 1
	spawn_report["nobots_in_bot_pool"] = excluded_in_pool
	_report_spawn_filter()
	if not bundle_spawn_refusal.is_empty():
		spawn_report["source"] = "bundle_reprobed"
		spawn_report["spawn_refusal"] = bundle_spawn_refusal
		printerr("MAP_ARENA_BUNDLE_SPAWNS_REPROBED map=%s profile=%s reason=%s proven=%d of %d probe_us=%d"
			% [map_id, profile, bundle_spawn_refusal, int(spawn_report["authored_proven"]),
				int(spawn_report["authored"]), int(spawn_report["probe_us"])])
	return spawn_report


## Runs on every report, filtered or not, so two runs can be diffed.
func _report_spawn_filter() -> void:
	var proven: Array[Dictionary] = []
	for record: Dictionary in spawn_records:
		if spawns_prepared and not bool(record.get("proven", false)):
			continue
		proven.append(record)
	spawn_report["provenance"] = SpawnProvenance.census(proven)
	spawn_report["filter"] = SpawnProvenance.allowed()
	spawn_report["filter_active"] = SpawnProvenance.active()
	spawn_report["load_test"] = SpawnProvenance.load_test()
	spawn_report["usable"] = spawn_points.size()
	spawn_report["bot_usable"] = usable_records(true).size()
	spawn_report["human_usable"] = usable_records(false).size()


## Refuses only when a launch filter leaves no proven start. A short pool is not refused,
## because `SelectRandomFurthestSpawnPoint` has no minimum (g_client.c:341-353).
func _spawn_filter_refusal() -> String:
	if not SpawnProvenance.active() or not spawns_prepared:
		return ""
	var usable := spawn_points.size()
	if usable > 0:
		return ""
	var census: Dictionary = spawn_report.get("provenance", {}) as Dictionary
	var breakdown: Array[String] = []
	for kind: String in SpawnProvenance.KINDS:
		breakdown.append("%s %d" % [kind, int(census.get(kind, 0))])
	var needed := 1
	var message := ("SPAWN FILTER STARVED %s: %s leaves no proven start at all, and a match "
		+ "needs at least one. That map's proven starts are %s. Nothing falls back to the "
		+ "full pool.") % [map_id, SpawnProvenance.describe(), ", ".join(breakdown)]
	push_error(message)
	printerr(message)
	spawn_report["filter_starved"] = {
		"map_id": map_id,
		"usable": usable,
		"needed": needed,
		"filter": SpawnProvenance.allowed(),
		"provenance": census,
	}
	return _error("spawn_filter_starved_%s_%d_of_%d" % [map_id, usable, needed])


func usable_records(is_bot: bool) -> Array[Dictionary]:
	var allowed: Array[Dictionary] = []
	var excluded: Array[Dictionary] = []
	for record: Dictionary in spawn_records:
		if spawns_prepared and not bool(record.get("proven", false)):
			continue
		# Asked of both lists, so the `nobots` fallback cannot put back a filtered population.
		if not SpawnProvenance.permits(record):
			continue
		if SpawnSelection.allows(record, is_bot, true):
			allowed.append(record)
		elif is_bot and allow_excluded_bot_starts and not bool(record.get("nohumans", false)):
			excluded.append(record)
	# g_client.c:404-495, `numAvailSpots == 0`.
	if not allowed.is_empty() or excluded.is_empty():
		return allowed
	allowed.append_array(excluded)
	return allowed


## `SelectRandomFurthestSpawnPoint`, avoiding the actor's own position as `ClientSpawn` passes
## the corpse's (g_client.c:2086-2110). There is no clearance query, because every start has passed the probe.
func choose_spawn(actor: CharacterBody3D, living_actors: Array[CharacterBody3D]) -> Vector3:
	if not is_instance_valid(actor):
		return Vector3.INF
	var is_bot := _actor_is_bot(actor)
	var pool := usable_records(is_bot)
	if pool.is_empty():
		return Vector3.INF
	var occupants: Array = []
	for other: CharacterBody3D in living_actors:
		if not is_instance_valid(other) or other == actor:
			continue
		occupants.append({
			"position": other.global_position,
			# `G_IsAnyClientWithinRadius` skips a dead client; `SpotWouldTelefrag` does not.
			"living": bool(other.get_meta(&"living", true)),
			"team": str(other.get_meta(&"team", "")),
		})
	var chosen: Dictionary = SpawnSelection.select(pool, {
		"avoid_point": actor.global_position,
		"occupants": occupants,
		"is_bot": is_bot,
		"ignore_team": StringName(str(actor.get_meta(&"team", ""))),
		"hull": SpawnMovementLoader.profile().standing_box_size(),
		"honour_nobots": false,
		"rng": spawn_rng,
	})
	var index := int(chosen["index"])
	if index < 0 or index >= pool.size():
		return Vector3.INF
	if is_bot and bool(pool[index].get("nobots", false)):
		spawn_report["nobots_used"] = int(spawn_report.get("nobots_used", 0)) + 1
	return pool[index]["feet"] as Vector3


## q3map2 gives cluster -1 to the void beyond the outer shell, so `cluster_at` is a
## containment test. It is null without a PVS, and the probe's physical tests then judge alone.
func _world_hull() -> RefCounted:
	if _world_hull_attempted:
		return _parsed_world_hull
	var path := str(map_metadata.get("bsp_path", ""))
	# Not latched before the manifest is read, or an arena asked too early would stay empty.
	if path.is_empty():
		return null
	_world_hull_attempted = true
	var visibility: RefCounted = MapVisibility.new()
	if not str(visibility.call("parse", path)).is_empty() or not bool(visibility.call("has_vis")):
		return null
	_parsed_world_hull = visibility
	return _parsed_world_hull


func _rebuild_spawn_points() -> void:
	spawn_points.clear()
	for record: Dictionary in spawn_records:
		if spawns_prepared and not bool(record.get("proven", false)):
			continue
		if not SpawnProvenance.permits(record):
			continue
		spawn_points.append(record["feet"] as Vector3)


## What `nobots` and `nohumans` turn on (`g_client.c:41-52`): an `is_bot` meta, else the
## `bot_NN` node name. Unknown means human, so `nohumans` is honoured.
func _actor_is_bot(actor: CharacterBody3D) -> bool:
	if actor.has_meta(&"is_bot"):
		return bool(actor.get_meta(&"is_bot"))
	return str(actor.name).begins_with("bot_")


func spawn_aim(point: Vector3) -> Vector2:
	for record: Dictionary in spawn_records:
		if point.is_equal_approx(record["feet"] as Vector3):
			return record["aim"] as Vector2
	return Vector2.ZERO


func map_name() -> String:
	return map_id


func map_facts() -> Dictionary:
	return map_metadata


func authored_spawns() -> Array:
	return spawn_records


func team_spawns() -> Array:
	return team_spawn_records


func intermission_spots() -> Array:
	return intermission_records


func target_points() -> Dictionary:
	return target_origins


func escape_volumes() -> RefCounted:
	return escape_zones


func item_drops() -> Array[Dictionary]:
	return map_item_drops


## A missing graph is no failure (a bot-free match must start); an unreadable one is. A start
## that does not route is reported on its `routes` field, not dropped.
func configure_navigation(world: World3D) -> String:
	if navigation != null:
		return ""
	connectivity = &"unproven"
	navigation_status = ""
	if world == null or not is_instance_valid(geometry):
		return _error("navigation_world_missing")
	var path := NavgraphNavigation.cache_path(map_id)
	if not FileAccess.file_exists(path):
		navigation_status = "no_graph"
		navigation = UnroutedNavigation.new()
		return ""
	var started_us := Time.get_ticks_usec()
	var graph_navigation: RefCounted = build_navigation(world)
	navigation_startup_us = Time.get_ticks_usec() - started_us
	if graph_navigation == null:
		navigation_status = "navgraph_unavailable"
		return _error("navigation_graph_unavailable")
	var load_error := str(graph_navigation.get("load_error"))
	if not load_error.is_empty():
		navigation_status = load_error
		return load_error
	navigation = graph_navigation
	navigation_build_count += 1
	_check_spawn_routes(graph_navigation)
	return ""


func build_navigation(world: World3D) -> RefCounted:
	var path := NavgraphNavigation.cache_path(map_id)
	if not FileAccess.file_exists(path):
		return null
	var graph_navigation := NavgraphNavigation.new()
	var dynamic_nodes: Array[Node3D] = []
	var nodes: Variant = reader.get("entity_nodes")
	if nodes is Array:
		for node: Variant in nodes as Array:
			var map_node := node as Node3D
			if map_node == null:
				continue
			var fields := map_node.get("source_fields") as Dictionary
			if fields != null and str(fields.get("classname", "")) in ["func_door", "func_door_rotating", "func_rotating", "func_bobbing", "func_pendulum"]:
				dynamic_nodes.append(map_node)
	graph_navigation.set_dynamic_obstacles(dynamic_nodes)
	graph_navigation.load_graph(path, world)
	return graph_navigation


func _check_spawn_routes(graph_navigation: RefCounted) -> void:
	if spawn_points.is_empty():
		return
	var started_us := Time.get_ticks_usec()
	var anchor: Vector3 = spawn_points[0]
	var routed := 0
	for index: int in spawn_records.size():
		var point: Vector3 = spawn_records[index]["feet"]
		var reachable := true
		if point != anchor:
			for pair: Array in [[anchor, point], [point, anchor]]:
				var route: Dictionary = graph_navigation.call("query_static", pair[0] as Vector3, pair[1] as Vector3)
				if not bool(route.get("reachable", false)):
					reachable = false
					break
		spawn_records[index]["routes"] = reachable
		if reachable:
			routed += 1
	spawn_route_check_us = Time.get_ticks_usec() - started_us
	connectivity = &"proven" if routed == spawn_records.size() else &"partial"


## Unlike the base, a null graph is not a fault; a host that wants bots asks `connectivity`.
func validate() -> String:
	if spawn_points.is_empty():
		return "spawn_points_empty"
	for point: Vector3 in spawn_points:
		if not (is_finite(point.x) and is_finite(point.y) and is_finite(point.z)):
			return "spawn_point_not_finite"
		if not spawn_bounds.has_point(point):
			return "spawn_point_out_of_bounds"
	if navigation != null and not navigation.has_method(&"query"):
		return "navigation_query_missing"
	return ""


func _read_world_bounds() -> String:
	var models: Variant = reader.get("models")
	if not models is Array or (models as Array).is_empty():
		return _error("world_model_missing_%s" % map_id)
	var model: Object = (models as Array)[0]
	if model == null:
		return _error("world_model_missing_%s" % map_id)
	var first := _from_source(model.get("bounds_min") as Vector3)
	var second := _from_source(model.get("bounds_max") as Vector3)
	var low := Vector3(minf(first.x, second.x), minf(first.y, second.y), minf(first.z, second.z))
	var high := Vector3(maxf(first.x, second.x), maxf(first.y, second.y), maxf(first.z, second.z))
	world_bounds = AABB(low, high - low)
	if not world_bounds.has_volume():
		return _error("world_model_degenerate_%s" % map_id)
	spawn_bounds = world_bounds
	world_min_y = world_bounds.position.y - 5.0
	return ""


func _view_request(material_script: Script, roots: Array[String]) -> MapLoadExtension.ViewRequest:
	var wanted := MapLoadExtension.ViewRequest.new()
	wanted.sky = MapLoadProfile.policy(profile, "sky")
	wanted.light_grid = MapLoadProfile.policy(profile, "light_grid")
	wanted.speakers = allow_speakers and MapLoadProfile.policy(profile, "speakers")
	wanted.material_script = material_script
	wanted.roots = roots
	wanted.original_textures = MapLoadProfile.policy(profile, "reads_player_textures") \
		and not DevSwitches.flag(DevSwitches.PLAYER_TEXTURES)
	return wanted


## Made at run time so the private reader keeps its manifest hash. A curved patch still builds
## a mesh, since its collision is cut from that tessellation, but gets no material.
func _collision_only_reader(base: Script) -> Script:
	var script := GDScript.new()
	script.source_code = "\n".join(PackedStringArray([
		"extends \"%s\"" % base.resource_path,
		"func add_brush_meshes(_bsp_model: BSPModel, _parent: Node) -> void:",
		"\tpass",
		"func material_from_path(_texture_id: int, _lightmap_id: int) -> Material:",
		"\treturn null",
		"",
	]))
	if script.reload() != OK:
		push_error("map_arena collision-only reader did not compile for %s" % map_id)
		return null
	return script


func _liquid_scene(tracked_path: String, manifest_key: String) -> Variant:
	if ResourceLoader.exists(tracked_path):
		var tracked: Variant = load(tracked_path)
		if tracked != null:
			return tracked
	return load(str(runtime_metadata.get(manifest_key, "")))


## One `G_SetItemBox` box swept 4096 units down per item. An unreadable BSP warns, never fails.
func _read_item_drops() -> bool:
	map_item_drops.clear()
	items_dropped_in_solid = 0
	var records: Variant = reader.get("entity_records")
	if not records is Array or (records as Array).is_empty():
		return false
	var result: Dictionary = MapEntityItems.drops(records as Array, str(map_metadata.get("bsp_path", "")))
	if not str(result.error).is_empty():
		push_warning("map_arena items %s: %s" % [map_id, result.error])
		return false
	map_item_drops.assign(result.rows as Array)
	items_dropped_in_solid = int(result.startsolid)
	return true


## Walks the records itself rather than through `_import_spawns`, because the baked deathmatch pool must not depend on it.
func _index_team_spawns() -> void:
	team_spawn_records.clear()
	if not is_instance_valid(reader):
		return
	var records: Variant = reader.get("entity_records")
	if not records is Array:
		return
	for raw: Variant in records as Array:
		var record := raw as Dictionary
		if record == null:
			continue
		var record_fields := record.get("fields", {}) as Dictionary
		if record_fields == null:
			continue
		var classname := str(record_fields.get("classname", "")).to_lower()
		if classname not in TEAM_CLASSES:
			continue
		var entity: Dictionary = record_fields.duplicate(true)
		entity["classname"] = classname
		entity["_source_index"] = int(record.get("index", -1))
		entity["_raw_fields"] = record_fields.duplicate(true)
		entity["origin"] = _from_source(_source_vector(str(record_fields.get("origin", ""))))
		if record_fields.has("angle"):
			entity["angle"] = float(record_fields.angle)
		team_spawn_records.append(_spawn_record(entity, classname, "team"))


## `SelectCTFSpawnPoint` (`g_team.c:1204-1226`). `sg_rtppoints` rotates all four classes and
## only two are guaranteed, so the deathmatch fall-through is load-bearing.
func choose_team_spawn(spawn_class: String, actor: CharacterBody3D, living_actors: Array[CharacterBody3D]) -> Vector3:
	if not is_instance_valid(actor):
		return Vector3.INF
	var occupants: Array = []
	for other: CharacterBody3D in living_actors:
		if not is_instance_valid(other) or other == actor:
			continue
		occupants.append({
			"position": other.global_position,
			"living": bool(other.get_meta(&"living", true)),
			"team": str(other.get_meta(&"team", "")),
		})
	var chosen: Dictionary = SpawnSelection.select_team(team_spawn_records, {
		"classname": spawn_class,
		"occupants": occupants,
		"hull": SpawnMovementLoader.profile().standing_box_size(),
		"rng": spawn_rng,
	})
	var index := int(chosen["index"])
	if index < 0 or index >= team_spawn_records.size():
		return choose_spawn(actor, living_actors)
	return team_spawn_records[index]["feet"] as Vector3


## Splits on spaces only, unlike `_source_vector`. Merging the two would change which origins a zone reads.
static func _escape_origin(value: Variant) -> Vector3:
	var parts := str(value).split_floats(" ", false)
	if parts.size() < 3:
		return Vector3.ZERO
	return Vector3(parts[0], parts[1], parts[2])


## Serves both load paths, because the bundle reader restores the nodes' fields, bounds and hulls first.
func _index_escapes() -> void:
	escape_zones = EscapeZones.new()
	_escape_nodes.clear()
	var nodes: Variant = reader.get("entity_nodes")
	if not nodes is Array:
		return
	for raw_node: Variant in nodes as Array:
		var node := raw_node as Node3D
		if node == null:
			continue
		var node_fields := node.get("source_fields") as Dictionary
		if node_fields == null:
			continue
		if str(node_fields.get("classname", "")).to_lower() != "trigger_escape":
			continue
		# Relative to the entity origin: `trap_SetBrushModel` plus `SV_LinkEntity` (`sv_world.c:270-273`).
		var node_bounds: AABB = node.get("bounds_source")
		var entity_origin := _escape_origin(node_fields.get("origin", "0 0 0"))
		escape_zones.add(AABB(node_bounds.position + entity_origin, node_bounds.size), node_fields)
		_escape_nodes.append(node)


## For an exact `trap_EntityContact` against the hulls; null once freed with the geometry.
func escape_node(index: int) -> Node3D:
	if index < 0 or index >= _escape_nodes.size():
		return null
	var node := _escape_nodes[index]
	return node if is_instance_valid(node) else null


func _load_manifest() -> String:
	if not FileAccess.file_exists(MANIFEST_PATH):
		return _error("runtime_not_prepared")
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST_PATH))
	if not parsed is Dictionary:
		return _error("manifest_invalid")
	runtime_metadata = (parsed as Dictionary).duplicate(true)
	# A build has none of these files; the bundle's own `payload_sha256` guards it.
	var verifiable := OS.has_feature("editor")
	if verifiable:
		if str(runtime_metadata.get("tool_commit", "")) != EXPECTED_TOOL_COMMIT:
			return _error("manifest_tool_mismatch")
		for prefix: String in ["reader", "material", "tool_reader", "tool_scene", "tool_math"]:
			var resource := str(runtime_metadata.get(prefix + "_resource", ""))
			var expected_hash := str(runtime_metadata.get(prefix + "_sha256", ""))
			if resource.is_empty() or expected_hash.is_empty() or FileAccess.get_sha256(resource) != expected_hash:
				return _error("runtime_dependency_missing_or_changed_%s" % prefix)
		for raw_dependency: Variant in runtime_metadata.get("dependencies", []):
			var dependency := raw_dependency as Dictionary
			var resource := str(dependency.get("resource", ""))
			var expected_hash := str(dependency.get("sha256", ""))
			if resource.is_empty() or expected_hash.is_empty() or FileAccess.get_sha256(resource) != expected_hash:
				return _error("runtime_manifest_dependency_mismatch")
	var entry: Dictionary = {}
	for raw_map: Variant in runtime_metadata.get("maps", []):
		var candidate := raw_map as Dictionary
		if candidate != null and str(candidate.get("id", "")) == map_id:
			entry = candidate
			break
	if entry.is_empty():
		return _error("not_in_manifest_%s" % map_id)
	if str(entry.get("status", "")) != "available":
		return _error("unavailable_%s" % map_id)
	if verifiable:
		for pair: Array in [["bsp_path", "bsp_sha256"], ["tex_path", "tex_sha256"]]:
			var path := str(entry.get(pair[0], ""))
			var expected_hash := str(entry.get(pair[1], ""))
			if path.is_empty() or expected_hash.is_empty() or FileAccess.get_sha256(path) != expected_hash:
				return _error("private_input_missing_or_changed_%s" % map_id)
	map_metadata = entry
	return ""


func _release() -> void:
	if is_instance_valid(geometry):
		geometry.queue_free()
	geometry = null
	if is_instance_valid(environment):
		environment.queue_free()
	environment = null
	if is_instance_valid(model_lighting):
		model_lighting.queue_free()
	model_lighting = null
	# Silence them now, or the old map's loops play over the new one's until freed.
	if is_instance_valid(speakers):
		speakers.call("reset_audio")
		speakers.queue_free()
	speakers = null
	speaker_summary = {}
	# Clear these too, or an arena reused for a second map would answer plausibly with the first map's tables.
	map_item_drops.clear()
	items_dropped_in_solid = 0
	escape_zones = EscapeZones.new()
	_escape_nodes.clear()
	team_spawn_records.clear()
	if is_instance_valid(reader):
		reader.queue_free()
	reader = null
	_baked_prepared.clear()
	_baked_report.clear()
	bundle_spawn_refusal = ""
	_parsed_world_hull = null
	_world_hull_attempted = false
	_intermission_records = []
	_target_origins = {}
	_authored_entity_tables_read = false
	load_source = &"live"
	if _extension_started != null:
		var started := _extension_started
		_extension_started = null
		started.released(self)


func _error(reason: String) -> String:
	return "%s_%s" % [error_prefix, reason]


func _to_source(point: Vector3) -> Vector3:
	return SourceAxes.to_source(point, SOURCE_UNITS_PER_METRE)


func _from_source(point: Vector3) -> Vector3:
	return SourceAxes.to_port(point, SOURCE_UNITS_PER_METRE)
