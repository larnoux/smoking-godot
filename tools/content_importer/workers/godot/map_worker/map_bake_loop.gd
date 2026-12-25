class_name SgMapWorkerBake
extends "res://tools/maps/map_bundle_tool.gd"
## The bake tool as main loop: a release template ignores --script, so application/run/main_loop_type names it.
##     <exe> --headless -- bakeall <id,id,...> <collision|play>

const Determinism = preload("map_determinism.gd")


func _bake_all(profile: StringName, wanted: PackedStringArray = PackedStringArray()) -> int:
	var code: int = await super._bake_all(profile, wanted)
	if code != 0:
		return code
	var suffix := "." + str(profile) + ".mapbundle"
	for file: String in DirAccess.get_files_at(BUNDLE_ROOT):
		if not file.ends_with(suffix):
			continue
		var map_id := file.trim_suffix(suffix)
		if not wanted.is_empty() and not wanted.has(map_id):
			continue
		var failure: String = Determinism.canonicalize(BUNDLE_ROOT.path_join(file))
		if not failure.is_empty():
			printerr("BAKEALL_FAILURE %s: %s" % [map_id, failure])
			return 1
		print("MAP_BUNDLE_CANONICALIZED %s profile=%s" % [map_id, profile])
	return 0
