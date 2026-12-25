# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The names of installed content: asset ids, output paths, legacy `res://assets/...` paths
## and kinds. One asset per file, and the file's path under its node follows from the id:
##   pkg:<archive>::<member>     a source member copied unchanged    -> <lane>/<member>
##   derived:<lane>/<path>       a file the importer made            -> <lane>/<path>
## `map:<map_id>` names a map inside the map pack: no file, output path or legacy path.
## The alias table must match `tools/content_importer/modules/lanes.py`; both run the same
## alias vectors. A failure's `path` is the text that was refused.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")

const NO_LANE := "no_lane"
const INVALID_ALIAS := "invalid_alias"
const INVALID_ASSET_ID := "invalid_asset_id"

const PKG := "pkg:"
const DERIVED := "derived:"
const MAP := "map:"
const MEMBER_SEPARATOR := "::"

const UPSTREAM := "res://assets/_restricted_upstream/"
const DERIVATIVES := "res://assets/_restricted_derivatives/"

## An archive with no lane (`baseq3/pak0.pk3`) has no copied member.
const ARCHIVE_LANES := {
	"smokinguns/sg_pak0.pk3": "sg_pak0",
	"smokinguns/included_fanpak0.pk3": "included_fanpak0",
}

const CATALOGUE_LANE := "asset_catalogue"
## The one derived subtree the checkout keeps under the upstream root, not the derivatives root.
const CATALOGUE_TEXTURES := "asset_catalogue/textures/"

## Has an output path but no legacy path: the checkout keeps nothing there.
const MAPS_LANE := "maps"
const MAP_PACK_PATH := "maps/mapdata.pck"
const MAP_RECORD_PATH := "maps/bake_record.json"

## Legacy prefix, asset id prefix. Longest legacy prefix first.
const _ALIASES: Array = [
	[UPSTREAM + CATALOGUE_TEXTURES, DERIVED + CATALOGUE_TEXTURES],
	[UPSTREAM + "included_fanpak0/", PKG + "smokinguns/included_fanpak0.pk3" + MEMBER_SEPARATOR],
	[UPSTREAM + "sg_pak0/", PKG + "smokinguns/sg_pak0.pk3" + MEMBER_SEPARATOR],
	[DERIVATIVES + CATALOGUE_LANE + "/", DERIVED + CATALOGUE_LANE + "/"],
]

const KIND_SOUND_WAV := "sound_wav"
const KIND_IMAGE := "image"
const KIND_SHADER_SCRIPT := "shader_script"
const KIND_SKIN := "skin"
const KIND_TEXT := "text"
const KIND_FONT_TABLE := "font_table"
const KIND_HIT_VOLUMES := "hit_volumes"
const KIND_ANIMATION_CFG := "animation_cfg"
const KIND_MODEL_MANIFEST := "model_manifest"
const KIND_MODEL_INDEX := "model_index"
const KIND_MODEL_GLB := "model_glb"
const KIND_MODEL_PAYLOAD := "model_payload"
const KIND_MAP_PACK := "map_pack"
const KIND_MAP_RECORD := "map_record"
const KIND_MAP := "map"

const _IMAGE_EXTENSIONS: Array[String] = ["tga", "jpg", "jpeg", "png", "pcx", "bmp"]
const _ANIMATION_CFG_PREFIX := "models/wq3_players/"
const _FONT_PREFIX := "fonts/"


## The prefix matches case-sensitively; the rest is ASCII-lowercased, as the importer's path
## normalizer does, and must then be a normalized relative path or it is `invalid_alias`.
static func asset_id_for_legacy_path(path: String) -> Dictionary:
	for entry: Array in _ALIASES:
		var legacy: String = entry[0]
		if path.begins_with(legacy):
			var rest := _ascii_lower(path.substr(legacy.length()))
			if not ContentAbi.is_rel_path(rest):
				return ContentAbi.fail(INVALID_ALIAS, path)
			return ContentAbi.ok(String(entry[1]) + rest)
	return ContentAbi.fail(NO_LANE, path)


## `no_lane` for an archive or derived lane the table has no place for; `invalid_asset_id`
## for any other refusal, a `map:` id included.
static func output_path(asset_id: String) -> Dictionary:
	if asset_id.begins_with(DERIVED):
		var path := asset_id.substr(DERIVED.length())
		if not path.begins_with(CATALOGUE_LANE + "/") and not path.begins_with(MAPS_LANE + "/"):
			return ContentAbi.fail(NO_LANE, asset_id)
		if not ContentAbi.is_rel_path(path):
			return ContentAbi.fail(INVALID_ASSET_ID, asset_id)
		return ContentAbi.ok(path)
	if asset_id.begins_with(PKG):
		var rest := asset_id.substr(PKG.length())
		var split := rest.find(MEMBER_SEPARATOR)
		if split < 0:
			return ContentAbi.fail(INVALID_ASSET_ID, asset_id)
		var archive := rest.substr(0, split)
		var member := rest.substr(split + MEMBER_SEPARATOR.length())
		if not ARCHIVE_LANES.has(archive):
			return ContentAbi.fail(NO_LANE, asset_id)
		if not ContentAbi.is_rel_path(member):
			return ContentAbi.fail(INVALID_ASSET_ID, asset_id)
		return ContentAbi.ok(String(ARCHIVE_LANES[archive]) + "/" + member)
	return ContentAbi.fail(INVALID_ASSET_ID, asset_id)


## The refusals of `output_path`, and `no_lane` for the `maps` lane.
static func legacy_path(asset_id: String) -> Dictionary:
	var made := output_path(asset_id)
	if not made["ok"]:
		return made
	var path: String = made["value"]
	if asset_id.begins_with(DERIVED) and path.begins_with(MAPS_LANE + "/"):
		return ContentAbi.fail(NO_LANE, asset_id)
	if asset_id.begins_with(PKG) or path.begins_with(CATALOGUE_TEXTURES):
		return ContentAbi.ok(UPSTREAM + path)
	return ContentAbi.ok(DERIVATIVES + path)


## "" when the path is not normalized or has no kind.
static func kind_for_member(path: String) -> String:
	if not ContentAbi.is_rel_path(path):
		return ""
	if path.begins_with(_ANIMATION_CFG_PREFIX) and path.get_file() == "animation.cfg":
		return KIND_ANIMATION_CFG
	var extension := path.get_extension()
	if extension == "wav":
		return KIND_SOUND_WAV
	if _IMAGE_EXTENSIONS.has(extension):
		return KIND_IMAGE
	match extension:
		"shader":
			return KIND_SHADER_SCRIPT
		"skin":
			return KIND_SKIN
		"txt", "cfg":
			return KIND_TEXT
		"dat":
			return KIND_FONT_TABLE if path.begins_with(_FONT_PREFIX) else ""
		"hit":
			return KIND_HIT_VOLUMES
	return ""


## `path` is the part after `derived:`. "" when it has no kind.
static func kind_for_derived(path: String) -> String:
	if not ContentAbi.is_rel_path(path):
		return ""
	if path == MAP_PACK_PATH:
		return KIND_MAP_PACK
	if path == MAP_RECORD_PATH:
		return KIND_MAP_RECORD
	if not path.begins_with(CATALOGUE_LANE + "/"):
		return ""
	if path == CATALOGUE_LANE + "/manifest.json":
		return KIND_MODEL_MANIFEST
	if path == CATALOGUE_LANE + "/glb/glb-index.json":
		return KIND_MODEL_INDEX
	var extension := path.get_extension()
	if _one_segment_under(path, CATALOGUE_LANE + "/glb/") and extension == "glb":
		return KIND_MODEL_GLB
	if _one_segment_under(path, CATALOGUE_LANE + "/models/") and extension == "json":
		return KIND_MODEL_PAYLOAD
	if _one_segment_under(path, CATALOGUE_TEXTURES) and _IMAGE_EXTENSIONS.has(extension):
		return KIND_IMAGE
	return ""


## "" for an id that is invalid, has no lane, or has no kind.
static func kind_for_asset_id(asset_id: String) -> String:
	if asset_id.begins_with(MAP):
		return KIND_MAP if is_map_id(asset_id.substr(MAP.length())) else ""
	var made := output_path(asset_id)
	if not made["ok"]:
		return ""
	var path: String = made["value"]
	if asset_id.begins_with(DERIVED):
		return kind_for_derived(path)
	return kind_for_member(path.substr(path.find("/") + 1))


## The importer's `MAP_ID`: one or more of `a-z`, `0-9` and `_`.
static func is_map_id(text: String) -> bool:
	if text.is_empty():
		return false
	for i in text.length():
		var c := text.unicode_at(i)
		if not ((c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 95):
			return false
	return true


static func _one_segment_under(path: String, prefix: String) -> bool:
	if not path.begins_with(prefix):
		return false
	var rest := path.substr(prefix.length())
	return not rest.is_empty() and not rest.contains("/")


## No Unicode case table takes part.
static func _ascii_lower(text: String) -> String:
	var out := ""
	for i in text.length():
		var c := text.unicode_at(i)
		out += char(c + 32) if c >= 65 and c <= 90 else char(c)
	return out
