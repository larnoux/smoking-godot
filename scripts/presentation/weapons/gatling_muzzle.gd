# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/cgame/cg_players.c:3230-3290 (CG_Turret muzzle flash and smoke),
# cg_weapons.c:3210-3265 (CG_FireWeapon smoke timing and CHAN_WEAPON sound),
# cg_sg_utils.c:1188-1215 (CG_AddSmokeParticle), cg_localents.c:820-873
# (CG_AddSmoke), scripts/weapons.shader (wqfx/f_gatling), scripts/wqfx.shader
# (wqfx/pistol_smoke).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends Node3D
## What a standing Gatling shows and plays at its muzzle, as CG_Turret and
## CG_FireWeapon do: the flash on tag_flash every frame its gunner fires (EF_FIRING),
## rolled +-10 degrees at random, with an orange dynamic light; the gunner's own smoke
## puffs; and each shot's sound on one channel per gun, so a new shot cuts the last
## (CHAN_WEAPON). Presentation only, on its own cosmetic random numbers.

const Model = preload("res://scripts/presentation/weapons/registered_weapon_model.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const FLASH_MODEL := "pkg:smokinguns/sg_pak0.pk3::models/weapons2/gatling/flash.md3"
const PAK_ROOT := "res://assets/_restricted_upstream/sg_pak0"
const FLASH_TEXTURE := "wqfx/flash/f_gatling.jpg"
const SMOKE_TEXTURE := "wqfx/pistol_smoke.tga"
## weaponInfo->flashDlightColor for WP_GATLING (cg_weapons.c:846-848).
const LIGHT_COLOR := Color(1.0, 0.8, 0.6)
const UNITS := 32.0
## CG_Turret's smoke: SMOKE_TIME, DELTA_TIME, LIFE_TIME; CG_AddSmokeParticle(
## origin, 3, 4, LIFE_TIME, 5, 0): radius 3 + rand()%4, boost 5.
const SMOKE_TIME := 1000
const DELTA_TIME := 75
const LIFE_TIME := 4000
const SMOKE_RADIUS := 3
const SMOKE_RANDOM_RADIUS := 4
## CG_AddSmoke: SPEED * (boost / 5) units a millisecond up; FADE_IN, FADE_OUT.
const SMOKE_RISE := 0.015
const FADE_IN := 750.0
const FADE_OUT := 2000.0
const SMOKE_ALPHA := 225.0

var flash: Node3D
var light: OmniLight3D
var status := "Not loaded"
## cent->smokeTime and cent->lastSmokeTime, on this gun's own clock (ms).
var smoke_time: int = 0
var last_smoke_time: int = 0
var puffs: Array[Dictionary] = []
## Set for the next shot when the simulated gun smoke draws it, so one shot does not
## show both. Puffs of earlier shots run their course. Cleared by the shot it is for.
var skip_next_smoke: bool = false
var shot_sounds: Array[AudioStream] = []
var shots_played: int = 0
var _shot_player: AudioStreamPlayer3D
var _clock_ms: int = 1
var _random := RandomNumberGenerator.new()
var _smoke_material: StandardMaterial3D
var _puff_mesh: QuadMesh
static var _texture_cache: Dictionary = {}


func _ready() -> void:
	_random.randomize() # Cosmetic only; never consumes gameplay RNG.
	flash = Model.new()
	flash.name = "GatlingFlash"
	add_child(flash)
	if flash.call("load_export", FLASH_MODEL):
		_additive(flash)
		status = "Original Gatling flash"
	else:
		status = "Gatling flash missing: " + str(flash.get("status"))
	flash.visible = false
	light = OmniLight3D.new()
	light.name = "GatlingFlashLight"
	# top_level: the assembly is scaled 1/32 and a light's range must not be.
	light.top_level = true
	light.light_color = LIGHT_COLOR
	light.shadow_enabled = false
	light.visible = false
	add_child(light)


## Draws this frame. `firing` is the gunner's EF_FIRING on a built gun; `own`
## is cg's thisplayer (the local player works this gun), who alone sees smoke.
func present(elapsed_ms: int, firing: bool, own: bool) -> void:
	_clock_ms += maxi(0, elapsed_ms)
	flash.visible = firing and status.begins_with("Original")
	light.visible = firing
	if firing:
		flash.rotation = Vector3(deg_to_rad(_random.randf_range(-10.0, 10.0)), 0.0, 0.0)
		light.global_position = global_position
		light.omni_range = float(50 + (_random.randi() & 31)) / UNITS
	if own and smoke_due():
		_add_puff(global_position)
	_advance_puffs()


## CG_FireWeapon: the smoke starts 500 ms after a first shot and restarts from any
## later one.
func fired() -> void:
	if skip_next_smoke:
		skip_next_smoke = false
		return
	if smoke_time == 0:
		smoke_time = _clock_ms + 500
	else:
		smoke_time = _clock_ms
	last_smoke_time = smoke_time


## CG_Turret's smoke test, at most once a frame: a puff when its time has come,
## the next 75 ms later, until a second has passed since the smoke started.
func smoke_due() -> bool:
	if last_smoke_time == 0 or _clock_ms < last_smoke_time:
		return false
	if last_smoke_time - smoke_time > SMOKE_TIME:
		last_smoke_time = 0
		smoke_time = 0
	else:
		last_smoke_time += DELTA_TIME
	return true


## One of gatling_1..4 at random, cutting the one before (CHAN_WEAPON).
func play_shot_sound() -> bool:
	if shot_sounds.is_empty():
		return false
	if not is_instance_valid(_shot_player):
		_shot_player = AudioStreamPlayer3D.new()
		_shot_player.name = "GatlingShot"
		_shot_player.volume_db = -6.0
		_shot_player.max_distance = 80.0
		add_child(_shot_player)
	if not _shot_player.is_inside_tree():
		return false
	_shot_player.stop()
	_shot_player.stream = shot_sounds[_random.randi_range(0, shot_sounds.size() - 1)]
	_shot_player.play()
	shots_played += 1
	return true


func clock_ms() -> int:
	return _clock_ms


func _add_puff(at: Vector3) -> void:
	if _smoke_material == null:
		_smoke_material = StandardMaterial3D.new()
		_smoke_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_smoke_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_smoke_material.cull_mode = BaseMaterial3D.CULL_DISABLED
		_smoke_material.albedo_texture = _texture(SMOKE_TEXTURE)
		_puff_mesh = QuadMesh.new()
		_puff_mesh.size = Vector2.ONE
		_puff_mesh.material = _smoke_material
	var puff := MeshInstance3D.new()
	puff.name = "GatlingSmoke"
	puff.mesh = _puff_mesh
	# Each puff fades on its own: its own material, as the Compatibility
	# renderer does not apply GeometryInstance3D.transparency.
	puff.material_override = _smoke_material.duplicate()
	puff.top_level = true
	puff.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(puff)
	puffs.append({"node": puff, "start": _clock_ms, "origin": at,
		"radius": float(SMOKE_RADIUS + _random.randi() % SMOKE_RANDOM_RADIUS),
		"rotation": float(_random.randi() % 360)})


## CG_AddSmoke for each puff: fading in and growing over 750 ms, rising, turning,
## then fading out and swelling over its last 2 s.
func _advance_puffs() -> void:
	var camera: Camera3D = get_viewport().get_camera_3d() if is_inside_tree() else null
	var kept: Array[Dictionary] = []
	for puff: Dictionary in puffs:
		var node: MeshInstance3D = puff.node
		var fade_in: int = _clock_ms - int(puff.start)
		var fade_out: int = int(puff.start) + LIFE_TIME - _clock_ms
		if fade_out <= 0 or not is_instance_valid(node):
			if is_instance_valid(node):
				node.queue_free()
			continue
		var radius: float = float(puff.radius)
		var alpha: float = SMOKE_ALPHA
		if fade_in <= FADE_IN:
			alpha = SMOKE_ALPHA * float(fade_in) / FADE_IN
			radius *= float(fade_in) / FADE_IN
		elif fade_out <= FADE_OUT:
			alpha = SMOKE_ALPHA * float(fade_out) / FADE_OUT
			radius *= 1.0 + (FADE_OUT - float(fade_out)) / 750.0
		var turn: float = deg_to_rad(float(puff.rotation) + floorf(float(fade_in) / 20.0))
		var facing: Basis = camera.global_basis if camera != null else Basis.IDENTITY
		var size: float = maxf(radius * 2.0 / UNITS, 0.0001)
		node.global_transform = Transform3D((facing * Basis(Vector3.BACK, turn)).scaled(Vector3(size, size, size)),
			(puff.origin as Vector3) + Vector3.UP * float(fade_in) * SMOKE_RISE / UNITS)
		(node.material_override as StandardMaterial3D).albedo_color = Color(1.0, 1.0, 1.0, clampf(alpha / 255.0, 0.0, 1.0))
		puff["alpha"] = alpha
		kept.append(puff)
	puffs = kept


## wqfx/f_gatling: `blendfunc GL_ONE GL_ONE`, `cull disable`.
func _additive(root: Node) -> void:
	var fallback: Texture2D = null
	for node: Node in root.find_children("*", "MeshInstance3D", true, false):
		var mesh_node := node as MeshInstance3D
		if mesh_node.mesh == null:
			continue
		for surface: int in mesh_node.mesh.get_surface_count():
			var texture: Texture2D = null
			var existing: Material = mesh_node.get_active_material(surface)
			if existing is BaseMaterial3D:
				texture = (existing as BaseMaterial3D).albedo_texture
			if texture == null:
				if fallback == null:
					fallback = _texture(FLASH_TEXTURE)
				texture = fallback
			var material := StandardMaterial3D.new()
			material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			material.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			material.cull_mode = BaseMaterial3D.CULL_DISABLED
			material.albedo_texture = texture
			mesh_node.set_surface_override_material(surface, material)


static func _texture(relative: String) -> Texture2D:
	var path: String = PAK_ROOT.path_join(relative)
	if _texture_cache.has(path):
		return _texture_cache[path]
	var texture: Texture2D = ContentImage.load_texture(path)
	_texture_cache[path] = texture
	return texture
