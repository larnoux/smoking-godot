extends RefCounted
## The runtime and lab share stance defaults. Packed files have a
## modification time of zero and cannot change under the cache.

const DynamicAimProfile = preload("res://scripts/domain/aim/dynamic_aim_profile.gd")
const DynamicAimPose = preload("res://scripts/domain/aim/dynamic_aim_pose.gd")
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const IronSightProfileLoader = preload("res://scripts/adapters/weapons/iron_sight_profile_loader.gd")
const IronSightProfile = preload("res://scripts/domain/weapons/iron_sight_profile.gd")
const CachedConfig = preload("res://scripts/adapters/config/cached_config.gd")

static var shared_path: String = DynamicAimProfile.PATH

static var _cache: CachedConfig = CachedConfig.new(_read_shared)


static func shared() -> RefCounted:
	return _cache.value(shared_path)


static func _read_shared(path: String) -> RefCounted:
	var loaded := load_from(path)
	for error: String in loaded.errors:
		push_warning(error)
	return loaded


## A missing or malformed file gives the built-in record (every stage off) with its errors.
static func load_from(path: String = DynamicAimProfile.PATH) -> RefCounted:
	if not FileAccess.file_exists(path):
		var absent := DynamicAimProfile.new()
		absent.errors.append("dynamic aim: %s is missing" % path)
		return absent
	return DynamicAimProfile.parse(FileAccess.get_file_as_string(path))


static func stance_for(weapon_id: String) -> String:
	var entry: Variant = WeaponCatalogue.entry_for(weapon_id)
	return str(entry.stance) if entry != null else ""


## "long" or "short" for a weapon id.
static func weapon_class(weapon_id: String) -> String:
	return shared().weapon_class(stance_for(weapon_id))


static func defaults_for_weapon(weapon_id: String) -> Dictionary:
	return shared().defaults_for_stance(stance_for(weapon_id))


## The weapon's asset-space front sight and shouldered point, as the lab takes them from its
## iron-sight record (null where the record has none): what the stock stage pivots about.
static func points_for(weapon_id: String, model_profile: Dictionary = {}) -> Dictionary:
	var profile := IronSightProfileLoader.shared_record_for(weapon_id) if model_profile.is_empty() else model_profile
	var front: Variant = IronSightProfile.to_vector(profile.front_sight) if profile.get("front_sight", null) is Array else null
	var rear: Variant = null
	if IronSightProfile.validation_error(profile).is_empty():
		rear = DynamicAimPose.shouldered_point(IronSightProfile.to_vector(profile.rear_sight), IronSightProfile.to_vector(profile.front_sight), float(profile.eye_relief))
	return {"front": front, "rear": rear}


## One set of points per weapon for this host. Local models may supply a
## validated record in their own asset coordinates without changing the catalogue.
static func runtime_inputs(definitions: Dictionary) -> Dictionary:
	var record: RefCounted = shared()
	var settings: Dictionary = {}
	var points: Dictionary = {}
	for key: Variant in definitions:
		var definition: Variant = definitions[key]
		if not (definition is Dictionary):
			continue
		var weapon_id := str((definition as Dictionary).get("weapon_id", ""))
		if weapon_id.is_empty() or settings.has(weapon_id):
			continue
		settings[weapon_id] = defaults_for_weapon(weapon_id)
		points[weapon_id] = points_for(weapon_id, definition.get("dynamic_sight_profile", {}))
	return {"record": {"stock_inertia": (record.stock_inertia as Dictionary).duplicate(true), "settings": settings}, "points": points}


## Drops the cache, so the next `shared` reads the file whatever its timestamp.
static func forget_shared() -> void:
	_cache.drop()
