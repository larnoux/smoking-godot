# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Infer the preset from current values every time. Use plain graphics table keys to
## avoid adapter dependencies. Applying a preset must leave ragdoll pieces, simulation
## time and waking untouched.

const VANILLA := "vanilla"
const ENHANCED := "enhanced"
const CUSTOM := "custom"

## Both presets name the same keys.
const PRESETS: Dictionary = {
	VANILLA: {
		"aim_mode": "original",
		"lighting": "original",
		"shadows": "original",
		"gunsmoke": "original",
		"enhanced_muzzle_light": false,
		"ragdoll_corpses": false,
		"sight_blur": false,
		"smooth_other_players": false,
		"decal_seconds": 5.0,
		"decal_budget": 24,
		"blood_budget": 24,
	},
	ENHANCED: {
		"aim_mode": "dynamic",
		"lighting": "raytraced",
		"shadows": "live",
		"gunsmoke": "simulated",
		"enhanced_muzzle_light": true,
		"ragdoll_corpses": true,
		"sight_blur": true,
		"smooth_other_players": true,
		"decal_seconds": 60.0,
		"decal_budget": 160,
		"blood_budget": 160,
	},
}


## A copy; {} for Custom and for a name that is no preset.
static func values(preset: String) -> Dictionary:
	return (PRESETS[preset] as Dictionary).duplicate() if PRESETS.has(preset) else {}


## A copy; Custom and an unknown name change nothing.
static func applied(settings: Dictionary, preset: String) -> Dictionary:
	var result: Dictionary = settings.duplicate()
	result.merge(values(preset), true)
	return result


## Custom unless `settings` holds every value of one preset; a missing key matches no preset.
static func matching(settings: Dictionary) -> String:
	for preset: String in PRESETS:
		var wanted: Dictionary = PRESETS[preset]
		var held_all := true
		for key: String in wanted:
			if not settings.has(key) or not _same(settings[key], wanted[key]):
				held_all = false
				break
		if held_all:
			return preset
	return CUSTOM


## Numbers compare by value: a saved budget is an int and a count read from JSON a float.
static func _same(held: Variant, wanted: Variant) -> bool:
	var numbers: Array[int] = [TYPE_INT, TYPE_FLOAT]
	if numbers.has(typeof(held)) and numbers.has(typeof(wanted)):
		return float(held) == float(wanted)
	return typeof(held) == typeof(wanted) and held == wanted
