# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived breakable destruction effect: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/cgame/cg_sg_utils.c:104-160
# (`CG_LaunchParticle`), 218-350 (`CG_LaunchGlass`), 352-508 (`CG_LaunchDefault`),
# 510-539 (`CG_LaunchFuncBreakable`); code/cgame/cg_localents.c:365-390
# (`CG_ReflectVelocity`) and 560-700 (`CG_AddFragment`);
# code/game/bg_misc.c:2601-2617 (`TR_GRAVITY` and `TR_GRAVITY_LOW2`);
# code/game/g_mover.c:1433-1470 (`func_breakable_die`).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later.
extends Node3D
## Debris for an already-authoritative break. Its randomness is its own generator, so presenting
## a break cannot perturb replay state.

signal sound_requested(source_path: String, position: Vector3)

const Body = preload("res://scripts/adapters/maps/map_entity_body.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")
const TransparentStages = preload("res://scripts/presentation/maps/map_transparent_stages.gd")
const MapMaterialsScript = preload("res://scripts/presentation/maps/map_materials.gd")
const ContentCatalogue = preload("res://scripts/adapters/content/content_catalogue.gd")

const GIB_SOURCE_PREFIX := "pkg:smokinguns/sg_pak0.pk3::models/gibs/"

## `CG_LaunchFuncBreakable` routes these to the pane grid and everything else to the default scatter.
const PANE_MATERIALS: Array[String] = ["glass", "cloth", "metal"]

## From `cg_main.c:1650-1680` and the gib shaders in `wqfx.shader`.
const GIB_SETS := {
	"glass": {"prefix": "glassgib", "count": 9, "shader": "glass"},
	"cloth": {"prefix": "papergib", "count": 5, "shader": "paper"},
	"metal": {"prefix": "glassgib", "count": 9, "shader": "metal"},
	"wood": {"prefix": "woodgib", "count": 3, "shader": "wood"},
	"stone": {"prefix": "dirtgib", "count": 3, "shader": "stone"},
	"dirt": {"prefix": "dirtgib", "count": 3, "shader": "dirt"},
}
const DEFAULT_SET := "dirt"

## `CG_LaunchGlass`: NUM_GIBS shards per cell at quad 40, five larger for cloth.
const GIB_COUNT := 9
const CLOTH_GIB_COUNT := 5
const QUAD_SIZE := 40.0
const CLOTH_QUAD_SIZE := 60.0
## `CG_LaunchDefault`: one fragment per four source units of the long axis.
const DEFAULT_STEP := 4.0
const WOOD_FACTOR := 2.0
const DEFAULT_FACTOR := 1.5
## `CG_LaunchParticle(..., 6000 + random()*4000, ...)`, and 5000 for the default.
const LIFETIME_BASE_MS := 6000
const DEFAULT_LIFETIME_BASE_MS := 5000
const LIFETIME_SPREAD_MS := 4000
## `gib->startTime = starttime + rand()%300` with `starttime += rand()%200` per row.
const ROW_STAGGER_MS := 200
const PIECE_STAGGER_MS := 300
## `VectorScale(dir, 100, le->pos.trDelta)`.
const RELEASE_SPEED := 100.0
const DEFAULT_GRAVITY := 800.0
## `TR_GRAVITY_LOW2` is 0.4 * DEFAULT_GRAVITY; a default fragment uses TR_GRAVITY.
const GRAVITY_LOW2 := 0.4 * DEFAULT_GRAVITY
## `BOUNCE_LIGHT` in `CG_LaunchParticle`.
const BOUNCE_LIGHT := 0.15
## `CG_ReflectVelocity` rests a fragment on an upward face below this speed.
const REST_SPEED := 40.0
## `SINK_TIME` in cg_localents.c; a resting piece sinks 16 units before it goes.
const SINK_TIME_MS := 1000
const SINK_DEPTH := 16.0
## A port budget: the original has no fragment cap. Each moving fragment costs a ray a frame.
const MAX_PIECES := 240

const SOURCE_SOUNDS := {
	"glass": ["sound/gibs/glass1.wav", "sound/gibs/glass2.wav"],
	"stone": ["sound/gibs/stone1.wav"],
	"metal": ["sound/gibs/stone1.wav"],
	"dirt": ["sound/gibs/stone1.wav"],
	"sand": ["sound/gibs/stone1.wav"],
}

const SOURCE_TO_GODOT := Basis(Vector3(-1.0 / 32.0, 0.0, 0.0), Vector3(0.0, 0.0, 1.0 / 32.0), Vector3(0.0, 1.0 / 32.0, 0.0))
## The catalogue exports MD3 vertices as (x, z, -y); the source scales the model's own X, Y, Z.
const MESH_FROM_SOURCE := Basis(Vector3(1.0, 0.0, 0.0), Vector3(0.0, 0.0, -1.0), Vector3(0.0, 1.0, 0.0))

var presented_breaks := 0
var status := ""

var _meshes: Dictionary = {}
var _materials: Dictionary = {}
var _pieces: Array[Dictionary] = []
var _clock_ms := 0.0
var _random := RandomNumberGenerator.new()


func _init() -> void:
	_random.seed = 633725


func configure(resolver: RefCounted = null) -> String:
	_meshes.clear()
	_materials.clear()
	# Through the catalogue, never a disk path: a build's lane may be a mounted pack.
	if not ContentCatalogue.index_present():
		status = "gib_models_unavailable"
		return status
	var pak_resolver: RefCounted = null
	var pak_asked := false
	for key: String in GIB_SETS:
		var set_data: Dictionary = GIB_SETS[key]
		var meshes: Array[Mesh] = []
		for index: int in range(1, int(set_data["count"]) + 1):
			var glb := ContentCatalogue.glb_for_source("%s%s%d.md3" % [GIB_SOURCE_PREFIX, str(set_data["prefix"]), index])
			if glb.is_empty():
				continue
			var mesh := _load_mesh(str(glb["path"]))
			if mesh != null:
				meshes.append(mesh)
		if not meshes.is_empty():
			_meshes[key] = meshes
		var material := _gib_material(resolver, str(set_data["shader"]))
		if material == null:
			if not pak_asked:
				pak_asked = true
				pak_resolver = _pak_resolver(resolver)
			material = _gib_material(pak_resolver, str(set_data["shader"]))
		if material != null:
			_materials[key] = material
	if _meshes.is_empty():
		status = "gib_models_unreadable"
		return status
	status = "ready" if _meshes.size() == GIB_SETS.size() else "gib_models_partial"
	return ""


func configure_with_meshes(meshes: Dictionary, materials: Dictionary = {}) -> String:
	_meshes = meshes.duplicate()
	_materials = materials.duplicate()
	status = "ready" if not _meshes.is_empty() else "gib_models_unreadable"
	return "" if not _meshes.is_empty() else status


## The bounds the domain broke, in source units: the event's `s.origin2`/`s.origin`.
func present_break(material: String, mins_source: Vector3, maxs_source: Vector3) -> int:
	var key := material.to_lower()
	var centre := Body.to_godot((mins_source + maxs_source) * 0.5)
	if SOURCE_SOUNDS.has(key):
		var options: Array = SOURCE_SOUNDS[key]
		sound_requested.emit(str(options[_random.randi_range(0, options.size() - 1)]), centre)
	if _meshes.is_empty():
		return 0
	presented_breaks += 1
	if PANE_MATERIALS.has(key):
		return _launch_pane(key, mins_source, maxs_source)
	return _launch_default(key, mins_source, maxs_source)


func reset_debris() -> void:
	for piece: Dictionary in _pieces:
		var node: Node3D = piece["node"]
		if is_instance_valid(node):
			node.queue_free()
	_pieces.clear()
	presented_breaks = 0
	_clock_ms = 0.0
	_random.seed = 633725


func get_diagnostics() -> Dictionary:
	return {"status": status, "sets": _meshes.keys(), "live_pieces": _pieces.size(), "presented_breaks": presented_breaks}


## `CG_LaunchGlass`'s cell layout, in source units.
static func pane_grid(material: String, mins_source: Vector3, maxs_source: Vector3) -> Dictionary:
	var length := maxs_source - mins_source
	var cloth := material.to_lower() == "cloth"
	var quad := CLOTH_QUAD_SIZE if cloth else QUAD_SIZE
	var side := 1 if length.y > length.x else 0
	var columns := int(length[side] / quad) + 1
	var rows := int(length.z / quad) + 1
	return {
		"side": side,
		"thin": 0 if side == 1 else 1,
		"columns": columns,
		"rows": rows,
		"column_width": length[side] / float(columns) + 1.0,
		"row_width": length.z / float(rows) + 1.0,
		"pieces_per_cell": CLOTH_GIB_COUNT if cloth else GIB_COUNT,
	}


## `CG_LaunchDefault`'s scatter layout, in source units.
static func default_scatter(mins_source: Vector3, maxs_source: Vector3) -> Dictionary:
	var length := maxs_source - mins_source
	var long_axis := 0 if length.x > length.y else 1
	return {
		"long_axis": long_axis,
		"short_axis": 1 if long_axis == 0 else 0,
		# `border = *xpos/step` truncates, and the loop always runs once.
		"fragments": maxi(1, int(length[long_axis] / DEFAULT_STEP)),
		"width": maxi(1, int(length[1 if long_axis == 0 else 0])),
		"height": maxi(1, int(length.z)),
	}


## The source scales a default fragment by the brush's own diagonal.
static func default_factor(material: String, length_source: Vector3) -> float:
	var factor := WOOD_FACTOR if material.to_lower() == "wood" else DEFAULT_FACTOR
	var diagonal := length_source.length()
	if diagonal > 100.0:
		factor *= minf(4.0, diagonal / 100.0)
	elif diagonal < 80.0:
		factor *= maxf(0.05, diagonal / 80.0)
	return factor


func _process(delta: float) -> void:
	if _pieces.is_empty():
		return
	FrameProfiler.begin(&"maps/debris")
	FrameProfiler.count(&"debris pieces", _pieces.size())
	_clock_ms += delta * 1000.0
	var space := get_world_3d().direct_space_state
	var expired: Array[Dictionary] = []
	for piece: Dictionary in _pieces:
		var node: Node3D = piece["node"]
		if not is_instance_valid(node):
			expired.append(piece)
			continue
		if _clock_ms >= float(piece["end_ms"]):
			node.queue_free()
			expired.append(piece)
			continue
		_advance(piece, space)
		node.transform = Transform3D(piece["basis"], Body.to_godot(_rendered_origin(piece)))
	for piece: Dictionary in expired:
		_pieces.erase(piece)
	FrameProfiler.end(&"maps/debris")


## One `CG_AddFragment` step.
func _advance(piece: Dictionary, space: PhysicsDirectSpaceState3D) -> void:
	if str(piece["motion"]) == "stationary":
		# `LEF_BREAKS` only flips the type; it never rebases `trTime`, so the
		# shard jumps to wherever its trajectory had already reached.
		if bool(piece["releases"]) and _clock_ms >= float(piece["release_ms"]):
			piece["motion"] = "gravity_low2"
			piece["releases"] = false
		else:
			return
	var next := _trajectory_at(piece, _clock_ms)
	var from := Body.to_godot(piece["origin_source"] as Vector3)
	var to := Body.to_godot(next)
	FrameProfiler.count(&"space queries")
	var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to, 1))
	if hit.is_empty():
		piece["origin_source"] = next
		piece["basis"] = _tumbled_basis(piece)
		return
	_reflect(piece, hit)


## `CG_ReflectVelocity`: mirror, damp, and stop on an upward face.
func _reflect(piece: Dictionary, hit: Dictionary) -> void:
	var velocity := _trajectory_delta(piece, _clock_ms)
	var normal := _to_source_direction(hit["normal"])
	var reflected: Vector3 = (velocity - normal * (2.0 * velocity.dot(normal))) * float(piece["bounce"])
	piece["origin_source"] = Body.to_source(hit["position"])
	piece["base_source"] = piece["origin_source"]
	piece["delta_source"] = reflected
	piece["time_ms"] = _clock_ms
	if normal.z > 0.0 and reflected.z < REST_SPEED:
		piece["motion"] = "stationary"
		piece["releases"] = false


func _trajectory_at(piece: Dictionary, at_ms: float) -> Vector3:
	var seconds := maxf(0.0, (at_ms - float(piece["time_ms"])) * 0.001)
	var result: Vector3 = (piece["base_source"] as Vector3) + (piece["delta_source"] as Vector3) * seconds
	result.z -= 0.5 * _gravity(piece) * seconds * seconds
	return result


func _trajectory_delta(piece: Dictionary, at_ms: float) -> Vector3:
	var seconds := maxf(0.0, (at_ms - float(piece["time_ms"])) * 0.001)
	var velocity: Vector3 = piece["delta_source"]
	velocity.z -= _gravity(piece) * seconds
	return velocity


func _gravity(piece: Dictionary) -> float:
	return GRAVITY_LOW2 if str(piece["motion"]) == "gravity_low2" else DEFAULT_GRAVITY


func _rendered_origin(piece: Dictionary) -> Vector3:
	var origin: Vector3 = piece["origin_source"]
	if str(piece["motion"]) != "stationary":
		return origin
	var remaining := float(piece["end_ms"]) - _clock_ms
	if remaining < float(SINK_TIME_MS):
		origin.z -= SINK_DEPTH * (1.0 - remaining / float(SINK_TIME_MS))
	return origin


## `LEF_TUMBLE` rescales the model axes after each turn, which is what `le->vector` preserves.
func _tumbled_basis(piece: Dictionary) -> Basis:
	var seconds := (_clock_ms - float(piece["angles_time_ms"])) * 0.001
	var angles: Vector3 = (piece["angles_base"] as Vector3) + (piece["angles_delta"] as Vector3) * seconds
	return _piece_basis(angles, piece["factor"] as Vector3)


## `CG_LaunchGlass`.
func _launch_pane(material: String, mins_source: Vector3, maxs_source: Vector3) -> int:
	var length := maxs_source - mins_source
	var grid := pane_grid(material, mins_source, maxs_source)
	var side: int = grid["side"]
	var thin: int = grid["thin"]
	var columns: int = grid["columns"]
	var rows: int = grid["rows"]
	var column_width: float = grid["column_width"]
	var row_width: float = grid["row_width"]
	var launched := 0
	for column: int in range(columns - 1, -1, -1):
		var start_ms := _clock_ms
		for row: int in range(rows - 1, -1, -1):
			if row < rows - 1:
				start_ms += float(_random.randi_range(0, ROW_STAGGER_MS - 1))
			var roll := float(_random.randi_range(0, 3) * 90)
			var origin := mins_source
			origin[side] += float(column) * column_width + column_width * 0.5
			origin.z += float(row) * row_width + row_width * 0.5
			# The source pushes the cell towards one face of the thin axis.
			origin[thin] += (3.0 if length.y > length.x else 6.0) / 8.0 * length[thin]
			for index: int in range(int(grid["pieces_per_cell"])):
				if _pieces.size() >= MAX_PIECES:
					return launched
				# `real_row`/`real_col` swap when the shard is rolled onto its side.
				var real_column := row_width if int(roll) % 180 != 0 else column_width
				var real_row := column_width if int(roll) % 180 != 0 else row_width
				var factor := Vector3(real_column / 10.0, length[thin] * 0.5, real_row / 10.0)
				# `gib->angles.trBase[0] = roll` writes PITCH; YAW turns a Y-wide pane's axis onto Y.
				var angles := Vector3(roll, 90.0 if side == 1 else 0.0, 0.0)
				var piece := _spawn_piece(material, index, origin, angles, true, factor, LIFETIME_BASE_MS)
				piece["motion"] = "stationary"
				piece["releases"] = true
				piece["release_ms"] = start_ms + float(_random.randi_range(0, PIECE_STAGGER_MS - 1))
				launched += 1
	return launched


## `CG_LaunchDefault`.
func _launch_default(material: String, mins_source: Vector3, maxs_source: Vector3) -> int:
	var length := maxs_source - mins_source
	var scatter := default_scatter(mins_source, maxs_source)
	var long_axis: int = scatter["long_axis"]
	var short_axis: int = scatter["short_axis"]
	var factor := default_factor(material, length)
	var cursor := mins_source + length * 0.5
	cursor[long_axis] = mins_source[long_axis]
	var launched := 0
	for index: int in range(int(scatter["fragments"])):
		if _pieces.size() >= MAX_PIECES:
			return launched
		cursor[long_axis] += DEFAULT_STEP
		cursor[short_axis] = mins_source[short_axis] + float(_random.randi_range(0, int(scatter["width"]) - 1))
		cursor.z = mins_source.z + float(_random.randi_range(0, int(scatter["height"]) - 1))
		var piece := _spawn_piece(material, _random.randi_range(0, 2), cursor, Vector3.ZERO, false, Vector3.ONE * factor, DEFAULT_LIFETIME_BASE_MS)
		# Never held: CG_LaunchParticle leaves it on TR_GRAVITY.
		piece["motion"] = "gravity"
		piece["releases"] = false
		launched += 1
	return launched


func _spawn_piece(material: String, index: int, origin_source: Vector3, angles: Vector3, use_angles: bool, factor: Vector3, lifetime_base_ms: int) -> Dictionary:
	var key: String = material if _meshes.has(material) else DEFAULT_SET
	if not _meshes.has(key):
		key = str(_meshes.keys()[0])
	var meshes: Array = _meshes[key]
	var node := MeshInstance3D.new()
	node.mesh = meshes[index % meshes.size()] as Mesh
	if _materials.has(key):
		node.material_override = _materials[key] as Material
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var direction := Vector3(
		float(_random.randi_range(0, 359) - 180),
		float(_random.randi_range(0, 359) - 180),
		float(_random.randi_range(0, 179) - 90),
	)
	if direction.length_squared() <= 0.0:
		direction = Vector3.UP
	# `CG_LaunchParticle` seeds a random angle base and an equal, opposite delta.
	var random_angles := Vector3(
		float(_random.randi_range(0, 359)),
		float(_random.randi_range(0, 359)),
		float(_random.randi_range(0, 359)),
	)
	var piece := {
		"node": node,
		"base_source": origin_source,
		"origin_source": origin_source,
		"delta_source": direction.normalized() * RELEASE_SPEED,
		# `le->pos.trTime = cg.time` at creation, and a release never rebases it.
		"time_ms": _clock_ms,
		"angles_base": angles if use_angles else random_angles,
		"angles_delta": -random_angles,
		"angles_time_ms": _clock_ms,
		"factor": factor,
		"bounce": BOUNCE_LIGHT,
		"motion": "gravity",
		"releases": false,
		"release_ms": _clock_ms,
		"end_ms": _clock_ms + float(lifetime_base_ms) + _random.randf() * float(LIFETIME_SPREAD_MS),
	}
	piece["basis"] = _piece_basis(piece["angles_base"] as Vector3, factor)
	add_child(node)
	node.transform = Transform3D(piece["basis"], Body.to_godot(origin_source))
	_pieces.append(piece)
	return piece


## `AnglesToAxis` in source space, rescaled by the fragment's axis factors.
static func _piece_basis(angles: Vector3, factor: Vector3) -> Basis:
	var rotation := Basis(Vector3(0, 0, 1), deg_to_rad(angles.y)) * Basis(Vector3(0, 1, 0), deg_to_rad(angles.x)) * Basis(Vector3(1, 0, 0), deg_to_rad(angles.z))
	return SOURCE_TO_GODOT * rotation.scaled_local(factor) * MESH_FROM_SOURCE.inverse()


static func _to_source_direction(godot_direction: Vector3) -> Vector3:
	return SourceAxes.to_source_direction(godot_direction)


static func _gib_material(resolver: RefCounted, shader_name: String) -> Material:
	if resolver == null:
		return null
	var environment := TransparentStages.build(resolver, shader_name, null, false)
	if environment != null:
		return environment
	if not resolver.has_method("stage_data_for") or not resolver.has_method("texture_for_stage"):
		return null
	var stages: Array = resolver.call("stage_data_for", shader_name) as Array
	if stages.is_empty():
		return null
	var maps := (stages[0] as Dictionary).get("maps", []) as Array
	if maps.is_empty():
		return null
	var texture := resolver.call("texture_for_stage", str(maps[0])) as Texture2D
	if texture == null:
		return null
	var material := StandardMaterial3D.new()
	material.albedo_texture = texture
	# `rgbgen lightingDiffuse` is not wired to the map light grid here: unshaded, not black.
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	return material


## The gib shaders belong to the original package, not the map, whose roots name a folder no
## export carries.
static func _pak_resolver(resolver: RefCounted) -> RefCounted:
	if resolver == null or not resolver is MapMaterialsScript:
		return null
	var roots: Array[String] = [MapMaterialsScript.PAK_ROOT]
	var made: RefCounted = (resolver.get_script() as Script).new(roots)
	if made == null:
		return null
	made.set("picmip", resolver.get("picmip"))
	made.set("texture_filter", resolver.get("texture_filter"))
	return made


static func _load_mesh(path: String) -> Mesh:
	var document := GLTFDocument.new()
	var state := GLTFState.new()
	if document.append_from_file(path, state, GLTFDocument.IMPORT_FLAG_FORCE_DISABLE_MESH_COMPRESSION) != OK:
		return null
	var scene := document.generate_scene(state)
	if scene == null:
		return null
	var mesh := _first_mesh(scene)
	scene.queue_free()
	return mesh


static func _first_mesh(node: Node) -> Mesh:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		return (node as MeshInstance3D).mesh
	for child: Node in node.get_children():
		var found := _first_mesh(child)
		if found != null:
			return found
	return null
