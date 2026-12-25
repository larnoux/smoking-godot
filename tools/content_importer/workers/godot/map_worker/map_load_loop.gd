class_name SgMapWorkerLoad
extends SceneTree
## Loads maps from a mounted map pack the way a shipped game does. In this consumer root `project.binary` lacks the `editor`
## feature and no lane is on disk, so `MapArena.load_into` refuses a live import: a map that loads came from the pack's bundle.
##     <exe> --headless -- pack=<abs .pck> maps=<id,id,...> [profiles=collision,play] [record=<abs bake_record.json>]
## Exit 0 when every load and check succeeded, 1 when one did not, 2 bad arguments, 3 the pack did not mount.

const ArenaScript = preload("res://scripts/adapters/maps/map_arena.gd")
const ProfileScript = preload("res://scripts/adapters/maps/map_load_profile.gd")
const ViewsScript = preload("res://sg_map_worker/map_load_views.gd")
const ChecksScript = preload("res://scripts/adapters/content/map_pack_checks.gd")
const MANIFEST := "res://assets/_restricted_derivatives/reference_maps/manifest.json"
## Loaded, not preloaded, and checked, as `release_data_pack.gd` does.
const GAME_FORMAT := "res://scripts/adapters/release/map_game_format.gd"


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var options := _options()
	if not options.has("pack") or not options.has("maps"):
		printerr("MAP_LOAD usage: -- pack=<abs .pck> maps=<id,id,...> [profiles=collision,play] [record=<abs bake_record.json>]")
		quit(2)
		return
	var profiles: PackedStringArray = PackedStringArray(["collision", "play"])
	if options.has("profiles"):
		profiles = String(options["profiles"]).split(",", false)
	var maps: PackedStringArray = String(options["maps"]).split(",", false)
	await process_frame
	var manifest_before := FileAccess.file_exists(MANIFEST)
	var began := Time.get_ticks_usec()
	var mounted := ProjectSettings.load_resource_pack(String(options["pack"]), false)
	var mount_ms := float(Time.get_ticks_usec() - began) / 1000.0
	print("MAP_LOAD_MOUNT ok=%s ms=%.1f manifest_before=%s manifest_after=%s" % [
		str(mounted).to_lower(), mount_ms, str(manifest_before).to_lower(), str(FileAccess.file_exists(MANIFEST)).to_lower()])
	if not mounted:
		quit(3)
		return
	var record_failures := 0
	if options.has("record"):
		record_failures = _check_record(String(options["record"]), maps)
	var loads := 0
	var successes := 0
	for map_id: String in maps:
		for profile: String in profiles:
			loads += 1
			if await _load_one(map_id.strip_edges(), StringName(profile.strip_edges())):
				successes += 1
	print("MAP_LOAD_TOTAL maps=%d loads=%d ok=%d failures=%d record_failures=%d" % [
		maps.size(), loads, successes, loads - successes + record_failures, record_failures])
	quit(0 if successes == loads and record_failures == 0 else 1)


func _options() -> Dictionary:
	var parsed: Dictionary = {}
	for argument: String in OS.get_cmdline_user_args():
		var at := argument.find("=")
		if at > 0:
			parsed[argument.substr(0, at)] = argument.substr(at + 1)
	return parsed


## The checks of a game start, in its order. Returns 0 or 1: a failed step ends the chain, as the next needs its answer.
func _check_record(path: String, maps: PackedStringArray) -> int:
	var read: Dictionary = ChecksScript.read_record(path)
	if not bool(read.get("ok", false)):
		_say("read", false, str(read.get("reason", "no_reason")), "", str(read.get("detail", "")))
		return 1
	var record: Dictionary = read["record"]
	_say("read", true, "-", "maps=%d" % (record["maps"] as Array).size(), "-")
	var ids: Array = []
	for id: String in maps:
		ids.append(id.strip_edges())
	var probed: Dictionary = ChecksScript.probe(record, ids)
	if not bool(probed.get("ok", false)):
		_say("probe", false, str(probed.get("reason", "no_reason")), "", str(probed.get("detail", "")))
		return 1
	_say("probe", true, "-", "files=%d hashed_bytes=%d msec=%d" % [int(probed["files"]), int(probed["hashed_bytes"]), int(probed["msec"])], "-")
	var script := load(GAME_FORMAT) as GDScript
	if script == null or not script.can_instantiate():
		_say("compatible", false, "map_game_format_unavailable", "", "%s is missing or does not compile in this build" % GAME_FORMAT)
		return 1
	var expected: Variant = script.call("expected")
	if typeof(expected) != TYPE_DICTIONARY:
		_say("compatible", false, "map_game_format_no_answer", "", "expected() returned %s" % type_string(typeof(expected)))
		return 1
	var compared: Dictionary = ChecksScript.compatible(record, expected as Dictionary)
	var shown := JSON.stringify(expected)
	if not bool(compared.get("ok", false)):
		_say("compatible", false, str(compared.get("reason", "no_reason")), "", "%s | game=%s" % [str(compared.get("detail", "")), shown])
		return 1
	_say("compatible", true, "-", "", shown)
	return 0


func _say(step: String, ok: bool, reason: String, numbers: String, detail: String) -> void:
	print("MAP_LOAD_RECORD step=%s ok=%s reason=%s %s detail=%s" % [step, str(ok).to_lower(), reason, "n=0" if numbers.is_empty() else numbers, detail.replace("\n", " ")])


func _load_one(map_id: String, profile: StringName) -> bool:
	var holder := Node3D.new()
	holder.name = "Holder_" + map_id
	root.add_child(holder)
	var arena = ArenaScript.new()
	arena.map_id = map_id
	arena.profile = profile
	var views = null
	if profile == ProfileScript.PLAY:
		views = ViewsScript.new()
		arena.load_extension = views
	var began := Time.get_ticks_usec()
	var error: String = arena.load_into(holder)
	var elapsed_ms := float(Time.get_ticks_usec() - began) / 1000.0
	var light := "n/a"
	var cells := 0
	if profile == ProfileScript.PLAY and error.is_empty():
		var status: String = arena.light_grid_status
		light = "ok" if status.is_empty() and views.views_built > 0 else (status if not status.is_empty() else "not_built")
		if views.grid != null:
			cells = int(views.grid.data.size() / 8)
	var graph := "n/a"
	var waypoints := 0
	if profile == ProfileScript.COLLISION and error.is_empty():
		graph = _graph_status(arena, holder)
		if graph == "ok":
			waypoints = int(arena.navigation.get("waypoint_count"))
	var refusal: String = arena.bundle_refusal
	print("MAP_LOAD map=%s profile=%s result=%s load_source=%s bundle_refusal=%s spawns=%d light_grid=%s grid_cells=%d navgraph=%s waypoints=%d ms=%.0f" % [
		map_id, profile, "ok" if error.is_empty() else error, arena.load_source, "-" if refusal.is_empty() else refusal,
		arena.spawn_records.size(), light, cells, graph, waypoints, elapsed_ms])
	# The light grid is reported, not judged here: a map compiled without light has an invalid grid whose sidecar reads back as such.
	var good: bool = error.is_empty() and str(arena.load_source) == "bundle" and (graph == "ok" or profile != ProfileScript.COLLISION)
	arena.release()
	holder.queue_free()
	await process_frame
	return good


## A map with no graph answers "" but sets `navigation_status` to `no_graph` and gets an `UnroutedNavigation` with no
## waypoints: neither is "ok" here.
func _graph_status(arena: RefCounted, holder: Node3D) -> String:
	var error: String = arena.configure_navigation(holder.get_world_3d())
	if not error.is_empty():
		return error
	var status: String = arena.navigation_status
	if not status.is_empty():
		return status
	if arena.navigation == null or int(arena.navigation.get("waypoint_count")) <= 0:
		return "navgraph_no_waypoints"
	return "ok"
