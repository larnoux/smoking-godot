extends "res://scripts/adapters/maps/map_load_extension.gd"
## Builds only the light grid of a play load, with the call map_dressing.gd makes. The sky and speakers read original
## data no map pack carries, and the kit lacks their scripts. With no BSP on disk, load_bsp reads the map's `.lightgrid` sidecar from the pack.
## `arena.light_grid_status` empty means a valid grid was read.

const MapLightGrid = preload("res://scripts/adapters/maps/map_light_grid.gd")
const MapLoadProfile = preload("res://scripts/adapters/maps/map_load_profile.gd")

var grid: RefCounted = null
var views_built: int = 0


func build_views(arena: RefCounted, _parent: Node3D, wanted: ViewRequest) -> void:
	if not wanted.light_grid:
		return
	views_built += 1
	grid = MapLightGrid.new()
	var metadata: Variant = arena.get("map_metadata")
	var bsp_path := ""
	if metadata is Dictionary:
		bsp_path = str((metadata as Dictionary).get("bsp_path", ""))
	arena.set("light_grid_status", str(grid.call("load_bsp", bsp_path, MapLoadProfile.SOURCE_UNITS_PER_METRE)))
