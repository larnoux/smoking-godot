# SPDX-License-Identifier: GPL-2.0-or-later
# Presentation-only adaptation of Smokin' Guns 1.1, commit
# 633725a6276cf2ab1be878d37fde0c953e79668a: scripts/wqfx.shader
# (wqfx/fire, wqfx/matchfire, wqfx/sparks, wqfx/whiskey_1..6 and
# wqfx/whiskey_mrk_1..3), scripts/gfx.shader (gfx/damage/burn_med_mrk) and
# cgame/cg_localents.c (CG_CreateFire 416-462, CG_AddFragment 510-555 and
# 720-783).
# Private source textures are read through the content resolver (the ignored restricted
# lane in a checkout, the installed store otherwise).
extends Node3D
## Bounded, caller-clocked presentation for a lit Molotov wick, drop, or pool, and
## for a lit dynamite's tag_sparks sprite (kind "sparks"). It owns no gameplay
## lifetime, physics or ignition rule.
##
## A pool is the client's side of a landed drop, on its own clock as in the source:
## a burning drop is a wqfx/fire sprite over a burn mark, an unlit one a whiskey mark.
## A pool set alight later (EV_WHISKEY_BURNS) gets the fire and burn mark then. The
## draws use the pool's own `seed_pool` generator; `is_finished` can come after the
## server's pool has gone.

const PAK_ROOT := "res://assets/_restricted_upstream/sg_pak0"
const FIRE_FRAME_COUNT := 8
const FIRE_FRAME_MS := 100 # wqfx/fire's and wqfx/matchfire's `animMap 10`.
const SPARKS_FRAME_MS := 50 # wqfx/sparks' `animMap 20`.
const ANIMATION_MATCHFIRE := "matchfire"
const ANIMATION_SPARKS := "sparks"
const ANIMATION_FIRE := "fire"
## CG_Missile's lit-dynamite sprite: RT_SPRITE radius 20 legacy units.
const MISSILE_SPARKS_RADIUS := 20.0
const WHISKEY_FRAME_COUNT := 6
const MAX_MESHES := 5
const BurnMark = preload("res://scripts/presentation/weapons/burn_mark_material.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const POOL_FIRE_RADIUS_MIN := 25
const POOL_FIRE_RADIUS_SPREAD := 16
const POOL_FIRE_BURN_MS := 15000 # WHISKEY_BURNTIME
const POOL_FIRE_EXTRA_MS := 5000
const POOL_FIRE_GROW_MS := 250
const POOL_FIRE_SHRINK_MS := 5000
const POOL_FIRE_SINK_UNITS := 5.0
const POOL_BURN_MARK_MIN := 25
const POOL_BURN_MARK_SPREAD := 8
const POOL_WHISKEY_MARK_MIN := 12
const POOL_WHISKEY_MARK_SPREAD := 3
const POOL_MARK_MS := 60000 # WHISKEY_SICKERTIME
## The whiskey mark's vertex colour: CG_AddFragment's light factor * 0.6, full light.
const WHISKEY_MARK_TINT := 0.6
const BURN_MARK_FILE := "gfx/damage/burn_med_mrk.jpg"
static var _texture_cache: Dictionary = {}

const _FIRE_FILES = [
	"wqfx/fire1.jpg", "wqfx/fire2.jpg", "wqfx/fire3.jpg", "wqfx/fire4.jpg",
	"wqfx/fire5.jpg", "wqfx/fire6.jpg", "wqfx/fire7.jpg", "wqfx/fire8.jpg",
]
const _MATCH_FIRE_FILES = [
	"wqfx/dynfire00.jpg", "wqfx/dynfire01.jpg", "wqfx/dynfire02.jpg", "wqfx/dynfire03.jpg",
	"wqfx/dynfire04.jpg", "wqfx/dynfire05.jpg", "wqfx/dynfire06.jpg", "wqfx/dynfire07.jpg",
]
const _SPARKS_FILES = [
	"wqfx/sparks00.jpg", "wqfx/sparks01.jpg", "wqfx/sparks02.jpg", "wqfx/sparks03.jpg",
	"wqfx/sparks04.jpg", "wqfx/sparks05.jpg", "wqfx/sparks06.jpg", "wqfx/sparks07.jpg",
]
const _WHISKEY_FILES = [
	"wqfx/whiskey_1.tga", "wqfx/whiskey_2.tga", "wqfx/whiskey_3.tga",
	"wqfx/whiskey_4.tga", "wqfx/whiskey_5.tga", "wqfx/whiskey_6.tga",
]

var _kind := "wick"
var _lit := false
var _elapsed_ms := 0
var _fire_textures: Array[Texture2D] = []
var _match_fire_textures: Array[Texture2D] = []
var _sparks_textures: Array[Texture2D] = []
var _whiskey_drop_textures: Array[Texture2D] = []
var _whiskey_mark_textures: Array[Texture2D] = []
var _burn_mark_texture: Texture2D
var _pool_random := RandomNumberGenerator.new()
var _pool_started := false
var _fire_active := false
var _fire_age_ms := 0
var _fire_end_ms := 0
var _fire_radius := 0.0
var _pool_marks: Array[Dictionary] = []
var _fire_cards: Array[MeshInstance3D] = []
var _owned_fire_cards: Array[MeshInstance3D] = []
var _authored_surfaces: Array[Dictionary] = []
var _pool_mark: MeshInstance3D
var _notes: Array[String] = []
var _loaded_paths: Array[String] = []
var _missing_paths: Array[String] = []


func _ready() -> void:
	# A caller may configure the helper before adding it to the tree; keep those visuals.
	if _visuals_empty():
		_rebuild()


func configure(kind: String) -> void:
	var normalized := kind.to_lower().strip_edges()
	if normalized not in ["wick", "drop", "pool", "sparks"]:
		normalized = "wick"
		_note("unknown kind '%s'; using wick" % kind)
	if normalized == _kind and not _visuals_empty():
		return
	_kind = normalized
	_elapsed_ms = 0
	_rebuild()


func set_lit(lit: bool) -> void:
	var was_lit := _lit
	_lit = lit
	if _kind == "pool":
		if not _pool_started:
			_pool_started = true
			if lit:
				_start_fire()
			else:
				_add_pool_mark(false)
		elif lit and not was_lit:
			_start_fire()
	_apply_visibility()
	if _kind == "pool":
		_apply_frame()


func seed_pool(seed: int) -> void:
	_pool_random.seed = seed


## Whether a pool's fire has burnt out and its marks have gone.
func is_finished() -> bool:
	return _kind == "pool" and _pool_started and not _fire_active and _pool_marks.is_empty()


func is_fire_active() -> bool:
	return _fire_active


func bind_authored_surfaces(mesh: MeshInstance3D, indices: Array[int]) -> void:
	## The model node stays the caller's, so the bottle shows while unlit; the flame
	## follows set_lit.
	var animations: Dictionary = {}
	for index: int in indices:
		animations[index] = ANIMATION_MATCHFIRE
	bind_authored_animations(mesh, animations, true)


func bind_authored_animations(mesh: MeshInstance3D, animations: Dictionary, lit_gated: bool) -> void:
	## `surface index -> animation`, as the source's two-stage additive animMap. With
	## `lit_gated` false the surfaces always draw: the original renders v_dynamite's
	## sparks and matchfire unconditionally, and its frames collapse them while unused.
	if _kind != "wick":
		_note("authored surfaces are intended for wick")
	_remove_owned_fire_cards()
	_fire_cards.clear()
	_authored_surfaces.clear()
	if mesh == null or not is_instance_valid(mesh) or mesh.mesh == null:
		_note("authored mesh unavailable")
		return
	for key: Variant in animations:
		var index := int(key)
		var animation := str(animations[key])
		if index < 0 or index >= mesh.mesh.get_surface_count():
			_note("authored surface %d unavailable" % index)
			continue
		if animation not in [ANIMATION_MATCHFIRE, ANIMATION_SPARKS]:
			_note("unknown authored animation '%s'" % animation)
			continue
		var material := _animated_material(_animation_textures(animation), _animation_frame_ms(animation), true)
		mesh.set_surface_override_material(index, material)
		_authored_surfaces.append({"material": material, "animation": animation, "lit_gated": lit_gated, "surface": index})
	_apply_visibility()
	_apply_frame()


func advance_visual(elapsed_ms: int) -> void:
	if elapsed_ms <= 0:
		return
	_elapsed_ms += elapsed_ms
	if _kind == "pool":
		_advance_pool(elapsed_ms)
	_apply_frame()


func diagnostics() -> Dictionary:
	return {
		"kind": _kind,
		"lit": _lit,
		"elapsed_ms": _elapsed_ms,
		"frame": _frame_index_at(SPARKS_FRAME_MS) if _kind == "sparks" else _frame_index(),
		"mesh_count": _mesh_count(),
		"max_meshes": MAX_MESHES,
		"fire_frame_count": _fire_textures.size(),
		"whiskey_frame_count": _whiskey_drop_textures.size(),
		"authored_surface_count": _authored_surfaces.size(),
		"authored_frames": _authored_frames(),
		"sparks_frame_count": _sparks_textures.size(),
		"loaded_paths": _loaded_paths.duplicate(),
		"missing_paths": _missing_paths.duplicate(),
		"notes": _notes.duplicate(),
		"fire_active": _fire_active,
		"fire_radius": _fire_radius,
		"fire_age_ms": _fire_age_ms,
		"fire_end_ms": _fire_end_ms,
		"pool_marks": _pool_marks.map(func(record: Dictionary) -> Dictionary: return {"name": str((record.node as Node).name), "radius": float(record.radius), "age_ms": int(record.age_ms)}),
	}


func _rebuild() -> void:
	_clear_visuals()
	_load_textures_once()
	if _kind == "pool":
		# CG_AddFragment's RT_SPRITE, centred on the landing point: the floor hides
		# its lower half.
		_pool_started = false
		_fire_active = false
		_add_fire_card("PoolFire", Vector3.ZERO, Vector2.ONE, 0.0, ANIMATION_FIRE)
	elif _kind == "drop":
		_add_drop_mark()
		_add_fire_card("DropFire", Vector3(0.0, 0.15, 0.0), Vector2(0.18, 0.28), 0.0, ANIMATION_FIRE)
	elif _kind == "sparks":
		# CG_Missile: wqfx/sparks RT_SPRITE of radius 20 on e_dynamite's tag_sparks.
		var side := MISSILE_SPARKS_RADIUS * 2.0 / 32.0
		_add_fire_card("SparksFire", Vector3.ZERO, Vector2(side, side), 0.0, ANIMATION_SPARKS)
	else:
		# `tag_fire` uses a source radius of 2: a 4/32 m square centred on the tag.
		_add_fire_card("WickFire", Vector3.ZERO, Vector2(4.0 / 32.0, 4.0 / 32.0), 0.0, ANIMATION_MATCHFIRE)
	_apply_visibility()
	_apply_frame()


func _load_textures_once() -> void:
	if _fire_textures.is_empty() and _match_fire_textures.is_empty() and _sparks_textures.is_empty() and _loaded_paths.is_empty() and _missing_paths.is_empty():
		for relative: String in _FIRE_FILES:
			var texture := _load_private_texture(relative)
			if texture != null:
				_fire_textures.append(texture)
		for relative: String in _MATCH_FIRE_FILES:
			var match_texture := _load_private_texture(relative)
			if match_texture != null:
				_match_fire_textures.append(match_texture)
		for relative: String in _SPARKS_FILES:
			var sparks_texture := _load_private_texture(relative)
			if sparks_texture != null:
				_sparks_textures.append(sparks_texture)
		for relative: String in _WHISKEY_FILES:
			var texture := _load_private_texture(relative)
			if texture != null:
				_whiskey_drop_textures.append(texture)
		for index: int in 3:
			var mark_texture := _load_private_texture("wqfx/whiskey_mrk_%d.tga" % (index + 1))
			if mark_texture != null:
				_whiskey_mark_textures.append(mark_texture)
		_burn_mark_texture = _load_private_texture(BURN_MARK_FILE)


func _load_private_texture(relative: String) -> Texture2D:
	var source_path := PAK_ROOT.path_join(relative)
	if _texture_cache.has(source_path):
		_loaded_paths.append(source_path)
		return _texture_cache[source_path]
	# A fresh Image, not a shared cached texture: the processing below edits it.
	var image := ContentImage.load_image(source_path)
	if image == null or image.is_empty():
		_missing_paths.append(source_path)
		return null
	if relative.begins_with("wqfx/dynfire") or relative.begins_with("wqfx/sparks"):
		# The additive JPGs' opaque black would composite as a black rectangle in the
		# transparent weapon viewport; RGB / coverage keeps the additive contribution.
		unpremultiply_coverage(image)
	elif relative.begins_with("wqfx/whiskey_mrk_"):
		# Source marks are clipped decals; this flat stand-in softens its edge instead.
		fade_edges(image)
	_loaded_paths.append(source_path)
	var texture := ImageTexture.create_from_image(image)
	_texture_cache[source_path] = texture
	return texture


static func unpremultiply_coverage(image: Image) -> void:
	image.convert(Image.FORMAT_RGBA8)
	var data := image.get_data()
	for at: int in range(0, image.get_width() * image.get_height() * 4, 4):
		var color := _texel(data, at)
		var coverage := maxf(color.r, maxf(color.g, color.b))
		_store_texel(data, at, Color(color.r / coverage, color.g / coverage, color.b / coverage, coverage) if coverage > 0.001 else Color.TRANSPARENT)
	image.set_data(image.get_width(), image.get_height(), image.has_mipmaps(), Image.FORMAT_RGBA8, data)


static func fade_edges(image: Image) -> void:
	image.convert(Image.FORMAT_RGBA8)
	var width := image.get_width()
	var height := image.get_height()
	var data := image.get_data()
	for y: int in height:
		for x: int in width:
			var at := (y * width + x) * 4
			var color := _texel(data, at)
			var edge := minf(minf(float(x), float(width - 1 - x)) / (width * 0.08), minf(float(y), float(height - 1 - y)) / (height * 0.08))
			color.a *= clampf(edge, 0.0, 1.0)
			_store_texel(data, at, color)
	image.set_data(width, height, image.has_mipmaps(), Image.FORMAT_RGBA8, data)


# Image.set_pixel's float-to-byte step differs between engine releases: truncate here.
static func _texel(data: PackedByteArray, at: int) -> Color:
	return Color(data[at] / 255.0, data[at + 1] / 255.0, data[at + 2] / 255.0, data[at + 3] / 255.0)


static func _store_texel(data: PackedByteArray, at: int, color: Color) -> void:
	data[at] = int(clampf(color.r * 255.0, 0.0, 255.0))
	data[at + 1] = int(clampf(color.g * 255.0, 0.0, 255.0))
	data[at + 2] = int(clampf(color.b * 255.0, 0.0, 255.0))
	data[at + 3] = int(clampf(color.a * 255.0, 0.0, 255.0))


## CG_CreateFire.
func _start_fire() -> void:
	_fire_active = true
	_fire_age_ms = 0
	_fire_end_ms = POOL_FIRE_BURN_MS + _pool_random.randi_range(0, POOL_FIRE_EXTRA_MS - 1)
	_fire_radius = float(POOL_FIRE_RADIUS_MIN + _pool_random.randi_range(0, POOL_FIRE_RADIUS_SPREAD - 1))
	_add_pool_mark(true)
	_apply_pool_fire()


## A flat stand-in for CG_ImpactMark under the pool: the burn mark or one of three
## whiskey marks, turned at random.
func _add_pool_mark(burn: bool) -> void:
	var texture: Texture2D = _burn_mark_texture
	var radius: float
	if burn:
		radius = float(POOL_BURN_MARK_MIN + _pool_random.randi_range(0, POOL_BURN_MARK_SPREAD - 1))
	else:
		texture = _whiskey_mark_textures[_pool_random.randi_range(0, _whiskey_mark_textures.size() - 1)] if not _whiskey_mark_textures.is_empty() else null
		radius = float(POOL_WHISKEY_MARK_MIN + _pool_random.randi_range(0, POOL_WHISKEY_MARK_SPREAD - 1))
	var turn := _pool_random.randf() * TAU
	if texture == null:
		_note("%s mark texture unavailable; mark skipped" % ("burn" if burn else "whiskey"))
		return
	if _mesh_count() >= MAX_MESHES:
		_note("mesh limit reached")
		return
	var mark := MeshInstance3D.new()
	mark.name = "PoolBurnMark" if burn else "WhiskeyPoolMark"
	mark.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mesh := PlaneMesh.new()
	mesh.size = Vector2.ONE * (2.0 * radius / 32.0)
	mark.mesh = mesh
	# The later mark draws over the earlier one, as the source's mark list does.
	mark.position.y = 0.004 + 0.002 * _pool_marks.size()
	mark.rotation.y = turn
	mark.material_override = BurnMark.make(texture) if burn else _pool_material(texture)
	add_child(mark)
	_pool_marks.append({"node": mark, "age_ms": 0, "lifetime_ms": POOL_MARK_MS, "radius": radius})


func _advance_pool(elapsed_ms: int) -> void:
	if _fire_active:
		_fire_age_ms += elapsed_ms
		if _fire_age_ms >= _fire_end_ms:
			_fire_active = false
		_apply_pool_fire()
	for index: int in range(_pool_marks.size() - 1, -1, -1):
		var record: Dictionary = _pool_marks[index]
		record.age_ms = int(record.age_ms) + elapsed_ms
		if int(record.age_ms) >= int(record.lifetime_ms):
			var node := record.node as Node
			if is_instance_valid(node):
				remove_child(node)
				node.queue_free()
			_pool_marks.remove_at(index)


## CG_AddFragment: sqrt(t/250) of the radius over the first 250 ms, rising from
## 5 units down; sqrt(t/5000) over the last 5 s, sinking 5 units.
func _apply_pool_fire() -> void:
	var card := get_node_or_null("PoolFire") as MeshInstance3D
	if card == null:
		return
	var radius := _fire_radius
	var sink := 0.0
	if _fire_age_ms < POOL_FIRE_GROW_MS:
		var t := float(_fire_age_ms)
		radius = sqrt(t / POOL_FIRE_GROW_MS) * _fire_radius
		sink = sqrt((POOL_FIRE_GROW_MS - t) / POOL_FIRE_GROW_MS) * POOL_FIRE_SINK_UNITS
	elif _fire_end_ms - _fire_age_ms <= POOL_FIRE_SHRINK_MS:
		var left := float(maxi(0, _fire_end_ms - _fire_age_ms))
		radius = sqrt(left / POOL_FIRE_SHRINK_MS) * _fire_radius
		sink = sqrt((POOL_FIRE_SHRINK_MS - left) / POOL_FIRE_SHRINK_MS) * POOL_FIRE_SINK_UNITS
	card.scale = Vector3.ONE * maxf(0.0001, 2.0 * radius / 32.0)
	card.position = Vector3.DOWN * (sink / 32.0)
	card.visible = _fire_active and not _fire_textures.is_empty()


func _add_drop_mark() -> void:
	var drop := MeshInstance3D.new()
	drop.name = "WhiskeyDrop"
	drop.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mesh := QuadMesh.new()
	mesh.size = Vector2(0.12, 0.12)
	drop.mesh = mesh
	drop.material_override = _drop_material()
	add_child(drop)
	_pool_mark = drop


func _add_fire_card(label: String, offset: Vector3, size: Vector2, yaw: float, animation: String) -> void:
	if _mesh_count() >= MAX_MESHES:
		_note("mesh limit reached")
		return
	var card := MeshInstance3D.new()
	card.name = label
	card.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mesh := QuadMesh.new()
	mesh.size = size
	card.mesh = mesh
	card.position = offset
	card.rotation.y = yaw
	card.set_meta("animation", animation)
	card.material_override = _animated_material(_animation_textures(animation), _animation_frame_ms(animation), false)
	add_child(card)
	_fire_cards.append(card)
	_owned_fire_cards.append(card)


func _pool_material(texture: Texture2D) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	# wqfx/whiskey_mrk_N: alpha blend, `rgbGen vertex`, the vertex colour being
	# the landing's light factor * 0.6.
	material.albedo_color = Color(WHISKEY_MARK_TINT, WHISKEY_MARK_TINT, WHISKEY_MARK_TINT, 1.0)
	material.albedo_texture = texture
	return material


func _drop_material() -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	material.albedo_color = Color(1.0, 1.0, 1.0, 0.62)
	if not _whiskey_drop_textures.is_empty():
		material.albedo_texture = _whiskey_drop_textures[0]
	else:
		_note("whiskey drop texture unavailable; transparent fallback")
	return material


func _animated_material(textures: Array[Texture2D], frame_ms: int, authored_surface: bool) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.billboard_mode = BaseMaterial3D.BILLBOARD_DISABLED if authored_surface else BaseMaterial3D.BILLBOARD_ENABLED
	material.billboard_keep_scale = true
	material.blend_mode = BaseMaterial3D.BLEND_MODE_ADD # Source uses GL_ONE GL_ONE.
	material.albedo_color = Color(1.0, 1.0, 1.0, 1.0)
	if not textures.is_empty():
		material.albedo_texture = textures[_frame_index_at(frame_ms) % textures.size()]
		# wqfx.shader cross-fades to the next frame at the animMap rate; a second
		# additive pass does it here without a global clock.
		var next_pass := StandardMaterial3D.new()
		next_pass.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		next_pass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		next_pass.cull_mode = BaseMaterial3D.CULL_DISABLED
		next_pass.billboard_mode = BaseMaterial3D.BILLBOARD_DISABLED if authored_surface else BaseMaterial3D.BILLBOARD_ENABLED
		next_pass.billboard_keep_scale = true
		next_pass.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		next_pass.albedo_color = Color(1.0, 1.0, 1.0, 0.0)
		next_pass.albedo_texture = textures[(_frame_index_at(frame_ms) + 1) % textures.size()]
		material.next_pass = next_pass
	else:
		_note("fire texture unavailable; additive color fallback")
	return material


func _apply_visibility() -> void:
	for card: MeshInstance3D in _fire_cards:
		var animation := str(card.get_meta("animation", ANIMATION_FIRE))
		var textures_available := not _animation_textures(animation).is_empty()
		card.visible = (_fire_active if _kind == "pool" else _lit) and textures_available
		if not textures_available:
			_note("fire texture unavailable; flame hidden")
		_apply_fire_weights(card.material_override as StandardMaterial3D, textures_available, _animation_frame_ms(animation))
	for record: Dictionary in _authored_surfaces:
		_apply_authored_weights(record)
	if _pool_mark != null:
		var mark_available := not _whiskey_drop_textures.is_empty()
		_pool_mark.visible = _kind == "drop" and mark_available
		if not mark_available:
			_note("whiskey texture unavailable; mark hidden")


func _apply_frame() -> void:
	for card: MeshInstance3D in _fire_cards:
		var material := card.material_override as StandardMaterial3D
		if material == null:
			continue
		var animation := str(card.get_meta("animation", ANIMATION_FIRE))
		var textures := _animation_textures(animation)
		if textures.is_empty():
			continue
		var frame := _frame_index_at(_animation_frame_ms(animation))
		material.albedo_texture = textures[frame % textures.size()]
		var next_pass := material.next_pass as StandardMaterial3D
		if next_pass != null:
			next_pass.albedo_texture = textures[(frame + 1) % textures.size()]
		_apply_fire_weights(material, true, _animation_frame_ms(animation))
	for record: Dictionary in _authored_surfaces:
		var material := record.get("material", null) as StandardMaterial3D
		var animation := str(record.get("animation", ANIMATION_MATCHFIRE))
		var textures := _animation_textures(animation)
		if material == null or textures.is_empty():
			continue
		var frame := _frame_index_at(_animation_frame_ms(animation))
		material.albedo_texture = textures[frame % textures.size()]
		var next_pass := material.next_pass as StandardMaterial3D
		if next_pass != null:
			next_pass.albedo_texture = textures[(frame + 1) % textures.size()]
		_apply_authored_weights(record)


func _apply_authored_weights(record: Dictionary) -> void:
	var animation := str(record.get("animation", ANIMATION_MATCHFIRE))
	var always_on := not bool(record.get("lit_gated", true))
	_apply_fire_weights(record.get("material", null) as StandardMaterial3D, not _animation_textures(animation).is_empty(), _animation_frame_ms(animation), always_on)


func _apply_fire_weights(material: StandardMaterial3D, texture_available: bool = true, frame_ms: int = FIRE_FRAME_MS, always_on: bool = false) -> void:
	if material == null:
		return
	# inverseSawtooth plus sawtooth at the animMap rate: the two passes sum to one.
	var phase := float(posmod(_elapsed_ms, frame_ms)) / float(frame_ms)
	var intensity := 1.0 if (_lit or always_on) and texture_available else 0.0
	material.albedo_color.a = (1.0 - phase) * intensity
	var next_pass := material.next_pass as StandardMaterial3D
	if next_pass != null:
		next_pass.albedo_color.a = phase * intensity


func _frame_index() -> int:
	return _frame_index_at(FIRE_FRAME_MS)


func _frame_index_at(frame_ms: int) -> int:
	return _elapsed_ms / frame_ms % FIRE_FRAME_COUNT


func _animation_textures(animation: String) -> Array[Texture2D]:
	if animation == ANIMATION_SPARKS:
		return _sparks_textures
	return _fire_textures if animation == ANIMATION_FIRE else _match_fire_textures


func _animation_frame_ms(animation: String) -> int:
	return SPARKS_FRAME_MS if animation == ANIMATION_SPARKS else FIRE_FRAME_MS


func _authored_frames() -> Dictionary:
	var frames: Dictionary = {}
	for record: Dictionary in _authored_surfaces:
		frames[int(record.get("surface", -1))] = _frame_index_at(_animation_frame_ms(str(record.get("animation", ANIMATION_MATCHFIRE))))
	return frames


func _mesh_count() -> int:
	return _fire_cards.size() + (1 if _pool_mark != null else 0) + _pool_marks.size()


func _visuals_empty() -> bool:
	return _fire_cards.is_empty() and _pool_mark == null and _authored_surfaces.is_empty() and _pool_marks.is_empty()


func _clear_visuals() -> void:
	_remove_owned_fire_cards()
	if _pool_mark != null and is_instance_valid(_pool_mark):
		remove_child(_pool_mark)
		_pool_mark.queue_free()
	for record: Dictionary in _pool_marks:
		var node := record.node as Node
		if is_instance_valid(node):
			remove_child(node)
			node.queue_free()
	_pool_marks.clear()
	_fire_active = false
	_fire_cards.clear()
	_authored_surfaces.clear()
	_pool_mark = null


func _remove_owned_fire_cards() -> void:
	for card: MeshInstance3D in _owned_fire_cards:
		if is_instance_valid(card):
			remove_child(card)
			card.queue_free()
	_owned_fire_cards.clear()


func _note(message: String) -> void:
	if not _notes.has(message):
		_notes.append(message)
