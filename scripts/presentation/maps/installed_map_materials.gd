# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/presentation/maps/map_materials.gd"
## The material bridge of an installed game: `map_materials.gd` with `PAK_ROOT` served from
## the process's content resolver instead of a folder. Only the three seams the base calls
## change, and only for that root.
## The selection is read through `ContentServices` at each call, never at construction: the
## base constructor calls the seams before this class's own members exist.
## This file never names the engine's file image loader: the export safety check counts its
## callers by text.

const ContentServices := preload("res://scripts/adapters/content/content_services.gd")

const SHADER_KIND := "shader_script"
const IMAGE_KIND := "image"


func _root_is_available(root: String) -> bool:
	if serves_pak_root() and root == PAK_ROOT:
		return true
	return super(root)


func _load_shader_files(directory: String) -> void:
	if not serves_pak_root() or directory != PAK_ROOT.path_join("scripts"):
		super(directory)
		return
	var resolver := ContentServices.resolver()
	var listed := resolver.list_legacy_folder(directory, SHADER_KIND)
	if listed.is_empty():
		_report["source_unavailable"].append(directory)
		_report["ok"] = false
		return
	for path: String in listed:
		var location := resolver.resolve_legacy_path(path, SHADER_KIND)
		if location == null:
			continue
		# Several legacy scripts are CP-1252-ish; see the base class.
		_parse_shader_text(resolver.read_bytes(location).get_string_from_ascii())
		_report["shader_files"].append(path)
	_report["shader_count"] = _shader_data.size()


func _case_preserved_path(root: String, relative: String) -> String:
	if not serves_pak_root() or root != PAK_ROOT:
		return super(root, relative)
	var resolver := ContentServices.resolver()
	var path := root.path_join(relative)
	if not resolver.has_legacy_path(path, IMAGE_KIND):
		return ""
	var location := resolver.resolve_legacy_path(path, IMAGE_KIND)
	return "" if location == null else resolver.file_path(location)


## A process with no selection at all (the importer's map worker) is not installed.
static func serves_pak_root() -> bool:
	return ContentServices.mode() == ContentServices.MODE_INSTALLED
