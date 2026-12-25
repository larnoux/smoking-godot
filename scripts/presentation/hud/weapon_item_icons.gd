# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed SG1.1 633725a: bg_misc.c:1709-1944 (bg_itemlist icons and their
# xyrelation).
extends RefCounted
## Each weapon's HUD icon as the original's item list names it. Not the registry's `hud_icon`,
## which keys the status bar's ammo table: "rem58", "winch66" and the 12 gauge's "remington"
## exist only here.

## wp_* -> [icon file stem under hud/weapons/, xyrelation (width over height)].
const BY_WEAPON := {
	"wp_rem58": ["rem58", 3],
	"wp_schofield": ["schofield", 3],
	"wp_peacemaker": ["peacemaker", 3],
	"wp_winchester66": ["winch66", 3],
	"wp_lightning": ["lightning", 3],
	"wp_sharps": ["sharps", 3],
	"wp_remington_gauge": ["remington", 3],
	"wp_sawedoff": ["sawedoff", 3],
	"wp_winch97": ["winch97", 3],
	"wp_gatling": ["gatling", 1],
	"wp_knife": ["knife", 3],
	"wp_dynamite": ["dynamite", 3],
	"wp_molotov": ["molotov", 3],
}


static func stem(weapon_id: String) -> String:
	var row: Array = BY_WEAPON.get(weapon_id, [])
	return "" if row.is_empty() else str(row[0])
