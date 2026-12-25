extends Node

const ContentBoot := preload("res://scripts/adapters/content/content_boot.gd")
const ContentServices := preload("res://scripts/adapters/content/content_services.gd")
const ContentSetupPaths := preload("res://scripts/adapters/content/content_setup_paths.gd")
const ScreenScene := preload("res://scenes/content_setup/content_setup.tscn")
const Capacity := preload("res://scripts/adapters/content/setup_capacity.gd")
const Manage := preload("res://scripts/presentation/content_setup/setup_manage.gd")

const SOURCE_HINT := ContentSetupPaths.PORTABLE_PREFERENCES

var _finished := false


static func wanted() -> bool:
	return ContentServices.mode() == ContentBoot.MODE_SETUP


## The app's `_ready` must return at once afterwards. Input is switched off too: the
## app's `_input` reads its HUD, which was never built.
static func take_over(app: Node) -> void:
	app.set_process(false)
	app.set_physics_process(false)
	app.set_process_input(false)
	app.set_process_shortcut_input(false)
	app.set_process_unhandled_input(false)
	app.set_process_unhandled_key_input(false)
	var host: Node = new()
	host.name = "ContentSetupHost"
	app.add_child(host)


## `OS.get_cmdline_args()` loses what the engine consumed, so `--headless` and a checkout's
## `--path` are rebuilt; a window mode or rendering driver is not carried.
static func engine_arguments() -> PackedStringArray:
	var arguments := PackedStringArray()
	if DisplayServer.get_name() == "headless":
		arguments.append("--headless")
	if OS.has_feature("editor"):
		var project := FileAccess.open("res://project.godot", FileAccess.READ)
		if project != null:
			arguments.append("--path")
			arguments.append(project.get_path_absolute().get_base_dir())
	arguments.append_array(OS.get_cmdline_args())
	return arguments


func _ready() -> void:
	# Installed launchers own the setup window, including recovery when the
	# game detects an incompatible store after the launcher's initial check.
	if OS.get_environment("SG_WINDOWS_INSTALL") == "1" and OS.get_environment("SG_NATIVE_SETUP") == "1":
		get_tree().quit(42)
		return
	var tabletop := OS.get_environment("SG_SETUP_V2") == "1"
	var windows_install := OS.get_environment("SG_WINDOWS_INSTALL") == "1"
	if tabletop and OS.get_environment("SG_SETUP_MODE") == "manage":
		var menu := Manage.new()
		menu.action_requested.connect(func(code: int) -> void: get_tree().quit(code))
		menu.shortcut_requested.connect(_shortcut.bind(menu))
		add_child(menu)
		return
	var screen := ScreenScene.instantiate()
	if tabletop:
		screen.set("capacity_probe", Capacity.measure)
		screen.set("allow_destination", not windows_install and not bool(_store().get("explicit", true)))
		var config := ConfigFile.new()
		if config.load(SOURCE_HINT) == OK:
			var hint := String(config.get_value("setup", "source", ""))
			if hint.is_absolute_path() and not hint.replace("\\", "/").begins_with("//"):
				screen.set("previous_source", hint)
		screen.tree_exiting.connect(_remember.bind(screen))
		if not windows_install:
			screen.connect("shortcut_requested", _shortcut.bind(screen))
			screen.connect("manage_requested", func() -> void: get_tree().quit(41))
	var because := _because()
	if not because.is_empty():
		screen.call("set_start_reason", because)
	add_child(screen)
	screen.connect("leave_requested", _on_leave)
	screen.connect("restart_requested", _on_restart)
	var store := _store()
	print("CONTENT_SETUP_SHOWN%s store=%s" % ["" if because.is_empty() else " because=" + because,
		String(store["value"] if store["ok"] else store["path"])])


## "" when the setup was asked for rather than chosen by the game.
func _because() -> String:
	var resolver := ContentServices.resolver()
	if resolver.has_method("because_reason"):
		return String(resolver.call("because_reason"))
	return ""


func _store() -> Dictionary:
	return ContentSetupPaths.process_store(OS.get_cmdline_user_args())


func _remember(screen: Node) -> void:
	var source := String(screen.call("verified_source"))
	if source.is_absolute_path():
		var config := ConfigFile.new()
		config.load(SOURCE_HINT)
		if screen.get("allow_destination"):
			config.set_value("setup", "store", String(screen.call("flow").store_path()))
		config.set_value("setup", "source", source)
		config.save(SOURCE_HINT)


func _shortcut(screen: Node) -> void:
	var app := OS.get_environment("SG_SETUP_APP_ROOT").path_join("Smokin' Guns.exe")
	var ok := OS.execute(app, PackedStringArray(["--desktop-shortcut"])) == 0
	screen.call("shortcut_result", ok)


func _on_leave() -> void:
	if _finished:
		return
	_finished = true
	print("CONTENT_SETUP_LEAVE")
	get_tree().quit(0)


func _on_restart() -> void:
	if _finished:
		return
	_finished = true
	var store := _store()
	if not store["ok"]:
		printerr("CONTENT_SETUP_RESTART_REFUSED %s" % String(store["path"]))
		get_tree().quit(0)
		return
	var arguments := ContentSetupPaths.restart_arguments(engine_arguments(), OS.get_cmdline_user_args(),
		String(store["value"]))
	print("CONTENT_SETUP_RESTART %s" % JSON.stringify(arguments))
	if OS.get_environment("SG_SETUP_V2") == "1":
		get_tree().quit(40)
		return
	OS.set_restart_on_exit(true, arguments)
	get_tree().quit(0)
