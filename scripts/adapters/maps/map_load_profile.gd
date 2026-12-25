# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What a map load is for (capture, play, collision), as one table. The three columns
## declare the same keys and `map_arena.gd` takes only a profile name, so a caller cannot
## invent a fourth state. Only `capture` reads the two environment switches or writes the
## byte-output global, and it restores what it found.

const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")

const CAPTURE := &"capture"
const PLAY := &"play"
const COLLISION := &"collision"
const PROFILES: Array[StringName] = [CAPTURE, PLAY, COLLISION]

## Q3 source units in one metre, the pinned reader's own `unit_scale`.
const SOURCE_UNITS_PER_METRE: float = 32.0

## What the original client runs the reference captures with, per its q3config.cfg.
## Set only to diagnose the texture treatment itself.
const PLAYER_TEXTURES_ENV := DevSwitches.PLAYER_TEXTURES
## Set only to see Godot's own dark-crushing colour output; see map_byte_output.gd.
const GODOT_OUTPUT_ENV := DevSwitches.GODOT_OUTPUT

## Every reader option the three profiles agree on. `map_arena.gd` adds the per-map ones.
const BASE := {
	"unit_scale": SOURCE_UNITS_PER_METRE,
	"light_brightness_multiplier": 1.0,
	"light_attenuation": 1.0,
	"print_missing_entities": false,
	"materials_path": "res://materials/{texture_name}.material",
	"textures_path": "textures/",
	"fallback_materials": true,
	# The port lights placed models from the light grid itself (map_light_grid.gd),
	# reads no BSP light entity, and builds no billboard or shadow-casting light.
	"import_lightgrid": false,
	"import_lights": false,
	"entity_shadow_light": false,
	"import_billboards": false,
	"split_mesh": false,
	"occlusion_culling": false,
	"remove_skies": true,
	"patch_detail": 4,
}

## Keys of `PROFILE` that are reader options. The rest are the port's own decisions
## and are read through `policy()`.
const READER_KEYS: Array[String] = [
	"import_lightmaps",
	"import_vertex_colors",
	"vis_culling",
	"original_patch_grids",
	"composite_blend_stages",
	"trajectory_movers",
]

## The reason for each cell is in the design document.
const PROFILE := {
	CAPTURE: {
		"import_lightmaps": true,
		"import_vertex_colors": true,
		# The comparison with the original is honest only if both resolve visibility
		# through the same PVS.
		"vis_culling": true,
		"original_patch_grids": true,
		"composite_blend_stages": true,
		"trajectory_movers": true,
		"draw_world": true,
		"sky": true,
		# The capture driver lights the items it draws from the grid it reads itself.
		"light_grid": false,
		"place_items": true,
		# A capture has no item service, so it is the one load that draws items itself.
		"draw_items": true,
		"speakers": false,
		"reads_player_textures": true,
		"writes_byte_output": true,
		"tracked_liquid": true,
		# A capture reads the PVS, culler and light grid through `arena.reader`; a bundle's
		# stand-in reader would answer "no clusters" and make the comparison quietly wrong.
		"bundle": false,
	},
	PLAY: {
		"import_lightmaps": true,
		"import_vertex_colors": true,
		# Draws only what the original's PVS admits from the camera's cluster
		# (`R_MarkLeaves`, tr_world.c:569-640). The culler touches mesh `visible` only.
		"vis_culling": true,
		# Its cost in a match is not measured.
		"original_patch_grids": false,
		# Baked into the tree, so flipping this cell needs a re-bake.
		"composite_blend_stages": true,
		"trajectory_movers": true,
		"draw_world": true,
		"sky": true,
		# The scene has no lights or ambient; the original lights models from the grid.
		"light_grid": true,
		"place_items": true,
		"draw_items": false,
		# The only profile with a listener.
		"speakers": true,
		"reads_player_textures": false,
		"writes_byte_output": false,
		"tracked_liquid": true,
		"bundle": true,
	},
	COLLISION: {
		"import_lightmaps": false,
		"import_vertex_colors": false,
		"vis_culling": false,
		"original_patch_grids": false,
		"composite_blend_stages": false,
		# A server and a bot client stand in the same world as a player, solid wheel and all.
		"trajectory_movers": true,
		"draw_world": false,
		"sky": false,
		"light_grid": false,
		# Server-owned; a joiner is sent every live one as a `world_item` event.
		"place_items": true,
		"draw_items": false,
		# In the original, looped and auto speakers are client-side and never on the wire.
		"speakers": false,
		"reads_player_textures": false,
		"writes_byte_output": false,
		"tracked_liquid": true,
		"bundle": true,
	},
}


static func known(profile: StringName) -> bool:
	return PROFILE.has(profile)


## The reader options for `profile`: the shared base with that column merged over it,
## and nothing else. A caller cannot pass a flag of its own.
static func reader_options(profile: StringName) -> Dictionary:
	var options: Dictionary = BASE.duplicate(true)
	if not known(profile):
		return options
	var column: Dictionary = PROFILE[profile]
	for key: String in READER_KEYS:
		options[key] = column[key]
	return options


## The port's own per-profile decisions: what is built, what may read the environment
## and what may write the byte-output global.
static func policy(profile: StringName, key: String) -> bool:
	if not known(profile):
		return false
	var column: Dictionary = PROFILE[profile]
	return bool(column.get(key, false))
