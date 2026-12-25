class_name SgMapWorkerProbe
extends SceneTree
## Says what process the staged root runs: whether the custom feature `editor` reached the template through
## project.binary, and the physics engine the settings select (the bundle key records it).


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	print("SG_MAP_WORKER_PROBE editor=%s template=%s debug=%s physics=%s version=%s name=%s" % [
		str(OS.has_feature("editor")).to_lower(), str(OS.has_feature("template")).to_lower(), str(OS.is_debug_build()).to_lower(),
		str(ProjectSettings.get_setting("physics/3d/physics_engine", "")).replace(" ", "_"),
		str(Engine.get_version_info()["string"]).replace(" ", "_"),
		str(ProjectSettings.get_setting("application/config/name", "")).replace(" ", "_")])
	quit(0)
