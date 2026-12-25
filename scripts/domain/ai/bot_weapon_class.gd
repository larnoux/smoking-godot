extends RefCounted
## Map inventory or catalogue IDs to combat stance classes. Cache spread per gun only
## for standing, unscoped primary fire using the same arithmetic as arsenal_combat._resolve_shot.

const Remington = preload("res://scripts/domain/weapons/remington_ballistics.gd")
const Winchester = preload("res://scripts/domain/weapons/winchester_ballistics.gd")
const Registered = preload("res://scripts/domain/weapons/registered_firearm_ballistics.gd")

const CLASSES: Dictionary = {
	"remington": "pistol", "wp_rem58": "pistol",
	"schofield": "pistol", "wp_schofield": "pistol",
	"peacemaker": "pistol", "wp_peacemaker": "pistol",
	"winchester": "rifle", "wp_winchester66": "rifle",
	"lightning": "rifle", "wp_lightning": "rifle",
	"sharps": "sniper", "wp_sharps": "sniper",
	"remington_gauge": "shotgun", "wp_remington_gauge": "shotgun",
	"sawedoff": "shotgun", "wp_sawedoff": "shotgun",
	"winch97": "shotgun", "wp_winch97": "shotgun",
	"gatling": "gatling", "wp_gatling": "gatling",
	"knife": "melee", "wp_knife": "melee",
}
## Weapons the bots hold but never fight with, so they have no class. A catalogue weapon that is in neither this
## list nor `CLASSES` is a gap the tests refuse.
const UNCLASSED: PackedStringArray = ["dynamite", "wp_dynamite", "molotov", "wp_molotov"]
## An endpoint offset is `spread` times this many metres, at `Remington.FORWARD_DISTANCE` metres (`offset_for`).
const OFFSET_METRES_PER_SPREAD: float = Registered.OFFSET_SCALE
## A shotgun's pellets sit up to 1.45 times the offset from the aim (`_new_shotgun_offset`).
const SHOTGUN_PELLET_REACH: float = 1.45


static func of(weapon_id: String) -> String:
	return str(CLASSES.get(weapon_id, ""))


## The widest angle in radians one shot of the gun can stray, standing still, under spread profile `profile`
## (`SpreadProfile`). `source_id` is the catalogue id (`wp_...`) and `recipe` its catalogue row. 0 for a gun the
## ballistics do not spread (the knife, the Gatling, thrown sticks): the caller reads that as unknown.
static func standing_spread(source_id: String, recipe: Dictionary, profile: int) -> float:
	var spread: float = 0.0
	if source_id == "wp_rem58":
		spread = Remington.spread_for(false, false, false, profile)
	elif source_id == "wp_winchester66":
		spread = Winchester.spread_for(false, false, profile)
	elif source_id in Registered.ROUTINE_IDS:
		spread = Registered.spread_for(recipe, false, false, false, false, false, profile)
		if source_id in Registered.SHOTGUN_IDS:
			spread *= SHOTGUN_PELLET_REACH
	if spread <= 0.0:
		return 0.0
	return atan(spread * OFFSET_METRES_PER_SPREAD / Remington.FORWARD_DISTANCE)
