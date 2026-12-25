# SPDX-License-Identifier: GPL-2.0-or-later
# Presentation-only adaptation of Smokin' Guns 1.1, commit
# 633725a6276cf2ab1be878d37fde0c953e79668a: cgame/cg_weapons.c
# CG_MissileHitWall (WP_DYNAMITE and WP_MOLOTOV, 3598-3616) and CG_BottleBreak
# (3283-3292), cgame/cg_effects.c CG_MakeExplosion (436-502), cgame/cg_localents.c
# CG_AddSpriteExplosion (1060-1096), CG_AddFragment (590-720) and
# CG_ReflectVelocity (365-390), cgame/cg_sg_utils.c CG_LaunchParticle (104-160),
# scripts/wqfx.shader (wqfx/dynexp).
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2000-2003 Iron Claw Interactive;
# (C) 2005-2012 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
extends Node3D
## Blast: one wqfx/dynexp sprite raised a quarter of its radius, its two additive
## stages cross-fading frames N and N+1 at 8 fps, and a dynamic light full for the
## first half. No smoke and no debris: the source registers wqfx/smokeexp but never
## draws it, and the blast event carries no surface.
##
## Original bottle: four glass gibs launched at (dx, dy, 1) * 100, dx and dy -1 or 0 (the
## source's integer `(rand()%10)/5 - 1`), bouncing, tumbling, and sinking at the end.
## Randomness is the caller's cosmetic generator; the gibs' floor test is a cosmetic ray.

const Model = preload("res://scripts/presentation/weapons/registered_weapon_model.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

const UNITS := 32.0
const EXPLOSION_FRAMES := [
	"wqfx/dynexp00.jpg", "wqfx/dynexp01.jpg", "wqfx/dynexp02.jpg", "wqfx/dynexp03.jpg",
	"wqfx/dynexp04.jpg", "wqfx/dynexp05.jpg", "wqfx/dynexp06.jpg", "wqfx/dynexp07.jpg",
	"wqfx/dynexp08.jpg",
]
const PAK_ROOT := "res://assets/_restricted_upstream/sg_pak0"
const EXPLOSION_MS := 1000
const EXPLOSION_FPS := 8.0
const EXPLOSION_RADIUS_MIN := 160 # 64 * 2.5
const EXPLOSION_RADIUS_SPREAD := 30
const EXPLOSION_SKEW_MASK := 63
const EXPLOSION_LIGHT := 150.0
const EXPLOSION_LIGHT_COLOR := Color(0.8, 0.8, 0.6)
const GIB_SOURCE := "pkg:smokinguns/sg_pak0.pk3::models/weapons2/molotov/gib%d.md3"
const GIB_COUNT := 4
const GIB_OFFSET := 8.0
const GIB_SPEED := 100.0
const GIB_GRAVITY := 800.0
const GIB_BOUNCE := 0.15
const GIB_STOP_SPEED := 40.0
const GIB_LIFE_MS := 4000
const GIB_LIFE_SPREAD := 2000
const GIB_SINK_MS := 1000
const GIB_SINK_UNITS := 16.0
const WORLD_MASK: int = CollisionLayers.WORLD_MASK
const MAX_EXPLOSIONS := 8
const MAX_GIBS := 32

const SPRITE_SHADER := """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled;
uniform sampler2D frame_a : source_color;
uniform sampler2D frame_b : source_color;
uniform float weight = 0.0;
uniform float size = 1.0;
uniform float roll = 0.0;
void vertex() {
	vec2 corner = VERTEX.xy * size;
	float c = cos(roll);
	float s = sin(roll);
	VERTEX = vec3(c * corner.x - s * corner.y, s * corner.x + c * corner.y, 0.0);
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
}
void fragment() {
	ALBEDO = texture(frame_a, UV).rgb * (1.0 - weight) + texture(frame_b, UV).rgb * weight;
}
"""

static var _frames: Array[Texture2D] = []
static var _sprite_shader: Shader = null

var _explosions: Array[Dictionary] = []
var _gibs: Array[Dictionary] = []
var created := {"explosions": 0, "gibs": 0}


## CG_MissileHitWall's WP_DYNAMITE branch at `position` (the snapped blast
## origin). Returns the drawn radius in legacy units, which is also the scorch's.
func present_explosion(position: Vector3, random: RandomNumberGenerator) -> float:
	var radius := float(EXPLOSION_RADIUS_MIN + random.randi_range(0, EXPLOSION_RADIUS_SPREAD - 1))
	var skew := random.randi_range(0, EXPLOSION_SKEW_MASK)
	var roll := deg_to_rad(float(random.randi_range(0, 359)))
	var origin := position + Vector3.UP * (radius / 4.0 / UNITS)
	var sprite := MeshInstance3D.new()
	sprite.name = "DynamiteExplosion"
	sprite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	sprite.mesh = quad
	# A billboard's bounds are not the quad's; keep it from being culled.
	sprite.extra_cull_margin = 2.0 * radius / UNITS
	var material := ShaderMaterial.new()
	material.shader = _shader()
	material.set_shader_parameter("size", 2.0 * radius / UNITS)
	material.set_shader_parameter("roll", roll)
	sprite.material_override = material
	# Local positions are world positions: the view sits at the origin.
	sprite.position = origin
	add_child(sprite)
	var light := OmniLight3D.new()
	light.name = "DynamiteExplosionLight"
	light.light_color = EXPLOSION_LIGHT_COLOR
	light.omni_range = EXPLOSION_LIGHT / UNITS
	light.light_energy = 1.0
	light.shadow_enabled = false
	add_child(light)
	light.position = sprite.position
	var record := {"sprite": sprite, "light": light, "material": material, "age_ms": skew, "radius": radius}
	_explosions.append(record)
	while _explosions.size() > MAX_EXPLOSIONS:
		_free_explosion(0)
	_apply_explosion(record)
	created.explosions = int(created.explosions) + 1
	return radius


func present_bottle_break(position: Vector3, normal: Vector3, random: RandomNumberGenerator, lit: bool = false) -> void:
	for index: int in GIB_COUNT:
		var dx := float(random.randi_range(0, 9) / 5 - 1)
		var dy := float(random.randi_range(0, 9) / 5 - 1)
		var angles := Vector3(float(random.randi_range(0, 359)), float(random.randi_range(0, 359)), float(random.randi_range(0, 359)))
		var life := GIB_LIFE_MS + random.randi_range(0, GIB_LIFE_SPREAD - 1)
		var gib := Model.new()
		gib.name = "MolotovGib%d" % (index + 1)
		add_child(gib)
		if not gib.load_export(GIB_SOURCE % (index + 1)):
			gib.queue_free()
			continue
		# Source (x, y, z) is Godot (-x, z, y).
		var velocity := Vector3(-dx, 1.0, dy) * (GIB_SPEED / UNITS)
		var origin := position + normal.normalized() * (GIB_OFFSET / UNITS)
		# The catalogue GLB keeps the MD3's legacy units.
		gib.scale = Vector3.ONE / UNITS
		gib.position = origin
		_gibs.append({"node": gib, "velocity": velocity, "origin": origin, "age_ms": 0, "life_ms": life,
			"angles": angles, "stationary": false})
		created.gibs = int(created.gibs) + 1
		while _gibs.size() > MAX_GIBS:
			_free_gib(0)
		_apply_gib_angles(_gibs.back())


func advance_visual(elapsed_ms: int) -> void:
	if elapsed_ms <= 0:
		return
	for index: int in range(_explosions.size() - 1, -1, -1):
		var record: Dictionary = _explosions[index]
		record.age_ms = int(record.age_ms) + elapsed_ms
		if int(record.age_ms) >= EXPLOSION_MS:
			_free_explosion(index)
		else:
			_apply_explosion(record)
	for index: int in range(_gibs.size() - 1, -1, -1):
		var gib: Dictionary = _gibs[index]
		gib.age_ms = int(gib.age_ms) + elapsed_ms
		if int(gib.age_ms) >= int(gib.life_ms):
			_free_gib(index)
			continue
		_move_gib(gib, float(elapsed_ms) / 1000.0)


func reset_effects() -> void:
	for index: int in range(_explosions.size() - 1, -1, -1):
		_free_explosion(index)
	for index: int in range(_gibs.size() - 1, -1, -1):
		_free_gib(index)
	created = {"explosions": 0, "gibs": 0}


func get_diagnostics() -> Dictionary:
	return {
		"active_explosions": _explosions.size(),
		"active_gibs": _gibs.size(),
		"created": created.duplicate(),
		"explosions": _explosions.map(func(record: Dictionary) -> Dictionary: return {"radius": float(record.radius), "age_ms": int(record.age_ms),
			"light_range_units": (record.light as OmniLight3D).omni_range * UNITS, "weight": float((record.material as ShaderMaterial).get_shader_parameter("weight")),
			"frame": _frame_of(int(record.age_ms))}),
		"gibs": _gibs.map(func(record: Dictionary) -> Dictionary: return {"position": (record.node as Node3D).position, "scale": (record.node as Node3D).scale.x, "velocity": record.velocity, "stationary": bool(record.stationary), "life_ms": int(record.life_ms)}),
		"frames_loaded": _frames.size(),
	}


## The shader clock is the local entity's: age plus its skew. Stage one shows
## frame N fading out (inverseSawtooth), stage two frame N+1 fading in.
func _apply_explosion(record: Dictionary) -> void:
	var age := int(record.age_ms)
	var material := record.material as ShaderMaterial
	var frames := _load_frames()
	if frames.size() >= 9:
		var frame := _frame_of(age)
		material.set_shader_parameter("frame_a", frames[frame])
		material.set_shader_parameter("frame_b", frames[frame + 1])
	var phase := fposmod(float(age) * EXPLOSION_FPS / 1000.0, 1.0)
	material.set_shader_parameter("weight", phase)
	(record.sprite as MeshInstance3D).visible = frames.size() >= 9
	# CG_AddSpriteExplosion: full light for the first half, then down to 0.
	var t := float(age) / float(EXPLOSION_MS)
	var strength := 1.0 if t < 0.5 else maxf(0.0, 1.0 - (t - 0.5) * 2.0)
	var light := record.light as OmniLight3D
	light.omni_range = maxf(0.001, EXPLOSION_LIGHT * strength / UNITS)
	light.visible = strength > 0.0


func _frame_of(age_ms: int) -> int:
	return int(float(age_ms) * EXPLOSION_FPS / 1000.0) % 8


## CG_AddFragment for a glass gib: free fall, a CONTENTS_SOLID line from the old
## to the new point, CG_ReflectVelocity on a hit, and the stop once it lies on a
## floor moving up slower than 40 units/s.
func _move_gib(gib: Dictionary, seconds: float) -> void:
	var node := gib.node as Node3D
	if not is_instance_valid(node):
		return
	if bool(gib.stationary):
		var left := int(gib.life_ms) - int(gib.age_ms)
		if left < GIB_SINK_MS:
			node.position = (gib.origin as Vector3) - Vector3.UP * (GIB_SINK_UNITS / UNITS) * (1.0 - float(left) / GIB_SINK_MS)
		return
	var velocity: Vector3 = gib.velocity
	var from := node.position
	var to := from + velocity * seconds - Vector3.UP * (0.5 * GIB_GRAVITY / UNITS) * seconds * seconds
	var next_velocity := velocity - Vector3.UP * (GIB_GRAVITY / UNITS) * seconds
	var hit := _cosmetic_ray(from, to)
	if hit.is_empty():
		node.position = to
		gib.velocity = next_velocity
		_apply_gib_angles(gib)
		return
	var normal: Vector3 = hit.normal
	var reflected := next_velocity - 2.0 * next_velocity.dot(normal) * normal
	reflected *= GIB_BOUNCE
	node.position = hit.position
	gib.origin = hit.position
	gib.velocity = reflected
	if normal.y > 0.0 and reflected.y * UNITS < GIB_STOP_SPEED:
		gib.stationary = true


## LEF_TUMBLE: the angles run linearly from the launch angles by minus themselves
## per second.
func _apply_gib_angles(gib: Dictionary) -> void:
	var node := gib.node as Node3D
	if not is_instance_valid(node) or bool(gib.stationary):
		return
	var seconds := float(gib.age_ms) / 1000.0
	var base: Vector3 = gib.angles
	var angles := base - base * seconds
	node.rotation = Vector3(deg_to_rad(angles.x), deg_to_rad(angles.y), deg_to_rad(angles.z))


func _cosmetic_ray(from: Vector3, to: Vector3) -> Dictionary:
	if not is_inside_tree() or from.is_equal_approx(to):
		return {}
	var world := get_world_3d()
	if world == null:
		return {}
	return world.direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(from, to, WORLD_MASK))


func _free_explosion(index: int) -> void:
	var record: Dictionary = _explosions[index]
	for key: String in ["sprite", "light"]:
		var node := record.get(key) as Node
		if is_instance_valid(node):
			node.queue_free()
	_explosions.remove_at(index)


func _free_gib(index: int) -> void:
	var node := _gibs[index].node as Node
	if is_instance_valid(node):
		node.queue_free()
	_gibs.remove_at(index)


static func _shader() -> Shader:
	if _sprite_shader == null:
		_sprite_shader = Shader.new()
		_sprite_shader.code = SPRITE_SHADER
	return _sprite_shader


static func _load_frames() -> Array[Texture2D]:
	if _frames.is_empty():
		for relative: String in EXPLOSION_FRAMES:
			# One frame short and the explosion has no sprite.
			var texture := ContentImage.load_texture(PAK_ROOT.path_join(relative))
			if texture == null:
				_frames.clear()
				return _frames
			_frames.append(texture)
	return _frames
