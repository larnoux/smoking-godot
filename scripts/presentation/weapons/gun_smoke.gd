# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/cgame/cg_weapons.c:1885-1943 (CG_AddPlayerWeapon smoke trail test),
# :3209-3252 (CG_FireWeapon smokeTime), :4351-4370 (CG_MakeSmokePuff),
# :4100-4128 (CG_ShotgunFire puff), game/g_weapon.c:612-619 (EV_SMOKE only for
# the three revolvers), cg_sg_utils.c:1188-1218 (CG_AddSmokeParticle),
# cg_localents.c:820-873 (CG_AddSmoke) and :912-947 (CG_AddMoveScaleFade),
# cg_effects.c:103-165 (CG_SmokePuff), cg_localents.c:1385 (freed at endTime),
# game/bg_misc.c bg_weaponlist wp_sort, scripts/wqfx.shader (wqfx/pistol_smoke),
# scripts/gfx.shader (shotgunSmokePuff).
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends Node3D
## Keep one CG_AddSmokeParticle timer per local gun. Use metres and byte opacity.
## Skip smoke underwater and suppress the local CG_SmokePuff for a
## first-person shotgun puff.

const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const PAK_ROOT := "res://assets/_restricted_upstream/sg_pak0"
## cg_weapons.c:1885-1887 SMOKE_TIME, DELTA_TIME, LIFE_TIME; CG_FireWeapon's 500.
const SMOKE_TIME := 1000
const DELTA_TIME := 75
const LIFE_TIME := 4000
const TRAIL_DELAY := 500
const UNITS := 32.0
## The wqfx/pistol_smoke map and the shotgunSmokePuff map.
const TRAIL_TEXTURE := "wqfx/pistol_smoke.tga"
const PUFF_TEXTURE := "gfx/misc/smokepuff2b.tga"
## CG_AddSmokeParticle(origin, 4, 2, 4000, 5, 0, ...): radius 4 + rand() % 2,
## colour alpha 225, boost 5.
const TRAIL_RADIUS := 4
const TRAIL_RANDOM_RADIUS := 2
const TRAIL_ALPHA := 225.0
## CG_AddSmoke: SPEED * (boost / 5) units a millisecond, FADE_IN, FADE_OUT.
const SMOKE_RISE := 0.015
const FADE_IN := 750.0
const FADE_OUT := 2000.0
## CG_SmokePuff's vel: (0, 0, 8) units a second.
const PUFF_RISE := 8.0
## Offset from the muzzle along the shot (cg_weapons.c VectorScale(v, 32, v)).
const PUFF_AHEAD := 32.0

## kind -> CG_SmokePuff(radius, r, g, b, a, duration), LEF_PUFF_DONT_SCALE.
const PUFFS := {
	"pistol": {"radius": 24.0, "color": Color(1.0, 1.0, 0.8), "alpha": 0.40, "duration": 400},
	"shotgun": {"radius": 32.0, "color": Color(1.0, 1.0, 1.0), "alpha": 0.33, "duration": 900},
}
## bg_weaponlist wp_sort WPS_PISTOL or WPS_GUN, less the Gatling.
const TRAIL_WEAPONS := [
	"wp_rem58", "wp_schofield", "wp_peacemaker", "wp_winchester66", "wp_lightning",
	"wp_sharps", "wp_remington_gauge", "wp_sawedoff", "wp_winch97",
]
## Weapons strictly between WP_KNIFE and WP_WINCHESTER66 (g_weapon.c:612-613).
const PISTOL_PUFF_WEAPONS := ["wp_rem58", "wp_schofield", "wp_peacemaker"]
## EV_SHOTGUN's weapons (temp entity g_weapon.c:1349; case labels :2043-2045).
const SHOTGUN_PUFF_WEAPONS := ["wp_remington_gauge", "wp_sawedoff", "wp_winch97"]
const ALIASES := {
	"remington": "wp_rem58", "winchester": "wp_winchester66", "peacemaker": "wp_peacemaker",
	"schofield": "wp_schofield", "lightning": "wp_lightning", "sharps": "wp_sharps",
	"remington_gauge": "wp_remington_gauge", "sawedoff": "wp_sawedoff", "winch97": "wp_winch97",
}

## Live puffs: kind, start (ms on this clock), node, origin and position (m),
## radius (current, source units), alpha (current, 0..1).
var puffs: Array[Dictionary] = []
## cent->smokeTime / lastSmokeTime, one pair per gun (ms on this clock; 0 = none).
var smoke_time: Array[int] = [0, 0]
var last_smoke_time: Array[int] = [0, 0]
var _clock_ms: int = 1
var _random := RandomNumberGenerator.new()
var _puff_mesh: QuadMesh
static var _texture_cache: Dictionary = {}


## An id or short alias to the port id; an unknown "wp_" id matches no list below.
static func canonical(id: String) -> String:
	return id if id.begins_with("wp_") else str(ALIASES.get(id, ""))


static func has_trail(weapon_id: String) -> bool:
	return TRAIL_WEAPONS.has(canonical(weapon_id))


## "pistol", "shotgun" or "".
static func observer_puff(weapon_id: String) -> String:
	var key := canonical(weapon_id)
	if PISTOL_PUFF_WEAPONS.has(key):
		return "pistol"
	if SHOTGUN_PUFF_WEAPONS.has(key):
		return "shotgun"
	return ""


## Relative to PAK_ROOT.
static func texture_paths() -> Array[String]:
	return [TRAIL_TEXTURE, PUFF_TEXTURE]


func _init() -> void:
	_random.randomize() # Cosmetic only; never consumes gameplay RNG.


## CG_FireWeapon for a shot of a trail weapon; hand 1 is the second pistol.
func trail_fired(hand: int = 0) -> void:
	var h := clampi(hand, 0, 1)
	if smoke_time[h] == 0:
		smoke_time[h] = _clock_ms + TRAIL_DELAY
	else:
		smoke_time[h] = _clock_ms
	last_smoke_time[h] = smoke_time[h]


## CG_AddPlayerWeapon's test, at most once a frame a hand.
func trail_due(hand: int = 0) -> bool:
	var h := clampi(hand, 0, 1)
	if last_smoke_time[h] == 0 or _clock_ms < last_smoke_time[h]:
		return false
	if last_smoke_time[h] - smoke_time[h] > SMOKE_TIME:
		last_smoke_time[h] = 0
		smoke_time[h] = 0
	else:
		last_smoke_time[h] += DELTA_TIME
	return true


## CG_AddSmokeParticle.
func add_trail_puff(at: Vector3) -> void:
	_spawn("trail", at, float(TRAIL_RADIUS + _random.randi() % TRAIL_RANDOM_RADIUS), TRAIL_TEXTURE)


## CG_MakeSmokePuff / CG_ShotgunFire. `kind` comes from observer_puff().
func add_observer_puff(origin: Vector3, direction: Vector3, kind: String) -> void:
	if not PUFFS.has(kind) or direction.length_squared() < 0.0000001:
		return
	var at: Vector3 = origin + direction.normalized() * (PUFF_AHEAD / UNITS)
	_spawn(kind, at, float(PUFFS[kind].radius), PUFF_TEXTURE)


func advance(elapsed_ms: int) -> void:
	_clock_ms += maxi(0, elapsed_ms)
	var camera: Camera3D = get_viewport().get_camera_3d() if is_inside_tree() else null
	var kept: Array[Dictionary] = []
	for puff: Dictionary in puffs:
		var node: MeshInstance3D = puff.node
		if not is_instance_valid(node):
			continue
		var elapsed: int = _clock_ms - int(puff.start)
		if elapsed >= int(puff.life) or (puff.kind != "trail" and _too_close(puff, elapsed, camera)):
			node.queue_free()
			continue
		if puff.kind == "trail":
			_step_trail(puff, elapsed)
		else:
			_step_observer(puff, elapsed)
		_apply(puff, camera)
		kept.append(puff)
	puffs = kept


## The node is top_level, so this transform is the world one.
func _apply(puff: Dictionary, camera: Camera3D) -> void:
	var node: MeshInstance3D = puff.node
	var facing: Basis = camera.global_basis if camera != null else Basis.IDENTITY
	var turn: float = deg_to_rad(float(puff.rotation_degrees))
	var size: float = maxf(float(puff.radius) * 2.0 / UNITS, 0.0001)
	node.transform = Transform3D((facing * Basis(Vector3.BACK, turn)).scaled(Vector3(size, size, size)), puff.position)
	var color: Color = puff.color
	color.a = clampf(float(puff.alpha), 0.0, 1.0)
	(node.material_override as StandardMaterial3D).albedo_color = color


func clock_ms() -> int:
	return _clock_ms


func clear() -> void:
	for puff: Dictionary in puffs:
		if is_instance_valid(puff.node):
			(puff.node as Node).queue_free()
	puffs = []
	smoke_time = [0, 0]
	last_smoke_time = [0, 0]


func _spawn(kind: String, at: Vector3, radius: float, texture: String) -> void:
	if _puff_mesh == null:
		_puff_mesh = QuadMesh.new()
		_puff_mesh.size = Vector2.ONE
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.albedo_texture = _texture(texture)
	# One material per puff: the Compatibility renderer ignores
	# GeometryInstance3D.transparency.
	var node := MeshInstance3D.new()
	node.name = "GunSmoke"
	node.mesh = _puff_mesh
	node.material_override = material
	node.top_level = true
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)
	var spin: float = float(_random.randi() % 360)
	var puff := {"kind": kind, "node": node, "start": _clock_ms, "origin": at, "position": at,
		"radius": radius, "base_radius": radius, "alpha": 0.0, "color": Color.WHITE,
		"spin_base": spin, "rotation_degrees": spin, "life": LIFE_TIME}
	if kind != "trail":
		puff["life"] = int(PUFFS[kind].duration)
		puff["color"] = PUFFS[kind].color
		puff["alpha"] = float(PUFFS[kind].alpha)
	else:
		puff["color"] = Color.WHITE
	puffs.append(puff)
	_step_puff_now(puff)
	# Correct whatever order the caller's frame runs in.
	_apply(puff, get_viewport().get_camera_3d() if is_inside_tree() else null)


func _step_puff_now(puff: Dictionary) -> void:
	if puff.kind == "trail":
		_step_trail(puff, 0)
	else:
		_step_observer(puff, 0)


## CG_AddSmoke: fading in and growing over 750 ms, rising, turning, then fading
## out and swelling over its last 2 s. The byte alpha is truncated as (int)temp.
func _step_trail(puff: Dictionary, elapsed: int) -> void:
	var fade_in: float = float(elapsed)
	var fade_out: float = float(LIFE_TIME - elapsed)
	var radius: float = float(puff.base_radius)
	var temp: float = TRAIL_ALPHA
	if fade_in <= FADE_IN:
		temp = TRAIL_ALPHA * (fade_in / FADE_IN)
		radius *= fade_in / FADE_IN
	elif fade_out <= FADE_OUT:
		temp = TRAIL_ALPHA * (fade_out / FADE_OUT)
		radius *= 1.0 + (FADE_OUT - fade_out) / 750.0
	puff["radius"] = radius
	puff["alpha"] = float(int(temp)) / 255.0
	puff["position"] = (puff.origin as Vector3) + Vector3.UP * (fade_in * SMOKE_RISE / UNITS)
	# re.rotation += fade_in / 20 (integer division).
	puff["rotation_degrees"] = float(puff.spin_base) + float(elapsed / 20)


## CG_AddMoveScaleFade for LEF_PUFF_DONT_SCALE with fadeInTime 0: c falls 1 -> 0
## linearly, alpha is 0xff * c * a, the radius stays, the puff drifts up.
func _step_observer(puff: Dictionary, elapsed: int) -> void:
	var spec: Dictionary = PUFFS[puff.kind]
	var c: float = float(int(puff.life) - elapsed) / float(puff.life)
	puff["alpha"] = float(int(255.0 * c * float(spec.alpha))) / 255.0
	puff["radius"] = float(spec.radius)
	puff["position"] = (puff.origin as Vector3) + Vector3.UP * (PUFF_RISE * float(elapsed) / 1000.0 / UNITS)


## "If the view would be inside the sprite, kill it": within `radius` of the eye.
func _too_close(puff: Dictionary, elapsed: int, camera: Camera3D) -> bool:
	if camera == null:
		return false
	var rise: float = PUFF_RISE * float(elapsed) / 1000.0 / UNITS
	var at: Vector3 = (puff.origin as Vector3) + Vector3.UP * rise
	return at.distance_to(camera.global_position) < float(PUFFS[puff.kind].radius) / UNITS


static func _texture(relative: String) -> Texture2D:
	var path: String = PAK_ROOT.path_join(relative)
	if _texture_cache.has(path):
		return _texture_cache[path]
	var texture: Texture2D = ContentImage.load_texture(path)
	_texture_cache[path] = texture
	return texture
