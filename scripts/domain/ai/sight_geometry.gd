extends RefCounted
## The flat geometry of a bot's sight sweep and awareness, and how often a pair is re-tested.

const Observation = preload("res://scripts/domain/ai/navigation_observation.gd")

const POINT_HEIGHT_M: float = 0.88
## How often a pair at that separation is re-tested; sight range is not limited by these.
const NEAR_METRES: float = 20.0
const MID_METRES: float = 40.0
const MID_INTERVAL: int = 4
const FAR_INTERVAL: int = 8


static func sight_point(feet: Vector3) -> Vector3:
	return feet + Vector3.UP * POINT_HEIGHT_M


static func facing(yaw: float) -> Vector3:
	return -Basis(Vector3.UP, yaw).z


## Horizontal only: a vertical cone would reject targets on stairs and balconies a player plainly
## sees.
static func within_cone(facing_direction: Vector3, direction: Vector3, cos_half_angle: float) -> bool:
	var flat := Vector3(direction.x, 0.0, direction.z)
	if flat.length_squared() < 0.000001:
		return true
	return facing_direction.dot(flat.normalized()) >= cos_half_angle


static func off_axis_cosine(facing_direction: Vector3, offset: Vector3) -> float:
	var flat := Vector3(offset.x, 0.0, offset.z)
	return facing_direction.dot(flat.normalized()) if flat.length_squared() > 0.000001 else 1.0


## The aim yaw's own forward is (-sin, -cos).
static func enemy_faces(enemy_yaw: float, enemy_position: Vector3, bot_position: Vector3) -> bool:
	var to_bot_x: float = bot_position.x - enemy_position.x
	var to_bot_z: float = bot_position.z - enemy_position.z
	var to_bot_length: float = sqrt(to_bot_x * to_bot_x + to_bot_z * to_bot_z)
	return to_bot_length < 0.001 or -sin(enemy_yaw) * to_bot_x - cos(enemy_yaw) * to_bot_z >= Observation.ENEMY_FACING_COS * to_bot_length


static func los_interval(distance: float) -> int:
	if distance < NEAR_METRES:
		return 1
	if distance < MID_METRES:
		return MID_INTERVAL
	return FAR_INTERVAL


## A pair's first test is put off by a phase of its own, so a whole roster does not fall due on the
## same tick.
static func next_los_tick(tick: int, interval: int, pair_key: String, first: bool) -> int:
	if not first:
		return tick + interval
	var phase: int = absi(hash(pair_key)) % interval if interval > 1 else 0
	return tick + interval + phase
