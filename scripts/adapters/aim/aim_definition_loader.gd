extends RefCounted
## File boundary for numeric V2 definitions. No GLB or scene-tree dependency.

const Contracts = preload("res://scripts/domain/aim/aim_contracts.gd")
const Profile = preload("res://scripts/domain/weapons/iron_sight_profile.gd")
const DynamicPose = preload("res://scripts/domain/aim/dynamic_aim_pose.gd")
const PhysicalRecoil = preload("res://scripts/domain/aim/physical_recoil_profile.gd")
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const DEFAULT_PATH := "res://scripts/domain/weapons/data/aim_v2.json"
## Every V2 definition needs its weapon's physical recoil profile; recoil has no other model.
const PHYSICAL_RECOIL_PATH := "res://scripts/domain/weapons/data/physical_recoil.json"


static func load_definitions(path: String = DEFAULT_PATH, recoil_path: String = PHYSICAL_RECOIL_PATH) -> Dictionary:
	var errors: Array[String] = []
	var definitions: Dictionary = {}
	var recoil_profiles := _physical_recoil_profiles(recoil_path, errors)
	if not FileAccess.file_exists(path):
		return {"ok": false, "definitions": definitions, "errors": ["definition file is absent: " + path]}
	var source := FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(source)
	if not (parsed is Dictionary):
		return {"ok": false, "definitions": definitions, "errors": ["definition JSON is not an object"]}
	var document: Dictionary = parsed
	if document.get("schema_version", null) != 1 or not (document.get("definitions", null) is Dictionary):
		return {"ok": false, "definitions": definitions, "errors": ["unsupported aim definition schema"]}
	var sight_path := str(document.get("sight_profile_path", ""))
	var sight_hash := str(document.get("sight_profile_sha256", ""))
	var local_profiles: Dictionary = {}
	if not sight_path.is_empty():
		if sight_hash.is_empty() or not FileAccess.file_exists(sight_path) or FileAccess.get_sha256(sight_path).to_upper() != sight_hash.to_upper():
			errors.append("source sight profile hash mismatch")
		elif path != DEFAULT_PATH:
			local_profiles = Profile.parse_data(FileAccess.get_file_as_string(sight_path))
	var raw_definitions: Dictionary = document["definitions"]
	for key: Variant in raw_definitions.keys():
		var definition_id := str(key)
		var raw: Variant = raw_definitions[key]
		if not (raw is Dictionary):
			errors.append(definition_id + ": not an object")
			continue
		var decoded := _decode(raw as Dictionary)
		if decoded.is_empty():
			errors.append(definition_id + ": malformed numeric data")
			continue
		if str(decoded.get("definition_id", "")) != definition_id:
			errors.append(definition_id + ": key and identity differ")
			continue
		if not sight_hash.is_empty() and str(decoded.get("source_sight_hash", "")).to_upper() != sight_hash.to_upper():
			errors.append(definition_id + ": source sight hash differs from bake manifest")
			continue
		if str(raw.get("definition_revision", "")) != _revision_for(raw as Dictionary):
			errors.append(definition_id + ": numeric definition revision mismatch")
			continue
		var error := Contracts.definition_error(decoded)
		if not error.is_empty():
			errors.append(definition_id + ": " + error)
			continue
		var weapon_id := str(decoded.get("weapon_id", ""))
		if not recoil_profiles.has(weapon_id):
			errors.append(definition_id + ": no physical recoil profile for " + weapon_id)
			continue
		var profile := PhysicalRecoil.decode(recoil_profiles[weapon_id], str(decoded.get("hand", "")))
		if profile == null:
			errors.append(definition_id + ": malformed physical recoil profile")
			continue
		decoded["physical_recoil"] = profile
		# The runtime may not read the weapon registry, so the akimbo trait arrives here.
		var entry: Variant = WeaponCatalogue.entry_for(weapon_id)
		decoded["akimbo"] = entry != null and bool(entry.akimbo)
		# A local replacement has its own asset coordinates: use only the source record
		# verified against this bake above.
		if not local_profiles.is_empty() and decoded.hand == "single":
			var sights := Profile.record_for(local_profiles, weapon_id)
			if Profile.validation_error(sights).is_empty():
				var front := Profile.to_vector(sights.front_sight)
				var rear := Profile.to_vector(sights.rear_sight)
				decoded["sight_points"] = {"front": front,
					"rear": DynamicPose.shouldered_point(rear, front, float(sights.eye_relief))}
		definitions[definition_id] = decoded
	return {"ok": errors.is_empty(), "definitions": definitions, "errors": errors}


static func _physical_recoil_profiles(path: String, errors: Array[String]) -> Dictionary:
	if path.is_empty() or not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (parsed is Dictionary) or (parsed as Dictionary).get("schema_version", null) != 1 or not ((parsed as Dictionary).get("profiles", null) is Dictionary):
		errors.append("unsupported physical recoil schema: " + path)
		return {}
	return (parsed as Dictionary)["profiles"]


static func _decode(raw: Dictionary) -> Dictionary:
	var decoded := raw.duplicate(true)
	for key: String in ["metric_from_asset", "sight_in_metric", "hip_sight_in_eye", "ads_sight_in_eye"]:
		var transform: Variant = Contracts.transform_from_record(raw.get(key, null))
		if transform == null:
			return {}
		decoded[key] = transform
	var bores_raw: Variant = raw.get("bores_metric", null)
	if not (bores_raw is Array):
		return {}
	var bores: Array[Transform3D] = []
	for entry: Variant in bores_raw:
		var bore: Variant = Contracts.transform_from_record(entry)
		if bore == null:
			return {}
		bores.append(bore)
	decoded["bores_metric"] = bores
	# Older bakes still carry these keys: covered by definition_revision, read by nothing.
	for key: String in ["recoil_primary_rad", "recoil_alternate_rad", "recoil_return_rad_per_second", "recoil_limit_rad"]:
		decoded.erase(key)
	var transition: Variant = raw.get("ads_transition_ms", null)
	if not (transition is int or transition is float) or not is_finite(float(transition)) or float(transition) != floorf(float(transition)):
		return {}
	decoded["ads_transition_ms"] = int(transition)
	return decoded


static func _revision_for(raw: Dictionary) -> String:
	var content := raw.duplicate(true)
	content.erase("definition_revision")
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(JSON.stringify(content).to_utf8_buffer())
	return hash.finish().hex_encode()
