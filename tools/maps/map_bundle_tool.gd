extends SceneTree
## Bakes and proves map bundles. Modes: bake, bakeall, surveyall, respawn, verify, time, arenatime,
## packedscene, verifypacked, invalidate; arguments `<mode> <map_id|all|id,id,...> [profile]`.

const MapArena = preload("res://scripts/adapters/maps/map_arena.gd")
const MapLoadProfile = preload("res://scripts/adapters/maps/map_load_profile.gd")
const MapBundleFormat = preload("res://scripts/adapters/maps/map_bundle_format.gd")
const MapTextureStore = preload("res://scripts/adapters/maps/map_texture_store.gd")
const MapBundleReader = preload("res://scripts/adapters/maps/map_bundle_reader.gd")
const MapSmokeEmitters = preload("res://scripts/presentation/maps/map_smoke_emitters.gd")
const MapMaterialsScript = preload("res://scripts/presentation/maps/map_materials.gd")

const BUNDLE_ROOT := "res://assets/_restricted_derivatives/map_bundles"
const SURVEY_PATH := BUNDLE_ROOT + "/texture_survey.json"
const SURVEY_KEYS_DIR := BUNDLE_ROOT + "/survey"
const SURVEY_KEYS_FORMAT := "sg.maps.survey_keys/1"
const SURVEY_BAKE_ENV := "SMOKING_MAP_BUNDLE_SURVEY_BAKE"


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var arguments: PackedStringArray = OS.get_cmdline_user_args()
	if arguments.size() < 2:
		printerr("usage: <bake|verify|time|packedscene|invalidate> <map_id> [profile]"
			+ " | bakeall|surveyall|respawn <all|id,id,...> <profile>")
		quit(2)
		return
	var mode := arguments[0]
	var map_id := arguments[1]
	var profile: StringName = MapLoadProfile.PLAY
	if arguments.size() >= 3:
		profile = StringName(arguments[2])
		if not MapLoadProfile.known(profile):
			printerr("unknown profile %s" % arguments[2])
			quit(2)
			return
	var chosen_mesh_mode := String(OS.get_environment("SMOKING_MAP_BUNDLE_MESHES"))
	if chosen_mesh_mode in ["res", "blob"]:
		MapBundleFormat.mesh_mode = chosen_mesh_mode
	var chosen_payload := String(OS.get_environment("SMOKING_MAP_BUNDLE_PAYLOAD"))
	if chosen_payload in ["packedscene", "blob"]:
		MapBundleFormat.payload_mode = chosen_payload
	# Off unless asked for. With sharing on and no survey behind it, a bake shares nothing and says so.
	MapTextureStore.enabled = not String(OS.get_environment("SMOKING_MAP_BUNDLE_SHARE")).is_empty()
	if MapTextureStore.enabled:
		print("MAP_BUNDLE_SHARING keys=%d" % MapTextureStore.load_shared_keys())
	bundle_profile = profile
	var code := 0
	match mode:
		"bake": code = await _bake(map_id, profile)
		"bakeall": code = await _bake_all(profile, _wanted_ids(map_id))
		"surveyall":
			if MapTextureStore.enabled:
				printerr("surveyall measures the unshared images; unset SMOKING_MAP_BUNDLE_SHARE")
				code = 2
			else:
				write_key_lists = true
				bake_bundles = not String(OS.get_environment(SURVEY_BAKE_ENV)).is_empty()
				code = await _bake_all(profile, _wanted_ids(map_id))
		"arenatime":
			if map_id == "all":
				code = await _arena_time_all(profile)
			else:
				code = await _arena_time(map_id, profile)
		"respawn": code = await _respawn_all(_wanted_ids(map_id))
		"verify": code = await _verify(map_id, profile)
		"time": code = await _time(map_id, profile)
		"packedscene": code = await _packedscene(map_id, profile)
		"verifypacked": code = await _verify_packed(map_id, profile)
		"invalidate": code = _invalidate(map_id)
		_:
			printerr("unknown mode %s" % mode)
			code = 2
	quit(code)


## One bundle per map per profile: profiles differ in resolution and tree, so none serves both.
var bundle_profile: StringName = MapLoadProfile.PLAY

var write_key_lists := false
var bake_bundles := true


func _bundle_path(map_id: String) -> String:
	return "%s/%s.%s.mapbundle" % [BUNDLE_ROOT, map_id, bundle_profile]


## Empty means the whole lane, spelled `all`: a positional argument left out is more likely a mistake.
static func _wanted_ids(argument: String) -> PackedStringArray:
	if argument.is_empty() or argument == "all":
		return PackedStringArray()
	var wanted := PackedStringArray()
	for raw: String in argument.split(",", false):
		var id := raw.strip_edges()
		if not id.is_empty() and not wanted.has(id):
			wanted.append(id)
	return wanted


## Hashes come off the files on disk, not the manifest row: a bundle load never checks that row.
func _expected_keys(map_id: String) -> Dictionary:
	var manifest := _manifest()
	var entry := _manifest_entry(manifest, map_id)
	if entry.is_empty():
		return {}
	return {
		"map_id": map_id,
		# A capture bundle handed to a match would draw the map at half resolution with no error.
		"profile": String(bundle_profile),
		"godot": str(Engine.get_version_info()["string"]),
		# Not the Godot version: a `res://override.cfg` can switch the solver without changing a tracked file.
		"physics": str(ProjectSettings.get_setting("physics/3d/physics_engine", "")),
		"bsp_sha256": FileAccess.get_sha256(str(entry.get("bsp_path", ""))),
		"tex_sha256": FileAccess.get_sha256(str(entry.get("tex_path", ""))),
		"pipeline_sha256": MapBundleFormat.structure_key(manifest),
		"spawn_sha256": MapBundleFormat.spawn_key(),
	}


func _bake(map_id: String, profile: StringName) -> int:
	var holder := Node3D.new()
	root.add_child(holder)
	await process_frame
	var keys := _expected_keys(map_id)
	if keys.is_empty():
		printerr("%s is not in the staged manifest" % map_id)
		return 1
	var loaded := await _live_load(holder, map_id, profile)
	if not str(loaded["error"]).is_empty():
		printerr("live load failed: %s" % loaded["error"])
		return 1
	var arena: RefCounted = loaded["arena"]
	var header := keys.duplicate()
	header["mesh_mode"] = MapBundleFormat.mesh_mode
	header["baked_at"] = Time.get_datetime_string_from_system(true)
	header["godot"] = Engine.get_version_info()["string"]
	header["derived"] = _derived_facts(arena, loaded["raw_records"] as Array)
	var began := Time.get_ticks_usec()
	var failure := MapBundleFormat.bake(_bundle_path(map_id), arena.get("geometry") as Node3D, header)
	var bake_us := Time.get_ticks_usec() - began
	arena.call("release")
	if not failure.is_empty():
		printerr("bake failed: %s" % failure)
		return 1
	var bytes := _bundle_bytes(map_id)
	print("MAP_BUNDLE_BAKE %s payload=%s write=%.1f ms bytes=%d total=%.2f MiB"
		% [map_id, MapBundleFormat.payload_mode, float(bake_us) / 1000.0, bytes,
			float(bytes) / 1048576.0])
	return 0


## Unshared, it writes `shared_keys.json`; with `SMOKING_MAP_BUNDLE_SHARE` set, those images become store files.
func _bake_all(profile: StringName, wanted: PackedStringArray = PackedStringArray()) -> int:
	var every_map := wanted.is_empty()
	var whole_lane := every_map and not write_key_lists
	var baked_ids := PackedStringArray()
	var manifest := _manifest()
	var holder := Node3D.new()
	root.add_child(holder)
	await process_frame
	var seen_in_maps: Dictionary = {}
	var key_bytes: Dictionary = {}
	var rows: Array = []
	var failures: Array[String] = []
	var total_bytes := 0
	var began_all := Time.get_ticks_usec()
	for raw: Variant in manifest.get("maps", []):
		var entry := raw as Dictionary
		if entry == null or str(entry.get("status", "")) != "available":
			continue
		var map_id := str(entry.get("id", ""))
		if not every_map and not wanted.has(map_id):
			continue
		baked_ids.append(map_id)
		var keys := _expected_keys(map_id)
		if keys.is_empty():
			failures.append("%s: not in the staged manifest" % map_id)
			continue
		var loaded := await _live_load(holder, map_id, profile)
		if not str(loaded["error"]).is_empty():
			failures.append("%s: %s" % [map_id, loaded["error"]])
			continue
		var arena: RefCounted = loaded["arena"]
		var scene := arena.get("geometry") as Node3D
		var inventory := MapTextureStore.survey(scene)
		var map_texture_bytes := 0
		for key: Variant in inventory:
			var bytes := int((inventory[key] as Dictionary)["bytes"])
			map_texture_bytes += bytes
			key_bytes[key] = bytes
			seen_in_maps[key] = int(seen_in_maps.get(key, 0)) + 1
		var bake_us := 0
		var failure := ""
		if bake_bundles:
			var header := keys.duplicate()
			header["mesh_mode"] = MapBundleFormat.mesh_mode
			header["baked_at"] = Time.get_datetime_string_from_system(true)
			header["godot"] = Engine.get_version_info()["string"]
			header["derived"] = _derived_facts(arena, loaded["raw_records"] as Array)
			var began := Time.get_ticks_usec()
			failure = MapBundleFormat.bake(_bundle_path(map_id), scene, header)
			bake_us = Time.get_ticks_usec() - began
		arena.call("release")
		(loaded["parent"] as Node3D).queue_free()
		await process_frame
		if not failure.is_empty():
			failures.append("%s: %s" % [map_id, failure])
			continue
		var bytes := _bundle_bytes(map_id) if bake_bundles else 0
		total_bytes += bytes
		var row := {
			"map_id": map_id, "bytes": bytes, "textures": inventory.size(),
			"texture_bytes": map_texture_bytes, "write_us": bake_us,
		}
		rows.append(row)
		if write_key_lists:
			var write_failure := _write_key_list(map_id, profile, row, inventory)
			if not write_failure.is_empty():
				failures.append("%s: %s" % [map_id, write_failure])
				continue
		print("MAP_BUNDLE_BAKEALL %s bytes=%d (%.2f MiB) textures=%d texture_bytes=%d write=%.0f ms"
			% [map_id, bytes, float(bytes) / 1048576.0, inventory.size(),
				map_texture_bytes, float(bake_us) / 1000.0])

	# A typo in the map list fails here rather than ship a bundle it never wrote.
	for asked: String in wanted:
		if not baked_ids.has(asked):
			failures.append("%s: not offered by the staged manifest as available" % asked)

	var unique_bytes := 0
	var carried_bytes := 0
	var shared_keys := PackedStringArray()
	var shared_unique := 0
	var shared_carried := 0
	for key: Variant in seen_in_maps:
		var bytes := int(key_bytes[key])
		var maps := int(seen_in_maps[key])
		unique_bytes += bytes
		carried_bytes += bytes * maps
		if maps > 1:
			shared_keys.append(str(key))
			shared_unique += bytes
			shared_carried += bytes * maps
	# Whole-lane measurements: a subset would call shared keys unduplicated, and sharing acts on them.
	if write_key_lists:
		print("MAP_BUNDLE_SURVEYALL maps=%d key lists in %s; shared_keys.json and "
			% [baked_ids.size(), SURVEY_KEYS_DIR] + "texture_survey.json are the union of them and are not written here")
	elif not whole_lane:
		print("MAP_BUNDLE_BAKEALL_SUBSET maps=%d of the lane; texture_survey.json and "
			% baked_ids.size() + "shared_keys.json left as the last whole-lane pass wrote them")
	if whole_lane:
		MapBundleFormat._ensure_lane(SURVEY_PATH)
		var survey_handle := FileAccess.open(SURVEY_PATH, FileAccess.WRITE)
		if survey_handle != null:
			survey_handle.store_string(JSON.stringify({
				"profile": String(profile), "maps": rows,
				"distinct_images": seen_in_maps.size(), "duplicated_images": shared_keys.size(),
				"unique_image_bytes": unique_bytes, "carried_image_bytes": carried_bytes,
				"duplicated_unique_bytes": shared_unique, "duplicated_carried_bytes": shared_carried,
				"bundle_bytes": total_bytes, "sharing": MapTextureStore.enabled,
			}, "  "))
			survey_handle.close()
		# A sharing pass must not rewrite the verdict it acts on.
		if not MapTextureStore.enabled:
			var keys_handle := FileAccess.open(MapTextureStore.SHARED_KEYS_PATH, FileAccess.WRITE)
			if keys_handle != null:
				keys_handle.store_string(JSON.stringify({"keys": Array(shared_keys)}))
				keys_handle.close()
	var store := MapTextureStore.measure_store()
	for line: String in failures:
		printerr("BAKEALL_FAILURE %s" % line)
	print("MAP_BUNDLE_BAKEALL_TOTAL profile=%s maps=%d failures=%d bundles=%.1f MiB "
		% [profile, rows.size(), failures.size(), float(total_bytes) / 1048576.0]
		+ "store=%.1f MiB (%d files) images_distinct=%d images_duplicated=%d "
		% [float(int(store["bytes"])) / 1048576.0, int(store["files"]),
			seen_in_maps.size(), shared_keys.size()]
		+ "image_bytes_carried=%.1f MiB image_bytes_unique=%.1f MiB duplication=%.1f%% wall=%.0f s"
		% [float(carried_bytes) / 1048576.0, float(unique_bytes) / 1048576.0,
			100.0 * float(carried_bytes - unique_bytes) / maxf(1.0, float(carried_bytes)),
			float(Time.get_ticks_usec() - began_all) / 1e6])
	return 1 if not failures.is_empty() else 0


func _write_key_list(map_id: String, profile: StringName, row: Dictionary,
		inventory: Dictionary) -> String:
	MapBundleFormat._ensure_lane(SURVEY_KEYS_DIR + "/x")
	var images: Array = []
	for key: Variant in inventory:
		images.append({"key": str(key), "bytes": int((inventory[key] as Dictionary)["bytes"])})
	var document := {
		"format": SURVEY_KEYS_FORMAT, "map_id": map_id, "profile": String(profile),
		"textures": int(row["textures"]), "texture_bytes": int(row["texture_bytes"]),
		"bundle_bytes": int(row["bytes"]), "write_us": int(row["write_us"]),
		"images": images,
	}
	var target := "%s/%s.keys.json" % [SURVEY_KEYS_DIR, map_id]
	var temporary := "%s.%d.tmp" % [target, OS.get_process_id()]
	var handle := FileAccess.open(temporary, FileAccess.WRITE)
	if handle == null:
		return "cannot write %s" % temporary
	handle.store_string(JSON.stringify(document))
	handle.close()
	if DirAccess.rename_absolute(temporary, target) != OK:
		DirAccess.remove_absolute(temporary)
		return "cannot move %s into place" % target
	print("MAP_BUNDLE_SURVEYALL_MAP %s textures=%d texture_bytes=%d bundle_bytes=%d"
		% [map_id, int(row["textures"]), int(row["texture_bytes"]), int(row["bytes"])])
	return ""


func _derived_facts(arena: RefCounted, raw_records: Array) -> Dictionary:
	var facts := {
		"raw_spawn_records": raw_records,
		"world_bounds": _aabb_array(arena.get("world_bounds")),
		"entity_count": int(arena.get("entity_count")),
		"surface_count": int(arena.get("surface_count")),
		"hull_repair": arena.get("hull_repair"),
		"spawn_records": arena.get("spawn_records"),
		"spawn_report": arena.get("spawn_report"),
		"map_item_drops": arena.get("map_item_drops"),
		"items_dropped_in_solid": int(arena.get("items_dropped_in_solid")),
	}
	# Without the reader's facts a bundle's dedicated server would have no doors or breakables, silently.
	facts.merge(MapBundleReader.bakeable_facts(arena.get("reader") as Node,
		arena.get("geometry") as Node3D))
	# A clean content import has no developer `.smoke` sidecar: keep the model boxes smoke needs.
	var reader: Node = arena.get("reader") as Node
	var wanted := MapSmokeEmitters.smoke_models(facts.get("entity_records", []) as Array)
	wanted.sort()
	facts["smoke_model_bounds"] = MapSmokeEmitters.model_bounds(reader.get("models"), "", "", wanted)
	return facts


func _live_load(holder: Node3D, map_id: String, profile: StringName) -> Dictionary:
	var parent := Node3D.new()
	parent.name = "Live_" + map_id
	holder.add_child(parent)
	var arena: RefCounted = MapArena.new()
	arena.set("map_id", map_id)
	arena.set("profile", profile)
	# Always the importer: else a bake copies a bundle and `verify` proves it identical to itself.
	arena.set("allow_bundle", false)
	var began := Time.get_ticks_usec()
	var error := str(arena.call("load_into", parent))
	var load_us := Time.get_ticks_usec() - began
	if not error.is_empty():
		return {"error": error, "arena": arena, "parent": parent, "load_us": load_us}
	# The pool as authored, before the probe: a bundle answers `load_into` and `prepare_spawns` apart.
	var raw_records: Array = []
	for record: Dictionary in arena.get("spawn_records") as Array:
		raw_records.append(record.duplicate(true))
	await physics_frame
	var spawn_began := Time.get_ticks_usec()
	arena.call("prepare_spawns", parent)
	return {
		"error": "",
		"arena": arena,
		"parent": parent,
		"raw_records": raw_records,
		"load_us": load_us,
		"spawn_us": Time.get_ticks_usec() - spawn_began,
	}


func _respawn_all(wanted: PackedStringArray) -> int:
	var manifest := _manifest()
	var holder := Node3D.new()
	root.add_child(holder)
	await process_frame
	var failures: Array[String] = []
	var done := PackedStringArray()
	var began_all := Time.get_ticks_usec()
	for raw: Variant in manifest.get("maps", []):
		var entry := raw as Dictionary
		if entry == null or str(entry.get("status", "")) != "available":
			continue
		var map_id := str(entry.get("id", ""))
		if not wanted.is_empty() and not wanted.has(map_id):
			continue
		done.append(map_id)
		var failure: String = await _respawn(holder, map_id)
		if not failure.is_empty():
			failures.append("%s: %s" % [map_id, failure])
	for asked: String in wanted:
		if not done.has(asked):
			failures.append("%s: not offered by the staged manifest as available" % asked)
	for line: String in failures:
		printerr("RESPAWN_FAILURE %s" % line)
	print("MAP_BUNDLE_RESPAWN_TOTAL profile=%s maps=%d failures=%d wall=%.1f s" % [bundle_profile,
		done.size() - failures.size(), failures.size(), float(Time.get_ticks_usec() - began_all) / 1e6])
	return 1 if not failures.is_empty() else 0


## Proves the authored starts again on the bundle's own geometry; rewrites only the spawn facts.
func _respawn(holder: Node3D, map_id: String) -> String:
	var keys := _expected_keys(map_id)
	if keys.is_empty():
		return "not in the staged manifest"
	var path := _bundle_path(map_id)
	# On stale geometry, rewriting the pool would stamp a current key on a stale bundle.
	var structure_keys := keys.duplicate()
	structure_keys.erase("spawn_sha256")
	var checked := MapBundleFormat.read_header(path, structure_keys)
	if not str(checked["error"]).is_empty():
		return "%s (the structure is stale or absent: that needs a full bakeall, not a respawn)" % checked["error"]
	var began := Time.get_ticks_usec()
	var parent := Node3D.new()
	parent.name = "Respawn_" + map_id
	holder.add_child(parent)
	var arena: RefCounted = MapArena.new()
	arena.set("map_id", map_id)
	arena.set("profile", bundle_profile)
	arena.set("serve_baked_spawns", false)
	var error := str(arena.call("load_into", parent))
	var failure := ""
	if not error.is_empty():
		failure = "bundle load failed: %s" % error
	elif arena.get("load_source") != &"bundle":
		failure = "the load did not use the bundle: %s" % arena.get("bundle_refusal")
	if failure.is_empty():
		# The bake's order: one physics frame, then the probe.
		await physics_frame
		var probe_began := Time.get_ticks_usec()
		arena.call("prepare_spawns", parent)
		var probe_us := Time.get_ticks_usec() - probe_began
		var report: Dictionary = (arena.get("spawn_report") as Dictionary).duplicate(true)
		report.erase("source")
		report.erase("spawn_refusal")
		var records: Array = arena.get("spawn_records")
		failure = MapBundleFormat.rewrite_spawns(path, {"spawn_records": records, "spawn_report": report},
			str(keys["spawn_sha256"]))
		if failure.is_empty():
			var proven := 0
			for record: Dictionary in records:
				if bool(record.get("proven", false)):
					proven += 1
			print("MAP_BUNDLE_RESPAWN %s profile=%s proven=%d of %d probe=%.0f ms total=%.0f ms"
				% [map_id, bundle_profile, proven, records.size(), float(probe_us) / 1000.0,
					float(Time.get_ticks_usec() - began) / 1000.0])
	arena.call("release")
	parent.queue_free()
	await process_frame
	return failure


func _verify(map_id: String, profile: StringName) -> int:
	var holder := Node3D.new()
	root.add_child(holder)
	await process_frame
	var keys := _expected_keys(map_id)
	if keys.is_empty():
		printerr("%s is not in the staged manifest" % map_id)
		return 1
	var loaded := await _live_load(holder, map_id, profile)
	if not str(loaded["error"]).is_empty():
		printerr("live load failed: %s" % loaded["error"])
		return 1
	var arena: RefCounted = loaded["arena"]
	var live := arena.get("geometry") as Node3D

	var bundle := MapBundleFormat.load_bundle(_bundle_path(map_id), keys)
	if not str(bundle["error"]).is_empty():
		printerr("bundle load failed: %s" % bundle["error"])
		return 1
	var baked := bundle["scene"] as Node3D
	holder.add_child(baked)
	# `water_volume.gd` measures itself deferred from `_ready`; comparing now reports zero bounds.
	await process_frame
	var derived: Dictionary = bundle.get("derived", {})
	# Before the tree compare: adopting puts back the plain `var`s a `PackedScene` drops.
	var reader_differences := _compare_reader(map_id, arena, derived, baked, holder)

	var all_differences := _compare(live, baked, "")
	var differences: Array[String] = []
	var layered: Array[String] = []
	for line: String in all_differences:
		if "layers" in line or "layer " in line:
			layered.append(line)
		else:
			differences.append(line)
	differences.append_array(_compare_derived(arena, derived))
	differences.append_array(reader_differences)

	var refusals := _refusal_checks(map_id, keys)
	arena.call("release")

	for line: String in differences:
		printerr("DIFFERENCE %s" % line)
	for line: String in layered:
		printerr("LAYERED_TEXTURE_KNOWN_GAP %s" % line)
	for line: String in refusals:
		printerr("INVALIDATION %s" % line)
	print("MAP_BUNDLE_VERIFY %s nodes=%d shapes=%d surfaces=%d spawns=%d differences=%d layered_gaps=%d invalidation_cases=%d invalidation_failures=%d"
		% [map_id, _count(baked), _count_class(baked, "CollisionShape3D"),
			_count_surfaces(baked), (derived.get("spawn_records", []) as Array).size(),
			differences.size(), layered.size(),
			MapBundleFormat.BAKE_SOURCES.size() + 8, refusals.size()])
	return 0 if differences.is_empty() and refusals.is_empty() else 1


## Every way a bundle must stop being served, each a named refusal with no scene; returns the misbehaving.
func _refusal_checks(map_id: String, keys: Dictionary) -> Array[String]:
	var failures: Array[String] = []
	var path := _bundle_path(map_id)
	failures.append_array(_source_refusal_checks(map_id, keys))

	var moved_bsp := keys.duplicate()
	moved_bsp["bsp_sha256"] = "0".repeat(64)
	var bsp_result := MapBundleFormat.load_bundle(path, moved_bsp)
	if str(bsp_result["error"]) != "mapbundle_bsp_sha256_mismatch" or bsp_result["scene"] != null:
		failures.append("a changed BSP hash gave %s" % bsp_result["error"])

	for pair: Array in [["godot", "0.0.0-never"], ["physics", "NoSuchSolver"]]:
		var moved := keys.duplicate()
		moved[pair[0]] = pair[1]
		var result := MapBundleFormat.load_bundle(path, moved)
		if str(result["error"]) != "mapbundle_%s_mismatch" % pair[0] or result["scene"] != null:
			failures.append("a changed %s gave %s" % [pair[0], result["error"]])

	var moved_pipeline := keys.duplicate()
	moved_pipeline["pipeline_sha256"] = "0".repeat(64)
	var pipeline_result := MapBundleFormat.load_bundle(path, moved_pipeline)
	if str(pipeline_result["error"]) != "mapbundle_pipeline_sha256_mismatch" \
		or pipeline_result["scene"] != null:
		failures.append("a changed pipeline hash gave %s" % pipeline_result["error"])

	var moved_spawn := keys.duplicate()
	moved_spawn["spawn_sha256"] = "0".repeat(64)
	failures.append_array(_spawn_refusal_failures(MapBundleFormat.load_bundle(path, moved_spawn),
		"a changed spawn hash"))

	# Under `user://`, so an interrupted run leaves no stray bundle in the lane.
	var older := FileAccess.get_file_as_bytes(path)
	var older_path := "user://map_bundle_tool_schema1_probe.mapbundle"
	var older_writer := FileAccess.open(older_path, FileAccess.WRITE) if older.size() > 8 else null
	if older_writer == null:
		failures.append("the schema 1 probe could not be written")
	else:
		older.encode_u32(4, MapBundleFormat.SCHEMA_VERSION - 1)
		older_writer.store_buffer(older)
		older_writer.close()
		var older_result := MapBundleFormat.load_bundle(older_path, keys)
		DirAccess.remove_absolute(ProjectSettings.globalize_path(older_path))
		if str(older_result["error"]) != "mapbundle_schema_unsupported" or older_result["scene"] != null:
			failures.append("a schema %d bundle gave %s" % [MapBundleFormat.SCHEMA_VERSION - 1, older_result["error"]])

	var payload := path.get_basename() + ".scene.res"
	if FileAccess.file_exists(payload):
		var original := FileAccess.get_file_as_bytes(payload)
		var tampered := original.duplicate()
		tampered[tampered.size() - 1] = (tampered[tampered.size() - 1] + 1) % 256
		var writer := FileAccess.open(payload, FileAccess.WRITE)
		if writer != null:
			writer.store_buffer(tampered)
			writer.close()
		var tampered_result := MapBundleFormat.load_bundle(path, keys)
		if str(tampered_result["error"]) != "mapbundle_payload_sha256_mismatch" \
			or tampered_result["scene"] != null:
			failures.append("a tampered payload gave %s" % tampered_result["error"])
		var restore_payload := FileAccess.open(payload, FileAccess.WRITE)
		if restore_payload != null:
			restore_payload.store_buffer(original)
			restore_payload.close()

	# A verify leaves the lane as it found it: every companion file invalidation removes is put back.
	var saved: Dictionary = {}
	for target: String in _companions(map_id):
		if FileAccess.file_exists(target):
			saved[target] = FileAccess.get_file_as_bytes(target)
	if _invalidate(map_id) != 0:
		failures.append("explicit invalidation did not remove the bundle")
	var absent := MapBundleFormat.load_bundle(path, keys)
	if str(absent["error"]) != "mapbundle_absent" or absent["scene"] != null:
		failures.append("an invalidated bundle gave %s" % absent["error"])
	for target: String in saved:
		var restore := FileAccess.open(target, FileAccess.WRITE)
		if restore != null:
			restore.store_buffer(saved[target] as PackedByteArray)
			restore.close()
	return failures


const _PROBE_LINES: Dictionary[String, String] = {
	"gd": "\nconst _MAP_BUNDLE_KEY_PROBE := 0\n",
	"cfg": "\nprobe=1\n",
	"gdshader": "\nconst int PROBE = 0;\n",
	"gdshaderinc": "\nconst int PROBE = 0;\n",
}


## Each file plus one appended line, as an override, never written. The line is code or a value:
## a blank line moves no key where comments do not count.
func _source_refusal_checks(map_id: String, keys: Dictionary) -> Array[String]:
	var failures: Array[String] = []
	var path := _bundle_path(map_id)
	var manifest := _manifest()
	for source: String in MapBundleFormat.BAKE_SOURCES:
		if not FileAccess.file_exists(source):
			failures.append("%s is in the key and not on disk, so its cell can never move" % source)
			continue
		var perturbed := FileAccess.get_file_as_bytes(source)
		perturbed.append_array(str(_PROBE_LINES.get(source.get_extension(), "\n")).to_utf8_buffer())
		var overrides := {source: perturbed}
		var moved := keys.duplicate()
		moved["pipeline_sha256"] = MapBundleFormat.structure_key(manifest, overrides)
		moved["spawn_sha256"] = MapBundleFormat.spawn_key(overrides)
		var result := MapBundleFormat.load_bundle(path, moved)
		if MapBundleFormat.SPAWN_SOURCES.has(source):
			if moved["pipeline_sha256"] != keys["pipeline_sha256"]:
				failures.append("touching spawn source %s moved the structure key" % source)
			failures.append_array(_spawn_refusal_failures(result, "touching %s" % source))
		else:
			if moved["spawn_sha256"] != keys["spawn_sha256"]:
				failures.append("touching structure source %s moved the spawn key" % source)
			if str(result["error"]) != "mapbundle_pipeline_sha256_mismatch" or result["scene"] != null:
				failures.append("touching %s gave %s, not a refusal" % [source, result["error"]])
	return failures


func _spawn_refusal_failures(result: Dictionary, what: String) -> Array[String]:
	var failures: Array[String] = []
	var scene := result.get("scene") as Node
	if not str(result["error"]).is_empty() or scene == null:
		failures.append("%s refused the bundle (%s) where only its pool should go" % [what, result["error"]])
	if str(result.get("spawn_error", "")) != "mapbundle_spawn_sha256_mismatch":
		failures.append("%s gave spawn_error %s, not mapbundle_spawn_sha256_mismatch" % [what, result.get("spawn_error", "")])
	var derived: Dictionary = result.get("derived", {})
	for fact: String in MapBundleFormat.SPAWN_FACTS:
		if derived.has(fact):
			failures.append("%s still served the baked %s" % [what, fact])
	if not derived.has("raw_spawn_records"):
		failures.append("%s lost the authored starts the pool is proven again from" % what)
	if scene != null:
		scene.free()
	return failures


## Byte for byte, node by node in order: no `is_equal_approx`, no tolerance.
func _compare(live: Node, baked: Node, path: String) -> Array[String]:
	var differences: Array[String] = []
	var here := path + "/" + str(live.name)
	if str(live.name) != str(baked.name):
		differences.append("%s: name %s vs %s" % [here, live.name, baked.name])
		return differences
	if live.get_class() != baked.get_class():
		differences.append("%s: class %s vs %s" % [here, live.get_class(), baked.get_class()])
		return differences
	if live is Node3D:
		var a := (live as Node3D).transform
		var b := (baked as Node3D).transform
		if a != b:
			differences.append("%s: transform %s vs %s" % [here, a, b])
	if live is CollisionObject3D:
		if (live as CollisionObject3D).collision_layer != (baked as CollisionObject3D).collision_layer:
			differences.append("%s: collision_layer" % here)
		if (live as CollisionObject3D).collision_mask != (baked as CollisionObject3D).collision_mask:
			differences.append("%s: collision_mask" % here)
	if live is CollisionShape3D:
		differences.append_array(_compare_shape(live as CollisionShape3D, baked as CollisionShape3D, here))
	if live is MeshInstance3D:
		differences.append_array(_compare_mesh(live as MeshInstance3D, baked as MeshInstance3D, here))
	var live_meta := live.get_meta_list()
	var baked_meta := baked.get_meta_list()
	if live_meta.size() != baked_meta.size():
		differences.append("%s: %d meta keys vs %d" % [here, live_meta.size(), baked_meta.size()])
	for key: StringName in live_meta:
		if not baked.has_meta(key):
			differences.append("%s: meta %s missing" % [here, key])
			continue
		if var_to_bytes(live.get_meta(key)) != var_to_bytes(baked.get_meta(key)):
			differences.append("%s: meta %s differs" % [here, key])
	differences.append_array(_compare_script_state(live, baked, here, path.is_empty()))
	if live.get_child_count() != baked.get_child_count():
		differences.append("%s: %d children vs %d" % [here, live.get_child_count(), baked.get_child_count()])
		return differences
	for index: int in live.get_child_count():
		differences.append_array(_compare(live.get_child(index), baked.get_child(index), here))
	return differences


## `PackedScene` silently drops every plain `var`, so each is enumerated. The baked root carries no
## script: a bake strips the live root's `BSPScene.gd`, whose variables nothing reads.
func _compare_script_state(live: Node, baked: Node, here: String,
		is_root: bool = false) -> Array[String]:
	var differences: Array[String] = []
	if is_root:
		if baked.get_script() != null:
			differences.append("%s: the baked root carries a script (%s)"
				% [here, (baked.get_script() as Script).resource_path])
		return differences
	var script := live.get_script() as Script
	if script == null or baked.get_script() == null:
		if (script == null) != (baked.get_script() == null):
			differences.append("%s: one side has a script" % here)
		return differences
	for property: Dictionary in script.get_script_property_list():
		var usage := int(property.get("usage", 0))
		if usage & PROPERTY_USAGE_SCRIPT_VARIABLE == 0:
			continue
		var name := str(property["name"])
		var one: Variant = live.get(name)
		var two: Variant = baked.get(name)
		if one is Object or two is Object:
			if (one == null) != (two == null):
				differences.append("%s: %s is null on one side" % [here, name])
			continue
		if one is Array or one is Dictionary or one is PackedVector3Array \
			or one is PackedStringArray or one is PackedInt32Array or one is PackedFloat32Array:
			if typeof(one) != typeof(two) or one.size() != two.size():
				differences.append("%s: %s holds %s vs %s" % [here, name, one, two]
					if typeof(one) != typeof(two)
					else "%s: %s has %d entries vs %d" % [here, name, one.size(), two.size()])
			continue
		if var_to_bytes(one) != var_to_bytes(two):
			differences.append("%s: %s is %s vs %s" % [here, name, one, two])
	return differences


func _compare_shape(live: CollisionShape3D, baked: CollisionShape3D, here: String) -> Array[String]:
	var differences: Array[String] = []
	if live.disabled != baked.disabled:
		differences.append("%s: disabled" % here)
	if (live.shape == null) != (baked.shape == null):
		differences.append("%s: one shape is null" % here)
		return differences
	if live.shape == null:
		return differences
	if live.shape.get_class() != baked.shape.get_class():
		differences.append("%s: shape %s vs %s" % [here, live.shape.get_class(), baked.shape.get_class()])
		return differences
	if live.shape is ConcavePolygonShape3D:
		var a := live.shape as ConcavePolygonShape3D
		var b := baked.shape as ConcavePolygonShape3D
		if a.backface_collision != b.backface_collision:
			differences.append("%s: backface_collision" % here)
		if a.get_faces().to_byte_array() != b.get_faces().to_byte_array():
			differences.append("%s: %d faces differ byte for byte" % [here, a.get_faces().size() / 3])
	elif live.shape is ConvexPolygonShape3D:
		if (live.shape as ConvexPolygonShape3D).points.to_byte_array() \
			!= (baked.shape as ConvexPolygonShape3D).points.to_byte_array():
			differences.append("%s: convex points differ" % here)
	elif live.shape is BoxShape3D:
		if (live.shape as BoxShape3D).size != (baked.shape as BoxShape3D).size:
			differences.append("%s: box size" % here)
	return differences


func _compare_mesh(live: MeshInstance3D, baked: MeshInstance3D, here: String) -> Array[String]:
	var differences: Array[String] = []
	if live.visible != baked.visible:
		differences.append("%s: visible" % here)
	# The save can drop an override's parameter: a `Color` in a `vec4` uniform came back unset.
	if (live.material_override == null) != (baked.material_override == null):
		differences.append("%s: one material_override is null" % here)
	elif live.material_override != null:
		differences.append_array(_compare_material(live.material_override, baked.material_override, "%s (override)" % here))
	var a := live.mesh as ArrayMesh
	var b := baked.mesh as ArrayMesh
	if (a == null) != (b == null):
		differences.append("%s: one mesh is null" % here)
		return differences
	if a == null:
		return differences
	if a.get_surface_count() != b.get_surface_count():
		differences.append("%s: %d surfaces vs %d" % [here, a.get_surface_count(), b.get_surface_count()])
		return differences
	for surface: int in a.get_surface_count():
		if a.surface_get_format(surface) != b.surface_get_format(surface):
			differences.append("%s#%d: format" % [here, surface])
		var live_arrays: Array = a.surface_get_arrays(surface)
		var baked_arrays: Array = b.surface_get_arrays(surface)
		for channel: int in Mesh.ARRAY_MAX:
			var one: Variant = live_arrays[channel] if channel < live_arrays.size() else null
			var two: Variant = baked_arrays[channel] if channel < baked_arrays.size() else null
			if (one == null) != (two == null):
				differences.append("%s#%d: channel %d present on one side" % [here, surface, channel])
				continue
			if one == null:
				continue
			if var_to_bytes(one) != var_to_bytes(two):
				differences.append("%s#%d: channel %d differs byte for byte" % [here, surface, channel])
		var live_material := a.surface_get_material(surface)
		var baked_material := b.surface_get_material(surface)
		if (live_material == null) != (baked_material == null):
			differences.append("%s#%d: one material is null" % [here, surface])
			continue
		if live_material != null:
			differences.append_array(_compare_material(live_material, baked_material,
				"%s#%d" % [here, surface]))
	return differences


## Textures by the bytes the GPU samples: object identity never survives a round trip.
func _compare_material(live: Material, baked: Material, here: String) -> Array[String]:
	var differences: Array[String] = []
	if live.get_class() != baked.get_class():
		differences.append("%s: material %s vs %s" % [here, live.get_class(), baked.get_class()])
		return differences
	if live is ShaderMaterial:
		var a := live as ShaderMaterial
		var b := baked as ShaderMaterial
		if (a.shader == null) != (b.shader == null):
			differences.append("%s: one shader is null" % here)
			return differences
		if a.shader != null and a.shader.code != b.shader.code:
			differences.append("%s: shader code differs" % here)
		if a.shader != null:
			for uniform: Dictionary in a.shader.get_shader_uniform_list():
				var name := str(uniform["name"])
				var one: Variant = a.get_shader_parameter(name)
				var two: Variant = b.get_shader_parameter(name)
				if one is TextureLayered or two is TextureLayered:
					# An `animMap` stage's `Texture2DArray` is a `TextureLayered`, not a `Texture2D`.
					differences.append_array(_compare_layered(one, two, here, name))
				elif one is Texture2D or two is Texture2D:
					differences.append_array(_compare_texture(one, two, here, name))
				elif one is Array and two is Array:
					if (one as Array).size() != (two as Array).size():
						differences.append("%s: uniform %s has %d entries vs %d"
							% [here, name, (one as Array).size(), (two as Array).size()])
					else:
						for frame: int in (one as Array).size():
							differences.append_array(_compare_texture((one as Array)[frame],
								(two as Array)[frame], here, "%s[%d]" % [name, frame]))
				elif var_to_bytes(one) != var_to_bytes(two):
					differences.append("%s: uniform %s differs" % [here, name])
	elif live is BaseMaterial3D:
		if (live as BaseMaterial3D).albedo_color != (baked as BaseMaterial3D).albedo_color:
			differences.append("%s: albedo_color" % here)
	return differences


func _compare_layered(one: Variant, two: Variant, here: String, name: String) -> Array[String]:
	var differences: Array[String] = []
	if (one is TextureLayered) != (two is TextureLayered):
		differences.append("%s: uniform %s is layered on one side" % [here, name])
		return differences
	var first := one as TextureLayered
	var second := two as TextureLayered
	if first.get_layers() != second.get_layers():
		differences.append("%s: uniform %s has %d layers vs %d"
			% [here, name, first.get_layers(), second.get_layers()])
		return differences
	for layer: int in first.get_layers():
		var a := first.get_layer_data(layer)
		var b := second.get_layer_data(layer)
		if (a == null) != (b == null):
			differences.append("%s: uniform %s layer %d null on one side" % [here, name, layer])
		elif a != null and a.get_data() != b.get_data():
			differences.append("%s: uniform %s layer %d bytes differ" % [here, name, layer])
	return differences


func _compare_texture(one: Variant, two: Variant, here: String, name: String) -> Array[String]:
	var differences: Array[String] = []
	if (one is Texture2D) != (two is Texture2D):
		differences.append("%s: uniform %s is a texture on one side" % [here, name])
		return differences
	if not one is Texture2D:
		if var_to_bytes(one) != var_to_bytes(two):
			differences.append("%s: uniform %s differs" % [here, name])
		return differences
	var first := (one as Texture2D).get_image()
	var second := (two as Texture2D).get_image()
	if (first == null) != (second == null):
		differences.append("%s: uniform %s one image is null" % [here, name])
	elif first != null:
		if first.get_size() != second.get_size() or first.get_format() != second.get_format():
			differences.append("%s: uniform %s image shape differs" % [here, name])
		elif first.get_data() != second.get_data():
			differences.append("%s: uniform %s image bytes differ" % [here, name])
	return differences


func _compare_derived(arena: RefCounted, derived: Dictionary) -> Array[String]:
	var differences: Array[String] = []
	var bounds := _aabb_array(arena.get("world_bounds"))
	if var_to_bytes(bounds) != var_to_bytes(derived.get("world_bounds", [])):
		differences.append("derived: world_bounds %s vs %s" % [bounds, derived.get("world_bounds", [])])
	if int(arena.get("entity_count")) != int(derived.get("entity_count", -1)):
		differences.append("derived: entity_count")
	var live_drops: Array = arena.get("map_item_drops")
	var baked_drops: Array = derived.get("map_item_drops", [])
	if live_drops.size() != baked_drops.size():
		differences.append("derived: %d item drops vs %d" % [live_drops.size(), baked_drops.size()])
	elif var_to_bytes(live_drops) != var_to_bytes(baked_drops):
		for index: int in live_drops.size():
			if var_to_bytes(live_drops[index]) != var_to_bytes(baked_drops[index]):
				differences.append("derived: item drop %d: %s vs %s"
					% [index, live_drops[index], baked_drops[index]])
	if int(arena.get("items_dropped_in_solid")) != int(derived.get("items_dropped_in_solid", -1)):
		differences.append("derived: items_dropped_in_solid %d vs %d"
			% [int(arena.get("items_dropped_in_solid")), int(derived.get("items_dropped_in_solid", -1))])
	var live_records: Array = arena.get("spawn_records")
	var baked_records: Array = derived.get("spawn_records", [])
	if live_records.size() != baked_records.size():
		differences.append("derived: %d spawn records vs %d" % [live_records.size(), baked_records.size()])
		return differences
	for index: int in live_records.size():
		var one: Dictionary = live_records[index]
		var two: Dictionary = baked_records[index]
		# `probe` holds the run's timings, the one field that may differ.
		for key: String in ["spawn_id", "origin", "tier", "classname", "entity_index",
				"nobots", "nohumans", "proven", "probed", "team", "part", "trio",
				"spawnflags", "angle_degrees"]:
			if var_to_bytes(one.get(key)) != var_to_bytes(two.get(key)):
				differences.append("derived: spawn %d key %s: %s vs %s"
					% [index, key, one.get(key), two.get(key)])
		for key: String in ["feet", "source_feet", "source_origin", "aim"]:
			if one.get(key) != two.get(key):
				differences.append("derived: spawn %d key %s: %s vs %s"
					% [index, key, one.get(key), two.get(key)])
	return differences


## Prints the path each load took, so no number comes from a silent fallback. The bundle goes first.
func _arena_time(map_id: String, profile: StringName) -> int:
	var holder := Node3D.new()
	root.add_child(holder)
	await process_frame
	var bundled := await _timed_arena(holder, map_id, profile, true)
	var live := await _timed_arena(holder, map_id, profile, false)
	if not str(bundled["error"]).is_empty() or not str(live["error"]).is_empty():
		printerr("arena load failed: bundle=%s live=%s" % [bundled["error"], live["error"]])
		return 1
	print("MAP_ARENA_TIME %s profile=%s bundle=%.0f ms source=%s refusal=%s "
		% [map_id, profile, float(int(bundled["us"])) / 1000.0, bundled["source"],
			str(bundled["refusal"]) if not str(bundled["refusal"]).is_empty() else "-"]
		+ "live=%.0f ms source=%s speedup=%.1fx spawns=%d/%d"
		% [float(int(live["us"])) / 1000.0, live["source"],
			float(int(live["us"])) / maxf(1.0, float(int(bundled["us"]))),
			int(bundled["spawns"]), int(live["spawns"])])
	return 0 if str(bundled["source"]) == "bundle" else 1


func _arena_time_all(profile: StringName) -> int:
	var manifest := _manifest()
	var holder := Node3D.new()
	root.add_child(holder)
	await process_frame
	var bundled_ok := 0
	var live_ok := 0
	var total := 0
	var bundle_us := 0
	var live_us := 0
	var problems: Array[String] = []
	for raw: Variant in manifest.get("maps", []):
		var entry := raw as Dictionary
		if entry == null or str(entry.get("status", "")) != "available":
			continue
		var map_id := str(entry.get("id", ""))
		total += 1
		var bundled := await _timed_arena(holder, map_id, profile, true)
		var live := await _timed_arena(holder, map_id, profile, false)
		bundle_us += int(bundled["us"])
		live_us += int(live["us"])
		if str(bundled["error"]).is_empty() and str(bundled["source"]) == "bundle":
			bundled_ok += 1
		else:
			problems.append("%s: bundle run gave error=%s source=%s refusal=%s"
				% [map_id, bundled["error"], bundled["source"], bundled["refusal"]])
		if str(live["error"]).is_empty() and str(live["source"]) == "live":
			live_ok += 1
		else:
			problems.append("%s: fallback run gave error=%s source=%s"
				% [map_id, live["error"], live["source"]])
		if int(bundled["spawns"]) != int(live["spawns"]):
			problems.append("%s: %d usable starts from the bundle vs %d live"
				% [map_id, int(bundled["spawns"]), int(live["spawns"])])
		print("MAP_ARENA_BATCH %s profile=%s bundle=%.0f ms live=%.0f ms starts=%d/%d"
			% [map_id, profile, float(int(bundled["us"])) / 1000.0,
				float(int(live["us"])) / 1000.0, int(bundled["spawns"]), int(live["spawns"])])
	for line: String in problems:
		printerr("MAP_ARENA_BATCH_PROBLEM %s" % line)
	print("MAP_ARENA_BATCH_TOTAL profile=%s maps=%d bundle_ok=%d fallback_ok=%d problems=%d "
		% [profile, total, bundled_ok, live_ok, problems.size()]
		+ "bundle_total=%.1f s live_total=%.1f s speedup=%.1fx"
		% [float(bundle_us) / 1e6, float(live_us) / 1e6,
			float(live_us) / maxf(1.0, float(bundle_us))])
	return 0 if problems.is_empty() and bundled_ok == total and live_ok == total else 1


func _timed_arena(holder: Node3D, map_id: String, profile: StringName,
		use_bundle: bool) -> Dictionary:
	var parent := Node3D.new()
	parent.name = "Arena_%s_%s" % [map_id, "bundle" if use_bundle else "live"]
	holder.add_child(parent)
	var arena: RefCounted = MapArena.new()
	arena.set("map_id", map_id)
	arena.set("profile", profile)
	arena.set("allow_bundle", use_bundle)
	# As `map_arena_factory.for_id` sets it, so the timed call includes the probe.
	arena.set("prepare_spawns_on_load", true)
	var began := Time.get_ticks_usec()
	var error := str(arena.call("load_into", parent))
	var us := Time.get_ticks_usec() - began
	var outcome := {
		"error": error, "us": us,
		"source": String(arena.get("load_source")),
		"refusal": str(arena.get("bundle_refusal")),
		"spawns": (arena.get("spawn_points") as Array).size(),
	}
	arena.call("release")
	parent.queue_free()
	await process_frame
	return outcome


## Every consumer of `arena.reader` guards on `is_instance_valid`: a wrong stand-in gives no doors, no error.
func _compare_reader(map_id: String, arena: RefCounted, derived: Dictionary,
		baked: Node3D, holder: Node3D) -> Array[String]:
	var differences: Array[String] = []
	var manifest := _manifest()
	var entry := _manifest_entry(manifest, map_id)
	var stand_in: Node = MapBundleReader.new()
	holder.add_child(stand_in)
	var roots: Array[String] = []
	for root: Variant in entry.get("material_roots", []):
		roots.append(str(root))
	var failure := str(stand_in.call("adopt", derived, baked, {
		"bsp_path": str(entry.get("bsp_path", "")),
		"material_bridge": MapMaterialsScript,
		"material_roots": roots,
		"picmip": -1,
		"texture_filter": "",
	}))
	if not failure.is_empty():
		differences.append("reader: adopt refused with %s" % failure)
		return differences
	var live: Node = arena.get("reader") as Node
	if (live.get("resolver") == null) != (stand_in.get("resolver") == null):
		differences.append("reader: one side has no material resolver")
	var live_textures: Array = live.get("textures")
	var baked_textures: Array = stand_in.get("textures")
	if live_textures.size() != baked_textures.size():
		differences.append("reader: %d textures vs %d" % [live_textures.size(), baked_textures.size()])
	else:
		for index: int in live_textures.size():
			if str(live_textures[index].get("name")) != str(baked_textures[index].get("name")) \
				or int(live_textures[index].get("flags")) != int(baked_textures[index].get("flags")) \
				or int(live_textures[index].get("content_flags")) != int(baked_textures[index].get("content_flags")):
				differences.append("reader: texture %d differs" % index)
	differences.append_array(_compare_culling(live, stand_in))
	var live_records: Array = live.get("entity_records")
	var baked_records: Array = stand_in.get("entity_records")
	if var_to_bytes(live_records) != var_to_bytes(baked_records):
		differences.append("reader: %d entity records vs %d, or their fields differ"
			% [live_records.size(), baked_records.size()])
	var live_nodes: Array = live.get("entity_nodes")
	var baked_nodes: Array = stand_in.get("entity_nodes")
	if live_nodes.size() != baked_nodes.size():
		differences.append("reader: %d entity nodes vs %d" % [live_nodes.size(), baked_nodes.size()])
		return differences
	for index: int in live_nodes.size():
		var one := live_nodes[index] as Node3D
		var two := baked_nodes[index] as Node3D
		for field: String in ["entity_id", "material_hint"]:
			if str(one.get(field)) != str(two.get(field)):
				differences.append("reader: entity %d %s: %s vs %s"
					% [index, field, one.get(field), two.get(field)])
		if one.get("bounds_source") != two.get("bounds_source"):
			differences.append("reader: entity %d bounds_source" % index)
		if one.get("initial_transform") != two.get("initial_transform"):
			differences.append("reader: entity %d initial_transform" % index)
		if var_to_bytes(one.get("source_fields")) != var_to_bytes(two.get("source_fields")):
			differences.append("reader: entity %d source_fields" % index)
		var one_hulls: Array = one.get("trigger_shapes")
		var two_hulls: Array = two.get("trigger_shapes")
		if one_hulls.size() != two_hulls.size():
			differences.append("reader: entity %d has %d trigger hulls vs %d"
				% [index, one_hulls.size(), two_hulls.size()])
			continue
		for hull: int in one_hulls.size():
			if (one_hulls[hull] as ConvexPolygonShape3D).points.to_byte_array() \
				!= (two_hulls[hull] as ConvexPolygonShape3D).points.to_byte_array():
				differences.append("reader: entity %d trigger hull %d differs byte for byte"
					% [index, hull])
	return differences


## Byte for byte: the tree compare sees the culler's plain `var`s by size only. Both null is a load that does not cull.
func _compare_culling(live: Node, stand_in: Node) -> Array[String]:
	var differences: Array[String] = []
	var live_culler: Variant = live.get("vis_culler")
	var baked_culler: Variant = stand_in.get("vis_culler")
	if is_instance_valid(live_culler) != is_instance_valid(baked_culler):
		differences.append("reader: one side has a vis culler")
		return differences
	if not is_instance_valid(live_culler):
		return differences
	var live_tables: Variant = live.get("visibility")
	var baked_tables: Variant = stand_in.get("visibility")
	if live_tables == null or baked_tables == null:
		differences.append("reader: one side has no PVS tables")
		return differences
	if var_to_bytes((live_tables as Object).call("to_facts")) != var_to_bytes((baked_tables as Object).call("to_facts")):
		differences.append("reader: the PVS tables differ")
	var live_geometry := (live_culler as Node).get("space_root") as Node
	var baked_geometry := (baked_culler as Node).get("space_root") as Node
	if live_geometry == null or baked_geometry == null:
		differences.append("reader: a vis culler has no space root")
		return differences
	var one: Dictionary = (live_culler as Node).call("registration", live_geometry)
	var two: Dictionary = (baked_culler as Node).call("registration", baked_geometry)
	if var_to_bytes(one) != var_to_bytes(two):
		differences.append("reader: the culler registers %d groups and %d entities vs %d and %d, or they differ"
			% [(one["groups"] as Array).size(), (one["entities"] as Array).size(),
				(two["groups"] as Array).size(), (two["entities"] as Array).size()])
	return differences


func _time(map_id: String, profile: StringName) -> int:
	var holder := Node3D.new()
	root.add_child(holder)
	await process_frame
	var keys := _expected_keys(map_id)
	if keys.is_empty():
		printerr("%s is not in the staged manifest" % map_id)
		return 1

	# Re-hashing the BSP, the .tex and the pipeline is part of a bundle load's cost.
	var bundle_began := Time.get_ticks_usec()
	var bundle := MapBundleFormat.load_bundle(_bundle_path(map_id), _expected_keys(map_id))
	var bundle_us := Time.get_ticks_usec() - bundle_began
	if not str(bundle["error"]).is_empty():
		printerr("bundle load failed: %s" % bundle["error"])
		return 1
	var baked := bundle["scene"] as Node3D
	holder.add_child(baked)
	await physics_frame
	var bundle_ready_us := Time.get_ticks_usec() - bundle_began
	baked.queue_free()
	await process_frame

	var loaded := await _live_load(holder, map_id, profile)
	if not str(loaded["error"]).is_empty():
		printerr("live load failed: %s" % loaded["error"])
		return 1
	var arena: RefCounted = loaded["arena"]
	var live_us := int(loaded["load_us"])
	var spawn_us := int(loaded["spawn_us"])
	arena.call("release")

	print("MAP_BUNDLE_TIME %s payload=%s live=%.0f ms live_spawns=%.0f ms live_total=%.0f ms "
		% [map_id, MapBundleFormat.payload_mode, float(live_us) / 1000.0,
			float(spawn_us) / 1000.0, float(live_us + spawn_us) / 1000.0]
		+ "bundle=%.0f ms bundle_in_tree=%.0f ms speedup=%.1fx bytes=%d"
		% [float(bundle_us) / 1000.0, float(bundle_ready_us) / 1000.0,
			float(live_us + spawn_us) / maxf(1.0, float(bundle_ready_us)),
			_bundle_bytes(map_id)])
	return 0


func _packedscene(map_id: String, profile: StringName) -> int:
	var holder := Node3D.new()
	root.add_child(holder)
	await process_frame
	var loaded := await _live_load(holder, map_id, profile)
	if not str(loaded["error"]).is_empty():
		printerr("live load failed: %s" % loaded["error"])
		return 1
	var arena: RefCounted = loaded["arena"]
	var live := arena.get("geometry") as Node3D
	MapBundleFormat.own_subtree(live, live)
	var packed := PackedScene.new()
	if packed.pack(live) != OK:
		printerr("PackedScene.pack refused the tree")
		return 1
	var path := "%s/%s.scene.res" % [BUNDLE_ROOT, map_id]
	DirAccess.make_dir_recursive_absolute(BUNDLE_ROOT)
	var write_began := Time.get_ticks_usec()
	if ResourceSaver.save(packed, path, ResourceSaver.FLAG_COMPRESS) != OK:
		printerr("could not save %s" % path)
		return 1
	var write_us := Time.get_ticks_usec() - write_began
	arena.call("release")
	await process_frame

	var read_began := Time.get_ticks_usec()
	var reloaded: PackedScene = ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE)
	var read_us := Time.get_ticks_usec() - read_began
	if reloaded == null:
		printerr("could not read %s back" % path)
		return 1
	var instance_began := Time.get_ticks_usec()
	var scene := reloaded.instantiate() as Node3D
	var instance_us := Time.get_ticks_usec() - instance_began
	holder.add_child(scene)
	await physics_frame
	var ready_us := Time.get_ticks_usec() - read_began
	print("MAP_BUNDLE_PACKEDSCENE %s write=%.0f ms read=%.0f ms instantiate=%.0f ms in_tree=%.0f ms bytes=%d"
		% [map_id, float(write_us) / 1000.0, float(read_us) / 1000.0,
			float(instance_us) / 1000.0, float(ready_us) / 1000.0,
			FileAccess.get_file_as_bytes(path).size()])
	return 0


func _verify_packed(map_id: String, profile: StringName) -> int:
	var holder := Node3D.new()
	root.add_child(holder)
	await process_frame
	var path := "%s/%s.scene.res" % [BUNDLE_ROOT, map_id]
	var reloaded: PackedScene = ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE)
	if reloaded == null:
		printerr("no packed scene at %s - run the packedscene mode first" % path)
		return 1
	var baked := reloaded.instantiate() as Node3D
	holder.add_child(baked)
	var loaded := await _live_load(holder, map_id, profile)
	if not str(loaded["error"]).is_empty():
		printerr("live load failed: %s" % loaded["error"])
		return 1
	var arena: RefCounted = loaded["arena"]
	var differences := _compare(arena.get("geometry") as Node3D, baked, "")
	arena.call("release")
	for line: String in differences:
		printerr("DIFFERENCE %s" % line)
	print("MAP_BUNDLE_VERIFY_PACKED %s nodes=%d differences=%d"
		% [map_id, _count(baked), differences.size()])
	return 0 if differences.is_empty() else 1


func _invalidate(map_id: String) -> int:
	var path := _bundle_path(map_id)
	var removed := 0
	for target: String in _companions(map_id):
		if FileAccess.file_exists(target):
			if DirAccess.remove_absolute(ProjectSettings.globalize_path(target)) != OK:
				printerr("could not remove %s" % target)
				return 1
			removed += 1
	print("MAP_BUNDLE_INVALIDATE %s removed=%d" % [map_id, removed])
	return 0


## Every payload kind: a payload left beside a removed header is a third state the design refuses.
func _companions(map_id: String) -> Array[String]:
	var path := _bundle_path(map_id)
	return [path, path.get_basename() + ".materials.res", path.get_basename() + ".scene.res"]



func _bundle_bytes(map_id: String) -> int:
	var bytes := 0
	for target: String in _companions(map_id):
		if FileAccess.file_exists(target):
			bytes += FileAccess.get_file_as_bytes(target).size()
	return bytes


func _aabb_array(bounds: AABB) -> Array:
	return [bounds.position.x, bounds.position.y, bounds.position.z,
		bounds.size.x, bounds.size.y, bounds.size.z]


func _count_class(node: Node, wanted: String) -> int:
	var found := 1 if node.get_class() == wanted else 0
	for child: Node in node.get_children():
		found += _count_class(child, wanted)
	return found


func _count_surfaces(node: Node) -> int:
	var found := 0
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		found += (node as MeshInstance3D).mesh.get_surface_count()
	for child: Node in node.get_children():
		found += _count_surfaces(child)
	return found


func _count(node: Node) -> int:
	var found := 1
	for child: Node in node.get_children():
		found += _count(child)
	return found


func _manifest() -> Dictionary:
	if not FileAccess.file_exists(MapArena.MANIFEST_PATH):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(MapArena.MANIFEST_PATH))
	return (parsed as Dictionary) if parsed is Dictionary else {}


func _manifest_entry(manifest: Dictionary, map_id: String) -> Dictionary:
	for raw: Variant in manifest.get("maps", []):
		var candidate := raw as Dictionary
		if candidate != null and str(candidate.get("id", "")) == map_id:
			return candidate
	return {}
