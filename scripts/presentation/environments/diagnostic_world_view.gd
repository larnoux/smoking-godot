## What a window adds to a diagnostic box world that a server builds without. The Western
## yard's adapter may not name a presentation script, so it builds collision only and a host
## that wants to look at the yard calls `dress` once the world is built.
extends RefCounted

const WesternYard = preload("res://scripts/adapters/arenas/western_yard.gd")
const WesternGreybox = preload("res://scripts/presentation/environments/western_greybox.gd")


## With the range markers hidden, as a match has them. A no-op for any other world and for a
## yard already dressed.
static func dress(world_root: Node3D, world_id: String) -> void:
	if world_id != "western" or not is_instance_valid(world_root):
		return
	var yard := world_root.get_node_or_null(NodePath(WesternYard.NODE_NAME)) as Node3D
	if yard == null or yard.get_script() != null:
		return
	yard.set_script(WesternGreybox)
	yard.set("range_markers", false)
	yard.call("build_view")
