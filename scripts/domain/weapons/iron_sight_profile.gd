extends RefCounted
## Iron sight alignment: the rigid transform that lays the line through a weapon's rear notch
## and front blade (source model units) onto the view axis, with the eye `eye_relief` units
## behind the rear. Smokin' Guns 1.1 has no iron sight mode: every value here is a port choice.

const DATA_PATH := "res://scripts/domain/weapons/data/iron_sights.json"
const SCHEMA_VERSION := 1
## Source model units at 1/32, as the first-person views render them.
const SOURCE_SCALE := 1.0 / 32.0
## Source +X is the bore forward axis; the view holder turns it onto -Z.
const MODEL_TO_VIEW := Basis(Vector3.UP, PI * 0.5)
const REQUIRED_VECTORS := ["rear_sight", "front_sight", "offset", "rotation_degrees"]
## Set once for the feature; a record may override one.
const GLOBAL_KEYS := ["fov_scale"]
## Aiming magnifies slightly: one number, not one per weapon.
const DEFAULT_FOV_SCALE := 1.05


static func absent_data(path: String) -> Dictionary:
	return {"schema_version": 0, "weapons": {}, "error": "iron sight data is absent: " + path}


## A refusal has `absent_data`'s shape: `schema_version` 0, no weapons, an `error`.
static func parse_data(text: String) -> Dictionary:
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return {"schema_version": 0, "weapons": {}, "error": "iron sight data is not a JSON object"}
	var data := parsed as Dictionary
	if int(data.get("schema_version", 0)) != SCHEMA_VERSION:
		return {"schema_version": 0, "weapons": {}, "error": "unsupported iron sight schema version"}
	if not (data.get("weapons", null) is Dictionary):
		return {"schema_version": 0, "weapons": {}, "error": "iron sight data has no weapons object"}
	return data


static func record_for(data: Dictionary, weapon_id: String) -> Dictionary:
	var weapons: Variant = data.get("weapons", {})
	if not (weapons is Dictionary):
		return {}
	var record: Variant = (weapons as Dictionary).get(weapon_id, null)
	if not (record is Dictionary):
		return {}
	var resolved := (record as Dictionary).duplicate(true)
	# Globals are folded in, so every consumer reads one complete record.
	var shared := defaults(data)
	for key: String in GLOBAL_KEYS:
		if not resolved.has(key):
			resolved[key] = shared[key]
	return resolved


## Falls back for data without them.
static func defaults(data: Dictionary) -> Dictionary:
	var stored: Variant = data.get("defaults", {})
	var shared := (stored as Dictionary).duplicate(true) if stored is Dictionary else {}
	var zoom: Variant = shared.get("fov_scale", null)
	if not (zoom is int or zoom is float) or not is_finite(float(zoom)) or float(zoom) <= 0.0:
		shared["fov_scale"] = DEFAULT_FOV_SCALE
	else:
		shared["fov_scale"] = float(zoom)
	return shared


## Drops values a record shares with the defaults, so saving one weapon cannot
## quietly fossilise a global setting into a per-weapon override.
static func without_defaults(data: Dictionary, record: Dictionary) -> Dictionary:
	var trimmed := record.duplicate(true)
	var shared := defaults(data)
	for key: String in GLOBAL_KEYS:
		if trimmed.has(key) and is_equal_approx(float(trimmed[key]), float(shared[key])):
			trimmed.erase(key)
	return trimmed


## Empty when the record can drive an aimed pose. An unsupported weapon keeps its hip pose,
## so a missing sight never hides a weapon.
static func validation_error(record: Dictionary) -> String:
	if record.is_empty():
		return "no iron sight record"
	if not bool(record.get("supported", false)):
		return str(record.get("unsupported_reason", "weapon has no supported iron sight"))
	for key: String in REQUIRED_VECTORS:
		var value: Variant = record.get(key, null)
		if not (value is Array) or (value as Array).size() != 3:
			return "record " + key + " is not a three-component vector"
		for component: Variant in value as Array:
			if not (component is int or component is float) or not is_finite(float(component)):
				return "record " + key + " has a non-finite component"
	var relief: Variant = record.get("eye_relief", null)
	if not (relief is int or relief is float) or not is_finite(float(relief)) or float(relief) <= 0.0:
		return "record eye_relief must be a positive distance"
	var scale: Variant = record.get("fov_scale", 1.0)
	if not (scale is int or scale is float) or not is_finite(float(scale)) or float(scale) <= 0.0:
		return "record fov_scale must be positive"
	if to_vector(record.get("front_sight")).distance_to(to_vector(record.get("rear_sight"))) < 1.0:
		return "rear and front sight points are closer than one source unit"
	return ""


static func to_vector(value: Variant) -> Vector3:
	if not (value is Array) or (value as Array).size() != 3:
		return Vector3.ZERO
	var array := value as Array
	return Vector3(float(array[0]), float(array[1]), float(array[2]))


## The unscaled model-to-view rotation that puts the sight line on the view axis.
static func aim_basis(record: Dictionary) -> Basis:
	var rear := to_vector(record.get("rear_sight"))
	var front := to_vector(record.get("front_sight"))
	var forward := (front - rear).normalized()
	var reference := Vector3.UP
	if absf(forward.dot(reference)) > 0.99:
		# A sight line this close to vertical cannot keep model up as the roll
		# reference; fall back to the bore side axis.
		reference = Vector3.BACK
	var up := (reference - forward * reference.dot(forward)).normalized()
	# Columns (forward, up, forward x up) are right-handed, so the transpose of
	# that frame maps the sight line onto model +X with the gun still upright.
	var align := Basis(forward, up, forward.cross(up)).transposed()
	var manual := Basis.from_euler(to_vector(record.get("rotation_degrees")) * (PI / 180.0))
	return manual * MODEL_TO_VIEW * align


## The line the two sights define, in model space. The bore runs parallel a few
## centimetres below (hitscan: no drop, no zeroing). Zero when the record cannot supply one.
static func sight_axis(record: Dictionary) -> Vector3:
	if not validation_error(record).is_empty():
		return Vector3.ZERO
	var axis := to_vector(record.get("front_sight")) - to_vector(record.get("rear_sight"))
	return axis.normalized() if axis.length_squared() > 0.000001 else Vector3.ZERO


## Bore drop below the sight line, in source units. Legacy presentation only: authoritative
## V2 uses baked physical openings, each shotgun barrel included, never this projection.
static func sight_height(record: Dictionary) -> float:
	if not validation_error(record).is_empty():
		return 0.0
	var bore: Variant = record.get("bore", null)
	if not (bore is Dictionary):
		return 0.0
	var muzzle: Vector3 = aim_transform(record) * to_vector((bore as Dictionary).get("origin"))
	return -muzzle.y / SOURCE_SCALE if is_finite(muzzle.y) else 0.0


## Legacy projected origin in model space, for older diagnostic and presentation paths;
## not V2's physical muzzle.
static func bullet_origin(record: Dictionary) -> Vector3:
	if not validation_error(record).is_empty():
		return Vector3.ZERO
	var bore: Variant = record.get("bore", null)
	if not (bore is Dictionary):
		return Vector3.ZERO
	var transform := aim_transform(record)
	var muzzle: Vector3 = transform * to_vector((bore as Dictionary).get("origin"))
	# Preserve legacy centering. Physical V2 origins retain their lateral offset.
	return transform.affine_inverse() * Vector3(0.0, muzzle.y, muzzle.z)


## The holder transform for the aimed pose, in the weapon viewport where the
## private view camera sits at the origin looking down -Z.
static func aim_transform(record: Dictionary, extra_view_offset: Vector3 = Vector3.ZERO) -> Transform3D:
	var basis := aim_basis(record).scaled(Vector3.ONE * SOURCE_SCALE)
	var eye_relief := float(record.get("eye_relief", 1.0))
	var target := (Vector3(0.0, 0.0, -eye_relief) + to_vector(record.get("offset"))) * SOURCE_SCALE
	return Transform3D(basis, target + extra_view_offset - basis * to_vector(record.get("rear_sight")))


## Where the two sights land in view space once the aimed pose is applied.
## Both should sit on the view axis: x and y are the alignment error in metres.
static func sight_view_points(record: Dictionary) -> Dictionary:
	var transform := aim_transform(record)
	return {
		"rear": transform * to_vector(record.get("rear_sight")),
		"front": transform * to_vector(record.get("front_sight")),
	}


## The worst angular offset of either sight from the view axis, in radians.
static func alignment_error_radians(record: Dictionary) -> float:
	var points := sight_view_points(record)
	var worst := 0.0
	for key: String in ["rear", "front"]:
		var point := points[key] as Vector3
		var depth := -point.z
		if depth <= 0.0:
			return PI
		worst = maxf(worst, atan(Vector2(point.x, point.y).length() / depth))
	return worst


## A record's override, else the shared default; `record_for` has usually folded it in.
static func fov_scale(record: Dictionary) -> float:
	var value := float(record.get("fov_scale", DEFAULT_FOV_SCALE))
	return value if is_finite(value) and value > 0.0 else DEFAULT_FOV_SCALE


static func hold_frame(record: Dictionary, fallback: float) -> float:
	var value: Variant = record.get("hold_frame", null)
	if (value is int or value is float) and is_finite(float(value)) and float(value) >= 0.0:
		return float(value)
	return fallback
