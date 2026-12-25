extends RefCounted
## Which accuracy profile a match fires with, parsed from the text of config/spread.cfg.
## "auto" lets the gametype choose, as the original does; "deathmatch" and "duel" force
## one in every gametype, for comparison. A caller with no gametype reads `profile`.

const SpreadProfile = preload("res://scripts/domain/weapons/spread_profile.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")

const SECTION := "spread"

const PROFILES := {
	"deathmatch": SpreadProfile.PROFILE_DEATHMATCH,
	"duel": SpreadProfile.PROFILE_DUEL,
}
const AUTO := "auto"
const DEFAULT_PROFILE_NAME := AUTO

var profile: int = SpreadProfile.PROFILE_DEATHMATCH
var profile_name: String = DEFAULT_PROFILE_NAME
var auto: bool = true
var rejected: Array[String] = []


## Under "auto", Duel's profile in `GT_DUEL` and deathmatch's elsewhere (`g_weapon.c:1955-1968`).
func profile_for_gametype(gametype: int) -> int:
	if not auto:
		return profile
	return SpreadProfile.PROFILE_DUEL if gametype == Gametype.GT_DUEL else SpreadProfile.PROFILE_DEATHMATCH


## Text that is not a config file reads as an absent file: the default, no error.
static func parse(text: String) -> RefCounted:
	var settings := new()
	var file := ConfigFile.new()
	if file.parse(text) != OK:
		return settings
	var value: Variant = file.get_value(SECTION, "profile", DEFAULT_PROFILE_NAME)
	if not (value is String or value is StringName):
		settings.rejected.append("profile is not a name; using %s" % DEFAULT_PROFILE_NAME)
		return settings
	var name := String(value).strip_edges().to_lower()
	if name == AUTO:
		return settings
	if not PROFILES.has(name):
		settings.rejected.append("profile %s is not one of %s; using %s" % [name, str(PROFILES.keys() + [AUTO]), DEFAULT_PROFILE_NAME])
		return settings
	settings.profile_name = name
	settings.profile = int(PROFILES[name])
	settings.auto = false
	return settings
