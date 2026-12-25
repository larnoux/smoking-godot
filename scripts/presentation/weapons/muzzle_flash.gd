# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/cgame/cg_weapons.c:2009-2060 (CG_AddPlayerWeapon flash model, roll and
# dynamic light), :707 (flashModel path "<weapon>flash.md3"), :782,:804,:847,:860
# (flashDlightColor), :3209-3252 (CG_FireWeapon muzzleFlashTime),
# cg_local.h:57 (MUZZLE_FLASH_TIME 20), scripts/weapons.shader:6-44
# (wqfx/f_pistol, f_rifle, f_shotgun, f_gatling).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends Node3D
## Attach flash.md3 under tag_flash and reroll around the barrel on each frame of
## MUZZLE_FLASH_TIME. Use a cosmetic random stream independent of shots.

const Model = preload("res://scripts/presentation/weapons/registered_weapon_model.gd")
const Volume = preload("res://scripts/presentation/weapons/muzzle_light_volume.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const PAK_ROOT := "res://assets/_restricted_upstream/sg_pak0"
## cg_local.h:57. Drawn while cg.time - muzzleFlashTime <= 20 (cg_weapons.c:2016, :2020).
const MUZZLE_FLASH_TIME := 20
## weaponInfo->flashDlightColor, the same for every firearm.
const LIGHT_COLOR := Color(1.0, 0.8, 0.6)
const UNITS := 32.0
## crandom() * 10 (cg_weapons.c:2034).
const ROLL_DEGREES := 10.0
## A first-person (`overlay`) flash is drawn in at least the shot's frame and the next:
## the shot's frame is long, so the catch-up advance after it would end the flash alone.
const MIN_DRAWN_ADVANCES := 2

## ENHANCED MUZZLE LIGHT (`graphics.enhanced_muzzle_light`), a deviation: the original lights
## only during the flash. Only the light outlives the flash model, on the same clock.
## Energy at the shot's frame; the original's is 1.
const ENHANCED_ENERGY := 6.0
## Metres (the original's is about 3.2 to 4.2).
const ENHANCED_RANGE := 8.0
const ENHANCED_FADE_MS := 100
## level = (1 - t / ENHANCED_FADE_MS) ^ this.
const ENHANCED_FADE_POWER := 2.0
## The light volume's gain on unshaded surfaces, and the share of it added flat.
const ENHANCED_VOLUME_GAIN := 0.5
const ENHANCED_VOLUME_FLOOR := 0.3
## What a surface turned away from the muzzle keeps; the floor share rides on it too.
const ENHANCED_BACK_SHARE := 0.04
## What a point directly behind the gun keeps; the cone's edges are cosines of the angle
## from the barrel (BEHIND_SHARE at or below START, 1 at or above END).
const ENHANCED_BEHIND_SHARE := 0.65
const ENHANCED_CONE_START := -0.95
const ENHANCED_CONE_END := -0.45
## The shooter's body shadow as capsules; radii and offsets in metres, from the drawn models.
const ENHANCED_BODY_SHADOW := true
const ENHANCED_BODY_SHADOW_STRENGTH := 0.8
const ENHANCED_MAX_SHAPES := 4
const ENHANCED_TORSO_RADIUS := 0.2
const ENHANCED_HEAD_RADIUS := 0.15
const ENHANCED_ARM_RADIUS := 0.07
const ENHANCED_GUN_RADIUS := 0.04
const ENHANCED_SHOULDER_DROP := 0.15
const ENHANCED_HEAD_LIFT := 0.07
## So the light does not sit on the gun shape's axis.
const ENHANCED_GUN_STOP := 0.08
## Off, every number above is unused and the light is the original's, to the byte.
static var enhanced := false
## Live copies of the constants, so a capture can switch them.
static var back_share := ENHANCED_BACK_SHARE
static var behind_share := ENHANCED_BEHIND_SHARE
static var cone_start := ENHANCED_CONE_START
static var cone_end := ENHANCED_CONE_END
static var shape_limit := ENHANCED_MAX_SHAPES
static var body_shadow := ENHANCED_BODY_SHADOW
static var body_shadow_strength := ENHANCED_BODY_SHADOW_STRENGTH

## The model directory under models/weapons2/ and the texture of the wqfx/f_* shader the
## flash surface names. Knife, dynamite and molotov have no flash model.
const WEAPONS := {
	"wp_rem58": {"dir": "remington58", "texture": "wqfx/flash/f_pistol.jpg"},
	"wp_schofield": {"dir": "schofield", "texture": "wqfx/flash/f_pistol.jpg"},
	"wp_peacemaker": {"dir": "peacemaker", "texture": "wqfx/flash/f_pistol.jpg"},
	"wp_winchester66": {"dir": "winch66", "texture": "wqfx/flash/f_rifle.jpg"},
	"wp_lightning": {"dir": "colt_light", "texture": "wqfx/flash/f_rifle.jpg"},
	"wp_sharps": {"dir": "sharps", "texture": "wqfx/flash/f_rifle.jpg"},
	"wp_remington_gauge": {"dir": "remgauge", "texture": "wqfx/flash/f_shotgun.jpg"},
	"wp_sawedoff": {"dir": "sawedoff", "texture": "wqfx/flash/f_shotgun.jpg"},
	"wp_winch97": {"dir": "winch97", "texture": "wqfx/flash/f_rifle.jpg"},
	"wp_gatling": {"dir": "gatling", "texture": "wqfx/flash/f_gatling.jpg"},
}

var weapon_id := ""
var status := "Not loaded"
var flash: Node3D
var light: OmniLight3D
## False when a first-person view drives a separate world light instead.
var light_enabled := true
## A character view with `body_shapes() -> Array` (each [a, b, radius], world space);
## null means no body shadow.
var shooter: Object = null
## Set BEFORE configure() when the flash is drawn in the gun's private transparent
## SubViewport: plain additive there composites an opaque black polygon.
var overlay := false

## A transparent viewport shows stored_colour * stored_alpha + world * (1 - stored_alpha),
## so alpha = max channel and colour = texel / max gives texel + world * (1 - max).
const OVERLAY_SHADER_CODE := "shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_premul_alpha;
uniform sampler2D flash_texture : filter_linear_mipmap, repeat_enable;
void fragment() {
	vec3 texel = texture(flash_texture, UV).rgb;
	float peak = max(max(texel.r, texel.g), texel.b);
	ALBEDO = texel / max(peak, 0.0001);
	ALPHA = peak;
}
"
static var _overlay_shader: Shader

var _showing := false
## Enhanced mode only: lit after the flash model has gone.
var _lit := false
var _light_ms: int = 0
var _light_fresh := false
## The first advance() after a fire() does not add to it.
var _since_fire: int = 0
var _fresh := false
var _advances := 0
var _random := RandomNumberGenerator.new()
static var _texture_cache: Dictionary = {}


## "" for a weapon with no flash model or one the registry does not declare.
static func canonical(id: String) -> String:
	var weapon := WeaponCatalogue.canonical(id)
	return weapon if WEAPONS.has(weapon) else ""


static func has_flash(id: String) -> bool:
	return not canonical(id).is_empty()


static func flash_source(id: String) -> String:
	var key := canonical(id)
	if key.is_empty():
		return ""
	return "pkg:smokinguns/sg_pak0.pk3::models/weapons2/%s/flash.md3" % str(WEAPONS[key].dir)


## Relative to PAK_ROOT.
static func flash_texture(id: String) -> String:
	var key := canonical(id)
	return "" if key.is_empty() else str(WEAPONS[key].texture)


static func weapon_ids() -> Array[String]:
	var ids: Array[String] = []
	for key: String in WEAPONS:
		ids.append(key)
	return ids


## Relative to PAK_ROOT, each once.
static func texture_paths() -> Array[String]:
	var paths: Array[String] = []
	for key: String in WEAPONS:
		var path: String = str(WEAPONS[key].texture)
		if not paths.has(path):
			paths.append(path)
	return paths


## 100 + (rand() & 31) units (cg_weapons.c:2049, :2055), in metres.
static func light_range(random: RandomNumberGenerator) -> float:
	return float(100 + (random.randi() & 31)) / UNITS


## Not top_level: the caller parents it. `world` marks a main-world light, which the
## enhanced mode gives a light volume.
static func make_light(world: bool = false) -> OmniLight3D:
	var made := OmniLight3D.new()
	made.name = "MuzzleFlashLight"
	made.light_color = LIGHT_COLOR
	made.shadow_enabled = false
	made.visible = false
	if world:
		made.set_meta(&"muzzle_world_light", true)
	return made


## 1 on the shot's frame, down to 0.
static func envelope(elapsed_ms: int) -> float:
	if elapsed_ms >= ENHANCED_FADE_MS:
		return 0.0
	return pow(1.0 - float(maxi(elapsed_ms, 0)) / float(ENHANCED_FADE_MS), ENHANCED_FADE_POWER)


## Mode off: the original's light (re-rolled range, energy 1). On: the enhanced range and
## energy at `level`, and on a world light the volume.
static func shape_light(light: OmniLight3D, level: float, random: RandomNumberGenerator) -> void:
	var volume := light.get_node_or_null("MuzzleLightVolume") as MeshInstance3D
	if not enhanced:
		light.omni_range = light_range(random)
		light.light_energy = 1.0
		if volume != null:
			volume.visible = false
		return
	light.omni_range = ENHANCED_RANGE
	light.light_energy = ENHANCED_ENERGY * level
	if light.has_meta(&"muzzle_world_light"):
		if volume == null:
			volume = Volume.create()
			light.add_child(volume)
		volume.visible = level > 0.0
		volume.call("apply", ENHANCED_RANGE, LIGHT_COLOR, ENHANCED_VOLUME_GAIN * ENHANCED_ENERGY * level, ENHANCED_VOLUME_FLOOR, back_share, behind_share, cone_start, cone_end)


## `barrel` is a world direction (zero: omnidirectional); `shapes` is [[a, b, radius], ...].
static func aim_light(light: OmniLight3D, barrel: Vector3, shapes: Array) -> void:
	if not enhanced or not is_instance_valid(light):
		return
	var volume := light.get_node_or_null("MuzzleLightVolume") as MeshInstance3D
	if volume != null:
		var used: Array = shapes if shapes.size() <= shape_limit else shapes.slice(0, shape_limit)
		volume.call("aim", barrel, used if body_shadow else [], body_shadow_strength)


## A capsule; a sphere when a == b.
static func shape(a: Vector3, b: Vector3, radius: float) -> Array:
	return [a, b, radius]


## The torso and legs as one shape, from one radius above the feet to `top`, never
## shorter than a hand's breadth.
static func torso_shape(feet: Vector3, top: Vector3) -> Array:
	var bottom := feet + Vector3.UP * ENHANCED_TORSO_RADIUS
	if top.y < bottom.y + 0.1:
		top = bottom + Vector3.UP * 0.1
	return [bottom, top, ENHANCED_TORSO_RADIUS]


## tag_flash's +X is the barrel, not -Z.
func barrel_direction() -> Vector3:
	return global_transform.basis.x.normalized()


func _aim_light() -> void:
	if not enhanced:
		return
	var shapes: Array = []
	if is_instance_valid(shooter) and shooter.has_method("body_shapes"):
		shapes = shooter.call("body_shapes")
	aim_light(light, barrel_direction(), shapes)


func _init() -> void:
	_random.randomize() # Cosmetic only; never consumes gameplay RNG.


func _ready() -> void:
	_ensure_light()


## False, with nothing visible, when the weapon has no flash or a file is missing.
func configure(id: String) -> bool:
	_ensure_light()
	_clear_flash()
	_showing = false
	_lit = false
	_hide()
	weapon_id = id
	var key := canonical(id)
	if key.is_empty():
		status = "No flash model for: " + id
		return false
	var holder := Model.new()
	holder.name = "MuzzleFlash"
	add_child(holder)
	if not holder.call("load_export", flash_source(key)):
		status = "Flash missing: " + str(holder.get("status"))
		holder.queue_free()
		remove_child(holder)
		return false
	var texture := _texture(flash_texture(key))
	if texture == null:
		status = "Flash texture missing: " + flash_texture(key)
		holder.queue_free()
		remove_child(holder)
		return false
	_additive(holder, texture, flash_texture(key))
	holder.visible = false
	flash = holder
	status = "Original flash: " + key
	return true


## CG_FireWeapon: muzzleFlashTime = cg.time.
func fire() -> void:
	if flash == null:
		return
	_showing = true
	_since_fire = 0
	_advances = 0
	_fresh = true
	_lit = enhanced
	_light_ms = 0
	_light_fresh = true
	_draw()


func advance(elapsed_ms: int) -> void:
	if not _showing and not _lit:
		return
	_advance_light(elapsed_ms)
	if not _showing:
		return
	if _fresh:
		# The frame the shot was fired in always draws one flash, however long it was.
		_fresh = false
	else:
		_since_fire += maxi(0, elapsed_ms)
	_advances += 1
	if _since_fire > MUZZLE_FLASH_TIME and (not overlay or _advances > MIN_DRAWN_ADVANCES):
		_showing = false
		_hide_flash()
		if not _lit:
			_hide()
		return
	_draw()


## The same first-advance rule as the flash's, so the shot's frame is full on.
func _advance_light(elapsed_ms: int) -> void:
	if not _lit:
		return
	if _light_fresh:
		_light_fresh = false
	else:
		_light_ms += maxi(0, elapsed_ms)
	if _light_ms >= ENHANCED_FADE_MS:
		_lit = false
		if not _showing:
			_hide()
		return
	_place_light()


func stop() -> void:
	_showing = false
	_fresh = false
	_lit = false
	_hide()


## The flash model only, not the light.
func is_showing() -> bool:
	return _showing


func is_light_lit() -> bool:
	return _lit


## A caller that advances only while the effect is up asks this, not is_showing().
func is_active() -> bool:
	return _showing or _lit


## With the mode off, 1 while the flash shows, else 0.
func light_level() -> float:
	if _lit:
		return envelope(_light_ms)
	return 1.0 if _showing else 0.0


func _draw() -> void:
	flash.visible = true
	flash.rotation = Vector3(deg_to_rad(_random.randf_range(-ROLL_DEGREES, ROLL_DEGREES)), 0.0, 0.0)
	light.visible = light_enabled
	if light_enabled:
		light.global_position = global_position
		if _lit:
			shape_light(light, light_level(), _random)
			_aim_light()
		else:
			light.omni_range = light_range(_random)


func _place_light() -> void:
	light.visible = light_enabled
	if light_enabled:
		light.global_position = global_position
		shape_light(light, light_level(), _random)
		_aim_light()


func _hide_flash() -> void:
	if is_instance_valid(flash):
		flash.visible = false


func _hide() -> void:
	if is_instance_valid(flash):
		flash.visible = false
	if is_instance_valid(light):
		light.visible = false


func _ensure_light() -> void:
	if is_instance_valid(light):
		return
	light = make_light(not overlay)
	# top_level: the holder is scaled 1/32 and a light's range must not be.
	light.top_level = true
	add_child(light)


func _clear_flash() -> void:
	if is_instance_valid(flash):
		remove_child(flash)
		flash.queue_free()
	flash = null


## wqfx/f_*: `blendfunc GL_ONE GL_ONE`, `cull disable`, the shader's own map.
func _additive(root: Node, texture: Texture2D, relative: String) -> void:
	for node: Node in root.find_children("*", "MeshInstance3D", true, false):
		var mesh_node := node as MeshInstance3D
		if mesh_node.mesh == null:
			continue
		for surface: int in mesh_node.mesh.get_surface_count():
			if overlay:
				var shader_material := ShaderMaterial.new()
				shader_material.shader = overlay_shader()
				shader_material.set_shader_parameter("flash_texture", texture)
				shader_material.set_meta("pak_texture", relative)
				mesh_node.set_surface_override_material(surface, shader_material)
				continue
			var material := StandardMaterial3D.new()
			material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			material.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			material.cull_mode = BaseMaterial3D.CULL_DISABLED
			material.albedo_texture = texture
			material.set_meta("pak_texture", relative)
			mesh_node.set_surface_override_material(surface, material)


static func overlay_shader() -> Shader:
	if _overlay_shader == null:
		_overlay_shader = Shader.new()
		_overlay_shader.code = OVERLAY_SHADER_CODE
	return _overlay_shader


static func _texture(relative: String) -> Texture2D:
	var path: String = PAK_ROOT.path_join(relative)
	if _texture_cache.has(path):
		return _texture_cache[path]
	var texture: Texture2D = ContentImage.load_texture(path)
	_texture_cache[path] = texture
	return texture
