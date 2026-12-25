# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Describes this process and its required content capabilities. Keep describe() identical
## to worker_main.gd's _engine_block. The reader compares text exactly and rejects even
## a spelling change as native_format_mismatch.

const BootFlags := preload("res://scripts/domain/network_match/boot_flags.gd")
const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")

const ROLE_CLIENT := "client"
const ROLE_SERVER := "server"


## `required_capabilities` is `[]`: `ContentBoot.select` replaces it with the role,
## so the compatibility check and the resolver cannot disagree about what this process needs.
static func describe() -> Dictionary:
	var info := Engine.get_version_info()
	return {
		"content_abi": ContentAbi.CONTENT_ABI,
		"engine_version": str(info.get("string", "")),
		"physics": str(ProjectSettings.get_setting("physics/3d/physics_engine", "")),
		"platform": OS.get_name(),
		"arch": Engine.get_architecture_name(),
		"required_capabilities": [],
	}


## Only a dedicated server, which has no presentation, does with `["server"]`; it wins over
## the server console flag, as in `ServerProcess.boot_scene_for_args`. The console loads menu
## sounds and textures beside its in-process server. A server started without the flag (by
## `--scene`) is indistinguishable from the game here and needs a store that carries both.
## The flag is read from `boot_flags.gd`: this file is in the release autoload's closure, and
## preloading the server launcher would drag its whole closure into every suite's content key.
static func role_for(user_arguments: PackedStringArray) -> Array:
	if user_arguments.has(BootFlags.DEDICATED_SERVER):
		return [ROLE_SERVER]
	return [ROLE_CLIENT, ROLE_SERVER]
