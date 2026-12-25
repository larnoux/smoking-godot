extends RefCounted
## The damage profile a match resolves hits with and whether landings deal falling damage,
## parsed from config/damage.cfg's text; the adapter reads the file.

const DamageModel = preload("res://scripts/domain/damage/damage_model.gd")

const SECTION := "damage"
const FALL_SECTION := "fall"

const PROFILES := {
	"source": DamageModel.PROFILE_SOURCE,
	"port_chest": DamageModel.PROFILE_PORT_CHEST,
}
const DEFAULT_PROFILE_NAME := "source"
## `[fall] damage`: 1 deals PM_CrashLand's damage (g_active.c:944-981), 0 does not
## (the original's `dmflags & DF_NO_FALLING`, g_active.c:953).
const DEFAULT_FALL_DAMAGE := true

var profile: int = DamageModel.PROFILE_SOURCE
var profile_name: String = DEFAULT_PROFILE_NAME
var fall_damage: bool = DEFAULT_FALL_DAMAGE
var rejected: Array[String] = []


## Text that is not a config file reads as an absent file: the original rules, no error.
## A rejected key leaves the others standing.
static func parse(text: String) -> RefCounted:
	var settings := new()
	var file := ConfigFile.new()
	if file.parse(text) != OK:
		return settings
	settings._read_profile(file)
	settings._read_fall(file)
	return settings


func _read_profile(file: ConfigFile) -> void:
	var value: Variant = file.get_value(SECTION, "profile", DEFAULT_PROFILE_NAME)
	if not (value is String or value is StringName):
		rejected.append("profile is not a name; using %s" % DEFAULT_PROFILE_NAME)
		return
	var name := String(value).strip_edges().to_lower()
	if not PROFILES.has(name):
		rejected.append("profile %s is not one of %s; using %s" % [name, str(PROFILES.keys()), DEFAULT_PROFILE_NAME])
		return
	profile_name = name
	profile = int(PROFILES[name])


## 0 or 1 (true or false is taken too); anything else is reported and the default kept.
func _read_fall(file: ConfigFile) -> void:
	var value: Variant = file.get_value(FALL_SECTION, "damage", 1 if DEFAULT_FALL_DAMAGE else 0)
	if value is bool:
		fall_damage = value
		return
	if value is int and (int(value) == 0 or int(value) == 1):
		fall_damage = int(value) == 1
		return
	rejected.append("[fall] damage %s is not 0 or 1; using %d" % [str(value), 1 if DEFAULT_FALL_DAMAGE else 0])
