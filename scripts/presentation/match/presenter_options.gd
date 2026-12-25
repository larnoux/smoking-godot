# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The match presenter's `configure` options, read once from the host's dictionary with the
## presenter's defaults and coercions.

const Self := preload("res://scripts/presentation/match/presenter_options.gd")

const KNOWN_KEYS: Array[String] = ["world_parent", "owner_actor", "actor_nodes", "owner_aim_projection",
	"owner_cue_prediction", "character_kit", "floor_probe", "light_grid", "graphics", "sun_shadows",
	"live_shadows_withheld", "floor_probe_mask", "missiles_drawn_by_source", "breakables", "map_resolver",
	"map_arena"]

## Null when the value is not a live Node3D: the presenter refuses then.
var world_parent: Node3D = null
var owner_actor: Node3D = null
var actor_nodes: Dictionary = {}
var owner_aim_projection: bool = false
var owner_cue_prediction: bool = false
var character_kit: RefCounted = null
var floor_probe: Variant = null
var light_grid: Variant = null
var graphics: Dictionary = {}
var sun_shadows: Dictionary = {}
var live_shadows_withheld: String = ""
## Without the key the presenter keeps the mask it already has.
var floor_probe_mask_given: bool = false
var floor_probe_mask: int = 0
var missiles_drawn_by_source: bool = false
var breakables: bool = false
## Cast only when `breakables` asks for them.
var map_resolver: Variant = null
var map_arena: Variant = null
var unknown_keys: PackedStringArray = PackedStringArray()


static func from_dictionary(options: Dictionary) -> Self:
	var parsed: Self = Self.new()
	var parent: Variant = options.get("world_parent")
	if parent is Node3D and is_instance_valid(parent as Node3D):
		parsed.world_parent = parent as Node3D
	var actor: Variant = options.get("owner_actor")
	parsed.owner_actor = actor as Node3D if actor is Node3D and is_instance_valid(actor as Node3D) else null
	var nodes: Variant = options.get("actor_nodes", {})
	parsed.actor_nodes = (nodes as Dictionary).duplicate() if nodes is Dictionary else {}
	parsed.owner_aim_projection = bool(options.get("owner_aim_projection", false))
	parsed.owner_cue_prediction = bool(options.get("owner_cue_prediction", false))
	var kit: Variant = options.get("character_kit")
	parsed.character_kit = kit as RefCounted if kit is RefCounted else null
	parsed.floor_probe = options.get("floor_probe")
	parsed.light_grid = options.get("light_grid")
	var supplied_graphics: Variant = options.get("graphics", {})
	parsed.graphics = (supplied_graphics as Dictionary).duplicate() if supplied_graphics is Dictionary else {}
	var sun_shadow_options: Variant = options.get("sun_shadows", {})
	parsed.sun_shadows = (sun_shadow_options as Dictionary).duplicate() if sun_shadow_options is Dictionary else {}
	parsed.live_shadows_withheld = str(options.get("live_shadows_withheld", ""))
	if options.has("floor_probe_mask"):
		parsed.floor_probe_mask_given = true
		parsed.floor_probe_mask = int(options["floor_probe_mask"])
	parsed.missiles_drawn_by_source = bool(options.get("missiles_drawn_by_source", false))
	parsed.breakables = bool(options.get("breakables", false))
	parsed.map_resolver = options.get("map_resolver")
	parsed.map_arena = options.get("map_arena")
	for key: Variant in options:
		if not KNOWN_KEYS.has(str(key)):
			parsed.unknown_keys.append(str(key))
	return parsed
