extends SceneTree
## Puts the port's body box at every waypoint and link the offline builder proposed, in the map as Godot loads it,
## and writes out what the engine refuses for `prune_navgraph.py`. The builder traces brushes only; Godot also collides patches.
##     $env:SMOKING_NAV_MAP="dm_hangemhigh"
##     $env:SMOKING_NAV_ENGINE_OUT="<...>/dm_hangemhigh.engine.json"
##     godot --headless --path . --script res://tools/maps/navgraph_engine_check.gd

const ReferenceMapLoader = preload("res://scripts/adapters/maps/reference_map_loader.gd")
const MapCaptureDriver = preload("res://scripts/presentation/maps/map_capture_driver.gd")
const NavGraphNavigation = preload("res://scripts/adapters/maps/navgraph_navigation.gd")
const ConditionalCheck = preload("res://tools/maps/navgraph_conditional_check.gd")

var map_id: String = "dm_hangemhigh"


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	map_id = OS.get_environment("SMOKING_NAV_MAP")
	if map_id.is_empty():
		map_id = "dm_hangemhigh"
	var holder := Node3D.new()
	holder.name = "NavGraphEngineCheck"
	root.add_child(holder)
	var loader: RefCounted = ReferenceMapLoader.new()
	MapCaptureDriver.attach(loader)
	loader.map_id = map_id
	var error: String = loader.load_into(holder)
	if not error.is_empty():
		push_error("NAVGRAPH_ENGINE_CHECK map unavailable: %s" % error)
		quit(1)
		return
	await physics_frame
	await physics_frame
	var navigation: RefCounted = NavGraphNavigation.new()
	var graph_path: String = OS.get_environment("SMOKING_NAV_GRAPH")
	if graph_path.is_empty():
		graph_path = NavGraphNavigation.cache_path(map_id)
	error = navigation.load_graph(graph_path, holder.get_world_3d())
	if not error.is_empty():
		push_error("NAVGRAPH_ENGINE_CHECK graph unavailable: %s" % error)
		quit(1)
		return

	var conditional: RefCounted = ConditionalCheck.new()
	var one: Dictionary = conditional.pass_one(navigation)
	var rejected_waypoints: PackedInt32Array = one["rejected_waypoints"]
	# `[id, [x, y, z]]`: new feet in Godot metres of each waypoint pass 1 re-seated onto a low patch.
	var reseated_waypoints: Array = one["reseated_waypoints"]
	var rejected_links: Array = one["rejected_links"]
	var walked: int = one["walked"]
	var waypoint_ms: int = one["waypoint_ms"]
	var link_ms: int = one["link_ms"]
	var entity_nodes: Array = []
	var reader: Variant = loader.get("reader")
	if reader != null and (reader as Object).get("entity_nodes") is Array:
		entity_nodes = (reader as Object).get("entity_nodes")
	var door_pass: bool = OS.get_environment("SMOKING_NAV_DOORS") != "0"
	# A door's activators are found by entity id.
	var entity_fields: Dictionary = {}
	if reader != null and (reader as Object).get("entity_records") is Array:
		for record: Dictionary in (reader as Object).get("entity_records"):
			entity_fields["%s:%s" % [map_id, str(record["index"])]] = record["fields"]
	var extra: Dictionary = await conditional.conditional_pass(
		navigation, holder.get_world_3d(), self, entity_nodes, one, door_pass, entity_fields)
	# What pass 3 kept stops being rejected; the prune then keeps it with no other change.
	var merged: Dictionary = conditional.merge_door_pass(one, extra)
	rejected_waypoints = merged["rejected_waypoints"]
	rejected_links = merged["rejected_links"]
	for bulky: String in ["door_kept_waypoints", "door_kept_links", "door_new_rejected_links"]:
		extra.erase(bulky)

	var payload := {
		"map_id": map_id,
		"bsp_sha256": str(navigation.header.get("bsp_sha256", "")),
		"waypoint_count": navigation.waypoint_count,
		"directed_links_checked": walked,
		"rejected_waypoints": rejected_waypoints,
		"reseated_waypoints": reseated_waypoints,
		"reseated_count": reseated_waypoints.size(),
		"rejected_links": rejected_links,
		"waypoint_check_ms": waypoint_ms,
		"link_check_ms": link_ms,
	}
	payload.merge(extra)
	var destination: String = OS.get_environment("SMOKING_NAV_ENGINE_OUT")
	if destination.is_empty():
		destination = "%s/%s.engine.json" % [NavGraphNavigation.CACHE_DIRECTORY, map_id]
	var file := FileAccess.open(destination, FileAccess.WRITE)
	if file == null:
		push_error("NAVGRAPH_ENGINE_CHECK cannot write %s" % destination)
		quit(1)
		return
	file.store_string(JSON.stringify(payload))
	file.close()
	print("NAVGRAPH_ENGINE_CHECK map=%s waypoints=%d rejected=%d reseated=%d links=%d rejected_links=%d conditional_waypoints=%d conditional_links=%d conditional_entities=%d intact_only=%d unattributed=%d/%d waypoint_ms=%d link_ms=%d pass2_ms=%d out=%s" % [
		map_id, navigation.waypoint_count, rejected_waypoints.size(), reseated_waypoints.size(), walked, rejected_links.size(),
		(extra["conditional_waypoints"] as Array).size(), (extra["conditional_links"] as Array).size(),
		(extra["conditional_entities"] as Array).size(), int(extra["intact_only_waypoints"]),
		int(extra["conditional_unattributed"]["waypoints"]), int(extra["conditional_unattributed"]["links"]),
		waypoint_ms, link_ms, int(extra["pass2_ms"]), destination])
	print("NAVGRAPH_ENGINE_CHECK doors=%s door_waypoints_kept=%d door_links_kept=%d doors_locked=%d doors_eye_unreachable=%d door_units=%d door_pass_ms=%d door_swing_links=%d door_swing_doors=%d door_swing_ms=%d" % [
		"on" if door_pass else "off", int(extra["door_waypoints_kept"]), int(extra["door_links_kept"]),
		(extra["doors_locked"] as Array).size(), int(extra["doors_eye_unreachable"]),
		(extra["door_per_unit"] as Dictionary).size(), int(extra["door_pass_ms"]),
		(extra["door_swing_links"] as Array).size(), (extra["door_swing_entities"] as Array).size(),
		int(extra["door_swing_ms"])])
	for unit_id: String in (extra["door_per_unit"] as Dictionary):
		var unit: Dictionary = extra["door_per_unit"][unit_id]
		print("NAVGRAPH_ENGINE_CHECK unit id=%s doors=%s waypoints=%d links=%d candidates=%d/%d links_eye_unreachable=%d" % [
			unit_id, JSON.stringify(unit["doors"]), int(unit["waypoints"]), int(unit["links"]),
			int(unit["candidate_waypoints"]), int(unit["candidate_links"]), int(unit["links_eye_unreachable"])])
	for door_id: String in (extra["door_per_door"] as Dictionary):
		var door: Dictionary = extra["door_per_door"][door_id]
		print("NAVGRAPH_ENGINE_CHECK door id=%s class=%s openable=%s reason=%s waypoints=%d links=%d links_eye_unreachable=%d door_swing_links=%d activators=%s" % [
			door_id, door["class"], door["openable"], door["reason"], int(door["waypoints"]),
			int(door["links"]), int(door["links_eye_unreachable"]), int(door.get("door_swing_links", 0)),
			JSON.stringify(door["activators"])])
	quit(0)
