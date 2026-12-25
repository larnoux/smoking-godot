extends RefCounted
## File boundary for the existing private arsenal recipes. Domain receives values only.

const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")

const PATH := "res://scripts/domain/weapons/data/arsenal.json"

## Each recipe carries `world.trajectory_gravity` from `config/movement.cfg` (the domain reads no
## file) and its registry row under `WeaponTraits.ROW_KEY`.
static func recipes() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var document: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
	if not document is Dictionary or not document.get("weapons") is Array:
		push_error("Arsenal catalogue is unavailable or malformed")
		return result
	var world: Dictionary = {"trajectory_gravity": MovementSettingsLoader.trajectory_gravity()}
	for entry: Variant in document.weapons:
		if entry is Dictionary:
			var recipe: Dictionary = entry.duplicate(true)
			recipe["world"] = world.duplicate()
			result.append(recipe)
	attach_registry_rows(result, WeaponCatalogue.registry())
	return result


## Answers the registry ids no recipe carries, each also pushed as an error: a declared
## weapon without a recipe would otherwise silently be missing from every loadout.
static func attach_registry_rows(recipes: Array[Dictionary], registry: Dictionary) -> Array[String]:
	var by_id: Dictionary = registry.get("by_id", {})
	var covered: Dictionary = {}
	for recipe: Dictionary in recipes:
		var id: String = str(recipe.get("id", ""))
		if by_id.has(id):
			recipe[WeaponTraits.ROW_KEY] = WeaponCatalogue.row_of(by_id[id])
			covered[id] = true
	var missing: Array[String] = []
	for entry: Variant in registry.get("entries", []):
		var id: String = str(entry.id)
		if not covered.has(id):
			missing.append(id)
			push_error("Weapon registry declares %s, but the arsenal has no recipe for it" % id)
	return missing


## `bg_weaponlist[weapon].clipAmmo` by weapon id. A source `clip == -1` (knife, dynamite,
## molotov) reports 0, which every caller reads as "never reloads".
static func clip_sizes(from_recipes: Array[Dictionary] = []) -> Dictionary:
	var sizes: Dictionary = {}
	for entry: Dictionary in (from_recipes if not from_recipes.is_empty() else recipes()):
		var id: String = str(entry.get("id", ""))
		if not id.is_empty():
			sizes[id] = maxi(0, int((entry.get("gameplay", {}) as Dictionary).get("clip_ammo", 0)))
	return sizes


## `PM_AnimLength(WP_ANIM_DROP)`/`(WP_ANIM_CHANGE)` by weapon id: the whole cost of a gun
## change (`bg_pmove.c:1990`, `:2151`; per-weapon table, `bg_misc.c:42` on). A missing clip
## is 0 ms, as the source's spent stick changes in no time (`bg_pmove.c:2000-2004`).
static func switch_clips(from_recipes: Array[Dictionary] = []) -> Dictionary:
	var clips: Dictionary = {}
	for entry: Dictionary in (from_recipes if not from_recipes.is_empty() else recipes()):
		var id: String = str(entry.get("id", ""))
		if id.is_empty():
			continue
		var animations: Variant = entry.get("animations", {})
		var table: Dictionary = animations as Dictionary if animations is Dictionary else {}
		clips[id] = {"drop_ms": _clip_ms(table, "DROP"), "change_ms": _clip_ms(table, "CHANGE")}
	return clips


static func _clip_ms(animations: Dictionary, action: String) -> int:
	var clip: Variant = animations.get(action, {})
	if not (clip is Dictionary):
		return 0
	return maxi(0, int((clip as Dictionary).get("duration_ms", 0)))
