# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed cue routing: Smokin' Guns 1.1 GPL-2.0-or-later commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/cgame/cg_event.c (another player's weapon
# events, EV_DBURN), code/cgame/cg_weapons.c CG_FireWeapon and code/cgame/cg_sg_utils.c
# CG_PlayReloadSound.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
extends RefCounted
## The match presenter's sound banks and their monitor. The presenter decides what is heard and when;
## this decides only which bank plays it.

const DualPistolAudio = preload("res://scripts/presentation/loadouts/dual_pistol_audio.gd")
const ImpactAudio = preload("res://scripts/presentation/weapons/weapon_impact_audio.gd")
const PickupAudio = preload("res://scripts/presentation/items/item_pickup_audio.gd")
const PlaytestWeaponAudio = preload("res://scripts/presentation/weapons/playtest_weapon_audio.gd")
const WeaponSoundFamilies = preload("res://scripts/presentation/weapons/weapon_sound_families.gd")
const AudioOutputMonitor = preload("res://scripts/presentation/audio/audio_output_monitor.gd")
const WaterAudio = preload("res://scripts/presentation/player/water_audio.gd")
const FootstepAudio = preload("res://scripts/presentation/player/footstep_audio.gd")
const LandingAudio = preload("res://scripts/presentation/player/landing_audio.gd")
const WaterFeedback = preload("res://scripts/presentation/player/water_feedback.gd")

const HELD_FUSE_SOUND := "sound/weapons/dyn_burn.wav"
const HELD_FUSE_CHANNEL := "held_fuse"
## EV_FIRE_WEAPON / EV_ALT_FIRE_WEAPON through CG_FireWeapon (cg_event.c:1247-1303, cg_weapons.c:3255-3266),
## EV_RELOAD / EV_RELOAD2 through CG_PlayReloadSound (cg_event.c:1226-1239, cg_sg_utils.c:1129-1161),
## EV_NOAMMO_CLIP (cg_event.c:1352-1354). Only an "insert" transfer is EV_RELOAD2; the others are silent.
const OTHER_WEAPON_EVENT_FAMILIES: Dictionary = {
	"shot": "primary",
	"melee": "primary",
	"reload_started": "reload_started",
	"reload_inserted": "reload_inserted",
	"dry_fire": "dry_fire",
}
## For a weapon_id the table does not know.
const OTHER_WEAPON_SOUNDS: Dictionary = {
	"shot": "sound/weapons/rem58_1.wav",
	"reload_started": "sound/weapons/rem58_reload.wav",
	"reload_inserted": "sound/weapons/rem58_reload.wav",
	"dry_fire": "sound/weapons/noammo.wav",
}

var weapon_audio: Node = null
var _held_fuse_unavailable := false
var dual_audio: Node = null
var impact_audio: Node3D = null
## CG_FireWeapon's `rand() % count`. Presentation's own stream, never a gameplay one.
var other_weapon_sound_random: RandomNumberGenerator = RandomNumberGenerator.new()
var unknown_sound_weapons: Dictionary = {}
## A bank of its own: the impact bank serves `sound/weapons/` and refuses everything else.
var pickup_audio: Node3D = null
var water_audio: Node3D = null
var footstep_audio: Node3D = null
var landing_audio: Node3D = null
var _water_feedback := WaterFeedback.new()
## Free-running, not the match clock: the underwater lens' 0.4 Hz wobble.
var _water_clock_ms: int = 0
var audio_monitor: Node = null


## `owner_id` "" for an observer. Called in `configure`, before the impact view.
func build(host: Node, owner_id: String) -> void:
	weapon_audio = PlaytestWeaponAudio.new()
	weapon_audio.name = "OwnerWeaponAudio"
	host.add_child(weapon_audio)
	dual_audio = DualPistolAudio.new()
	dual_audio.name = "OwnerDualPistolAudio"
	host.add_child(dual_audio)
	impact_audio = ImpactAudio.new()
	impact_audio.name = "SharedImpactAudio"
	impact_audio.set("sound_bank", weapon_audio)
	host.add_child(impact_audio)
	WeaponSoundFamilies.warm()
	other_weapon_sound_random.randomize()
	pickup_audio = PickupAudio.new()
	pickup_audio.name = "ItemPickupAudio"
	host.add_child(pickup_audio)
	audio_monitor = AudioOutputMonitor.new()
	audio_monitor.name = "AudioOutputMonitor"
	host.add_child(audio_monitor)
	# An observer has no gun of their own, so their own banks staying quiet says
	# nothing; for a player it is the plainest sign they never got into the match.
	audio_monitor.call("watch_owner" if not owner_id.is_empty() else "watch", weapon_audio)
	audio_monitor.call("watch_owner" if not owner_id.is_empty() else "watch", dual_audio)
	audio_monitor.call("watch", impact_audio)
	# The original plays a pickup on the toucher's own entity, so a player hears someone else take a gun.
	audio_monitor.call("watch", pickup_audio)
	# Everyone's, the owner's included: never counted as one of the owner's own banks.
	water_audio = WaterAudio.new() as Node3D
	water_audio.name = "WaterCues"
	host.add_child(water_audio)
	audio_monitor.call("watch", water_audio)
	footstep_audio = FootstepAudio.new() as Node3D
	footstep_audio.name = "FootstepCues"
	host.add_child(footstep_audio)
	audio_monitor.call("watch", footstep_audio)
	# cg_event.c:820-927 plays a landing for any entity; its very short tier is a footstep.
	landing_audio = LandingAudio.new() as Node3D
	landing_audio.name = "LandingCues"
	landing_audio.set("footsteps", footstep_audio)
	host.add_child(landing_audio)
	audio_monitor.call("watch", landing_audio)


## A bank built somewhere else (the breakables', a world node).
func watch(bank: Node) -> void:
	if is_instance_valid(audio_monitor):
		audio_monitor.call("watch", bank)


func advance(elapsed: int) -> void:
	_water_clock_ms += elapsed


func has_water_audio() -> bool:
	return is_instance_valid(water_audio)


## `camera` is the listened-through player's, for the lens' wobble.
func present_water_depth(id: String, level: int, listening: bool, camera: Camera3D) -> void:
	_water_feedback.present_depth(id, level, listening, water_audio, camera, _water_clock_ms)


func present_water_events(events: Array, at: Vector3) -> void:
	_water_feedback.present_events(events, at, water_audio)


func present_stride(water_level: int, running: bool, at: Vector3) -> void:
	if not is_instance_valid(footstep_audio):
		return
	footstep_audio.call("present_stride", water_level, running, at)


func can_present_land(tier: String) -> bool:
	return tier in LandingAudio.TIERS and is_instance_valid(landing_audio)


func present_land(actor_id: String, tier: String, at: Vector3, own: bool, character: String) -> Dictionary:
	return landing_audio.call("present_land", actor_id, tier, at, own, character)


## The victim's fall's pain does not repeat these.
func recent_voice_keys(victim_id: String) -> PackedStringArray:
	if not is_instance_valid(landing_audio):
		return PackedStringArray()
	return landing_audio.call("recent_voice_keys", victim_id)


func present_world_sound(source_path: String, at: Variant) -> void:
	impact_audio.call("present_sound", source_path, at)


func present_pickup(sound: String, at: Vector3) -> void:
	if not is_instance_valid(pickup_audio):
		return
	pickup_audio.call("present_pickup", sound, at)


func inspect_owner_sound(source_path: String) -> Dictionary:
	return weapon_audio.call("inspect_source_sound", source_path) if is_instance_valid(weapon_audio) else {}


func select_owner_weapon(id: String) -> void:
	weapon_audio.call("select_weapon", id)


func select_owner_pair(left_id: String, right_id: String, left_instance: String, right_instance: String) -> void:
	weapon_audio.call("leave_weapon")
	dual_audio.call("select_pair", left_id, right_id, left_instance, right_instance)


func clear_owner_pair() -> void:
	dual_audio.call("clear_pair")


## PM_Weapon's EV_DBURN every frame a lit stick is held (bg_pmove.c:3064-3083) adds the dyn_burn loop
## (cg_event.c:1347-1350). A lit Molotov has no such sound; a thrown stick's loop is the projectile's.
func sync_held_fuse(inventory: Dictionary, selected: String) -> void:
	if not is_instance_valid(weapon_audio) or not weapon_audio.has_method("is_source_looping"):
		return
	var lit := false
	if selected == "dynamite" and bool(inventory.get("alive", true)):
		for weapon: Variant in inventory.get("weapons", []):
			if weapon is Dictionary and str((weapon as Dictionary).get("id", "")) == "dynamite":
				lit = str((weapon as Dictionary).get("action_state", "")) == "burning"
	var looping: bool = bool(weapon_audio.call("is_source_looping", HELD_FUSE_CHANNEL))
	if lit and not looping and not _held_fuse_unavailable:
		_held_fuse_unavailable = not bool(weapon_audio.call("start_source_loop", HELD_FUSE_SOUND, HELD_FUSE_CHANNEL))
	elif not lit:
		_held_fuse_unavailable = false
		if looping:
			weapon_audio.call("stop_source_loop", HELD_FUSE_CHANNEL)


## Drawn uniformly as CG_FireWeapon draws. An unknown weapon_id warns once per id.
func other_weapon_sound(weapon_event: Dictionary) -> String:
	var kind: String = str(weapon_event.get("kind", ""))
	var weapon_id: String = str(weapon_event.get("weapon_id", ""))
	var families: Dictionary = WeaponSoundFamilies.shared()
	if not families.has(weapon_id):
		var fallback: String = str(OTHER_WEAPON_SOUNDS.get(kind, ""))
		if not fallback.is_empty() and not unknown_sound_weapons.has(weapon_id):
			unknown_sound_weapons[weapon_id] = true
			push_warning("MatchPresenter: no sounds for weapon '%s'; another player's %s plays %s" % [weapon_id, kind, fallback])
		return fallback
	if kind == "reload_inserted" and str(weapon_event.get("phase", "")) != "insert":
		return ""
	var family: Dictionary = families[weapon_id]
	var names: Array = family.get(str(OTHER_WEAPON_EVENT_FAMILIES.get(kind, "")), [])
	if names.is_empty():
		return ""
	return WeaponSoundFamilies.source_path(str(names[other_weapon_sound_random.randi_range(0, names.size() - 1)]))


func present_owner_event(event: Dictionary) -> void:
	if not str(event.get("hand", "")).is_empty() and not str(event.get("instance_id", "")).is_empty():
		dual_audio.call("present_event", event)
	elif event.has("sound_event"):
		weapon_audio.call("present_source_sound", str(event.sound_event))
	else:
		weapon_audio.call("present_event", event)


func reset_owner_weapon() -> void:
	weapon_audio.call("reset_audio")
	dual_audio.call("reset_audio")


func reset_water() -> void:
	if is_instance_valid(water_audio):
		water_audio.call("reset_audio")
	if is_instance_valid(footstep_audio):
		footstep_audio.call("reset_audio")
	if is_instance_valid(landing_audio):
		landing_audio.call("reset_audio")


func reset_pickup() -> void:
	if is_instance_valid(pickup_audio):
		pickup_audio.call("reset_audio")


func reset_impact() -> void:
	impact_audio.call("reset_audio")


func silence() -> void:
	reset_impact()
	reset_pickup()
	reset_owner_weapon()
	reset_water()


func diagnostics() -> Dictionary:
	return audio_monitor.call("get_diagnostics") if is_instance_valid(audio_monitor) else {}
