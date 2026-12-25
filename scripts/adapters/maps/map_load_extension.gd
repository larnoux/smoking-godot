# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What a load adds on top of the map it builds, for a host that draws it, so the arena
## imports no script that draws. A host sets a subclass on `MapArena.load_extension`; a
## load that draws nothing sets none. A bundle load calls only `build_views` and
## `released`; `released` also follows a load that failed partway.


## Filled by the arena from the profile; an extension reads no profile of its own.
class ViewRequest extends RefCounted:
	var sky: bool = false
	var light_grid: bool = false
	## `profile.speakers`, and the arena's `allow_speakers`.
	var speakers: bool = false
	## Null means no sky is built.
	var material_script: Script = null
	var roots: Array[String] = []
	## Picmip and the texture filter apply to the sky's faces and cloud stages too.
	var original_textures: bool = false


func will_read_bsp(_arena: RefCounted, _materials: Object) -> void:
	pass


## The material bridge script a bundle load builds its resolver from; a bundle loads no
## staged code and the arena may not import presentation. Null means no sky and no resolver.
func material_bridge() -> Script:
	return null


func entities_read(_arena: RefCounted, _materials: Object, _drops_read: bool) -> void:
	pass


func build_views(_arena: RefCounted, _parent: Node3D, _wanted: ViewRequest) -> void:
	pass


func released(_arena: RefCounted) -> void:
	pass
