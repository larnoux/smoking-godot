# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What a match asks of the arena it is played in, and all it asks. Positions are metres in
## world space, a spawn point is the feet of a standing body, record angles are source
## degrees. A neutral answer means the arena has none of the thing asked. Record tables are
## answered by a field of the source name when one is declared, and are lent: never write
## into or keep them. `choose_team_spawn` is absent because callers probe it with
## `has_method`, and its presence is the answer.

## One object for the whole match: every route follower is given this same one.
var navigation: RefCounted = null
## Null when the host owns the static collision unnamed.
var geometry: Node3D = null
## Doors, buttons, breakables, hurt and round volumes, or null where there are none.
var interactions: Node = null
## Metres; a standing player below it has fallen out of the world and dies.
var world_min_y: float = -5.0


## Empty when a match can be played here; otherwise the arena's own refusal of itself.
func validate() -> String:
	return ""


## Lets go of what the load made outside the arena (process-wide output, queued nodes). A
## second call does nothing.
func release() -> void:
	pass


## The map's id (`dm_canyon`), empty for the yard or a box fixture; the gametype is read
## against it.
func map_name() -> String:
	return str(get("map_id")) if "map_id" in self else ""


## What the load recorded about its source (`bsp_sha256`, `id`, ...).
func map_facts() -> Dictionary:
	return get("map_metadata") as Dictionary if "map_metadata" in self else {}


## `Vector3.INF` when there is none to give now; the caller retries on a later tick.
func choose_spawn(_actor: CharacterBody3D, _living_actors: Array[CharacterBody3D]) -> Vector3:
	return Vector3.INF


## x is yaw, y is pitch, in radians; zero for a point that carries none.
func spawn_aim(_point: Vector3) -> Vector2:
	return Vector2.ZERO


## In pool order, `spawn_provenance.gd` rules applied. Empty means "no initial start"
## (`SpawnSelection.initial_index`).
func usable_records(_is_bot: bool) -> Array[Dictionary]:
	return []


## Authored or derived spawn records in the arena's order; Duel reads its part points here.
func authored_spawns() -> Array:
	return get("spawn_records") as Array if "spawn_records" in self else []


func team_spawns() -> Array:
	return get("team_spawn_records") as Array if "team_spawn_records" in self else []


## `info_player_intermission` records in entity order.
func intermission_spots() -> Array:
	return get("intermission_records") as Array if "intermission_records" in self else []


## targetname -> origin in source units, not metres.
func target_points() -> Dictionary:
	return get("target_origins") as Dictionary if "target_origins" in self else {}


## `trigger_escape` volumes, or null.
func escape_volumes() -> RefCounted:
	return get("escape_zones") as RefCounted if "escape_zones" in self else null


## Unfiltered by mode.
func item_drops() -> Array[Dictionary]:
	var none: Array[Dictionary] = []
	return get("map_item_drops") as Array[Dictionary] if "map_item_drops" in self else none
