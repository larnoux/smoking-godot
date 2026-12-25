extends SceneTree
## Writes each map's light grid, already colour-shifted, to a sidecar that `pack_map_data.gd` packs beside the
## bundles, so a release that ships no BSP can still light guns, placed models and bullet marks.
##   GODOT --headless --path . --script tools/maps/light_grid_tool.gd -- write <all|id,id,...>
## Exit code: the number of maps that failed. A BSP that cannot be opened writes no sidecar: one that said
## "unreadable" would ship as if it were the grid.

const MapLightGrid = preload("res://scripts/adapters/maps/map_light_grid.gd")
const MapLoadProfile = preload("res://scripts/adapters/maps/map_load_profile.gd")
const MANIFEST := "res://assets/_restricted_derivatives/reference_maps/manifest.json"


func _initialize() -> void:
	var arguments: PackedStringArray = OS.get_cmdline_user_args()
	if arguments.size() < 2 or arguments[0] != "write":
		printerr("LIGHT_GRID_SIDECAR usage: -- write <all|id,id,...>")
		quit(2)
		return
	var paths: Dictionary = _bsp_paths()
	if paths.is_empty():
		printerr("LIGHT_GRID_SIDECAR no maps in %s" % MANIFEST)
		quit(1)
		return
	var wanted: Array = paths.keys() if arguments[1] == "all" else Array(arguments[1].split(",", false))
	var failures: int = 0
	var written: int = 0
	var valid: int = 0
	var total_bytes: int = 0
	for entry: Variant in wanted:
		var map_id: String = String(entry).strip_edges()
		if not paths.has(map_id):
			print("LIGHT_GRID_SIDECAR %s failed error=unknown_map" % map_id)
			failures += 1
			continue
		var bsp_path: String = paths[map_id]
		var grid: RefCounted = MapLightGrid.new()
		var problem: String = grid.call("load_bsp", bsp_path, MapLoadProfile.SOURCE_UNITS_PER_METRE)
		if problem == "light_grid_bsp_unreadable":
			print("LIGHT_GRID_SIDECAR %s failed error=%s" % [map_id, problem])
			failures += 1
			continue
		var target: String = MapLightGrid.SIDECAR_DIRECTORY.path_join(MapLightGrid.sidecar_name(bsp_path))
		var saved: String = grid.call("save_sidecar", target)
		if not saved.is_empty():
			print("LIGHT_GRID_SIDECAR %s failed error=%s" % [map_id, saved])
			failures += 1
			continue
		var is_valid: bool = grid.call("is_valid")
		var cells: int = (grid.get("data") as PackedByteArray).size() / 8
		var bytes: int = FileAccess.get_file_as_bytes(target).size()
		var line: String = "LIGHT_GRID_SIDECAR %s valid=%s cells=%d bytes=%d" % [map_id, str(is_valid).to_lower(), cells, bytes]
		if not problem.is_empty():
			line += " error=" + problem
		print(line)
		written += 1
		valid += 1 if is_valid else 0
		total_bytes += bytes
	print("LIGHT_GRID_SIDECAR_TOTAL maps=%d written=%d valid=%d bytes=%d failures=%d" % [wanted.size(), written, valid, total_bytes, failures])
	quit(failures)


func _bsp_paths() -> Dictionary:
	var paths: Dictionary = {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST))
	if not parsed is Dictionary:
		return paths
	for row: Variant in (parsed as Dictionary).get("maps", []):
		if row is Dictionary and (row as Dictionary).has("id") and (row as Dictionary).has("bsp_path"):
			paths[str((row as Dictionary)["id"])] = str((row as Dictionary)["bsp_path"])
	return paths
