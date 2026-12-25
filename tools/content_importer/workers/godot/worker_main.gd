extends Node
## Headless content worker:
##   <dir>/<stem>.exe --headless -- --mode <mode> --request <request.json> --result <result.json>
## <stem>.exe is a copy of the release export template, with this project's <stem>.pck beside it: the templates
## refuse --main-pack. The request file holds a JSON object ({} for identity); stdout is not part of the protocol.
## Exit 0 ok, 2 bad request, 4 failed. Godot's rename over an existing file is delete-then-move, so the result path
## must not exist at start (exit 2, nothing written) and the result is renamed from <result>.tmp into it.

const Probe := preload("probe_scene.gd")
const Media := preload("media_probe.gd")

const SCHEMA := "sg.content.worker_result/1"
const EXIT_OK := 0
const EXIT_BAD_REQUEST := 2
const EXIT_FAILED := 4
const MODES := ["identity", "serialize-probe", "consume-probe", "lease-hold"]
const EXPECT_KEYS := ["face_count", "vertex_count", "node_count", "collision_face_count", "collision_sha256"]

var _mode := ""
var _error := ""
var _exit_code := EXIT_OK
var _outputs: Array = []
var _metrics: Dictionary = {}


func _ready() -> void:
	var code := await _run()
	get_tree().quit(code)


func _run() -> int:
	var args := _parse_args(OS.get_cmdline_user_args())
	var result_path := str(args.get("result", ""))
	if result_path.is_empty():
		printerr("content worker: --result <file> is required")
		return EXIT_BAD_REQUEST
	if FileAccess.file_exists(result_path):
		printerr("content worker: result path already exists, refusing to touch it: %s" % result_path)
		return EXIT_BAD_REQUEST
	_mode = str(args.get("mode", ""))
	if _mode.is_empty():
		_bad_request("missing_mode")
		return _finish(result_path)
	if not MODES.has(_mode):
		_bad_request("unknown_mode")
		return _finish(result_path)
	var request_path := str(args.get("request", ""))
	if request_path.is_empty():
		_bad_request("missing_request_argument")
		return _finish(result_path)
	if not FileAccess.file_exists(request_path):
		_bad_request("request_not_found")
		return _finish(result_path)
	# JSON.new().parse() reports through its return value; parse_string() also logs an engine ERROR.
	var parser := JSON.new()
	if parser.parse(FileAccess.get_file_as_string(request_path)) != OK:
		_bad_request("request_unparsable")
		return _finish(result_path)
	var parsed: Variant = parser.data
	if not (parsed is Dictionary):
		_bad_request("request_unparsable")
		return _finish(result_path)
	var request: Dictionary = parsed

	match _mode:
		"identity":
			pass
		"serialize-probe":
			if _require(request, ["out_dir"]):
				_serialize_probe(request)
		"consume-probe":
			if _require(request, ["pack", "expect"]):
				await _consume_probe(request)
		"lease-hold":
			if _require(request, ["file", "hold_seconds", "marker"]):
				_lease_hold(request)
	return _finish(result_path)


func _parse_args(user_args: PackedStringArray) -> Dictionary:
	var out := {}
	var i := 0
	while i < user_args.size():
		var arg := user_args[i]
		if arg.begins_with("--"):
			var value := ""
			if i + 1 < user_args.size() and not user_args[i + 1].begins_with("--"):
				value = user_args[i + 1]
				i += 1
			out[arg.substr(2)] = value
		i += 1
	return out


func _bad_request(token: String) -> void:
	_error = token
	_exit_code = EXIT_BAD_REQUEST


func _failed(token: String) -> void:
	if _error.is_empty():
		_error = token
		_exit_code = EXIT_FAILED


func _require(request: Dictionary, names: Array) -> bool:
	for field in names:
		if not request.has(field) or request[field] == null:
			_bad_request("missing_field_%s" % field)
			return false
	return true


func _engine_block() -> Dictionary:
	var info := Engine.get_version_info()
	return {
		"version": str(info.get("string", "")),
		"hash": str(info.get("hash", "")),
		"physics": str(ProjectSettings.get_setting("physics/3d/physics_engine", "")),
		"platform": OS.get_name(),
		"arch": Engine.get_architecture_name(),
		"headless": DisplayServer.get_name() == "headless",
		"is_export_template": not OS.has_feature("editor"),
	}


func _finish(result_path: String) -> int:
	var result := {
		"schema": SCHEMA,
		"mode": _mode,
		"ok": _error.is_empty(),
		"error": null if _error.is_empty() else _error,
		"engine": _engine_block(),
		"outputs": _outputs,
		"metrics": _metrics,
	}
	if not _write_result(result_path, result):
		return EXIT_FAILED
	return _exit_code


func _write_result(result_path: String, result: Dictionary) -> bool:
	var tmp_path := result_path + ".tmp"
	var file := FileAccess.open(tmp_path, FileAccess.WRITE)
	if file == null:
		printerr("content worker: cannot write %s (error %d)" % [tmp_path, FileAccess.get_open_error()])
		return false
	file.store_string(JSON.stringify(result, "  ", true))
	file.flush()
	file.close()
	var err := DirAccess.rename_absolute(tmp_path, result_path)
	if err != OK:
		printerr("content worker: cannot rename %s into place (error %d)" % [tmp_path, err])
		return false
	return true


func _file_entry(base_dir: String, relative: String) -> Dictionary:
	var full := base_dir.path_join(relative)
	return {
		"path": relative,
		"size": FileAccess.get_file_as_bytes(full).size(),
		"sha256": FileAccess.get_sha256(full),
	}


func _serialize_probe(request: Dictionary) -> void:
	var out_dir := str(request["out_dir"])
	var made := DirAccess.make_dir_recursive_absolute(out_dir)
	if made != OK:
		_failed("out_dir_unavailable")
		_metrics["godot_error"] = made
		return
	var root := Probe.build_scene()
	var metrics := Probe.measure(root)
	var packed := PackedScene.new()
	packed.resource_scene_unique_id = "ProbeScene"
	var pack_err := packed.pack(root)
	root.free()
	if pack_err != OK:
		_failed("scene_pack_failed")
		return
	var scene_path := out_dir.path_join(Probe.SCENE_FILE)
	var save_err := ResourceSaver.save(packed, scene_path)
	if save_err != OK:
		_failed("scene_save_failed")
		_metrics["godot_error"] = save_err
		return
	var pck_path := out_dir.path_join(Probe.PACK_FILE)
	var packer := PCKPacker.new()
	if packer.pck_start(pck_path) != OK:
		_failed("pck_start_failed")
		return
	if packer.add_file(Probe.VIRTUAL_SCENE_PATH, scene_path) != OK:
		_failed("pck_add_file_failed")
		return
	if packer.flush() != OK:
		_failed("pck_flush_failed")
		return
	_outputs.append(_file_entry(out_dir, Probe.SCENE_FILE))
	_outputs.append(_file_entry(out_dir, Probe.PACK_FILE))
	_metrics = metrics


func _consume_probe(request: Dictionary) -> void:
	var pack_path := str(request["pack"])
	if not (request["expect"] is Dictionary):
		_bad_request("bad_field_expect")
		return
	var expect: Dictionary = request["expect"]
	if not FileAccess.file_exists(pack_path):
		_bad_request("pack_not_found")
		return
	if not ProjectSettings.load_resource_pack(pack_path, false):
		_failed("pack_mount_failed")
		return
	if not ResourceLoader.exists(Probe.VIRTUAL_SCENE_PATH):
		_failed("scene_not_in_pack")
		return
	var packed := ResourceLoader.load(Probe.VIRTUAL_SCENE_PATH, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		_failed("scene_load_failed")
		return
	var instance := packed.instantiate() as Node3D
	if instance == null:
		_failed("scene_instantiate_failed")
		return
	var measured := Probe.measure(instance)
	var mismatches: Array = []
	for key in EXPECT_KEYS:
		if expect.has(key) and expect[key] != measured[key]:
			mismatches.append(key)
	if not bool(measured["meta_ok"]):
		mismatches.append("metadata")
	measured["mismatches"] = mismatches
	_metrics = measured
	if not mismatches.is_empty():
		_failed("%s_mismatch" % mismatches[0])

	add_child(instance)
	for i in range(3):
		await get_tree().physics_frame
	var ray := Probe.ray_probe(instance)
	_metrics["raycast"] = ray
	if not bool(ray.get("hit", false)):
		_failed("raycast_missed_collision")
	remove_child(instance)
	instance.free()

	if request.has("glb") and request["glb"] != null:
		var glb := Media.load_glb(str(request["glb"]))
		_metrics["glb"] = glb["info"]
		if glb["error"] != "":
			if glb["error"] == "glb_not_found":
				_bad_request("glb_not_found")
			else:
				_failed(glb["error"])
	if request.has("wav") and request["wav"] != null:
		var wav := Media.load_wav(str(request["wav"]))
		_metrics["wav"] = wav["info"]
		if wav["error"] != "":
			_failed(wav["error"])
	if request.has("ogg") and request["ogg"] != null:
		var ogg := Media.load_ogg(str(request["ogg"]))
		_metrics["ogg"] = ogg["info"]
		if ogg["error"] != "":
			_failed(ogg["error"])


func _lease_hold(request: Dictionary) -> void:
	var path := str(request["file"])
	var hold_ms := int(float(request["hold_seconds"]) * 1000.0)
	var held := FileAccess.open(path, FileAccess.READ)
	if held == null:
		_failed("lease_open_failed")
		_metrics["godot_error"] = FileAccess.get_open_error()
		return
	var marker := FileAccess.open(str(request["marker"]), FileAccess.WRITE)
	if marker == null:
		held.close()
		_failed("marker_write_failed")
		_metrics["godot_error"] = FileAccess.get_open_error()
		return
	marker.store_string("held")
	marker.close()
	var started := Time.get_ticks_msec()
	while Time.get_ticks_msec() - started < hold_ms:
		OS.delay_msec(20)
	held.close()
	_metrics["held_ms"] = Time.get_ticks_msec() - started
