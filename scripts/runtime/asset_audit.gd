extends Node
## Audit shipped maps with --headless -- --asset-audit --audit-out=<absolute.json>.
## Engine flags --scene and --main-pack abort exported builds. Compare via audit_pack_assets.py diff.

const MapArena = preload("res://scripts/adapters/maps/map_arena.gd")
const MapDressing = preload("res://scripts/presentation/maps/map_dressing.gd")
const MapItems = preload("res://scripts/presentation/maps/map_items.gd")
const MapItemRules = preload("res://scripts/domain/maps/map_item_rules.gd")
const MapSpeakerRules = preload("res://scripts/domain/maps/map_speaker_rules.gd")
const ContentBoot = preload("res://scripts/adapters/content/content_boot.gd")
const ContentServices = preload("res://scripts/adapters/content/content_services.gd")

## `scripts/bootstrap/main.gd` repeats this literal rather than load this script and
## everything it imports; a test holds the two together.
const FLAG: String = "--asset-audit"

const SCHEMA: int = 1
## A print is only an event when it says something is wrong; the rest is progress chatter.
const PRINT_KEYWORDS: Array[String] = ["missing", "unavailable", "not found", "absent", "fallback",
	"refused", "failed", "cannot", "unreadable", "invalid", "no_graph", "not staged", "not in build"]

## `OS.add_logger` calls it from whichever thread logged, hence the mutex.
class AuditLogger extends Logger:
	var _mutex: Mutex = Mutex.new()
	var _events: Array[Dictionary] = []
	var _ignored_prints: int = 0
	var recording: bool = false

	func _log_error(_function: String, _file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if not recording:
			return
		var kind: String = "error"
		if error_type == ERROR_TYPE_WARNING:
			kind = "warning"
		elif error_type == ERROR_TYPE_SCRIPT:
			kind = "script_error"
		elif error_type == ERROR_TYPE_SHADER:
			kind = "shader_error"
		var text: String = rationale if not rationale.is_empty() else code
		_mutex.lock()
		_events.append({"kind": kind, "text": text})
		_mutex.unlock()

	func _log_message(message: String, error: bool) -> void:
		if not recording:
			return
		var text: String = message.strip_edges()
		if text.is_empty():
			return
		var lowered: String = text.to_lower()
		var named: bool = error
		if not named:
			for keyword: String in PRINT_KEYWORDS:
				if lowered.contains(keyword):
					named = true
					break
		_mutex.lock()
		if named:
			_events.append({"kind": "stderr" if error else "message", "text": text})
		else:
			_ignored_prints += 1
		_mutex.unlock()

	func take() -> Dictionary:
		_mutex.lock()
		var taken: Array[Dictionary] = _events.duplicate()
		var ignored: int = _ignored_prints
		_events.clear()
		_ignored_prints = 0
		_mutex.unlock()
		return {"events": taken, "ignored_prints": ignored}


var _logger: AuditLogger = AuditLogger.new()
var _options: Dictionary = {}


static func wanted(arguments: PackedStringArray) -> bool:
	return arguments.has(FLAG)


## Not under `--content-setup`: its resolver knows no asset, so every map would be
## reported missing. A refused content start already quits with its own code.
static func may_start() -> bool:
	return ContentServices.refusal().is_empty() and ContentServices.mode() != ContentBoot.MODE_SETUP


## The same code as an audit with nothing to audit, so a launcher reads one "could not
## run" code. A refused start ends with `ReleaseDataPack.EXIT_CONTENT_REFUSED` instead.
const EXIT_UNABLE: int = 3


## One line; "" when this process can audit.
static func unable_reason() -> String:
	var refusal: Dictionary = ContentServices.refusal()
	if not refusal.is_empty():
		return ("the content start was refused (reason=%s detail=%s), so there is nothing to audit" % [
			str(refusal.get("reason", "")), str(refusal.get("detail", ""))]).replace("\r", " ").replace("\n", " ")
	if ContentServices.mode() == ContentBoot.MODE_SETUP:
		var because: String = ""
		var resolver: Object = ContentServices.resolver()
		if resolver != null and resolver.has_method("because_reason"):
			because = str(resolver.call("because_reason"))
		return ("this process is showing the content setup (%s), which serves no content, so there is nothing to audit" % [
			"because=" + because if not because.is_empty() else "asked for with --content-setup"]).replace("\r", " ").replace("\n", " ")
	return ""


## Added to the root deferred, because the root is still setting up its children while
## a scene's `_ready` runs. A process that cannot audit fails at once rather than
## leave the caller waiting.
static func queue_start(host: Node) -> void:
	var arguments: PackedStringArray = OS.get_cmdline_user_args()
	if not wanted(arguments):
		return
	var why: String = unable_reason()
	if not why.is_empty():
		fail_unable(host.get_tree(), arguments, why)
		return
	var audit: Node = new()
	host.get_tree().root.add_child.call_deferred(audit)


## One `ASSET_AUDIT_FAILED <why>` line on stderr and the result file with a top-level
## `error`. A refused start keeps the exit code the autoload already asked for.
static func fail_unable(tree: SceneTree, arguments: PackedStringArray, why: String) -> void:
	printerr("ASSET_AUDIT_FAILED %s" % why)
	var result: Dictionary = {
		"schema": SCHEMA,
		"mode": "checkout" if OS.has_feature("editor") else "build",
		"godot": str(Engine.get_version_info().get("string", "")),
		"executable": OS.get_executable_path(),
		"audit_maps_source": "",
		"maps": {},
		"order": [],
		"wall_ms": 0,
		"error": why,
	}
	write_result(result, parse_arguments(arguments))
	if ContentServices.refusal().is_empty():
		tree.quit(EXIT_UNABLE)


func _ready() -> void:
	OS.add_logger(_logger)
	_options = parse_arguments(OS.get_cmdline_user_args())
	_run.call_deferred()


static func parse_arguments(arguments: PackedStringArray) -> Dictionary:
	var parsed: Dictionary = {}
	for argument: String in arguments:
		if not argument.begins_with("--"):
			continue
		var split: PackedStringArray = argument.trim_prefix("--").split("=", true, 1)
		parsed[split[0]] = split[1] if split.size() > 1 else true
	return parsed


func _run() -> void:
	# The booted scene is freed so its prints do not land among the audit's; two frames
	# let the tree finish its own startup first.
	await get_tree().process_frame
	await get_tree().process_frame
	var booted: Node = get_tree().current_scene
	if booted != null and booted != self:
		booted.queue_free()
		await get_tree().process_frame

	var listed: Dictionary = _map_list()
	var maps: Array[String] = listed["maps"]
	var result: Dictionary = {
		"schema": SCHEMA,
		"mode": "checkout" if OS.has_feature("editor") else "build",
		"godot": str(Engine.get_version_info().get("string", "")),
		"executable": OS.get_executable_path(),
		"audit_maps_source": str(listed["source"]),
		"maps": {},
		"order": maps,
	}
	print("ASSET_AUDIT_MAPS source=%s count=%d" % [result["audit_maps_source"], maps.size()])
	var started_ms: int = Time.get_ticks_msec()
	if not str(listed["error"]).is_empty():
		result["error"] = str(listed["error"])
		printerr("ASSET_AUDIT_FAILED %s" % result["error"])
	elif maps.is_empty():
		result["error"] = "no maps to audit: --audit-maps, version.json and release_surface.json all empty"
	for map_id: String in maps:
		var row: Dictionary = await audit_map(map_id)
		(result["maps"] as Dictionary)[map_id] = row
		print("ASSET_AUDIT_MAP %s load_error=%s events=%d ms=%d" % [map_id, str(row["load_error"]),
			(row["events"] as Array).size(), int(row["ms"])])
	result["wall_ms"] = Time.get_ticks_msec() - started_ms
	_write(result)
	get_tree().quit(0 if not result.has("error") else 3)


## Returns the row `audit_pack_assets.py diff` reads.
func audit_map(map_id: String) -> Dictionary:
	var holder: Node3D = Node3D.new()
	holder.name = "AuditHolder_%s" % map_id
	add_child(holder)
	var arena: MapArena = MapArena.new()
	arena.map_id = map_id
	# Without it the load builds no sky, light grid or speakers, as for a server.
	arena.load_extension = MapDressing.new()
	var began: int = Time.get_ticks_msec()
	_logger.take()
	_logger.recording = true
	var load_error: String = arena.load_into(holder)
	var navigation_error: String = ""
	if load_error.is_empty():
		navigation_error = arena.configure_navigation(holder.get_world_3d())
		# One frame, so nodes that report from `_ready` or a deferred call have reported.
		await get_tree().process_frame
	_logger.recording = false
	var heard: Dictionary = _logger.take()
	var status: Dictionary = {
		"load_source": str(arena.load_source),
		"bundle_refusal": arena.bundle_refusal,
		"sky": arena.sky_status,
		"light_grid": arena.light_grid_status,
		"navigation": navigation_error if not navigation_error.is_empty() else arena.navigation_status,
		"surfaces": arena.surface_count,
		"item_drops": arena.map_item_drops.size(),
		"spawn_points": arena.spawn_records.size(),
	}
	status.merge(witnesses(arena))
	status["speakers_authored"] = speakers_authored(arena)
	var events: Array = (heard["events"] as Array).duplicate()
	# The speaker bank skips an unreadable file silently; each one becomes an event here.
	var speaker_events: Array[Dictionary] = []
	if is_instance_valid(arena.speakers):
		var bank_status: Variant = arena.speakers.get("sound_status")
		if bank_status is Dictionary:
			var verified: int = 0
			for source: Variant in (bank_status as Dictionary):
				var state: String = str((bank_status as Dictionary)[source])
				if state == "verified_private_pcm":
					verified += 1
				else:
					speaker_events.append({"kind": "speaker_sound", "text": "%s: %s" % [str(source), state]})
			status["speaker_sounds_verified"] = verified
			status["speaker_sounds_named"] = (bank_status as Dictionary).size()
		var unknown: Variant = arena.speakers.get("unknown_sounds")
		if unknown is Array:
			for source: Variant in (unknown as Array):
				speaker_events.append({"kind": "speaker_sound", "text": "%s: unknown_to_the_sound_table" % str(source)})
	events.append_array(speaker_events)
	# Placement skips a pickup with an empty model payload silently, and a bundle load
	# draws none yet, so the lookup is made here.
	var item_events: Array[Dictionary] = _audit_item_models(arena, status)
	events.append_array(item_events)
	if not load_error.is_empty():
		events.append({"kind": "load_error", "text": load_error})
	var row: Dictionary = {
		"load_error": load_error,
		"status": status,
		"events": events,
		"ignored_prints": int(heard["ignored_prints"]),
		"ms": Time.get_ticks_msec() - began,
	}
	arena.release()
	holder.queue_free()
	await get_tree().process_frame
	return row


## A load given no extension builds none of these and says nothing, so the diff checks
## them: an audit that forgot the extension cannot read as a clean pass.
static func witnesses(arena: MapArena) -> Dictionary:
	return {
		"sky_built": is_instance_valid(arena.environment),
		"light_grid_built": is_instance_valid(arena.model_lighting),
		"speakers_built": is_instance_valid(arena.speakers),
	}


## The arena's own count when it decides whether to build a bank. 0 when the load
## failed or the reader is gone.
static func speakers_authored(arena: MapArena) -> int:
	if not is_instance_valid(arena.reader):
		return 0
	var records: Variant = arena.reader.get("entity_records")
	if not records is Array:
		return 0
	return MapSpeakerRules.from_entity_records(records as Array).size()


## Each payload must carry first-frame geometry: one that lost its vertices reads as a
## zero-size box and an invisible pickup.
func _audit_item_models(arena: MapArena, status: Dictionary) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	var catalogue: Dictionary = MapItems.catalogue_index()
	var wanted: Dictionary = {}
	for placement: Dictionary in MapItemRules.placements(arena.map_item_drops, MapItemRules.capture_gametype(arena.map_id)):
		var classname: String = str(placement.get("item_class", ""))
		if MapItems.ITEMS.has(classname):
			wanted[str((MapItems.ITEMS[classname] as Array)[0])] = classname
	var loaded: int = 0
	for model: String in wanted:
		var payload_path := str(catalogue.get(model, ""))
		var payload: Dictionary = MapItems.load_payload(payload_path)
		if payload.is_empty():
			var why := MapItems.payload_refusal(payload_path)
			found.append({"kind": "item_model", "text": "%s (%s): no catalogue payload could be read%s" % [model, str(wanted[model]), "" if why.is_empty() else " [" + why + "]"]})
		elif MapItems.payload_bounds(payload).size == Vector3.ZERO:
			found.append({"kind": "item_model", "text": "%s (%s): payload has no first-frame geometry" % [model, str(wanted[model])]})
		else:
			loaded += 1
	status["item_models_wanted"] = wanted.size()
	status["item_models_loaded"] = loaded
	return found


## `audit_maps_source` values.
const SOURCE_ARGUMENT := "argument"
const SOURCE_STORE := "store"
const SOURCE_VERSION_JSON := "version_json"
const SOURCE_RELEASE_SURFACE := "release_surface"
const RELEASE_SURFACE := "res://tools/release/release_surface.json"


func _map_list() -> Dictionary:
	var beside: String = OS.get_executable_path().get_base_dir().path_join("version.json")
	return map_list(_options, "" if OS.has_feature("editor") else beside)


## `{"maps", "source", "error"}`; the order of precedence is in the design doc. A
## store that cannot say is an error, never a fall-back to the release surface, which
## names maps no store need hold.
static func map_list(options: Dictionary, version_json: String = "") -> Dictionary:
	var maps: Array[String] = []
	var named: Variant = options.get("audit-maps", "")
	if named is String and not (named as String).is_empty():
		for part: String in (named as String).split(",", false):
			maps.append(part.strip_edges())
		return {"maps": maps, "source": SOURCE_ARGUMENT, "error": ""}
	if ContentServices.mode() == ContentServices.MODE_INSTALLED:
		return _store_map_list()
	if not version_json.is_empty() and FileAccess.file_exists(version_json):
		maps = _maps_from(version_json)
		if not maps.is_empty():
			return {"maps": maps, "source": SOURCE_VERSION_JSON, "error": ""}
	return {"maps": _maps_from(RELEASE_SURFACE), "source": SOURCE_RELEASE_SURFACE, "error": ""}


static func _store_map_list() -> Dictionary:
	var answer: Dictionary = ContentServices.resolver().map_set()
	var maps: Array[String] = []
	if not bool(answer.get("ok", false)):
		return {"maps": maps, "source": SOURCE_STORE, "error": "the installed store's map set is invalid, so there is no list of maps to audit: %s: %s" % [
			str(answer.get("reason", "")), str(answer.get("detail", ""))]}
	if not bool(answer.get("installed", false)):
		return {"maps": maps, "source": SOURCE_STORE, "error": "the installed store carries no maps (a generation without maps), so there is nothing to audit; --audit-maps names maps explicitly"}
	var ids: Variant = answer.get("map_ids", [])
	if ids is Array:
		for id: Variant in (ids as Array):
			maps.append(str(id))
	maps.sort()
	if maps.is_empty():
		return {"maps": maps, "source": SOURCE_STORE, "error": "the installed store's map set lists no map ids, so there is nothing to audit"}
	return {"maps": maps, "source": SOURCE_STORE, "error": ""}


static func _maps_from(path: String) -> Array[String]:
	var maps: Array[String] = []
	if not FileAccess.file_exists(path):
		return maps
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path).trim_prefix("﻿"))
	if parsed is Dictionary:
		for entry: Variant in (parsed as Dictionary).get("maps", []):
			maps.append(str(entry))
	return maps


func _write(result: Dictionary) -> void:
	write_result(result, _options)


## To the `--audit-out` file, else on one stdout line.
static func write_result(result: Dictionary, options: Dictionary) -> void:
	var text: String = JSON.stringify(result, "  ")
	var out: Variant = options.get("audit-out", "")
	if out is String and not (out as String).is_empty():
		var file: FileAccess = FileAccess.open(out as String, FileAccess.WRITE)
		if file == null:
			printerr("ASSET_AUDIT_FAILED could not write %s (error %d)" % [out, FileAccess.get_open_error()])
			return
		file.store_string(text)
		file.close()
		print("ASSET_AUDIT_WROTE %s" % out)
	else:
		print("ASSET_AUDIT_JSON %s" % text.replace("\n", " "))
