extends RefCounted
## The only V2 writer of a generated GLB model root's camera-local pose.
## The supplied transform already contains source scale and hand conversion.



static func validation_error(pose: Dictionary, weapon_id: String, hand: String, instance_id: String = "") -> String:
	if not bool(pose.get("ok", false)):
		return "pose is not valid"
	if str(pose.get("weapon_id", "")) != weapon_id or weapon_id.is_empty():
		return "pose weapon identity mismatch"
	if str(pose.get("hand", "")) != hand or hand not in ["single", "left", "right"]:
		return "pose hand identity mismatch"
	if instance_id != "" and str(pose.get("instance_id", "")) != instance_id:
		return "pose instance identity mismatch"
	if str(pose.get("instance_id", "")).is_empty():
		return "pose instance identity is empty"
	if not (pose.get("tick") is int) or int(pose["tick"]) < 0:
		return "pose tick is invalid"
	if not (pose.get("life") is int) or int(pose["life"]) < 0 or str(pose.get("actor_id", "")).is_empty():
		return "pose actor life identity is invalid"
	if str(pose.get("definition_id", "")).is_empty() or str(pose.get("definition_revision", "")).is_empty():
		return "pose definition identity is invalid"
	if not (pose.get("asset_to_eye") is Transform3D):
		return "pose asset_to_eye is missing"
	var transform: Transform3D = pose["asset_to_eye"]
	if not transform.is_finite() or absf(transform.basis.determinant()) < 0.000000001:
		return "pose asset_to_eye is not finite and invertible"
	if not (pose.get("hold_frame") is float or pose.get("hold_frame") is int) or not is_finite(float(pose["hold_frame"])):
		return "pose hold_frame is invalid"
	for field: String in ["ads_blend", "fov_scale", "near_clip_m"]:
		if not (pose.get(field) is float or pose.get(field) is int) or not is_finite(float(pose[field])):
			return "pose %s is invalid" % field
	if float(pose["ads_blend"]) < 0.0 or float(pose["ads_blend"]) > 1.0 or float(pose["fov_scale"]) <= 0.0 or float(pose["near_clip_m"]) <= 0.0:
		return "pose projection values are out of range"
	if not (pose.get("bores_eye") is Array) or (pose["bores_eye"] as Array).is_empty():
		return "pose has no bore frames"
	for bore: Variant in pose["bores_eye"]:
		if not (bore is Transform3D) or not (bore as Transform3D).is_finite() or (bore as Transform3D).basis.determinant() <= 0.0:
			return "pose bore frame is invalid"
	return ""


## Actions that pose the gun at the simulated hold, and those of them whose authored clip is
## carried under it.
const HELD_ACTIONS: Array[String] = ["IDLE", "FIRE", "ALT_FIRE"]
const CARRIED_ACTIONS: Array[String] = ["FIRE", "ALT_FIRE"]


## `hold_geometry` freezes the model at the pose's hold frame. With `carry_clip` the authored
## frame plays, counter-moved so `tag_flash` stays where the hold frame puts it: asset_to_eye
## owns the gun's motion, hands and moving parts (palm, hammer, lever) keep their own.
static func present(asset: Node3D, private_camera: Camera3D, pose: Dictionary, authored_frame: float, hold_geometry: bool, carry_clip: bool = false) -> bool:
	return _present(asset, private_camera, pose, authored_frame, hold_geometry, carry_clip)


## The rule every weapon view follows: IDLE holds the hold frame; FIRE and ALT_FIRE hold it too
## but carry their authored clip; anything else (reload, draw) plays the clip as authored.
static func present_action(asset: Node3D, private_camera: Camera3D, pose: Dictionary, authored_frame: float, action: String) -> bool:
	return _present(asset, private_camera, pose, authored_frame, holds(action), action in CARRIED_ACTIONS)


static func holds(action: String) -> bool:
	return action in HELD_ACTIONS


static func _present(asset: Node3D, private_camera: Camera3D, pose: Dictionary, authored_frame: float, hold_geometry: bool, carry_clip: bool) -> bool:
	if not is_instance_valid(asset) or not is_instance_valid(private_camera):
		return false
	var model: Node3D = asset.get("model") as Node3D
	if not is_instance_valid(model) or not is_instance_valid(model.get_parent_node_3d()):
		return false
	var hold_frame := float(pose["hold_frame"])
	var correction := Transform3D.IDENTITY
	if hold_geometry and carry_clip:
		var carried: Variant = _carry_correction(asset, model, hold_frame, authored_frame)
		if carried is Transform3D:
			correction = carried
		else:
			_sample_frame(asset, hold_frame)
	else:
		_sample_frame(asset, hold_frame if hold_geometry else authored_frame)
	# The wrapper and legacy holder can both have transforms: solve from the actual parent
	# hierarchy, so no source scale or reflection is applied a second time.
	var eye_to_world := private_camera.global_transform
	var target_world: Transform3D = eye_to_world * (pose["asset_to_eye"] as Transform3D) * correction
	model.transform = model.get_parent_node_3d().global_transform.affine_inverse() * target_world
	return true


## Whether `_sample_frame` leaves alone a model already posed on the frame asked for; off, every
## call samples.
static var skip_repeated_samples: bool = true
## Diagnostics for a test; they change nothing.
static var sample_calls: int = 0
static var samples_skipped: int = 0


## `asset.sample_frame(frame)` unless the model already stands on `frame`: an equal
## `sampled_frame` is an equal pose. A frame outside the clip, a non-finite frame or a model with
## no `sampled_frame` is always sampled.
static func _sample_frame(asset: Node3D, frame: float) -> void:
	sample_calls += 1
	if skip_repeated_samples and is_finite(frame):
		var sampled: Variant = asset.get("sampled_frame")
		if sampled is float and sampled == frame and asset.get("animation_player") != null:
			samples_skipped += 1
			return
	asset.call("sample_frame", frame)


## Samples `authored_frame` and returns the model-space transform that puts
## tag_flash back at its hold-frame pose, or null (nothing sampled) when the
## model has no muzzle tag. The hold-frame tag is cached per model and frame.
static func _carry_correction(asset: Node3D, model: Node3D, hold_frame: float, authored_frame: float) -> Variant:
	var tag: Node3D = null
	if model.has_meta("carry_tag"):
		tag = model.get_meta("carry_tag") as Node3D
	if not is_instance_valid(tag):
		var tags := model.find_children("tag_flash", "Node3D", true, false)
		if tags.is_empty():
			return null
		tag = tags[0] as Node3D
		model.set_meta("carry_tag", tag)
	var hold_tag: Transform3D
	if model.has_meta("carry_hold_tag") and is_equal_approx(float(model.get_meta("carry_hold_frame", -1.0)), hold_frame):
		hold_tag = model.get_meta("carry_hold_tag")
	else:
		_sample_frame(asset, hold_frame)
		hold_tag = _tag_in_model(model, tag)
		model.set_meta("carry_hold_tag", hold_tag)
		model.set_meta("carry_hold_frame", hold_frame)
	_sample_frame(asset, authored_frame)
	return hold_tag * _tag_in_model(model, tag).affine_inverse()


static func _tag_in_model(model: Node3D, tag: Node3D) -> Transform3D:
	var local := Transform3D.IDENTITY
	var node: Node = tag
	while node != model and node is Node3D:
		local = (node as Node3D).transform * local
		node = node.get_parent()
	return local


## Presentation diagnostic only. Gameplay never reconstructs a shot from pixels.
static func bore_screen_path(pose: Dictionary, private_camera: Camera3D, host_camera: Camera3D, length_m: float = 0.08) -> Dictionary:
	var invalid := {"valid": false, "muzzle": Vector2.ZERO, "forward": Vector2.ZERO, "muzzle_depth": 0.0, "forward_depth": 0.0, "source": "authoritative_bore"}
	if not is_instance_valid(private_camera) or not is_instance_valid(host_camera) or not (pose.get("bores_eye") is Array) or (pose["bores_eye"] as Array).is_empty():
		return invalid
	var bore: Transform3D = pose["bores_eye"][0]
	var forward_eye := bore.origin - bore.basis.z.normalized() * length_m
	var muzzle := host_camera.unproject_position(host_camera.to_global(bore.origin))
	var forward := host_camera.unproject_position(host_camera.to_global(forward_eye))
	var muzzle_depth := -bore.origin.z
	var forward_depth := -forward_eye.z
	return {"valid": muzzle.is_finite() and forward.is_finite() and muzzle_depth > 0.0 and forward_depth > muzzle_depth,
		"muzzle": muzzle, "forward": forward, "muzzle_depth": muzzle_depth,
		"forward_depth": forward_depth, "source": "authoritative_bore"}


static func place_bore_marker(marker: MeshInstance3D, private_camera: Camera3D, pose: Dictionary, length_m: float = 0.08) -> bool:
	if not is_instance_valid(marker) or not is_instance_valid(private_camera) or not (pose.get("bores_eye") is Array) or (pose["bores_eye"] as Array).is_empty():
		return false
	var bore: Transform3D = pose["bores_eye"][0]
	var direction_world := (private_camera.global_transform.basis * -bore.basis.z).normalized()
	marker.global_position = private_camera.to_global(bore.origin) + direction_world * (length_m * 0.5)
	marker.global_basis = Basis(Quaternion(Vector3.UP, direction_world))
	if marker.mesh is CylinderMesh:
		(marker.mesh as CylinderMesh).height = length_m
	return true
