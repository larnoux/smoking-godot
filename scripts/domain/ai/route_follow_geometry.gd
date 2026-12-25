extends RefCounted
## The route follower's pure geometry: the shortcut corridor, the pace blend at a shortcut aim, and
## the steering of a ladder climb from its record. It reads only its arguments.

const CORRIDOR_M: float = 0.75
## A turn this sharp at a shortcut aim is taken at the arriving pace; gentler ones blend toward full.
const SHARP_TURN_DEGREES: float = 60.0
const LADDER_ARRIVE_M: float = 0.12
## Further than this short of the column, along its normal, `ladder_observation` does not read the ladder.
const LADDER_REACH_M: float = 0.02
## Below the near waypoint by less than this, a descent is still at the top.
const LADDER_TOP_M: float = 0.25
const LADDER_SLIPPED_M: float = 0.25
## Far enough that a body at the column still has a direction to the face point.
const LADDER_FACE_POINT_M: float = 2.0


## 0 straight on to 1 at SHARP_TURN_DEGREES: at full pace a bot cannot turn in time and runs wide.
static func turn_at_aim(path: PackedVector3Array, aim: int, toward: Vector3) -> float:
	if aim + 1 >= path.size():
		return 1.0
	var onward: Vector3 = path[aim + 1] - path[aim]
	onward.y = 0
	if toward.length_squared() <= 0.0 or onward.length_squared() <= 0.0:
		return 0.0
	return clampf(rad_to_deg(toward.angle_to(onward)) / SHARP_TURN_DEGREES, 0.0, 1.0)


static func in_corridor(path: PackedVector3Array, waypoint: int, position: Vector3, candidate: int) -> bool:
	var end: Vector3 = path[candidate]
	var line: Vector3 = end - position
	var length_squared: float = line.length_squared()
	for index: int in range(waypoint, candidate):
		var along: float = 0.0 if length_squared <= 0.0 else clampf((path[index] - position).dot(line) / length_squared, 0.0, 1.0)
		if path[index].distance_to(position + line * along) > CORRIDOR_M:
			return false
	return true


## A body slipped off the column may be out of the sweep's reach and would bob until the stall, so it works back.
static func ladder_on_column(ladder: Dictionary, position: Vector3, column: Vector3, up: bool) -> Vector3:
	var into: Vector3 = ladder.into_face
	var along: Vector3 = into if up else -into
	# At the top, a press back is a walk back until the ladder is read, maybe off over a lower floor.
	if not up and position.y > (ladder.source as Vector3).y - LADDER_TOP_M and (column - position).dot(into) > LADDER_REACH_M:
		along = into
	var off: Vector3 = column - position
	off.y = 0.0
	off -= into * off.dot(into)
	return along if off.length() <= LADDER_SLIPPED_M else (along + off.normalized()).normalized()


## PM_LadderMove lifts by forward input whatever the view, so moving back while on takes a body down
## (`MapLadderRules._wish_velocity`): a far waypoint on the climber's side is reached sideways first.
static func ladder_off_column(ladder: Dictionary, position: Vector3, target: Vector3, up: bool) -> Vector3:
	var into: Vector3 = ladder.into_face
	var toward: Vector3 = target - position
	toward.y = 0.0
	var along: float = toward.dot(into)
	if up and along < 0.0:
		var sideways: Vector3 = toward - into * along
		if sideways.length() > LADDER_ARRIVE_M:
			return ladder_walk(position, position + sideways)
	return ladder_walk(position, target)


static func ladder_walk(position: Vector3, point: Vector3) -> Vector3:
	var direction: Vector3 = point - position
	direction.y = 0.0
	return direction.normalized() * clampf(direction.length() / 0.5, 0.2, 1.0)


static func ladder_face_point(ladder: Dictionary) -> Vector3:
	return (ladder.column as Vector3) + (ladder.into_face as Vector3) * LADDER_FACE_POINT_M
