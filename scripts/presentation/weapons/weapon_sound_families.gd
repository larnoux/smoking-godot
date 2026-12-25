# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, commit 633725a6276cf2ab1be878d37fde0c953e79668a:
# cgame/cg_sg_utils.c:1129-1161 (CG_PlayReloadSound), cgame/cg_event.c:1183-1209 (EV_CHANGETO_SOUND).
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2000-2003 Iron Claw Interactive;
# (C) 2005-2010 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## Map weapon events to bare names under sound/weapons/. Play equip only for the owner.
## Both local and remote playback use the same event families for shots and reloads.

const ARSENAL := "res://scripts/domain/weapons/data/arsenal.json"
const SOURCE_DIRECTORY := "sound/weapons/"
## EV_CHANGETO_SOUND: the pistols share snd_pistol_raise, five long guns have their own, the rest none.
const EQUIPS := {"wp_knife": "", "wp_rem58": "pistol", "wp_schofield": "pistol", "wp_peacemaker": "pistol", "wp_winchester66": "winch66", "wp_lightning": "lightning", "wp_sharps": "sharps", "wp_remington_gauge": "shotgun", "wp_winch97": "winch97"}
## CG_PlayReloadSound's switch for a weapon with no `snd_reload` (cg_sg_utils.c:1137-1152).
const RELOAD_FALLBACK := {"wp_lightning": "rifle_reload2", "wp_remington_gauge": "shotgun_reload", "wp_sawedoff": "shotgun_reload"}
## The same switch for EV_RELOAD2, sent only by the four staged reloads (bg_pmove.c:2288-2290).
const INSERTS := {"wp_peacemaker": "peacem_reload2", "wp_winchester66": "rifle_reload2", "wp_lightning": "rifle_reload2", "wp_winch97": "winch97_reload2"}

static var _shared: Dictionary = {}
static var _shared_built: bool = false


## The families read from `path`, built afresh; empty when the file is absent.
static func build(path: String = ARSENAL) -> Dictionary:
	var families := {}
	if not FileAccess.file_exists(path):
		return families
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	for weapon: Dictionary in data.weapons:
		var id: String = weapon.id
		var family := {}
		var source: String = str(weapon.gameplay.snd_fire)
		var shots: Array = []
		if source.ends_with(".wav"):
			shots.append(source.get_file().get_basename())
		elif source.ends_with("_"):
			for number: int in range(1, 5 if id == "wp_gatling" else 4):
				shots.append(source.get_file() + str(number))
		if not shots.is_empty():
			family["primary"] = shots
		var reload_source: String = str(weapon.gameplay.snd_reload) if weapon.gameplay.snd_reload != null else ""
		if not reload_source.is_empty():
			family["reload_started"] = [reload_source.get_file().get_basename()]
		elif RELOAD_FALLBACK.has(id):
			family["reload_started"] = [RELOAD_FALLBACK[id]]
		if INSERTS.has(id):
			family["reload_inserted"] = [INSERTS[id]]
		if EQUIPS.has(id) and not str(EQUIPS[id]).is_empty():
			family["equip"] = ["changeto_" + str(EQUIPS[id])]
		if id != "wp_dynamite":
			family["dry_fire"] = ["noammo"]
		families[id] = family
	return families


## The families from the game's own arsenal.json, read once per process and shared by every
## reader. Read-only: a caller that edits what it gets edits everyone's.
static func shared() -> Dictionary:
	warm()
	return _shared


## Reads the shared table now, so the first shot heard does not pay for the file.
static func warm() -> void:
	if not _shared_built:
		_shared = build()
		_shared_built = true


static func source_path(name: String) -> String:
	return SOURCE_DIRECTORY + name + ".wav"
