extends RefCounted
## Where a follower stands: behind the leader on its current side, clear of the leader's line ahead
## by CLEAR_M. A point already clear and in the spacing band is returned unchanged, so the follower
## does not shuffle around a stationary leader.

## The smallest distance from the leader's ray ahead that counts as off their line.
const CLEAR_M: float = 1.2
const LATERAL_M: float = 1.5
## Slack on the distance band's edges, so a point chosen on an edge is not moved again by rounding.
const EDGE_EPSILON: float = 0.01


## Forward is (-sin yaw, 0, -cos yaw), as `atan2(-dx, -dz)` gives it. The point is at the leader's
## height.
static func choose(leader: Vector3, leader_yaw: float, follower: Vector3, spacing_min: float = 3.0, spacing_max: float = 8.0) -> Vector3:
	var low: float = maxf(0.0, minf(spacing_min, spacing_max))
	var high: float = maxf(spacing_min, spacing_max)
	var forward := Vector2(-sin(leader_yaw), -cos(leader_yaw))
	var right := Vector2(forward.y * -1.0, forward.x)
	var offset := Vector2(follower.x - leader.x, follower.z - leader.z)
	var distance: float = offset.length()
	var along: float = offset.dot(forward)
	var lateral: float = offset.dot(right)
	var in_band: bool = distance >= low - EDGE_EPSILON and distance <= high + EDGE_EPSILON
	# The distance to the ray ahead: the lateral distance when the follower is level with or
	# ahead of the leader, and the distance to the leader when it is behind.
	var ray_distance: float = absf(lateral) if along >= 0.0 else distance
	if in_band and ray_distance >= CLEAR_M:
		return follower
	var side: float = -1.0 if lateral < 0.0 else 1.0
	var spacing: float = clampf(distance, low, high)
	var sideways: float = minf(LATERAL_M, spacing * 0.8)
	var back: float = sqrt(maxf(0.0, spacing * spacing - sideways * sideways))
	var target: Vector2 = Vector2(leader.x, leader.z) - forward * back + right * (side * sideways)
	return Vector3(target.x, leader.y, target.y)
