# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/content/content_resolver.gd"
## Resolve only registered assets of the leased generation. Hold the lease through use
## to prevent replacement. One capability shared with the process role suffices.

const ContentRegistration := preload("res://scripts/domain/content/content_registration.gd")

const ASSET_UNAVAILABLE := "asset_unavailable"
const CAPABILITY_MISMATCH := "capability_mismatch"
const ASSET_NOT_SINGLE_FILE := "asset_not_single_file"
const MAP_NOT_INSTALLED := "map_not_installed"
const MAP_SET_INVALID := "map_set_invalid"
const INVALID_REQUEST := "invalid_request"
## Bounds the kept `list_legacy_folder` answers, so a loop over folders cannot grow memory.
const MAX_LISTED := 256

const MAP_KIND := "map"
const MAP_ID_PREFIX := "map:"
const PACK_ID := ContentAliases.DERIVED + ContentAliases.MAP_PACK_PATH
const RECORD_ID := ContentAliases.DERIVED + ContentAliases.MAP_RECORD_PATH

var _registration: Dictionary = {}
var _generation_dir: String = ""
var _generation_id: String = ""
var _role: ContentCapabilities = null
var _assets: Dictionary = {}
var _unavailable: Dictionary = {}
## `"<kind>\n<legacy folder>"` -> sorted paths.
var _listed: Dictionary = {}
## Held for as long as this object lives; never read.
var _lease: RefCounted = null


## `opened` is `ContentStoreReader.open_selected`'s result; its lease must be held and of the
## same generation. Anything wrong is `invalid_request`, the path naming what.
static func create(opened: Dictionary, role: ContentCapabilities) -> Dictionary:
	if not opened.get("ok", false):
		return ContentAbi.fail(INVALID_REQUEST, "opened")
	if typeof(opened.get("value")) != TYPE_DICTIONARY or typeof(opened.get("generation_dir")) != TYPE_STRING \
			or typeof(opened.get("selection")) != TYPE_DICTIONARY:
		return ContentAbi.fail(INVALID_REQUEST, "opened")
	var registration: Dictionary = opened["value"]
	var selection: Dictionary = opened["selection"]
	var lease: Variant = opened.get("lease")
	if typeof(lease) != TYPE_OBJECT or lease == null or not lease.has_method("is_held") or not lease.is_held():
		return ContentAbi.fail(INVALID_REQUEST, "lease")
	var generation_id := String(registration.get("generation_id", ""))
	if not ContentAbi.is_hex64(generation_id) or selection.get("generation_id") != generation_id \
			or lease.generation_id != generation_id:
		return ContentAbi.fail(INVALID_REQUEST, "generation_id")
	if role == null or role.is_empty():
		return ContentAbi.fail(INVALID_REQUEST, "role")
	# A dictionary assembled by hand is checked again so no later lookup meets a missing key.
	var checked := ContentRegistration.from_dictionary(registration)
	if not checked["ok"]:
		return ContentAbi.fail(INVALID_REQUEST, "registration")
	var made := new()
	made._registration = checked["value"]
	made._generation_dir = String(opened["generation_dir"])
	made._generation_id = generation_id
	made._role = role
	made._lease = lease
	for asset: Dictionary in made._registration["assets"]:
		made._assets[asset["id"]] = asset
	for entry: Dictionary in made._registration["unavailable"]:
		made._unavailable[entry["id"]] = String(entry["reason"])
	return ContentAbi.ok(made)


## An unavailable id cannot also be an asset, so the first two refusals never compete.
func _lookup(id: String, kind: String, _spelling: String) -> Dictionary:
	if _unavailable.has(id):
		return _refusal(ASSET_UNAVAILABLE, String(_unavailable[id]))
	if not _assets.has(id):
		return _refusal(ASSET_MISSING, "not an asset of generation %s" % _generation_id)
	var asset: Dictionary = _assets[id]
	if asset["kind"] != kind:
		return _refusal(KIND_MISMATCH, "the asset is of kind %s" % asset["kind"])
	if not _usable(asset["capabilities"]):
		return _refusal(CAPABILITY_MISMATCH, "the asset serves %s, this process is %s" % [
			",".join(asset["capabilities"]), ",".join(_role.values())])
	var outputs: Array = asset["outputs"]
	if outputs.size() != 1:
		return _refusal(ASSET_NOT_SINGLE_FILE, "the asset has %d outputs" % outputs.size())
	var made := ContentLocation.from_dictionary({"logical_id": id, "kind": kind,
		"generation_id": _generation_id, "file_path": outputs[0]})
	if not made["ok"]:
		return _refusal(ASSET_NOT_SINGLE_FILE, "output %s is not an installed path" % outputs[0])
	return {"ok": true, "location": made["value"]}


static func _refusal(reason: String, detail: String) -> Dictionary:
	return {"ok": false, "reason": reason, "detail": detail}


## From the registration, never a directory of the store. An asset is listed only when its
## legacy path turns back into its own id, so every path listed resolves. The answer is kept:
## the registration cannot change under a lease.
func _list_folder(folder: String, kind: String) -> PackedStringArray:
	var asked := folder
	while asked.length() > 1 and asked.ends_with("/"):
		asked = asked.substr(0, asked.length() - 1)
	var probe := ContentAliases.asset_id_for_legacy_path(asked + "/x")
	if not probe["ok"]:
		return PackedStringArray()
	var legacy := ContentAliases.legacy_path(String(probe["value"]))
	if not legacy["ok"]:
		return PackedStringArray()
	var canonical := String(legacy["value"]).get_base_dir()
	var key := kind + "\n" + canonical
	# A copy each time: a packed array is shared by reference, and a caller must not be able to
	# change the kept answer for every later caller.
	if _listed.has(key):
		return (_listed[key] as PackedStringArray).duplicate()
	# The id of the probe is "<prefix>x"; the assets directly in the folder are "<prefix><name>".
	var prefix := String(probe["value"]).left(String(probe["value"]).length() - 1)
	var found := PackedStringArray()
	for id: String in _assets:
		if not id.begins_with(prefix) or id.find("/", prefix.length()) >= 0:
			continue
		var asset: Dictionary = _assets[id]
		if asset["kind"] != kind:
			continue
		var path := ContentAliases.legacy_path(id)
		if not path["ok"] or String(path["value"]).get_base_dir() != canonical:
			continue
		var back := ContentAliases.asset_id_for_legacy_path(String(path["value"]))
		if not back["ok"] or back["value"] != id:
			continue
		if bool(_lookup(id, kind, String(path["value"]))["ok"]):
			found.append(String(path["value"]))
	var sorted := _sort_listing(found)
	if _listed.size() < MAX_LISTED:
		_listed[key] = sorted.duplicate()
	return sorted


## Empty, with a `map_not_installed` diagnostic, unless the map's outputs are exactly the map
## pack's one output: every map lives in the pack.
func map_capabilities(map_id: String) -> ContentCapabilities:
	var id := MAP_ID_PREFIX + map_id
	if map_id.is_empty() or not ContentAbi.is_asset_id(id):
		_record(MAP_NOT_INSTALLED, id, MAP_KIND, "not a map id")
		return _empty_capabilities()
	if _unavailable.has(id):
		_record(MAP_NOT_INSTALLED, id, MAP_KIND, "unavailable: %s" % _unavailable[id])
		return _empty_capabilities()
	if not _assets.has(id):
		_record(MAP_NOT_INSTALLED, id, MAP_KIND, "not an asset of generation %s" % _generation_id)
		return _empty_capabilities()
	var asset: Dictionary = _assets[id]
	if asset["kind"] != MAP_KIND:
		_record(MAP_NOT_INSTALLED, id, MAP_KIND, "the asset is of kind %s" % asset["kind"])
		return _empty_capabilities()
	var pack_output := _map_pack_output()
	if pack_output.is_empty() or asset["outputs"] != [pack_output]:
		_record(MAP_NOT_INSTALLED, id, MAP_KIND, "the asset's outputs are not exactly the one output of the map pack %s" % PACK_ID)
		return _empty_capabilities()
	var made := ContentCapabilities.create(asset["capabilities"])
	if not made["ok"]:
		_record(MAP_NOT_INSTALLED, id, MAP_KIND, "capabilities unreadable")
		return _empty_capabilities()
	return made["value"]


## A generation without maps is legitimate. One with any map asset must hold a whole,
## consistent set, or the answer is `map_set_invalid`. `map_ids` lists only the maps this
## process's role can use. Records nothing and issues nothing.
func map_set() -> Dictionary:
	var named := false
	for id: String in _assets:
		var asset: Dictionary = _assets[id]
		if id == PACK_ID or id == RECORD_ID or id.begins_with(ContentAliases.MAP) \
				or [ContentAliases.KIND_MAP_PACK, ContentAliases.KIND_MAP_RECORD, MAP_KIND].has(asset["kind"]):
			named = true
			break
	if not named:
		return {"ok": true, "installed": false}

	var pack := _map_set_asset(PACK_ID, ContentAliases.KIND_MAP_PACK, "map pack")
	if not pack["ok"]:
		return pack
	var record := _map_set_asset(RECORD_ID, ContentAliases.KIND_MAP_RECORD, "map record")
	if not record["ok"]:
		return record
	var pack_output: String = pack["output"]
	var maps: Array[String] = []
	var usable: Array[String] = []
	for id: String in _assets:
		var asset: Dictionary = _assets[id]
		var kind: String = asset["kind"]
		if id != PACK_ID and kind == ContentAliases.KIND_MAP_PACK:
			return _invalid("%s is of kind %s, but the only map pack is %s" % [id, kind, PACK_ID])
		if id != RECORD_ID and kind == ContentAliases.KIND_MAP_RECORD:
			return _invalid("%s is of kind %s, but the only map record is %s" % [id, kind, RECORD_ID])
		if not id.begins_with(ContentAliases.MAP) and kind != MAP_KIND:
			continue
		if kind != MAP_KIND:
			return _invalid("%s is of kind %s, not %s" % [id, kind, MAP_KIND])
		if not id.begins_with(ContentAliases.MAP) \
				or not ContentAliases.is_map_id(id.substr(ContentAliases.MAP.length())):
			return _invalid("%s is of kind %s but is not named map:<id> with an id of a-z, 0-9 and _" % [id, MAP_KIND])
		var outputs: Array = asset["outputs"]
		if outputs != [pack_output]:
			return _invalid("%s has %d outputs, and they are not exactly the one output of %s" % [id, outputs.size(), PACK_ID])
		maps.append(id)
		if _usable(asset["capabilities"]):
			usable.append(id.substr(ContentAliases.MAP.length()))
	if maps.is_empty():
		return _invalid("the generation has no asset of kind %s" % MAP_KIND)
	for found: Dictionary in [pack, record]:
		if not _usable(found["capabilities"]):
			return _refusal(CAPABILITY_MISMATCH, "%s serves %s, this process is %s" % [
				found["id"], ",".join(found["capabilities"]), ",".join(_role.values())])
	if usable.is_empty():
		return _refusal(CAPABILITY_MISMATCH, "no map serves this process (%d maps, this process is %s)" % [
			maps.size(), ",".join(_role.values())])
	usable.sort()
	return {"ok": true, "installed": true, "pack_path": pack["path"], "record_path": record["path"],
		"map_ids": usable}


## `what` names the asset in the detail.
func _map_set_asset(id: String, kind: String, what: String) -> Dictionary:
	if _unavailable.has(id):
		return _invalid("the %s %s is unavailable (%s) while the generation has maps" % [what, id, _unavailable[id]])
	if not _assets.has(id):
		return _invalid("the generation has maps but no %s asset %s" % [what, id])
	var asset: Dictionary = _assets[id]
	if asset["kind"] != kind:
		return _invalid("the %s %s is of kind %s, not %s" % [what, id, asset["kind"], kind])
	var outputs: Array = asset["outputs"]
	if outputs.size() != 1:
		return _invalid("the %s %s has %d outputs, not one" % [what, id, outputs.size()])
	var made := ContentLocation.from_dictionary({"logical_id": id, "kind": kind,
		"generation_id": _generation_id, "file_path": outputs[0]})
	if not made["ok"]:
		return _invalid("the %s %s: output %s is not an installed path" % [what, id, outputs[0]])
	return {"ok": true, "id": id, "output": outputs[0], "path": _path_of(made["value"]),
		"capabilities": asset["capabilities"]}


## "" when there is no usable pack asset.
func _map_pack_output() -> String:
	if _unavailable.has(PACK_ID) or not _assets.has(PACK_ID):
		return ""
	var asset: Dictionary = _assets[PACK_ID]
	if asset["kind"] != ContentAliases.KIND_MAP_PACK or (asset["outputs"] as Array).size() != 1:
		return ""
	return String(asset["outputs"][0])


static func _invalid(detail: String) -> Dictionary:
	return {"ok": false, "reason": MAP_SET_INVALID, "detail": detail}


func selected_generation() -> String:
	return _generation_id


func mode() -> String:
	return MODE_INSTALLED


func process_role() -> ContentCapabilities:
	return _role


func lease_held() -> bool:
	return _lease != null and _lease.is_held()


func _path_of(location: ContentLocation) -> String:
	return _generation_dir.path_join(location.file_path)


func _usable(asset_capabilities: Array) -> bool:
	for capability: Variant in asset_capabilities:
		if _role.has(String(capability)):
			return true
	return false
