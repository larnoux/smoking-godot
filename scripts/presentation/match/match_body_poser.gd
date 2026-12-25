extends RefCounted
## Which bodies the match presenter poses each rendered frame, and with how much time.

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const LeanRules = preload("res://scripts/domain/movement/lean_rules.gd")
const LeanSettingsLoader = preload("res://scripts/adapters/movement/lean_settings_loader.gd")
const DeathPresentation = preload("res://scripts/presentation/death/death_presentation.gd")
const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")

## Chest height above the feet, wide enough for a corpse lying flat. Generous, because a missed
## pose is a body frozen mid-stride in front of the player.
const BODY_CENTRE_HEIGHT: float = 0.9
const BODY_RADIUS: float = 1.5

## Fractions of the screen's height, not distances, so a scope brings the far players back to every frame.
const POSE_BODY_HEIGHT: float = 1.8
const POSE_NEAR_FRACTION: float = 0.05
const POSE_MID_FRACTION: float = 0.025
## Metres times `half_height_per_metre`: 18 and 36.
const POSE_NEAR_REACH: float = POSE_BODY_HEIGHT * 0.5 / POSE_NEAR_FRACTION
const POSE_MID_REACH: float = POSE_BODY_HEIGHT * 0.5 / POSE_MID_FRACTION
## Frames in a row, whatever the cap says.
const POSE_MAX_WAIT: int = 2
## Below this speed in metres per second the character stands still. A skipped frame must not delay a clip change.
const POSE_MOTION_EPSILON: float = 0.05

## A presenter with no camera poses every body whatever this says.
var pose_only_what_is_seen: bool = true
## The three levers apply neither without a camera, nor to the owner's body or the followed one.
var settled_skip_enabled: bool = true
var pose_rate_enabled: bool = true
var pose_cap_enabled: bool = true
var far_pose_cap: int = 4
var posed_ids: Array[String] = []
## id -> milliseconds owed to the clip when the body is posed again.
var unseen_ms: Dictionary = {}
## id -> frames in a row a living body in view was left unposed. Absent: posed the next frame it is seen.
var rest_frames: Dictionary = {}
## id -> `_pose_key` of its last pose.
var posed_keys: Dictionary = {}
## Parallel arrays of the bodies left to the cap this frame.
var _waiting_ids: Array[String] = []
var _waiting_replicas: Array = []
var _waiting_owed: PackedInt32Array = PackedInt32Array()
var _waiting_waited: PackedInt32Array = PackedInt32Array()
var _waiting_keys: PackedInt64Array = PackedInt64Array()
## Empty when nothing is looking, and then every body is posed.
var _frustum: Array[Plane] = []
## Zero scale (no camera, or not a perspective one) makes every body near.
var _rate_origin: Vector3 = Vector3.ZERO
var _rate_scale: float = 0.0
## This frame's gauges. `_forced`: non-near bodies posed without waiting for the cap (first sight, or overdue).
var settled: int = 0
var _rested: int = 0
var _capped: int = 0
var _timed: int = 0
var _near: int = 0
var _mid: int = 0
var _far: int = 0
var _forced: int = 0
var _views: Dictionary
var _anchors: Dictionary
var _hit_feedback: Dictionary
var _view_kits: Dictionary
var _lean_profile: MovementProfile
var _viewport: Callable
var _owner_id: String = ""
var _followed_id: String = ""
var _bag_carrier_id: String = ""
var _death: DeathPresentation = null


func _init(views: Dictionary, anchors: Dictionary, hit_feedback: Dictionary, view_kits: Dictionary,
		lean_profile: MovementProfile, viewport: Callable) -> void:
	_views = views
	_anchors = anchors
	_hit_feedback = hit_feedback
	_view_kits = view_kits
	_lean_profile = lean_profile
	_viewport = viewport


func begin_frame(owner_id: String, followed_id: String, bag_carrier_id: String, death: DeathPresentation) -> void:
	_owner_id = owner_id
	_followed_id = followed_id
	_bag_carrier_id = bag_carrier_id
	_death = death
	var camera: Camera3D = looking_camera()
	_frustum = []
	if camera != null:
		_frustum = camera.get_frustum()
	_rate_origin = Vector3.ZERO
	_rate_scale = 0.0
	if pose_rate_enabled and camera != null and camera.projection == Camera3D.PROJECTION_PERSPECTIVE:
		_rate_origin = camera.global_position
		_rate_scale = half_height_per_metre(camera)
	settled = 0
	_rested = 0
	_capped = 0
	_timed = 0
	_near = 0
	_mid = 0
	_far = 0
	_forced = 0
	posed_ids.clear()


## After the presenter has placed the player for this frame. `body`: their replica says spawned.
func pose(id: String, view: Node3D, replica: ParticipantReplica, body: bool, elapsed: int) -> void:
	# A dead player is posed whether watched or not, so their death clip reaches the hold the body queue keeps.
	var owed: int = int(unseen_ms.get(id, 0)) + elapsed
	var may_wait: bool = body and replica.alive and not _death.is_dead(id)
	if may_wait and not _frustum.is_empty() and not in_frustum(_frustum, _anchors[id]):
		if rest_frames.has(id) and owed > elapsed:
			# Frames rested in view are spent on their clip as it stood; only time out of view is kept.
			view.call("advance_visual", owed - elapsed)
			owed = elapsed
		unseen_ms[id] = owed
		rest_frames.erase(id)
		(_hit_feedback[id] as Node).call("advance_visual", elapsed)
		# A flash runs its 20 ms whatever the camera sees (cg_weapons.c:1961-1964) and its light is
		# in the world, so an unseen body still puts it out; the enhanced light outlives the model.
		if view.has_method("muzzle_effect_active") and bool(view.call("muzzle_effect_active")):
			view.call("advance_muzzle_flash", elapsed)
		return
	# 0 pose now, 1 leave this frame, 2 leave to the cap.
	var verdict: int = 0
	var tracked: bool = false
	var changed: bool = false
	var key: int = 0
	var interval: int = 1
	var waited: int = -1
	if not may_wait:
		# The kept milliseconds were their living clip's; their death clip begins where the death event put it.
		owed = elapsed
		rest_frames.erase(id)
		posed_keys.erase(id)
		if is_settled(view):
			unseen_ms[id] = 0
			settled += 1
			(_hit_feedback[id] as Node).call("advance_visual", elapsed)
			return
	elif _rate_scale > 0.0 and id != _owner_id and id != _followed_id and is_instance_valid(_anchors[id]):
		tracked = true
		var reach: float = _rate_origin.distance_to((_anchors[id] as Node3D).global_position + Vector3.UP * BODY_CENTRE_HEIGHT) * _rate_scale
		if reach > POSE_NEAR_REACH:
			interval = 2 if reach <= POSE_MID_REACH else 3
		if interval == 1:
			_near += 1
		elif interval == 2:
			_mid += 1
		else:
			_far += 1
		key = _pose_key(replica, id)
		waited = int(rest_frames.get(id, -1))
		changed = key != int(posed_keys.get(id, key + 1))
		if interval > 1:
			if view.has_method(&"pose_timed") and bool(view.call(&"pose_timed")):
				# A shot or a flash ends on its own clock, and a late end is seen.
				_timed += 1
			elif changed:
				pass
			elif waited < 0 or waited >= POSE_MAX_WAIT:
				_forced += 1
			elif waited + 1 < interval:
				verdict = 1
			elif pose_cap_enabled:
				verdict = 2
	if verdict == 1:
		_rest_body(id, owed, waited, elapsed)
		_rested += 1
		return
	if verdict == 2:
		_waiting_ids.append(id)
		_waiting_replicas.append(replica)
		_waiting_owed.append(owed)
		_waiting_waited.append(waited)
		_waiting_keys.append(key)
		return
	unseen_ms[id] = 0
	if changed and waited >= 0 and owed > elapsed:
		# The frames the body rested were the old clip's: spent on it before the new one starts.
		view.call("advance_visual", owed - elapsed)
		owed = elapsed
	_pose_body(id, view, replica, owed)
	(_hit_feedback[id] as Node).call("advance_visual", elapsed)
	if tracked:
		_note_posed(id, key, interval, waited, int(replica.slot))


func finish_frame(elapsed: int) -> void:
	if not _waiting_ids.is_empty():
		var deferred: int = _serve_waiting(elapsed, maxi(far_pose_cap - _forced, 0) if pose_cap_enabled else _waiting_ids.size())
		_capped += deferred
		_rested += deferred
	var posed: int = posed_ids.size()
	FrameProfiler.gauge(&"character views", float(_views.size()))
	FrameProfiler.gauge(&"character views posed", float(posed))
	FrameProfiler.gauge(&"character corpses settled", float(settled))
	FrameProfiler.gauge(&"character bodies near", float(_near))
	FrameProfiler.gauge(&"character bodies mid", float(_mid))
	FrameProfiler.gauge(&"character bodies far", float(_far))
	FrameProfiler.gauge(&"character bodies rested", float(_rested))
	FrameProfiler.gauge(&"character bodies capped", float(_capped))
	FrameProfiler.gauge(&"character bodies timed", float(_timed))


## A slot just seen empty.
func put_away(id: String) -> void:
	unseen_ms[id] = 0
	rest_frames.erase(id)
	posed_keys.erase(id)


func _pose_body(id: String, view: Node3D, replica: ParticipantReplica, owed: int) -> void:
	present_body(id, view, replica, owed)
	posed_ids.append(id)


## Not counted among those posed for the camera: the owner's hidden body uses it too.
func present_body(id: String, view: Node3D, replica: ParticipantReplica, owed: int) -> void:
	# A body only ever turns about the up axis.
	var pose: Dictionary = {
		"velocity_local": Basis(Vector3.UP, replica.yaw).inverse() * replica.velocity,
		"aim_pitch": replica.pitch, "crouched": replica.crouched,
		"walking": replica.walking,
		"lean_tilt": LeanRules.pose_tilt(replica.lean, LeanSettingsLoader.shared(), _lean_profile, replica.crouched),
		"lean_pivot": LeanSettingsLoader.shared().pivot_metres(replica.crouched),
		"weapon_id": replica.weapon_id,
		"gatling_deployed": replica.gatling_deployed,
		# Bank Robbery: the bag on the carrier's back, seen by everybody (cg_players.c:4263).
		"carries_bag": id == _bag_carrier_id,
	}
	# One call: `apply_pose` and `advance_visual` each end by putting the whole body in its pose.
	view.call("present", pose, owed)
	var kit: RefCounted = _view_kits.get(id) as RefCounted
	if kit != null:
		kit.call("follow_view", view)


func _rest_body(id: String, owed: int, waited: int, elapsed: int) -> void:
	unseen_ms[id] = owed
	rest_frames[id] = waited + 1
	(_hit_feedback[id] as Node).call("advance_visual", elapsed)


## A first pose in view starts a body part-way through its interval by its slot, so bodies that appear
## together do not come due together.
func _note_posed(id: String, key: int, interval: int, waited: int, slot: int) -> void:
	posed_keys[id] = key
	rest_frames[id] = (slot % interval) if waited < 0 else 0


## Ties go to roster order. Returns how many waited.
func _serve_waiting(elapsed: int, slots: int) -> int:
	var count: int = _waiting_ids.size()
	var chosen: PackedByteArray = PackedByteArray()
	chosen.resize(count)
	for pick: int in mini(slots, count):
		var best: int = -1
		for index: int in count:
			if chosen[index] == 0 and (best < 0 or _waiting_waited[index] > _waiting_waited[best]):
				best = index
		chosen[best] = 1
	var deferred: int = 0
	for index: int in count:
		var id: String = _waiting_ids[index]
		if chosen[index] == 1:
			unseen_ms[id] = 0
			_pose_body(id, _views[id] as Node3D, _waiting_replicas[index] as ParticipantReplica, _waiting_owed[index])
			(_hit_feedback[id] as Node).call("advance_visual", elapsed)
			_note_posed(id, _waiting_keys[index], 2, 0, 0)
		else:
			_rest_body(id, _waiting_owed[index], _waiting_waited[index], elapsed)
			deferred += 1
	_waiting_ids.clear()
	_waiting_replicas.clear()
	_waiting_owed.clear()
	_waiting_waited.clear()
	_waiting_keys.clear()
	return deferred


## Exactly what the views pick a clip and gun from, so a change of key is posed the frame it happens.
func _pose_key(replica: ParticipantReplica, id: String) -> int:
	var key: int = replica.weapon_id.hash() << 6
	if replica.crouched:
		key |= 4
	if replica.walking:
		key |= 8
	if replica.gatling_deployed:
		key |= 16
	if id == _bag_carrier_id:
		key |= 32
	var velocity: Vector3 = replica.velocity
	if velocity.x * velocity.x + velocity.z * velocity.z > POSE_MOTION_EPSILON * POSE_MOTION_EPSILON:
		key |= 1
		# The z of `Basis(UP, yaw).inverse() * velocity`, the view's backwards.
		if velocity.x * sin(replica.yaw) + velocity.z * cos(replica.yaw) > POSE_MOTION_EPSILON:
			key |= 2
	return key


## A view without `pose_settled` is never settled.
func is_settled(view: Node3D) -> bool:
	return settled_skip_enabled and view.has_method(&"pose_settled") and bool(view.call(&"pose_settled"))


## Before a shot is shown on a rested body: the shot clip starts now, so the time owed to the clip
## it leaves is spent first. A body out of view keeps what it owes.
func catch_up_rested(id: String, view: Node3D) -> void:
	var owed: int = int(unseen_ms.get(id, 0))
	if owed > 0 and rest_frames.has(id):
		view.call("advance_visual", owed)
		unseen_ms[id] = 0


func looking_camera() -> Camera3D:
	if not pose_only_what_is_seen:
		return null
	var viewport: Viewport = _viewport.call()
	return viewport.get_camera_3d() if viewport != null else null


## The tangent of the vertical half angle, derived when the field of view is the width's.
func half_height_per_metre(camera: Camera3D) -> float:
	var half: float = tan(deg_to_rad(camera.fov) * 0.5)
	if camera.keep_aspect == Camera3D.KEEP_WIDTH:
		var size: Vector2 = (_viewport.call() as Viewport).get_visible_rect().size
		if size.x > 0.0:
			half *= size.y / size.x
	return half


## Read once a frame, not once a body: `Camera3D.get_frustum` builds the array each time.
func camera_frustum() -> Array[Plane]:
	var camera: Camera3D = looking_camera()
	if camera == null:
		return []
	return camera.get_frustum()


## The planes face outward, as `Camera3D.is_position_in_frustum` reads them.
func in_frustum(frustum: Array[Plane], anchor: Node3D) -> bool:
	if not is_instance_valid(anchor):
		return true
	var centre: Vector3 = anchor.global_position + Vector3.UP * BODY_CENTRE_HEIGHT
	for plane: Plane in frustum:
		if plane.distance_to(centre) > BODY_RADIUS:
			return false
	return true
