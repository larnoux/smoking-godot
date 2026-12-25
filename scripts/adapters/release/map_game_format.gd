# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The map format THIS build reads: what `MapPackChecks.compatible` compares a bake record with.
## An autoload names this file, so it loads no script: each value is a literal, held equal to the
## constant of the map class that owns it by a test.

const BUNDLE_SCHEMA: int = 3
const TOOL_COMMIT := "7adf74b7821db7c7c944343c65ae526ceed764f7"
const LIGHTGRID_MAGIC := "SGLG"
const LIGHTGRID_VERSION: int = 1
const NAVGRAPH_SCHEMA: int = 1
const NAVGRAPH_BUILDER_VERSIONS: Array[int] = [1, 2]

const MOVEMENT_CFG := "res://config/movement.cfg"


## One key per row of `MapBakeRecord.COMPARED`. `physics` is read the way
## `ContentRuntime.describe` reads it.
static func expected() -> Dictionary:
	var builders: Array = []
	for version: int in NAVGRAPH_BUILDER_VERSIONS:
		builders.append(version)
	return {
		"bundle_schema": BUNDLE_SCHEMA,
		"godot": str(Engine.get_version_info().get("string", "")),
		"physics": str(ProjectSettings.get_setting("physics/3d/physics_engine", "")),
		"tool_commit": TOOL_COMMIT,
		"movement_cfg_sha256": FileAccess.get_sha256(MOVEMENT_CFG),
		"lightgrid_magic": LIGHTGRID_MAGIC,
		"lightgrid_version": LIGHTGRID_VERSION,
		"navgraph_schema": NAVGRAPH_SCHEMA,
		"navgraph_builder_versions": builders,
	}
