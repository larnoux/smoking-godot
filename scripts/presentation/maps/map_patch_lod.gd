# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived per-view curve level of detail: SG 1.1
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/renderer/tr_surface.c
# (LodErrorForVolume, RB_SurfaceGrid). Copyright 1999-2005 Id Software; 2005-2012
# Smokin' Guns. GNU GPL version 2 or later; without warranty.
class_name MapPatchLod
extends Node
## Redraws each patch mesh with the rows the original would draw from the current
## camera. RB_SurfaceGrid picks the rows every frame from
## `r_lodCurveError / (depth - lodRadius)`, depth being the LOD origin's distance along
## the view axis after the entity's own transform; a mesh is rebuilt only when that
## choice changes, and stays at full detail until a camera sees it.

const PatchGrid = preload("res://scripts/presentation/maps/map_patch_grid.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")

var unit_scale := 32.0
var _entries: Array[Dictionary] = []


## Builds the mesh at full detail now and returns that triangle list (Godot space) for
## the caller's collision.
func add_patch_mesh(mesh_instance: MeshInstance3D, grids: Array[Dictionary], material: Material, use_colors: bool) -> PackedVector3Array:
	var mesh := ArrayMesh.new()
	mesh_instance.mesh = mesh
	var entry := {"node": mesh_instance, "mesh": mesh, "grids": grids, "material": material, "use_colors": use_colors, "signature": PackedInt32Array()}
	_entries.append(entry)
	var full := PackedInt32Array()
	for grid: Dictionary in grids:
		full.append_array([int(grid["width"]), int(grid["height"])])
	var arrays := _rebuild(entry, full, INF)
	var faces := PackedVector3Array()
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	for index: int in arrays[Mesh.ARRAY_INDEX] as PackedInt32Array:
		faces.append(vertices[index])
	return faces


func entry_count() -> int:
	return _entries.size()


func _process(_delta: float) -> void:
	var viewport := get_viewport()
	if viewport == null:
		return
	var camera: Camera3D = viewport.get_camera_3d()
	if camera != null:
		update_for(camera.global_position, -camera.global_transform.basis.z)


## `eye` and `forward` in Godot space. Returns how many meshes were rebuilt.
func update_for(eye: Vector3, forward: Vector3) -> int:
	var rebuilt := 0
	for entry: Dictionary in _entries:
		var node := entry["node"] as MeshInstance3D
		if not is_instance_valid(node) or (node.is_inside_tree() and not node.is_visible_in_tree()):
			continue
		var transform := node.global_transform if node.is_inside_tree() else Transform3D.IDENTITY
		var signature := PackedInt32Array()
		var errors := PackedFloat32Array()
		for grid: Dictionary in entry["grids"]:
			var origin: Vector3 = grid["lod_origin"]
			var world := transform * SourceAxes.to_port(origin, unit_scale)
			var error := PatchGrid.lod_error((world - eye).dot(forward) * unit_scale, float(grid["lod_radius"]))
			errors.append(error)
			# The chosen rows are those at or under the error, so their count is enough.
			signature.append(PatchGrid.lod_rows(grid["width_lod_error"], int(grid["width"]), error).size())
			signature.append(PatchGrid.lod_rows(grid["height_lod_error"], int(grid["height"]), error).size())
		if signature == (entry["signature"] as PackedInt32Array):
			continue
		_rebuild(entry, signature, 0.0, errors)
		rebuilt += 1
	return rebuilt


func _rebuild(entry: Dictionary, signature: PackedInt32Array, fixed_error: float, errors: PackedFloat32Array = PackedFloat32Array()) -> Array:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var use_colors := bool(entry["use_colors"])
	var grids: Array = entry["grids"]
	for g in range(grids.size()):
		var grid := grids[g] as Dictionary
		var error := fixed_error if errors.is_empty() else errors[g]
		var width := int(grid["width"])
		var columns := PatchGrid.lod_rows(grid["width_lod_error"], width, error)
		var rows := PatchGrid.lod_rows(grid["height_lod_error"], int(grid["height"]), error)
		var xyz: PackedVector3Array = grid["xyz"]
		var normal: PackedVector3Array = grid["normal"]
		var st: PackedVector2Array = grid["st"]
		var lm: PackedVector2Array = grid["lm"]
		var color: PackedInt32Array = grid["color"]
		var base := vertices.size()
		for row: int in rows:
			for column: int in columns:
				var v := row * width + column
				var p := xyz[v]
				vertices.append(SourceAxes.to_port(p, unit_scale))
				var n := normal[v]
				normals.append(SourceAxes.to_port_direction(n))
				uvs.append(st[v])
				uv2s.append(lm[v])
				if use_colors:
					colors.append(Color(color[v * 4] / 255.0, color[v * 4 + 1] / 255.0, color[v * 4 + 2] / 255.0, color[v * 4 + 3] / 255.0))
		# RB_SurfaceGrid's quad order over the compacted rows.
		var lod_width := columns.size()
		for i in range(rows.size() - 1):
			for j in range(lod_width - 1):
				var v1 := base + i * lod_width + j + 1
				var v2 := v1 - 1
				var v3 := v2 + lod_width
				var v4 := v3 + 1
				indices.append_array([v2, v3, v1, v1, v3, v4])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	if use_colors:
		arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := entry["mesh"] as ArrayMesh
	mesh.clear_surfaces()
	if not indices.is_empty():
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_material(0, entry["material"] as Material)
	entry["signature"] = signature
	return arrays
