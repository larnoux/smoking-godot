extends Node

const ContentBoot := preload("res://scripts/adapters/content/content_boot.gd")
const ContentRuntime := preload("res://scripts/adapters/content/content_runtime.gd")
const ContentServices := preload("res://scripts/adapters/content/content_services.gd")
const ContentSetupPaths := preload("res://scripts/adapters/content/content_setup_paths.gd")
const MapPackChecks := preload("res://scripts/adapters/content/map_pack_checks.gd")
const MapPackMount := preload("res://scripts/adapters/content/map_pack_mount.gd")

## Loaded, never preloaded: it references the map scripts, the arena's whole closure.
const MAP_GAME_FORMAT := "res://scripts/adapters/release/map_game_format.gd"

## 1 is the test guard and a server that could not open its port, 3 the asset audit with no
## maps, 4 a checkout's audit start whose script is not in the build.
const EXIT_CONTENT_REFUSED := 5

## Beside the executable, where `build_release.ps1` stages them.
const PACK_NAMES := ["MapData.pck", "Content.pck"]
const MAP_PACK_FOLDER := "maps"
## Must match where `build_release.ps1 -PackStore` puts the store.
const BESIDE_STORE_FOLDER := "content"


var _content_refused := false
var _skip_legacy_map_pack := false


func _init() -> void:
	if not OS.has_feature("editor") and ProjectSettings.get_setting("installer/portable", false):
		if OS.get_environment("SG_SETUP_V2") != "1":
			if DisplayServer.get_name() != "headless":
				OS.alert("Open Smokin' Guns.exe next to GameData to prepare and play the game.", "Smokin' Guns")
			_content_refused = true
			return
		ProjectSettings.set_setting("hd_menu/content_root", OS.get_executable_path().get_base_dir().path_join("hd_menu"))
	_select_content()


func _select_content() -> void:
	var arguments := OS.get_cmdline_user_args()
	var role := ContentRuntime.role_for(arguments)
	var facts := _start_facts()
	var chosen := ContentBoot.select(arguments, role, ContentRuntime.describe(), true, -1, facts)
	# A compatible active generation in "content" or a portable store plays without transferring ownership.
	if ProjectSettings.get_setting("installer/portable", false) \
			and chosen.get("reason", "") == ContentBoot.REASON_CONTENT_ABSENT:
		var base := ContentSetupPaths.local_data_dir()
		var stores := PackedStringArray([base.path_join("SmokinGunsGodot/content")])
		if OS.get_environment("SG_WINDOWS_INSTALL") == "1":
			stores.insert(0, base.path_join("SmokinGunsGodot/compact47"))
			var saved := ContentSetupPaths.previous_store(base)
			if not stores.has(saved):
				stores.insert(0, saved)
		for legacy in stores:
			if not FileAccess.file_exists(legacy.path_join("active.json")):
				continue
			var fallback := facts.duplicate()
			fallback[ContentBoot.FACT_DEFAULT_STORE] = legacy
			var previous := ContentBoot.select(arguments, role, ContentRuntime.describe(), true, -1, fallback)
			if previous.get("mode", "") == ContentServices.MODE_INSTALLED:
				chosen = previous
				break
	var maps_line := ""
	if bool(chosen.get("ok", false)) and String(chosen.get("mode", "")) == ContentServices.MODE_INSTALLED:
		# Checked before installing, so a default-store refusal can still lead to the setup: a quit cannot be undone.
		var checked := _check_generation_maps(chosen["resolver"])
		if bool(checked.get("ok", false)):
			maps_line = String(checked.get("line", ""))
		else:
			# Drops the refused generation's resolver, the only holder of its lease.
			chosen = _after_refused_maps(chosen, checked, role)
	if not ContentServices.install(chosen):
		_refuse_start()
		return
	var route := String(chosen.get("route", ""))
	if ContentServices.mode() == ContentServices.MODE_INSTALLED:
		# Second lock, failing closed: no line means the checks were abandoned by a runtime error.
		if maps_line.is_empty():
			ContentServices.refuse(MapPackChecks.MAP_CHECKS_INCOMPLETE,
				"the map checks did not finish (no CONTENT_MAPS line and no refusal)")
			_refuse_start()
			return
		# The store path is last because it may hold spaces.
		print("CONTENT_BOOT mode=%s generation=%s checked=%s%s store=%s" % [ContentServices.mode(),
			ContentServices.resolver().selected_generation(), chosen.get("checked", "unchecked"),
			"" if route.is_empty() else " route=" + route, ContentServices.store_root()])
		print(maps_line)
		if route == ContentBoot.ROUTE_BESIDE_STORE:
			print("CONTENT_STORE_CHOSEN %s" % chosen.get("chosen_because", ""))
		if not String(chosen.get("stamp_note", "")).is_empty():
			printerr("CONTENT_BOOT_NOTE %s" % chosen["stamp_note"])
	elif ContentServices.mode() == ContentBoot.MODE_SETUP:
		if route.is_empty():
			print("CONTENT_BOOT mode=%s" % ContentServices.mode())
		else:
			print("CONTENT_BOOT mode=%s route=%s reason=%s" % [ContentServices.mode(), route,
				chosen.get("reason", "")])
	elif route == ContentBoot.ROUTE_LEGACY_PACKS:
		# An editor or `--script` development start prints nothing: it is every ordinary run.
		print("CONTENT_BOOT mode=%s route=%s" % [ContentServices.mode(), route])


## The one place that asks the engine for the facts `ContentBoot.select` cannot ask for itself.
func _start_facts() -> Dictionary:
	if not OS.has_feature("editor") and ProjectSettings.get_setting("installer/portable", false):
		return {ContentBoot.FACT_EXPORTED: true, ContentBoot.FACT_DEFAULT_STORE:
			ContentSetupPaths.default_store(ContentSetupPaths.local_data_dir())}
	return start_facts(not OS.has_feature("editor"), OS.get_executable_path().get_base_dir(),
		ContentSetupPaths.local_data_dir())


## Not exported: only `exported`, since beside the editor binary is no store of this game. A legacy
## pack beside a shipped build answers no store either. The beside-store path is given unchecked.
static func start_facts(exported: bool, executable_dir: String, local_data_dir: String) -> Dictionary:
	var facts := {ContentBoot.FACT_EXPORTED: exported}
	if not exported:
		return facts
	var beside := executable_dir.replace("\\", "/")
	var legacy := false
	for name: String in PACK_NAMES:
		if FileAccess.file_exists(beside.path_join(name)):
			legacy = true
	facts[ContentBoot.FACT_LEGACY_PACKS] = legacy
	if not legacy:
		if not beside.is_empty():
			facts[ContentBoot.FACT_BESIDE_STORE] = beside.path_join(BESIDE_STORE_FOLDER)
		facts[ContentBoot.FACT_DEFAULT_STORE] = ContentSetupPaths.default_store(local_data_dir)
	return facts


## What replaces a selection whose map checks refused; `checked` is `{}` when they were abandoned.
## The default store may lead to the setup; the beside store refuses naming its folder.
func _after_refused_maps(chosen: Dictionary, checked: Dictionary, role: Array) -> Dictionary:
	var reason := String(checked.get("reason", ""))
	var detail := String(checked.get("detail", ""))
	if checked.is_empty():
		reason = MapPackChecks.MAP_CHECKS_INCOMPLETE
		detail = "the map checks did not finish (no CONTENT_MAPS line and no refusal)"
	elif reason.is_empty():
		reason = MapPackChecks.MAP_CHECKS_INCOMPLETE
		detail = "a map check refused without saying why"
	if String(chosen.get("route", "")) == ContentBoot.ROUTE_DEFAULT_STORE:
		return ContentBoot.default_store_refused(reason, detail, String(chosen.get("store_root", "")), role)
	if String(chosen.get("route", "")) == ContentBoot.ROUTE_BESIDE_STORE:
		return ContentBoot.beside_store_refused(reason, detail, String(chosen.get("store_root", "")))
	return {"ok": false, "reason": reason, "detail": detail}


## `{"ok": true, "line": <CONTENT_MAPS line>}` or a refusal. Changes nothing in `ContentServices`.
func _check_generation_maps(resolver: RefCounted) -> Dictionary:
	var map_set: Dictionary = resolver.map_set()
	var plan := MapPackMount.plan(resolver.mode(), OS.has_feature("editor"), map_set)
	if plan["action"] == MapPackMount.ACTION_REFUSE:
		return _map_refusal(plan)
	if plan["action"] != MapPackMount.ACTION_MOUNT:
		return {"ok": true, "line": "CONTENT_MAPS source=none"}
	var mounted := MapPackMount.mount(plan["pack_path"])
	if not mounted["ok"]:
		return _map_refusal(mounted)
	_skip_legacy_map_pack = plan["skip_legacy_map_pack"]
	# Not trusted on the registration's hash alone: a start fails loudly rather than play unverified content.
	var read := MapPackChecks.read_record(map_set["record_path"])
	if not read["ok"]:
		return _map_refusal(read)
	var probed := MapPackChecks.probe(read["record"], map_set["map_ids"])
	if not probed["ok"]:
		return _map_refusal(probed)
	var game_format := _game_format()
	if not game_format["ok"]:
		return _map_refusal(game_format)
	var compatible := MapPackChecks.compatible(read["record"], game_format["expected"])
	if not compatible["ok"]:
		return _map_refusal(compatible)
	return {"ok": true, "line": "CONTENT_MAPS source=generation maps=%d probed_files=%d hashed_mb=%.1f probe_ms=%d pack=%s" % [
		plan["map_count"], probed["files"], float(probed["hashed_bytes"]) / 1048576.0, probed["msec"], plan["pack_path"]]}


## `load` may return an unparsable script, and a script can answer anything: no answer is a refusal.
func _game_format() -> Dictionary:
	var script := load(MAP_GAME_FORMAT) as GDScript
	if script == null or not script.can_instantiate():
		return {"ok": false, "reason": MapPackChecks.MAP_FORMAT_MISMATCH,
			"detail": "%s did not answer: the script is missing or does not compile in this build" % MAP_GAME_FORMAT}
	var answer: Variant = script.call("expected")
	if typeof(answer) != TYPE_DICTIONARY:
		return {"ok": false, "reason": MapPackChecks.MAP_FORMAT_MISMATCH,
			"detail": "%s did not answer: expected() returned %s, not a Dictionary" % [MAP_GAME_FORMAT, type_string(typeof(answer))]}
	return {"ok": true, "expected": answer}


## A missing reason stays missing: `_after_refused_maps` makes it `map_checks_incomplete`.
func _map_refusal(refusal: Dictionary) -> Dictionary:
	return {"ok": false, "reason": String(refusal.get("reason", "")), "detail": String(refusal.get("detail", ""))}


func _refuse_start() -> void:
	var refusal := ContentServices.refusal()
	printerr("CONTENT_BOOT_REFUSED reason=%s detail=%s" % [
		refusal.get("reason", "content_already_selected"), refusal.get("detail", "")])
	_content_refused = true
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		tree.quit(EXIT_CONTENT_REFUSED)


## A later `quit(0)` (a script's, the main scene's) must not turn a refusal into success.
func _exit_tree() -> void:
	if _content_refused and get_tree() != null:
		get_tree().quit(EXIT_CONTENT_REFUSED)


func _ready() -> void:
	# Asked again: in `_init`, `Engine.get_main_loop()` is not promised to be the tree.
	if _content_refused:
		get_tree().quit(EXIT_CONTENT_REFUSED)
		return
	## `editor` covers the editor and `--script` runs; an exported build reports false.
	if OS.has_feature("editor") or ProjectSettings.get_setting("installer/portable", false):
		return
	var beside := OS.get_executable_path().get_base_dir()
	for name: String in PACK_NAMES:
		var path := beside.path_join(name)
		if not FileAccess.file_exists(path):
			# Not an error: the map layer reports a missing map with its own reason.
			print("RELEASE_DATA_PACK absent %s" % name)
			continue
		if name == MapPackMount.LEGACY_MAP_PACK_NAME and _skip_legacy_map_pack:
			print("RELEASE_DATA_PACK skipped %s (maps come from the content generation)" % name)
			continue
		# Packs add lanes that could not be exported; a silent override would be very hard to diagnose.
		if ProjectSettings.load_resource_pack(path, false):
			print("RELEASE_DATA_PACK mounted %s" % name)
		else:
			printerr("RELEASE_DATA_PACK failed to mount %s" % path)
	if not OS.has_feature("web"):
		_mount_map_packs(beside.path_join(MAP_PACK_FOLDER))


func _mount_map_packs(folder: String) -> void:
	var started := Time.get_ticks_msec()
	var mounted := 0
	for name: String in DirAccess.get_files_at(folder) if DirAccess.dir_exists_absolute(folder) else PackedStringArray():
		if name.get_extension() != "pck":
			continue
		if ProjectSettings.load_resource_pack(folder.path_join(name), false):
			mounted += 1
		else:
			printerr("RELEASE_DATA_PACK failed to mount %s" % folder.path_join(name))
	if mounted > 0:
		print("RELEASE_DATA_PACK mounted %s/ packs=%d ms=%d" % [MAP_PACK_FOLDER, mounted, Time.get_ticks_msec() - started])
