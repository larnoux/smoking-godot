extends RefCounted
## Value-boundary validation for V2 aim. No nodes, files, or presentation state.

const HANDS: Array[String] = ["single", "left", "right"]
const AIMABLE_ACTIONS: Array[String] = ["IDLE", "FIRE", "ALT_FIRE"]
const ACTIONS: Array[String] = ["IDLE", "FIRE", "ALT_FIRE", "RELOAD", "SPECIAL2", "DRAW", "HOLSTER", "DEAD"]


static func finite_vector2(value: Variant) -> bool:
	return value is Vector2 and is_finite(value.x) and is_finite(value.y)


static func finite_vector3(value: Variant) -> bool:
	return value is Vector3 and is_finite(value.x) and is_finite(value.y) and is_finite(value.z)


static func finite_transform(value: Variant) -> bool:
	if not (value is Transform3D):
		return false
	var transform: Transform3D = value
	return finite_vector3(transform.origin) and finite_vector3(transform.basis.x) \
		and finite_vector3(transform.basis.y) and finite_vector3(transform.basis.z) \
		and is_finite(transform.basis.determinant())


static func rigid_transform(value: Variant) -> bool:
	if not finite_transform(value):
		return false
	var basis: Basis = (value as Transform3D).basis
	return absf(basis.determinant() - 1.0) <= 0.0001 \
		and absf(basis.x.length() - 1.0) <= 0.0001 \
		and absf(basis.y.length() - 1.0) <= 0.0001 \
		and absf(basis.z.length() - 1.0) <= 0.0001 \
		and absf(basis.x.dot(basis.y)) <= 0.0001 \
		and absf(basis.x.dot(basis.z)) <= 0.0001 \
		and absf(basis.y.dot(basis.z)) <= 0.0001


static func vector3_from_array(value: Variant) -> Variant:
	if not (value is Array) or (value as Array).size() != 3:
		return null
	var parts: Array = value
	for part: Variant in parts:
		if not (part is int or part is float) or not is_finite(float(part)):
			return null
	return Vector3(float(parts[0]), float(parts[1]), float(parts[2]))


static func vector2_from_array(value: Variant) -> Variant:
	if not (value is Array) or (value as Array).size() != 2:
		return null
	var parts: Array = value
	for part: Variant in parts:
		if not (part is int or part is float) or not is_finite(float(part)):
			return null
	return Vector2(float(parts[0]), float(parts[1]))


static func transform_from_record(value: Variant) -> Variant:
	if not (value is Dictionary):
		return null
	var data: Dictionary = value
	var basis_data: Variant = data.get("basis", null)
	if not (basis_data is Array) or (basis_data as Array).size() != 3:
		return null
	var x: Variant = vector3_from_array(basis_data[0])
	var y: Variant = vector3_from_array(basis_data[1])
	var z: Variant = vector3_from_array(basis_data[2])
	var origin: Variant = vector3_from_array(data.get("origin", null))
	if x == null or y == null or z == null or origin == null:
		return null
	return Transform3D(Basis(x, y, z), origin)


static func definition_error(definition: Dictionary) -> String:
	var weapon_id := str(definition.get("weapon_id", ""))
	var hand := str(definition.get("hand", ""))
	if weapon_id.is_empty() or not HANDS.has(hand) or str(definition.get("definition_id", "")) != weapon_id + ":" + hand:
		return "invalid definition identity"
	if not bool(definition.get("supported", false)):
		return str(definition.get("unsupported_reason", "definition is unsupported"))
	if str(definition.get("definition_revision", "")).is_empty() or str(definition.get("source_sight_hash", "")).is_empty():
		return "missing definition revision or source sight hash"
	if str(definition.get("asset_root_key", "")) != "model":
		return "asset root must be generated GLB model"
	var frame: Variant = definition.get("hold_frame", null)
	if not (frame is int or frame is float) or not is_finite(float(frame)) or float(frame) < 0.0:
		return "invalid hold frame"
	for key: String in ["sight_in_metric", "hip_sight_in_eye", "ads_sight_in_eye"]:
		if not rigid_transform(definition.get(key, null)):
			return "invalid rigid " + key
	var conversion: Variant = definition.get("metric_from_asset", null)
	if not finite_transform(conversion) or absf((conversion as Transform3D).basis.determinant()) < 0.000001:
		return "invalid asset conversion"
	var bores: Variant = definition.get("bores_metric", null)
	if not (bores is Array) or (bores as Array).is_empty():
		return "no bore emitters"
	for bore: Variant in bores:
		if not rigid_transform(bore):
			return "invalid rigid bore"
	var transition: Variant = definition.get("ads_transition_ms", null)
	if not (transition is int) or transition < 0:
		return "invalid ADS transition"
	var fov: Variant = definition.get("fov_scale", null)
	var near_clip: Variant = definition.get("near_clip_m", null)
	if not (fov is int or fov is float) or not is_finite(float(fov)) or float(fov) <= 0.0:
		return "invalid FOV scale"
	if not (near_clip is int or near_clip is float) or not is_finite(float(near_clip)) or float(near_clip) <= 0.0:
		return "invalid near clip"
	if not ["single_axis", "legacy_shotgun_cone"].has(str(definition.get("pellet_policy", ""))):
		return "invalid pellet policy"
	return ""


## FNV-1a of the SHA-256 revision, small enough to ride every snapshot, so both ends of a
## match can check they hold the same calibration. A check, not a secret.
static func revision_digest(revision: String) -> int:
	var digest: int = 2166136261
	for byte: int in revision.to_utf8_buffer():
		digest = ((digest ^ byte) * 16777619) & 0xFFFFFFFF
	return digest
