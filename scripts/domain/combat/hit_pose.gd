extends RefCounted
## Exactly the inputs `G_HitModelCheck` reads, so the animation state and the hit model
## need not know each other. Source space: Quake units, Z up, degrees as (PITCH, YAW, ROLL).
## Frames are absolute MD3 frames; `*_backlerp` is the fraction still owed to the old frame
## (1.0 is entirely `*_old_frame`).

## `ent->s.pos.trBase`.
var origin: Vector3 = Vector3.ZERO
## `client->legs_angles`.
var legs_angles: Vector3 = Vector3.ZERO
## `client->torso_angles`.
var torso_angles: Vector3 = Vector3.ZERO
## `client->ps.viewangles`, used for the head.
var head_angles: Vector3 = Vector3.ZERO

var legs_frame: int = 0
var legs_old_frame: int = 0
var legs_backlerp: float = 0.0

var torso_frame: int = 0
var torso_old_frame: int = 0
var torso_backlerp: float = 0.0

## The port's lean, not in the original: radians, positive to the right. The hit model
## turns only the upper body and head, about the placed `tag_torso`; 0 is the source pose.
var lean_tilt: float = 0.0
## Height above `origin` of the drawn body's lean axis; the hit model does not pivot here.
var lean_pivot: float = 0.0


func duplicate_pose() -> RefCounted:
	var copy: RefCounted = get_script().new()
	copy.origin = origin
	copy.legs_angles = legs_angles
	copy.torso_angles = torso_angles
	copy.head_angles = head_angles
	copy.legs_frame = legs_frame
	copy.legs_old_frame = legs_old_frame
	copy.legs_backlerp = legs_backlerp
	copy.torso_frame = torso_frame
	copy.torso_old_frame = torso_old_frame
	copy.torso_backlerp = torso_backlerp
	copy.lean_tilt = lean_tilt
	copy.lean_pivot = lean_pivot
	return copy
