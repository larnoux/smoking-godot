class_name SgMapWorkerCompare
extends SceneTree
## Compares two baked map bundles structurally: a `.scene.res` is not byte-reproducible, so two bakes of one map are
## equal when their header, derived facts, dependency lists and scene trees are.
##     <exe> --headless -- a=<abs .mapbundle> b=<abs .mapbundle> scene_a=<abs .scene.res> scene_b=<abs .scene.res>
##         [mask=<key,key>] [sharing=ignore] [auto_names=ignore]
## Exit 0 only when every count is zero and the dependency lists are equal; 2 bad arguments, 3 a scene would not load.

const MapBundleFormat = preload("res://scripts/adapters/maps/map_bundle_format.gd")
const StoreScript = preload("res://scripts/adapters/maps/map_texture_store.gd")
const MASK_HEADER: Array = ["baked_at", "payload_resource", "material_resource", "payload_bytes", "payload_sha256"]
const MASK_SHARING: Array = ["shared_textures", "embedded_textures"]
const MASK_DERIVED: Array = ["probe_us", "total_us"]
const STORE_PREFIX := "res://assets/_restricted_derivatives/map_bundles/textures/"
const MAX_LINES := 25

var _diffs := 0
var _sharing_ignored := false
var _auto_names_ignored := false


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var options := _options()
	for required: String in ["a", "b", "scene_a", "scene_b"]:
		if not options.has(required):
			printerr("MAP_COMPARE usage: -- a=<.mapbundle> b=<.mapbundle> scene_a=<.scene.res> scene_b=<.scene.res> [mask=<key,key>]")
			quit(2)
			return
	_sharing_ignored = String(options.get("sharing", "")) == "ignore"
	_auto_names_ignored = String(options.get("auto_names", "")) == "ignore"
	var header_mask: Array = MASK_HEADER.duplicate()
	if _sharing_ignored:
		header_mask.append_array(MASK_SHARING)
	for key: String in String(options.get("mask", "")).split(",", false):
		header_mask.append(key)
	var header_a: Dictionary = MapBundleFormat.read_header(options["a"], {})["header"]
	var header_b: Dictionary = MapBundleFormat.read_header(options["b"], {})["header"]
	_diffs = 0
	_diff_value(header_a, header_b, "header", header_mask)
	var header_diffs := _diffs
	_diffs = 0
	_diff_value(MapBundleFormat.read_derived(options["a"]), MapBundleFormat.read_derived(options["b"]), "derived", MASK_DERIVED)
	var derived_diffs := _diffs
	var scene_a: Variant = ResourceLoader.load(options["scene_a"], "PackedScene", ResourceLoader.CACHE_MODE_IGNORE)
	var scene_b: Variant = ResourceLoader.load(options["scene_b"], "PackedScene", ResourceLoader.CACHE_MODE_IGNORE)
	if scene_a == null or scene_b == null:
		printerr("MAP_COMPARE scene did not load a=%s b=%s" % [scene_a != null, scene_b != null])
		quit(3)
		return
	var dependencies_a := _dependencies(options["scene_a"])
	var dependencies_b := _dependencies(options["scene_b"])
	dependencies_a.sort()
	dependencies_b.sort()
	var dependencies_equal := dependencies_a == dependencies_b
	var tree_a := (scene_a as PackedScene).instantiate()
	var tree_b := (scene_b as PackedScene).instantiate()
	var prints_a: Dictionary = {}
	var prints_b: Dictionary = {}
	_flatten(tree_a, ".", prints_a)
	_flatten(tree_b, ".", prints_b)
	_diffs = 0
	for key: Variant in prints_a:
		if not prints_b.has(key):
			_report("scene " + str(key), "<present>", "<absent>")
		elif prints_a[key] != prints_b[key]:
			_report("scene " + str(key), prints_a[key], prints_b[key])
	for key: Variant in prints_b:
		if not prints_a.has(key):
			_report("scene " + str(key), "<absent>", "<present>")
	var scene_diffs := _diffs
	print("MAP_COMPARE header_diffs=%d derived_diffs=%d dependencies_equal=%s dependencies=%d nodes_a=%d nodes_b=%d scene_diffs=%d"
		% [header_diffs, derived_diffs, str(dependencies_equal).to_lower(), dependencies_a.size(),
			_node_count(prints_a), _node_count(prints_b), scene_diffs])
	tree_a.free()
	tree_b.free()
	quit(0 if header_diffs + derived_diffs + scene_diffs == 0 and dependencies_equal else 1)


func _options() -> Dictionary:
	var parsed: Dictionary = {}
	for argument: String in OS.get_cmdline_user_args():
		var at := argument.find("=")
		if at > 0:
			parsed[argument.substr(0, at)] = argument.substr(at + 1)
	return parsed


func _node_count(prints: Dictionary) -> int:
	var count := 0
	for key: Variant in prints:
		if str(key).ends_with("|@class"):
			count += 1
	return count


func _diff_value(a: Variant, b: Variant, path: String, mask: Array) -> void:
	if a is Dictionary and b is Dictionary:
		var keys: Dictionary = {}
		for key: Variant in a:
			keys[key] = true
		for key: Variant in b:
			keys[key] = true
		for key: Variant in keys:
			if str(key) in mask:
				continue
			if not a.has(key):
				_report(path + "." + str(key), "<absent>", b[key])
			elif not b.has(key):
				_report(path + "." + str(key), a[key], "<absent>")
			else:
				_diff_value(a[key], b[key], path + "." + str(key), mask)
	elif a is Array and b is Array:
		if a.size() != b.size():
			_report(path + ".size", a.size(), b.size())
		for index: int in mini(a.size(), b.size()):
			_diff_value(a[index], b[index], path + "[%d]" % index, mask)
	elif typeof(a) != typeof(b) or a != b:
		_report(path, a, b)


func _report(path: String, a: Variant, b: Variant) -> void:
	_diffs += 1
	if _diffs <= MAX_LINES:
		print("DIFF ", path, "  a=", str(a).left(120), "  b=", str(b).left(120))


func _dependencies(scene_path: String) -> Array:
	var rows: Array = []
	for row: String in ResourceLoader.get_dependencies(scene_path):
		if _sharing_ignored and row.contains(STORE_PREFIX):
			continue
		rows.append(row)
	return rows


## A node name Godot made up, `@Class@N`: N counts every such node made in the process.
func _auto_name_class(node_name: String) -> String:
	if not node_name.begins_with("@") or node_name.count("@") != 2 or not node_name.right(-(node_name.rfind("@") + 1)).is_valid_int():
		return ""
	return node_name.substr(1, node_name.rfind("@") - 1)


func _flatten(node: Node, path: String, out: Dictionary) -> void:
	out[path + "|@class"] = node.get_class()
	for property: Dictionary in node.get_property_list():
		if not (int(property["usage"]) & PROPERTY_USAGE_STORAGE):
			continue
		var name := str(property["name"])
		if name == "script" or name == "owner":
			continue
		out[path + "|" + name] = _fingerprint(node.get(name), 0)
	for meta: Variant in node.get_meta_list():
		out[path + "|meta:" + str(meta)] = _fingerprint(node.get_meta(meta), 0)
	var seen_auto: Dictionary = {}
	for child: Node in node.get_children():
		var child_name := str(child.name)
		var auto_class := _auto_name_class(child_name) if _auto_names_ignored else ""
		if not auto_class.is_empty():
			var position := int(seen_auto.get(auto_class, 0))
			seen_auto[auto_class] = position + 1
			child_name = "@%s@#%d" % [auto_class, position]
		_flatten(child, child_name if path == "." else path + "/" + child_name, out)


func _fingerprint(value: Variant, depth: int) -> String:
	if _sharing_ignored and value is Texture2D:
		var image := (value as Texture2D).get_image()
		if image != null and not image.is_empty():
			return "tex:" + StoreScript.image_key(image)
	if value is Resource:
		var resource := value as Resource
		var resource_path := resource.resource_path
		var embedded := resource_path.is_empty() or resource_path.contains("::")
		if not embedded:
			return "ext:" + resource_path
		if depth > 6:
			return "deep:" + resource.get_class()
		if resource is Image:
			return "img:%s" % _digest((resource as Image).get_data())
		var text := resource.get_class() + "{"
		for property: Dictionary in resource.get_property_list():
			if not (int(property["usage"]) & PROPERTY_USAGE_STORAGE):
				continue
			var name := str(property["name"])
			if name == "resource_path" or (name == "resource_name" and resource.resource_name == ""):
				continue
			text += name + "=" + _fingerprint(resource.get(name), depth + 1) + ";"
		for meta: Variant in resource.get_meta_list():
			text += "meta:" + str(meta) + "=" + _fingerprint(resource.get_meta(meta), depth + 1) + ";"
		return text + "}"
	if value is Object:
		return "obj:" + (value as Object).get_class()
	if value is Array:
		var parts := PackedStringArray()
		for element: Variant in value:
			parts.append(_fingerprint(element, depth + 1))
		return "[" + ",".join(parts) + "]"
	if value is Dictionary:
		var pairs := PackedStringArray()
		for key: Variant in value:
			pairs.append(str(key) + ":" + _fingerprint(value[key], depth + 1))
		return "{" + ",".join(pairs) + "}"
	if value is PackedByteArray or value is PackedFloat32Array or value is PackedVector3Array or value is PackedInt32Array \
			or value is PackedVector2Array or value is PackedColorArray or value is PackedFloat64Array or value is PackedInt64Array:
		return "%s#%d:%s" % [type_string(typeof(value)), value.size(), _digest(var_to_bytes(value))]
	return var_to_str(value)


func _digest(bytes: PackedByteArray) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA1)
	context.update(bytes)
	return context.finish().hex_encode().left(12)
