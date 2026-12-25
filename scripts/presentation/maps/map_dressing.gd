# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/maps/map_load_extension.gd"
## The views a map load builds beside its geometry for a screen: the sky, the light grid that
## lights the models standing in the map, the map's own speakers, and the smoke its
## `func_smoke` brushes give off.
## The arena asks for them through `build_views` on the live and bundle paths alike, and
## frees what it keeps in its own slots. The smoke has no slot (`map_arena.gd` is a bake
## source), so it is kept in the arena's metadata and freed in `released`. None of it is
## in a bundle. Reads only the arena's public members.

const MapArena = preload("res://scripts/adapters/maps/map_arena.gd")
const MapBundleReader = preload("res://scripts/adapters/maps/map_bundle_reader.gd")
const MapLoadProfile = preload("res://scripts/adapters/maps/map_load_profile.gd")
const MapSky = preload("res://scripts/presentation/maps/map_sky.gd")
const MapMaterialsScript = preload("res://scripts/presentation/maps/map_materials.gd")
const InstalledMapMaterialsScript = preload("res://scripts/presentation/maps/installed_map_materials.gd")
const ContentServices = preload("res://scripts/adapters/content/content_services.gd")
const MapLightGrid = preload("res://scripts/adapters/maps/map_light_grid.gd")
const MapSpeakerBank = preload("res://scripts/presentation/maps/map_speaker_bank.gd")
const MapSpeakerRules = preload("res://scripts/domain/maps/map_speaker_rules.gd")
const MapModelLighting = preload("res://scripts/presentation/maps/map_model_lighting.gd")
const MapSmokeEmitters = preload("res://scripts/presentation/maps/map_smoke_emitters.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")

## Q3 surfaceFlags bit for a sky surface, as stored in the SG TEXFILE sidecar rows.
const SURF_SKY := 0x4
## The image of `wqfx/smoke` (scripts/wqfx.shader:39-53), which no map root carries: the pak's.
const SMOKE_IMAGE := "wqfx/smoke"
## Set (to anything) to build no smoke: a measurement's control arm.
const NO_SMOKE_ENV := DevSwitches.NO_SMOKE
## A level time in ms at which the smoke's first batch spawns, not at 0
## (`MapSmokeEmitters.origin_ms`).
const SMOKE_ORIGIN_ENV := DevSwitches.SMOKE_ORIGIN_MS
## Another throw of the dice for the sprites (`MapSmokeEmitters.seed_salt`).
const SMOKE_SALT_ENV := DevSwitches.SMOKE_SALT
## A dressing holds no state of its own.
const SMOKE_META := &"map_smoke"


## A bundle load builds the sky's resolver and the bundle reader's `resolver` from this
## script. Asked through `ContentServices.mode()`, which a process with no selection at all
## (the importer's map worker, no autoload) answers without error, unlike `resolver()`.
func material_bridge() -> Script:
	if ContentServices.mode() == ContentServices.MODE_INSTALLED:
		return InstalledMapMaterialsScript
	return MapMaterialsScript


func build_views(arena: RefCounted, parent: Node3D, wanted: ViewRequest) -> void:
	var map := arena as MapArena
	if wanted.sky and wanted.material_script != null:
		_build_sky(map, parent, wanted)
	if wanted.light_grid:
		_build_light_grid(map, parent)
	if wanted.speakers:
		_build_speakers(map, parent)
	if wanted.sky and not DevSwitches.flag(DevSwitches.NO_SMOKE):
		_build_smoke(map, parent)


func released(arena: RefCounted) -> void:
	if arena == null or not arena.has_meta(SMOKE_META):
		return
	var smoke: Variant = arena.get_meta(SMOKE_META)
	if smoke is Node and is_instance_valid(smoke):
		(smoke as Node).queue_free()
	arena.remove_meta(SMOKE_META)


func _build_sky(arena: MapArena, parent: Node3D, wanted: ViewRequest) -> void:
	arena.environment = WorldEnvironment.new()
	arena.environment.name = "MapEnvironment"
	arena.environment.environment = Environment.new()
	# The skybox images live in the original pak root, not the map's own roots.
	var sky_roots := wanted.roots.duplicate()
	if MapMaterialsScript.PAK_ROOT not in sky_roots:
		sky_roots.append(MapMaterialsScript.PAK_ROOT)
	var sky_materials: Object = wanted.material_script.new(sky_roots)
	# tr_shader.c ParseSkyParms loads the faces mipmapped and picmip-allowed like any world
	# texture, and the cloud stages go through ParseStage the same way.
	if wanted.original_textures:
		sky_materials.set("picmip", MapArena.ORIGINAL_PICMIP)
		sky_materials.set("texture_filter", MapArena.ORIGINAL_TEXTURE_FILTER)
	arena.sky_shader = MapSky.resolve(sky_materials, _sky_shader_candidates(arena))
	arena.sky_status = MapSky.configure(arena.environment.environment, sky_materials, arena.sky_shader)
	if not arena.sky_status.is_empty():
		push_warning("map_arena_sky %s: %s" % [arena.map_id, arena.sky_status])
	arena.environment.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	arena.environment.environment.ambient_light_energy = 0.0
	if arena.geometry != null:
		var source := preload("res://scripts/presentation/maps/weapon_sun.gd").new(
			arena.geometry, str(arena.map_metadata.get("bsp_sha256", "")), arena.world_bounds)
		arena.environment.environment.set_meta(&"weapon_sun", source)
	parent.add_child(arena.environment)


## The scene has no lights and no ambient, right for the lightmapped world; the original
## lights models from the map's light grid instead.
func _build_light_grid(arena: MapArena, parent: Node3D) -> void:
	var grid: RefCounted = MapLightGrid.new()
	arena.light_grid_status = str(grid.call("load_bsp", str(arena.map_metadata.get("bsp_path", "")), MapLoadProfile.SOURCE_UNITS_PER_METRE))
	if not arena.light_grid_status.is_empty():
		push_warning("map_arena light grid %s: %s" % [arena.map_id, arena.light_grid_status])
	arena.model_lighting = MapModelLighting.new()
	arena.model_lighting.name = "MapModelLighting"
	arena.model_lighting.set("grid", grid)
	parent.add_child(arena.model_lighting)


## Under `parent`, never `geometry`: the bundle tool packs `geometry`, a `PackedScene`
## drops a scripted node's plain `var`s, and this node is nothing but plain `var`s,
## a live `RandomNumberGenerator` among them.
func _build_speakers(arena: MapArena, parent: Node3D) -> void:
	var records: Variant = arena.reader.get("entity_records")
	if not records is Array:
		return
	var classified := MapSpeakerRules.from_entity_records(records as Array)
	if classified.is_empty():
		return
	arena.speakers = MapSpeakerBank.new()
	arena.speakers.name = "MapSpeakers"
	parent.add_child(arena.speakers)
	arena.speaker_summary = arena.speakers.call("configure", classified, MapLoadProfile.SOURCE_UNITS_PER_METRE) as Dictionary


## Under `parent` for the same reason as the speakers; only the source boxes are baked.
## The boxes come from a bundle's baked smoke bounds, else from the reader's `models` or the
## `.smoke` sidecar; a map with neither draws no smoke and warns.
func _build_smoke(arena: MapArena, parent: Node3D) -> void:
	var records: Variant = arena.reader.get("entity_records")
	if not records is Array:
		return
	var wanted := MapSmokeEmitters.smoke_models(records as Array)
	if wanted.is_empty():
		return
	var bounds: Dictionary = (arena.reader as MapBundleReader).smoke_model_bounds if arena.reader is MapBundleReader else {}
	if bounds.is_empty():
		bounds = MapSmokeEmitters.model_bounds(arena.reader.get("models"), MapSmokeEmitters.SIDECAR_DIRECTORY, arena.map_id, wanted)
	var emitters := MapSmokeEmitters.emitters_from_records(records as Array, bounds)
	if emitters.is_empty():
		push_warning("map_arena_smoke %s: no model box for %d func_smoke model(s)" % [arena.map_id, wanted.size()])
		return
	var resolver: Variant = arena.reader.get("resolver")
	var texture: Texture2D = null
	if resolver is Object and (resolver as Object).has_method("texture_for_stage_or_pak"):
		# cg_main.c:1645 registers "wqfx/smoke.tga"; the shader's stage names the same image.
		texture = (resolver as Object).call("texture_for_stage_or_pak", SMOKE_IMAGE) as Texture2D
	if texture == null:
		push_warning("map_arena_smoke %s: wqfx/smoke did not resolve" % arena.map_id)
		return
	var smoke := MapSmokeEmitters.new()
	smoke.name = "MapSmoke"
	smoke.unit_scale = MapLoadProfile.SOURCE_UNITS_PER_METRE
	smoke.smoke_texture = texture
	if DevSwitches.is_set(DevSwitches.SMOKE_SALT):
		smoke.seed_salt = DevSwitches.integer(DevSwitches.SMOKE_SALT, smoke.seed_salt)
	if DevSwitches.is_set(DevSwitches.SMOKE_ORIGIN_MS):
		smoke.origin_ms = DevSwitches.number(DevSwitches.SMOKE_ORIGIN_MS, smoke.origin_ms)
	var chosen_filter: Variant = (resolver as Object).get("texture_filter")
	if chosen_filter != null and not str(chosen_filter).is_empty():
		smoke.texture_filter = str(chosen_filter)
	parent.add_child(smoke)
	for emitter: Dictionary in emitters:
		smoke.add_emitter(emitter)
	arena.set_meta(SMOKE_META, smoke)


## Shader names the map marks as sky, in table order, then the remaining names: a
## declaration outside the sky-flagged rows is tried only after every flagged one.
func _sky_shader_candidates(arena: MapArena) -> PackedStringArray:
	var flagged := PackedStringArray()
	var remaining := PackedStringArray()
	var textures: Variant = arena.reader.get("textures")
	if not textures is Array:
		return flagged
	for texture: Variant in textures as Array:
		if texture == null:
			continue
		var name := str(texture.get("name"))
		if name.is_empty():
			continue
		if int(texture.get("flags")) & SURF_SKY != 0:
			flagged.append(name)
		else:
			remaining.append(name)
	flagged.append_array(remaining)
	return flagged
