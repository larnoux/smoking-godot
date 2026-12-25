# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## When a shooter saw the world they fired at, for the shot rewind (`shot_history.gd`): the server
## reads it from the wire, the local host from its own drawn frame. The base compensates nobody.


## The simulated time, in the history's tick units, that `_id` was looking at when they made the
## command being run; negative when it is not known.
func view_time(_id: String) -> float:
	return -1.0


func is_tracked(_id: String) -> bool:
	return false
