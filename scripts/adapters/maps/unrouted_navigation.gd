# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/navigation/greybox_navigation.gd"
## The navigation of a map with no graph: every route is unreachable with reason `no_graph`. The session
## calls `arena.navigation` every bot tick, so it must not be null. The base is the type that
## `bot_path_follower.navigation` declares. No `segment_clear`: there is no cached route to re-validate.

const NO_GRAPH := &"no_graph"

## `no_graph`, not the base's `not_configured`: nothing failed to configure.
func query(_start: Vector3, _goal: Vector3) -> Dictionary:
	return {"reachable": false, "path": PackedVector3Array(), "reason": String(NO_GRAPH)}


## The static form the arena's own spawn-route check calls.
func query_static(_start: Vector3, _goal: Vector3) -> Dictionary:
	return query(_start, _goal)


## `Vector3.INF`, as the base returns for an empty graph.
func roam_point(_from: Vector3, _random: RandomNumberGenerator, _min_distance: float = 12.0) -> Vector3:
	return Vector3.INF
