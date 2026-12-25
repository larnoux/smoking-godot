# SPDX-License-Identifier: GPL-2.0-or-later
# Presentation-only adaptation of Smokin' Guns 1.1, commit
# 633725a6276cf2ab1be878d37fde0c953e79668a: cg_weapons.c CG_Tracer
# (4144-4219), CG_Bullet (4273-4348), and CG_MissileHitWall (3342-3631).
# The original source textures are private and are not part of this repository.
extends Node3D
## Bounded local visual feedback for already-resolved shots and impacts. It never queries
## physics or creates events; its random choices use a local RNG, never the game's.

signal sound_requested(source_path: String, position: Vector3)

const BlastEffects = preload("res://scripts/presentation/weapons/missile_blast_effects.gd")
const Surface = preload("res://scripts/domain/weapons/surface_penetration.gd")
const BurnMark = preload("res://scripts/presentation/weapons/burn_mark_material.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const AimDebugViews = preload("res://scripts/domain/aim/aim_debug_views.gd")
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const WeaponRegistry = preload("res://scripts/domain/weapons/weapon_registry.gd")
const RICOCHET_FAMILIES: Array[String] = ["pistol", "rifle", "shotgun", "automatic"]

const MAX_TRANSIENT_EFFECTS := 32
const MAX_SHOT_LINES := 256
const MAX_MARKS := 24
const TRACER_LIFETIME_MS := 90
const IMPACT_LIFETIME_MS := 600
const FLESH_LIFETIME_MS := 280
const DEBUG_SEGMENT_LIFETIME_MS := 800
const SHOT_LINE_LIFETIME_MS := 2000
const MARK_LIFETIME_MS := 5000
## CG_ImpactMark's MARK_TOTAL_TIME (cg_marks.c); the burn mark does not fade.
const SCORCH_LIFETIME_MS := 20000
## CG_ImpactMark projects 20 units along -dir from the blast.
const SCORCH_PROJECTION_UNITS := 20.0
const MAX_SCORCHES := 8
const EXPLOSION_SOUND := "sound/weapons/exp_1.wav"
const PRIVATE_SCORCH_TEXTURE := "res://assets/_restricted_upstream/sg_pak0/gfx/damage/burn_med_mrk.jpg"

const SOURCE_TRACER_CHANCE := 0.8
const SOURCE_TRACER_MIN_LENGTH := 100.0 / 32.0
const SOURCE_TRACER_START_OFFSET := 50.0 / 32.0
const SOURCE_TRACER_LENGTH := 500.0 / 32.0
# CG_Tracer offsets each quad edge by cg_tracerWidth: 7 is a half-width.
const SOURCE_TRACER_HALF_WIDTH := 7.0 / 32.0
const DOUBLE_BARREL_SOUND_DISTANCE := 650.0 / 32.0
const DEBUG_TRAJECTORY_WIDTH := 0.012
const SHOT_LINE_WIDTH := 0.016

## Every other material's shader in `weapon_fx.shader` is `clampmap mark_other`
## (cg_main.c:1710-1714, cg_weapons.c:3685-3694).
const MARK_MATERIALS: PackedStringArray = ["metal", "glass", "wood"]
const MARK_TEXTURE_FORMAT := "res://assets/_restricted_upstream/sg_pak0/gfx/wq_marks/mark_%s_%d.tga"

## cg_main.c:1693-1701, thrown by CG_LaunchImpactParticle (cg_sg_utils.c:709-840).
const PARTICLE_TEXTURE_FORMAT := "res://assets/_restricted_upstream/sg_pak0/particles/particle_%s_%d.tga"
## Its own budget: one sand hit throws 25 and would empty the shared transient one.
const MAX_IMPACT_PARTICLES := 96
## `#define DIR_FACTOR 0.8f` (cg_sg_utils.c:352), divided by the material's weight.
const PARTICLE_DIR_FACTOR := 0.8
## `VectorScale(dir, 100, le->pos.trDelta)` in CG_LaunchSpriteParticle.
const PARTICLE_SPEED_UNITS := 100.0
const PARTICLE_UP_FACTOR := 2.4
const PARTICLE_DOWN_FACTOR := 0.5
## `le->endTime = startTime + duration + rand()%500`, duration `2000*1/weight`.
const PARTICLE_LIFETIME_MS := 2000
const PARTICLE_LIFETIME_JITTER_MS := 500
## TR_GRAVITY_LOW2: `result[2] -= 0.4 * DEFAULT_GRAVITY * t * t` (bg_misc.c:2612-2616).
const PARTICLE_GRAVITY := 0.4 * 800.0 / 32.0
## CG_AddFragment drops a particle from the scene past 500 units (cg_localents.c:559).
const PARTICLE_VISIBLE_UNITS := 500.0
## The shotguns throw a fraction of the debris a rifle does, and a knife two thirds of
## it at twice the weight (cg_sg_utils.c:789-797).
const PARTICLE_COUNT_DIVISOR: Dictionary = {"wp_remington_gauge": 3.0, "wp_sawedoff": 4.0, "wp_knife": 1.5}
## qcommon/surfaceflags.h:74-75. NOIMPACT draws nothing (g_weapon.c:644-647, cg_weapons.c:3857-3859);
## NOMARKS puffs, sounds and throws debris, but R_MarkFragments skips it (tr_marks.c:161-164, tr_shader.c:1381).
const SURF_NOIMPACT := 0x10
const SURF_NOMARKS := 0x20
## The sound's own else-chain, not the particle table's order (cg_sg_utils.c:722-739).
const IMPACT_SOUND_MATERIALS: Array[Dictionary] = [
	{"name": "wood", "flag": Surface.SURF_WOOD},
	{"name": "metal", "flag": Surface.SURF_METAL},
	{"name": "water", "flag": Surface.SURF_WATER},
	{"name": "glass", "flag": Surface.SURF_GLASS},
	{"name": "stone", "flag": Surface.SURF_STONE},
	{"name": "sand", "flag": Surface.SURF_SAND | Surface.SURF_SNOW},
	{"name": "grass", "flag": Surface.SURF_GRASS},
]
## These sound their surface one time in three.
const SPREAD_IMPACT_SOUND_WEAPONS: PackedStringArray = ["wp_sawedoff", "wp_remington_gauge", "wp_winch97"]

const PRIVATE_TRACER_TEXTURE := "res://assets/_restricted_upstream/sg_pak0/gfx/misc/tracer2.jpg"
const PRIVATE_PUFF_TEXTURE := "res://assets/_restricted_upstream/sg_pak0/gfx/misc/smokepuff3.tga"
const PRIVATE_MARK_TEXTURE := "res://assets/_restricted_upstream/sg_pak0/gfx/wq_marks/mark_other_1.tga"
const PRIVATE_BLOOD_TEXTURE := "res://assets/_restricted_upstream/sg_pak0/gfx/damage/blood_1.tga"

## With `decal_budget`, a ratio against the constants so the marks keep their relative
## durations. 0 for either means never retired by it.
var decal_seconds: float = float(MARK_LIFETIME_MS) / 1000.0
## Null leaves the marks at full brightness, as the original does on a map with no grid.
var light_grid: RefCounted = null
var decal_budget: int = MAX_MARKS
## Null in the game. Told `impact_sound_skipped(reason: StringName)`; changes nothing.
var latency_observer: Object = null

var _transient: Array[Dictionary] = []
var _shot_lines: Array[Dictionary] = []
var _marks: Array[Dictionary] = []
var _particles: Array[Dictionary] = []
var _scorches: Array[Dictionary] = []
var _blasts: Node3D
var _debug_trajectories := false
var _shot_line_mode := false
var _shot_sequence := 0
var _impact_sequence := 0
var _diagnostics: Array[String] = []
var _created := {"shots_presented": 0, "tracers": 0, "shot_lines": 0, "impacts": 0, "impacts_presented": 0, "marks": 0, "flesh": 0, "debug_segments": 0, "sounds": 0, "ignored": 0, "particles": 0}
var _visual_random := RandomNumberGenerator.new()
var _visual_seed := 633725
var _listener_position := Vector3.ZERO
var _has_listener_position := false
var _private_textures: Dictionary = {}
## Only effects that never fade may share: a fading one animates its own material's alpha.
var _shared_materials: Dictionary = {}
var _particle_quads: Dictionary = {}
var _shot_line_pool: MultiMeshInstance3D
var _shot_line_pool_dirty := false
var _shot_line_visual_time_ms := 0
var _shot_line_material: ShaderMaterial


func _init() -> void:
	_visual_random.seed = _visual_seed
	_create_shot_line_pool()
	_blasts = BlastEffects.new()
	_blasts.name = "MissileBlastEffects"
	add_child(_blasts)


func present_shot(query: Dictionary, weapon_id: String, flesh: bool = false, shotgun: bool = false, melee: bool = false) -> void:
	FrameProfiler.begin(&"impact/shot")
	var origin: Vector3 = query.get("origin", Vector3.ZERO)
	# CG_CalcMuzzlePoint's cosmetic origin when the adapter passed a valid one; the game
	# trace may keep a corrected eye origin.
	var visual_origin: Vector3 = origin if bool(query.get("authoritative", false)) else (query.get("visual_origin", origin) if query.get("visual_origin", origin) is Vector3 else origin)
	var end: Vector3 = query.get("end", origin)
	var hit: Dictionary = query.get("hit", {}) if query.get("hit", {}) is Dictionary else {}
	var destination: Vector3 = hit.get("position", end) if not hit.is_empty() else end
	_shot_sequence += 1
	_created["shots_presented"] = int(_created["shots_presented"]) + 1
	if _shot_line_mode and AimDebugViews.overlay_shown() and AimDebugViews.shown(AimDebugViews.LINE):
		_add_shot_line(visual_origin, destination)
	present_segment(origin, destination, weapon_id)
	# No tracer per pellet: CG_ShotgunPellet has its own hit path.
	if not shotgun and _should_show_source_tracer(visual_origin, destination):
		FrameProfiler.begin(&"impact/tracer")
		_add_tracer(visual_origin, destination, false)
		FrameProfiler.end(&"impact/tracer")
	if not hit.is_empty():
		var impact := hit.duplicate(true)
		impact["weapon_id"] = weapon_id
		impact["flesh"] = flesh
		# CheckKnifeAttack's stab is not a thrown knife (g_weapon.c:263-336).
		impact["melee"] = melee
		present_impact(impact)
	FrameProfiler.end(&"impact/shot")


func present_impact(event: Dictionary) -> void:
	FrameProfiler.begin(&"impact/present")
	_present_impact(event)
	FrameProfiler.end(&"impact/present")


func _present_impact(event: Dictionary) -> void:
	if bool(event.get("miss", false)) or bool(event.get("sky", false)) or bool(event.get("no_impact", false)):
		_created["ignored"] = int(_created["ignored"]) + 1
		return
	var kind := str(event.get("kind", "impact")).to_lower()
	var event_weapon := str(event.get("weapon_id", "")).to_lower()
	if kind == "explosion" and event.get("position", null) is Vector3:
		_present_explosion(event)
		return
	# Pools and their fire are drawn by whoever owns the missiles.
	if kind in ["bounce", "explosion", "midair_explosion", "whiskey_drop", "whiskey_ignited"] or event_weapon in ["wp_dynamite", "dynamite", "whiskey_drop"]:
		_created["ignored"] = int(_created["ignored"]) + 1
		_note("exceptional %s/%s delegated; no bullet mark or ricochet" % [kind, event_weapon])
		return
	var surface_flags := int(event.get("surface_flags", 0))
	if surface_flags & SURF_NOIMPACT:
		_created["ignored"] = int(_created["ignored"]) + 1
		_note("impact ignored: SURF_NOIMPACT face")
		return
	# Off a corpse, only a world surface inside the mark's box takes it (cg_marks.c:201).
	var marks := (surface_flags & SURF_NOMARKS) == 0
	var needs_surface := bool(event.get("corpse", false))
	var position_variant: Variant = event.get("position", null)
	if not position_variant is Vector3:
		_created["ignored"] = int(_created["ignored"]) + 1
		_note("impact ignored: missing Vector3 position")
		return
	var position := position_variant as Vector3
	var normal: Vector3 = _safe_normal(event.get("normal", Vector3.UP))
	var weapon_id := str(event.get("weapon_id", ""))
	var flesh := bool(event.get("flesh", false))
	_impact_sequence += 1
	_created["impacts_presented"] = int(_created["impacts_presented"]) + 1
	if weapon_id.to_lower() in ["wp_knife", "knife"]:
		# Thrown: CG_MissileHitWall (cg_weapons.c:3541-3543), EV_MISSILE_HIT at a player. Stabbed:
		# EV_KNIFEHIT (g_weapon.c:276-332, cg_event.c:1607-1620), always knife_hitflesh and no mark.
		var stab: bool = bool(event.get("melee", false))
		var hitflesh: bool = flesh or stab
		_emit_source_impact_sound(weapon_id, position, hitflesh)
		if flesh:
			_add_flesh_puff(position, normal)
			_created["flesh"] = int(_created["flesh"]) + 1
			_note("flesh_primitive_approximation")
		else:
			_launch_impact_particles(position, normal, event, weapon_id)
			if not stab and marks:
				_add_mark(position, normal, _mark_texture(event), not needs_surface)
			_created["impacts"] = int(_created["impacts"]) + 1
		return
	if weapon_id.to_lower() in ["wp_molotov", "molotov"]:
		# CG_MissileHitWall's WP_MOLOTOV: CG_BottleBreak's gibs, no puff and no mark.
		FrameProfiler.begin(&"impact/particles")
		_blasts.present_bottle_break(position, normal, _visual_random, bool(event.get("lit", false)))
		FrameProfiler.end(&"impact/particles")
		_emit_source_impact_sound(weapon_id, position)
		_launch_impact_particles(position, normal, event, weapon_id)
		return
	if flesh:
		_add_flesh_puff(position, normal)
		_created["flesh"] = int(_created["flesh"]) + 1
		# CG_Bullet's flesh case, CG_Bleed and its particles, is not renderer-ported.
		_note("flesh_primitive_approximation")
		return
	_add_wall_puff(position, normal)
	if marks:
		_add_mark(position, normal, _mark_texture(event), not needs_surface)
	_created["impacts"] = int(_created["impacts"]) + 1
	# Two sounds: the ricochet (cg_weapons.c:3579-3581), then the material's in the particles.
	_emit_source_impact_sound(weapon_id, position)
	_launch_impact_particles(position, normal, event, weapon_id)


## CG_MissileHitWall's WP_DYNAMITE: one sound per blast, however many chain.
func _present_explosion(event: Dictionary) -> void:
	var position: Vector3 = event.position
	_impact_sequence += 1
	_created["impacts_presented"] = int(_created["impacts_presented"]) + 1
	FrameProfiler.begin(&"impact/explosion")
	var radius_units: float = _blasts.present_explosion(position, _visual_random)
	FrameProfiler.end(&"impact/explosion")
	FrameProfiler.begin(&"impact/sound")
	sound_requested.emit(EXPLOSION_SOUND, position)
	FrameProfiler.end(&"impact/sound")
	_created["sounds"] = int(_created["sounds"]) + 1
	_created["explosions"] = int(_created.get("explosions", 0)) + 1
	var turn := _visual_random.randf() * TAU
	_add_scorch(event, radius_units / 32.0, turn)


## A flat stand-in for the projected burn mark, on the floor the adapter found.
func _add_scorch(event: Dictionary, radius: float, turn: float) -> void:
	if not event.get("mark_position", null) is Vector3:
		_note("blast with no floor within 20 units: no burn mark")
		return
	var normal := _safe_normal(event.get("mark_normal", Vector3.UP))
	var mesh := PlaneMesh.new()
	mesh.size = Vector2.ONE * (2.0 * radius)
	var visual := MeshInstance3D.new()
	visual.name = "BlastScorch"
	visual.mesh = mesh
	visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	visual.position = (event.mark_position as Vector3) + normal * 0.008
	visual.basis = _basis_with_y(normal) * Basis(Vector3.UP, turn)
	visual.material_override = _scorch_material()
	add_child(visual)
	_add_bounded(_scorches, {"node": visual, "age_ms": 0, "lifetime_ms": _decal_lifetime(SCORCH_LIFETIME_MS), "kind": "scorch"}, _decal_limit(MAX_SCORCHES))


func _scorch_material() -> Material:
	var probe := _material(Color.WHITE, PRIVATE_SCORCH_TEXTURE)
	return BurnMark.make(probe.albedo_texture)


func present_segment(from: Vector3, to: Vector3, weapon_id: String) -> void:
	if not _debug_trajectories or from.distance_to(to) <= 0.001:
		return
	_add_tracer(from, to, true)
	_created["debug_segments"] = int(_created["debug_segments"]) + 1
	_note("debug trajectory: " + weapon_id)


func advance_visual(elapsed_ms: int) -> void:
	if elapsed_ms <= 0:
		return
	_advance_collection(_transient, elapsed_ms)
	_shot_line_visual_time_ms += elapsed_ms
	var shot_line_count := _shot_lines.size()
	_advance_collection(_shot_lines, elapsed_ms)
	if _shot_lines.size() != shot_line_count:
		_shot_line_pool_dirty = true
	_refresh_shot_line_pool()
	_advance_collection(_marks, elapsed_ms)
	# Evaluated from the burst's origin, not stepped, so a long frame cannot change the arc.
	for entry: Dictionary in _particles:
		if is_instance_valid(entry.node):
			var seconds := float(int(entry.age_ms) + elapsed_ms) / 1000.0
			entry.node.position = entry.origin + entry.velocity * seconds - Vector3.UP * PARTICLE_GRAVITY * seconds * seconds
	_advance_collection(_particles, elapsed_ms)
	_advance_collection(_scorches, elapsed_ms)
	_blasts.advance_visual(elapsed_ms)


func reset_effects() -> void:
	_clear_collection(_transient)
	_clear_collection(_shot_lines)
	_shot_line_visual_time_ms = 0
	_shot_line_pool_dirty = true
	_refresh_shot_line_pool()
	_clear_collection(_marks)
	_clear_collection(_particles)
	_clear_collection(_scorches)
	_blasts.reset_effects()
	_shot_sequence = 0
	_impact_sequence = 0
	_visual_random.seed = _visual_seed
	_diagnostics.clear()
	_created = {"shots_presented": 0, "tracers": 0, "shot_lines": 0, "impacts": 0, "impacts_presented": 0, "marks": 0, "flesh": 0, "debug_segments": 0, "sounds": 0, "ignored": 0, "particles": 0}


func set_debug_trajectories(enabled: bool) -> void:
	_debug_trajectories = enabled
	if not enabled:
		for index: int in range(_transient.size() - 1, -1, -1):
			if str(_transient[index].get("kind", "")) == "debug_segment":
				_retire(_transient, index)


func set_shot_line_mode(enabled: bool) -> void:
	_shot_line_mode = enabled


func set_visual_seed(seed: int) -> void:
	_visual_seed = seed
	_visual_random.seed = seed


func set_listener_position(position: Vector3) -> void:
	_listener_position = position
	_has_listener_position = true


func get_diagnostics() -> Dictionary:
	return {
		"debug_trajectories": _debug_trajectories,
		"shot_line_mode": _shot_line_mode,
		"active_transients": _transient.size(),
		"active_marks": _marks.size(),
		"decal_seconds": decal_seconds,
		"decal_budget": decal_budget,
		"mark_budget": _decal_limit(MAX_MARKS),
		"active_particles": _particles.size(),
		"active_scorches": _scorches.size(),
		"blasts": _blasts.get_diagnostics(),
		"active_tracers": _active_count("tracer"),
		"active_debug_segments": _active_count("debug_segment"),
		"active_shot_lines": _shot_lines.size(),
		"shot_line_renderer": "pooled_multimesh",
		"shot_line_renderer_instances": _shot_line_pool.multimesh.visible_instance_count if is_instance_valid(_shot_line_pool) and _shot_line_pool.multimesh != null else 0,
		"shot_line_first": {"origin": _shot_lines[0].get("from", Vector3.ZERO), "destination": _shot_lines[0].get("to", Vector3.ZERO)} if not _shot_lines.is_empty() else {},
		"shots_presented": int(_created["shots_presented"]),
		"impacts_presented": int(_created["impacts_presented"]),
		"created": _created.duplicate(true),
		"notes": _diagnostics.duplicate(),
		"texture_candidates": {
			"tracer": ContentImage.has_image(PRIVATE_TRACER_TEXTURE),
			"puff": ContentImage.has_image(PRIVATE_PUFF_TEXTURE),
			"mark": ContentImage.has_image(PRIVATE_MARK_TEXTURE),
			"flesh": ContentImage.has_image(PRIVATE_BLOOD_TEXTURE),
			"particle": ContentImage.has_image(PARTICLE_TEXTURE_FORMAT % ["other", 1])
		}
	}


func _should_show_source_tracer(origin: Vector3, destination: Vector3) -> bool:
	if origin.distance_to(destination) < SOURCE_TRACER_MIN_LENGTH:
		return false
	return _visual_random.randf() < SOURCE_TRACER_CHANCE


func _add_tracer(from: Vector3, to: Vector3, debug: bool) -> void:
	var length := from.distance_to(to)
	if length <= 0.001:
		return
	var start := from
	var finish := to
	if not debug:
		var direction := from.direction_to(to)
		# CG_Tracer: begin = 50 + random() * (len - 60), end = begin + 500.
		var begin := SOURCE_TRACER_START_OFFSET + _visual_random.randf() * (length - 60.0 / 32.0)
		start = from + direction * begin
		finish = from + direction * minf(length, begin + SOURCE_TRACER_LENGTH)
		if start.distance_to(finish) <= 0.001:
			return
	var mesh := QuadMesh.new()
	mesh.size = Vector2(DEBUG_TRAJECTORY_WIDTH if debug else SOURCE_TRACER_HALF_WIDTH * 2.0, start.distance_to(finish))
	var visual := MeshInstance3D.new()
	visual.name = "DebugTrajectory" if debug else "SourceTracer"
	visual.mesh = mesh
	visual.position = (start + finish) * 0.5
	visual.basis = _camera_facing_segment_basis(start.direction_to(finish), visual.position)
	var material := _material(Color(0.2, 0.8, 1.0, 0.95) if debug else Color(1.0, 0.78, 0.32, 0.85), "" if debug else PRIVATE_TRACER_TEXTURE)
	if debug:
		material.emission_enabled = true
		material.emission = Color(0.12, 0.7, 1.0)
	else:
		# gfx/misc/tracer is GL_ONE GL_ONE; the JPG has no alpha to blend by.
		material.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	visual.material_override = material
	add_child(visual)
	_add_bounded(_transient, {"node": visual, "age_ms": 0, "lifetime_ms": DEBUG_SEGMENT_LIFETIME_MS if debug else TRACER_LIFETIME_MS, "kind": "debug_segment" if debug else "tracer"}, MAX_TRANSIENT_EFFECTS)
	if not debug:
		_created["tracers"] = int(_created["tracers"]) + 1


func _add_shot_line(from: Vector3, to: Vector3) -> void:
	if from.distance_to(to) <= 0.001:
		return
	_add_bounded(_shot_lines, {"from": from, "to": to, "age_ms": 0, "lifetime_ms": SHOT_LINE_LIFETIME_MS, "created_at_ms": _shot_line_visual_time_ms}, MAX_SHOT_LINES)
	_shot_line_pool_dirty = true
	_created["shot_lines"] = int(_created["shot_lines"]) + 1


func _create_shot_line_pool() -> void:
	var mesh := QuadMesh.new()
	mesh.size = Vector2.ONE
	var shader := Shader.new()
	shader.code = "shader_type spatial;\nrender_mode unshaded, cull_disabled, blend_mix, depth_draw_never;\nuniform float visual_time_ms = 0.0;\nvarying float line_created_at_ms;\nvoid vertex() { line_created_at_ms = INSTANCE_CUSTOM.x; }\nvoid fragment() { float age = clamp((visual_time_ms - line_created_at_ms) / 2000.0, 0.0, 1.0); ALBEDO = vec3(1.0, 0.26, 0.12); EMISSION = vec3(1.0, 0.08, 0.02) * (1.0 - age); ALPHA = 0.96 * (1.0 - age); }"
	_shot_line_material = ShaderMaterial.new()
	_shot_line_material.shader = shader
	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.mesh = mesh
	multimesh.instance_count = MAX_SHOT_LINES
	multimesh.visible_instance_count = 0
	_shot_line_pool = MultiMeshInstance3D.new()
	_shot_line_pool.name = "ActualShotLinePool"
	_shot_line_pool.multimesh = multimesh
	_shot_line_pool.material_override = _shot_line_material
	add_child(_shot_line_pool)


func _refresh_shot_line_pool() -> void:
	if not is_instance_valid(_shot_line_pool) or _shot_line_pool.multimesh == null:
		return
	if _shot_line_pool_dirty:
		var multimesh := _shot_line_pool.multimesh
		multimesh.visible_instance_count = _shot_lines.size()
		for index: int in _shot_lines.size():
			var record: Dictionary = _shot_lines[index]
			var from := record.get("from", Vector3.ZERO) as Vector3
			var to := record.get("to", from) as Vector3
			var midpoint := (from + to) * 0.5
			var basis := _camera_facing_segment_basis(from.direction_to(to), midpoint)
			var length := from.distance_to(to)
			multimesh.set_instance_transform(index, Transform3D(Basis(basis.x * SHOT_LINE_WIDTH, basis.y * length, basis.z), midpoint))
			multimesh.set_instance_custom_data(index, Color(float(record["created_at_ms"]), 0.0, 0.0, 1.0))
		_shot_line_pool_dirty = false
	if _shot_line_material != null:
		_shot_line_material.set_shader_parameter("visual_time_ms", float(_shot_line_visual_time_ms))


func _add_wall_puff(position: Vector3, normal: Vector3) -> void:
	FrameProfiler.begin(&"impact/particles")
	var mesh := QuadMesh.new()
	mesh.size = Vector2(12.0 / 32.0, 12.0 / 32.0)
	var visual := MeshInstance3D.new()
	visual.name = "WallImpactPuff"
	visual.mesh = mesh
	visual.position = position + normal * 0.012
	var material := _material(Color(0.78, 0.67, 0.47, 0.76), PRIVATE_PUFF_TEXTURE)
	material.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	material.billboard_keep_scale = true
	visual.material_override = material
	add_child(visual)
	_add_bounded(_transient, {"node": visual, "age_ms": 0, "lifetime_ms": IMPACT_LIFETIME_MS, "kind": "impact", "fade": true, "initial_alpha": 0.76}, MAX_TRANSIENT_EFFECTS)
	FrameProfiler.end(&"impact/particles")


func _add_flesh_puff(position: Vector3, normal: Vector3) -> void:
	FrameProfiler.begin(&"impact/particles")
	var mesh := QuadMesh.new()
	mesh.size = Vector2(0.14, 0.14)
	var visual := MeshInstance3D.new()
	visual.name = "FleshImpactApproximation"
	visual.mesh = mesh
	visual.position = position + normal * 0.012
	var material := _material(Color(0.55, 0.06, 0.04, 0.7), PRIVATE_BLOOD_TEXTURE)
	material.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	material.billboard_keep_scale = true
	visual.material_override = material
	add_child(visual)
	_add_bounded(_transient, {"node": visual, "age_ms": 0, "lifetime_ms": FLESH_LIFETIME_MS, "kind": "flesh", "fade": true, "initial_alpha": 0.7}, MAX_TRANSIENT_EFFECTS)
	FrameProfiler.end(&"impact/particles")


## CG_LaunchImpactParticle's non-flesh half (cg_sg_utils.c:709-840), without the BOUNCE_MEDIUM
## bounce (cg_localents.c:369-385), the surface tint or water's splash.
func _launch_impact_particles(position: Vector3, normal: Vector3, event: Dictionary, weapon_id: String) -> void:
	var surface_flags := int(event.get("surface_flags", 0))
	var normalized := weapon_id.to_lower()
	_emit_surface_impact_sound(surface_flags, position, normalized)
	FrameProfiler.begin(&"impact/particles")
	var material: Dictionary = Surface.impact_material(surface_flags)
	var weight := float(material["weight"])
	var count := int(material["particles"])
	if PARTICLE_COUNT_DIVISOR.has(normalized):
		count = int(float(count) / float(PARTICLE_COUNT_DIVISOR[normalized]))
	elif normalized == "knife":
		count = int(float(count) / float(PARTICLE_COUNT_DIVISOR["wp_knife"]))
	if normalized in ["wp_knife", "knife"]:
		weight *= 2.0
	if count <= 0:
		FrameProfiler.end(&"impact/particles")
		return
	# CG_AddFragment tests the distance every frame; the port tests it once, at the throw.
	if position.distance_to(_listener_for(position)) > PARTICLE_VISIBLE_UNITS / 32.0:
		_note("impact particles beyond 500 units are not thrown at all")
		FrameProfiler.end(&"impact/particles")
		return
	var name := str(material["name"])
	for index: int in count:
		var direction := normal
		for axis: int in 3:
			direction[axis] += float(_visual_random.randi_range(-10, 9)) / 10.0
		direction = direction.normalized() * (PARTICLE_DIR_FACTOR / weight)
		direction.y *= PARTICLE_UP_FACTOR if direction.y > 0.0 else PARTICLE_DOWN_FACTOR
		var visual := MeshInstance3D.new()
		visual.name = "SourceImpactParticle"
		visual.mesh = _particle_quad(name, float(material["radius"]))
		visual.position = position + normal * 0.012
		visual.material_override = _sprite_material(PARTICLE_TEXTURE_FORMAT % [name, _visual_random.randi_range(1, 3)])
		add_child(visual)
		_add_bounded(_particles, {"node": visual, "age_ms": 0,
			"lifetime_ms": int(float(PARTICLE_LIFETIME_MS) / weight) + _visual_random.randi_range(0, PARTICLE_LIFETIME_JITTER_MS - 1),
			"kind": "impact_particle", "origin": visual.position,
			"velocity": direction * (PARTICLE_SPEED_UNITS / 32.0)}, MAX_IMPACT_PARTICLES)
		_created["particles"] = int(_created["particles"]) + 1
	FrameProfiler.end(&"impact/particles")


## `refEntity.radius` is a radius in units, so the quad is twice it across.
func _particle_quad(material_name: String, radius_units: float) -> QuadMesh:
	if not _particle_quads.has(material_name):
		var quad := QuadMesh.new()
		quad.size = Vector2.ONE * (2.0 * radius_units / 32.0)
		_particle_quads[material_name] = quad
	return _particle_quads[material_name]


func _emit_surface_impact_sound(surface_flags: int, position: Vector3, normalized_weapon: String) -> void:
	FrameProfiler.begin(&"impact/sound")
	if SPREAD_IMPACT_SOUND_WEAPONS.has(normalized_weapon) and _visual_random.randi_range(0, 2) != 0:
		if latency_observer != null:
			latency_observer.call(&"impact_sound_skipped", &"spread_one_in_three")
		FrameProfiler.end(&"impact/sound")
		return
	var material := "default"
	for row: Dictionary in IMPACT_SOUND_MATERIALS:
		if surface_flags & int(row["flag"]):
			material = str(row["name"])
			break
	sound_requested.emit("sound/weapons/ric_%s%d.wav" % [material, _visual_random.randi_range(1, 3)], position)
	_created["sounds"] = int(_created["sounds"]) + 1
	FrameProfiler.end(&"impact/sound")


func _sprite_material(texture_path: String) -> StandardMaterial3D:
	var key := "sprite:" + texture_path
	if not _shared_materials.has(key):
		var material := _material(Color.WHITE, texture_path)
		material.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
		_shared_materials[key] = material
	return _shared_materials[key]


## An event with no flags (a client's, an exit face) takes "other", as a face matching no row does.
func _mark_texture(event: Dictionary) -> String:
	var material := Surface.material_name(int(event.get("surface_flags", 0)))
	if not MARK_MATERIALS.has(material):
		material = "other"
	return MARK_TEXTURE_FORMAT % [material, _visual_random.randi_range(1, 2)]


## `flat_fallback` false needs a real surface, which only the projecting view has.
func _add_mark(position: Vector3, normal: Vector3, texture_path: String = PRIVATE_MARK_TEXTURE, flat_fallback: bool = true) -> void:
	if not flat_fallback:
		return
	FrameProfiler.begin(&"impact/decal_node")
	var mesh := PlaneMesh.new()
	mesh.size = Vector2(6.0 / 32.0, 6.0 / 32.0)
	var visual := MeshInstance3D.new()
	visual.name = "WallImpactMark"
	visual.mesh = mesh
	visual.position = position + normal * 0.006
	visual.basis = _basis_with_y(normal)
	visual.material_override = _material(Color(0.16, 0.12, 0.08, 0.85), texture_path)
	visual.set_meta("impact_normal", normal)
	add_child(visual)
	_add_bounded(_marks, {"node": visual, "age_ms": 0, "lifetime_ms": _decal_lifetime(MARK_LIFETIME_MS), "kind": "mark"}, _decal_limit(MAX_MARKS))
	_created["marks"] = int(_created["marks"]) + 1
	FrameProfiler.count(&"impact marks")
	FrameProfiler.end(&"impact/decal_node")


func _emit_source_impact_sound(weapon_id: String, position: Vector3, flesh: bool = false) -> void:
	FrameProfiler.begin(&"impact/sound")
	var source_path := _source_impact_sound(weapon_id, position, flesh)
	if source_path.is_empty():
		if latency_observer != null:
			latency_observer.call(&"impact_sound_skipped", _ricochet_skip_reason(weapon_id))
		FrameProfiler.end(&"impact/sound")
		return
	sound_requested.emit(source_path, position)
	_created["sounds"] = int(_created["sounds"]) + 1
	FrameProfiler.end(&"impact/sound")


func _source_impact_sound(weapon_id: String, position: Vector3, flesh: bool = false) -> String:
	if weapon_id == "wp_molotov" or weapon_id == "molotov":
		return "sound/weapons/ric_glass%d.wav" % (_visual_random.randi_range(1, 3))
	var normalized := weapon_id.to_lower()
	if normalized in ["wp_knife", "knife"]:
		# cg_weapons.c:3541, cg_event.c:1609.
		return "sound/weapons/knife_hitflesh.wav" if flesh else "sound/weapons/knife_hitwall.wav"
	var firearm := ricochet_firearm(normalized)
	if firearm == null:
		return ""
	if firearm.id == "wp_gatling" and _visual_random.randi_range(0, 3) != 0:
		return ""
	if firearm.double_barrel and position.distance_to(_listener_for(position)) <= DOUBLE_BARREL_SOUND_DISTANCE:
		return ""
	return "sound/weapons/ric%d.wav" % _visual_random.randi_range(1, 6)


## The registry row of a gun whose bullet whines off a wall (`sfx_ric`, cg_weapons.c:3579-3581),
## else null. Takes either id.
static func ricochet_firearm(weapon_id: String) -> WeaponRegistry.Entry:
	var entry := WeaponCatalogue.entry_for(weapon_id)
	return entry if entry != null and RICOCHET_FAMILIES.has(entry.family) else null


## Why `_source_impact_sound` answered "". Reads no random: each weapon has one way to "".
func _ricochet_skip_reason(weapon_id: String) -> StringName:
	var firearm := ricochet_firearm(weapon_id.to_lower())
	if firearm != null and firearm.id == "wp_gatling":
		return &"gatling_one_in_four"
	if firearm != null and firearm.double_barrel:
		return &"double_barrel_near_listener"
	return &"no_ricochet_for_weapon"


func _material(color: Color, texture_path: String) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	if texture_path.begins_with("res://assets/_restricted_upstream/"):
		# Source bytes through the content resolver, never the import cache: a stale .import
		# sidecar would point a cold archive at a missing .ctex. A miss is cached as null.
		if not _private_textures.has(texture_path):
			FrameProfiler.begin(&"impact/texture_load")
			var texture: Texture2D = null
			var source := ContentImage.load_image(texture_path)
			if source != null and not source.is_empty():
				# `nopicmip` is not `nomipmaps`: the original mipmaps marks (tr_shader.c:640).
				source.generate_mipmaps()
				texture = ImageTexture.create_from_image(source)
			_private_textures[texture_path] = texture
			FrameProfiler.end(&"impact/texture_load")
		material.albedo_texture = _private_textures[texture_path]
	elif ResourceLoader.exists(texture_path):
		var texture := load(texture_path) as Texture2D
		if texture != null:
			material.albedo_texture = texture
	return material


## CG_LightForPoint (cg_sg_utils.c:660-680), then the original's own per-channel
## `sqrt(light/255)` (cg_weapons.c:3670-3678), without the per-surface tint.
func _mark_light(position: Vector3, normal: Vector3) -> Color:
	if light_grid == null or not is_instance_valid(light_grid):
		return Color.WHITE
	var light: Variant = light_grid.call("sample", position)
	if not light is Dictionary or not (light as Dictionary).has("ambient"):
		return Color.WHITE
	var sample: Dictionary = light
	var ambient: Color = sample["ambient"]
	var directed: Color = sample["directed"]
	var incoming: float = _safe_normal(normal).dot(sample["direction"] as Vector3)
	var lit := ambient
	if incoming > 0.0:
		lit = Color(minf(1.0, ambient.r + incoming * directed.r),
			minf(1.0, ambient.g + incoming * directed.g),
			minf(1.0, ambient.b + incoming * directed.b))
	return Color(sqrt(lit.r), sqrt(lit.g), sqrt(lit.b), 1.0)


func _basis_with_y(normal: Vector3) -> Basis:
	var y := _safe_normal(normal)
	var reference := Vector3.FORWARD if absf(y.dot(Vector3.FORWARD)) < 0.95 else Vector3.RIGHT
	var x := reference.cross(y).normalized()
	return Basis(x, y, x.cross(y).normalized())


func _camera_facing_segment_basis(direction: Vector3, midpoint: Vector3) -> Basis:
	var y := _safe_normal(direction)
	var camera := get_viewport().get_camera_3d() if get_viewport() != null else null
	if camera == null:
		return _basis_with_y(y)
	var to_camera := midpoint.direction_to(camera.global_position)
	var x := y.cross(to_camera)
	if x.length_squared() <= 0.000001:
		return _basis_with_y(y)
	x = x.normalized()
	return Basis(x, y, x.cross(y).normalized())


func _safe_normal(value: Variant) -> Vector3:
	if value is Vector3 and (value as Vector3).length_squared() > 0.000001:
		return (value as Vector3).normalized()
	return Vector3.UP


func _add_bounded(collection: Array[Dictionary], record: Dictionary, limit: int) -> void:
	collection.append(record)
	while limit > 0 and collection.size() > limit:
		_retire(collection, 0)


## 0 never expires.
func _decal_lifetime(base_ms: int) -> int:
	if decal_seconds <= 0.0:
		return 0
	return maxi(1, roundi(float(base_ms) * decal_seconds * 1000.0 / float(MARK_LIFETIME_MS)))


## Scaled, not used directly, so the 24:8 split of wall and burn marks holds. 0 is no limit.
func _decal_limit(base_limit: int) -> int:
	if decal_budget <= 0:
		return 0
	return maxi(1, roundi(float(base_limit) * float(decal_budget) / float(MAX_MARKS)))


func _advance_collection(collection: Array[Dictionary], elapsed_ms: int) -> void:
	for index: int in range(collection.size() - 1, -1, -1):
		var record: Dictionary = collection[index]
		record["age_ms"] = int(record["age_ms"]) + elapsed_ms
		collection[index] = record
		# Lifetime 0 is "until replaced": neither faded (the fade divides by it) nor aged out.
		var lifetime: int = int(record["lifetime_ms"])
		if lifetime <= 0:
			continue
		if bool(record.get("fade", false)):
			_fade_and_expand(record)
		if int(record["age_ms"]) >= lifetime:
			_retire(collection, index)


func _clear_collection(collection: Array[Dictionary]) -> void:
	for index: int in range(collection.size() - 1, -1, -1):
		_retire(collection, index)


func _listener_for(fallback: Vector3) -> Vector3:
	if _has_listener_position:
		return _listener_position
	var viewport := get_viewport()
	if viewport == null:
		return fallback
	var camera := viewport.get_camera_3d()
	return camera.global_position if camera != null else fallback


func _fade_and_expand(record: Dictionary) -> void:
	var node := record.get("node", null) as MeshInstance3D
	if node == null:
		return
	var progress := clampf(float(record["age_ms"]) / float(record["lifetime_ms"]), 0.0, 1.0)
	node.scale = Vector3.ONE * lerpf(1.0, float(record.get("scale_to", 1.8)), progress)
	var material := node.material_override as StandardMaterial3D
	if material != null:
		var color := material.albedo_color
		color.a = float(record.get("initial_alpha", 1.0)) * (1.0 - progress)
		material.albedo_color = color
		if str(record.get("kind", "")) == "shot_line":
			material.emission = Color(1.0, 0.08, 0.02) * (1.0 - progress)


func _note(note: String) -> void:
	if _diagnostics.has(note):
		return
	_diagnostics.append(note)
	if _diagnostics.size() > 24:
		_diagnostics.pop_front()


func _active_count(kind: String) -> int:
	var count := 0
	for record: Dictionary in _transient:
		if str(record.get("kind", "")) == kind:
			count += 1
	return count


func _retire(collection: Array[Dictionary], index: int) -> void:
	var node := collection[index].get("node", null) as Node
	if is_instance_valid(node):
		node.queue_free()
	collection.remove_at(index)
