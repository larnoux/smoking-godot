# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed water cue routing: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/cgame/cg_event.c:1034-1049
# (EV_WATER_TOUCH/LEAVE/UNDER/CLEAR), cg_event.c:798-817 (the splash bank),
# cg_event.c:1340-1344 (the local EV_UNDERWATER loop), cg_main.c:997-999,
# 1039-1043, 1196 (the registered files), and code/game/g_active.c:137-144
# (the drowning voice).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later.
extends Node3D
## Plays the original's water cues for what the movement rules already decided; it owns no
## water state. Without the private lane every call is a silent no-op.

const SoundBank = preload("res://scripts/presentation/audio/private_sound_bank.gd")

## PM_SetWaterLevel's "head under" classification.
const SUBMERGED_LEVEL := 3

const ENTER := "sound/player/watr_in.wav"
const LEAVE := "sound/player/watr_out.wav"
const UNDER := "sound/player/watr_un.wav"
const UNDERWATER_LOOP := "sound/player/underwater.wav"
const SPLASHES: PackedStringArray = [
	"sound/footsteps/splash1.wav",
	"sound/footsteps/splash2.wav",
	"sound/footsteps/splash3.wav",
	"sound/footsteps/splash4.wav",
]
## The source's `*gasp.wav` and `*drown.wav`, resolved per character.
const VOICES := {
	"male": {"gasp": "sound/player/male/gasp.wav", "drown": "sound/player/male/drown.wav"},
	"female": {"gasp": "sound/player/female/gasp.wav", "drown": "sound/player/female/drown.wav"},
}
const GURPS: PackedStringArray = ["sound/player/gurp1.wav", "sound/player/gurp2.wav"]

const SOURCE_SOUNDS := {
	"sound/player/watr_in.wav": "f40dfccc8b6c5fca7d765a5e1fa5ae4c222977406821a5a10f06cd551ecbcd61",
	"sound/player/watr_out.wav": "d36e84218e8bce545926ba42fd3b992464f673409e40477ccc77e674ecba971e",
	"sound/player/watr_un.wav": "36ba575106c56f1282c7acf547da88aa465b9526314a45726511e7551499bf6a",
	"sound/player/underwater.wav": "2bb742582e4b13da6e81fa596680615cfe964fe68bb259c6d4147711aacd2c1b",
	"sound/player/male/gasp.wav": "fd2fca638b6db930e492b9f60b189a581a9e2a04dc9bbd1af5cd8ff59fec8d83",
	"sound/player/female/gasp.wav": "34107e6156438da7dc0ab1923545f1e8b138da491a9b35dfa70cc78158e91990",
	"sound/player/male/drown.wav": "c6c2cd6afc992ae8266b03a703921439c7849a760bfe5cdc99af40df2e4be28a",
	"sound/player/female/drown.wav": "af6a6965df89d234b76a34947526414e5c1e947c055b6a2970df0c311d930d38",
	"sound/player/gurp1.wav": "cbe64fef01bc9a19d12bc816267495dc09a99086215c25d5581dce3e2ca18fa1",
	"sound/player/gurp2.wav": "e168c013ad6078a81ea961b9e77894ea9fe132aa9b8d725a415a086e3612e5cb",
	"sound/footsteps/splash1.wav": "9f36865a269fdebb6b56d70451c6836600c3ba4786bfa40fef1977d480b5a953",
	"sound/footsteps/splash2.wav": "1098b36ff141278bc3efc7b43b7a2d19a065054c49af7d7c7d9cfbe53f56b271",
	"sound/footsteps/splash3.wav": "fabcf6a380c8e5cc8de374adfe5aa93172228084366c50229a09d9ee41339aa3",
	"sound/footsteps/splash4.wav": "981c6d0e6493627ec9cf3a3c2a98bf908cbdac0c6f0e15f48daec1abe3642ead",
}

var bank: Node3D
var _random := RandomNumberGenerator.new()
var _loop_owners: Dictionary = {}


func _ready() -> void:
	bank = SoundBank.new()
	bank.name = "WaterSoundBank"
	add_child(bank)
	bank.call("load_sources", SOURCE_SOUNDS)
	_random.seed = 4102


## A `drown` event's `lethal` is set by the host, which alone owns health.
func present_events(events: Array, at: Vector3, gender: String = "male") -> void:
	for event: Dictionary in events:
		match str(event.get("kind", "")):
			"water_touch":
				bank.call("present_sound", ENTER, at)
			"water_leave":
				bank.call("present_sound", LEAVE, at)
			"water_under":
				bank.call("present_sound", UNDER, at)
			"water_clear":
				bank.call("present_sound", _voice(gender, "gasp"), at)
			"drown":
				_present_drown(event, at, gender)


## Once a step per actor; only the one listened through starts the loop, as the source adds
## it for the local client alone.
func set_submerged(actor_id: String, water_level: int, listening: bool) -> void:
	var wanted := listening and water_level == SUBMERGED_LEVEL
	if wanted:
		_loop_owners[actor_id] = true
	else:
		_loop_owners.erase(actor_id)
	bank.call("set_loop", "underwater:" + actor_id, UNDERWATER_LOOP, wanted)


## The death voice for a lethal tick, else one of two gurgles (g_active.c:137-144).
func _present_drown(event: Dictionary, at: Vector3, gender: String) -> void:
	if bool(event.get("lethal", false)):
		bank.call("present_sound", _voice(gender, "drown"), at)
		return
	bank.call("present_sound", GURPS[_random.randi_range(0, GURPS.size() - 1)], at)


## The port's own stride cadence, on the ground as PM_Footsteps: the same situations as the
## source at a different rhythm. Nothing when fully under.
func present_stride(water_level: int, at: Vector3) -> bool:
	if water_level <= 0 or water_level >= SUBMERGED_LEVEL:
		return false
	return bool(bank.call("present_sound", SPLASHES[_random.randi_range(0, SPLASHES.size() - 1)], at))


func reset_audio() -> void:
	for actor_id: String in _loop_owners.keys():
		bank.call("set_loop", "underwater:" + actor_id, UNDERWATER_LOOP, false)
	_loop_owners.clear()
	bank.call("reset_audio")
	_random.seed = 4102


func get_diagnostics() -> Dictionary:
	return bank.call("get_diagnostics")


func _voice(gender: String, cue: String) -> String:
	var entry: Dictionary = VOICES.get(gender, VOICES["male"])
	return str(entry[cue])
