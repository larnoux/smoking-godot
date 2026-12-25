extends "res://scripts/presentation/weapons/weapon_light_mode.gd"

const Reflection = preload("res://scripts/presentation/weapons/weapon_reflection_sky.gd")
const SunAndShade = preload("res://scripts/presentation/weapons/weapon_sun_and_shade.gd")

var sun := SunAndShade.new()
var _view: Node3D
var _prepare: Callable
var _version := -1


func attach_look(prepare: Callable) -> void:
	_prepare = prepare
	if not rig.uses_original_lighting():
		rig.select_mode(self)


func detach_look() -> void:
	_prepare = Callable()
	if rig.active_mode == self:
		rig.select_mode(null)


func activate(view: Node3D) -> void:
	_view = view
	rig.set_view_follow(view.get("_source_camera"), view.get("_view_camera"))
	if _prepare.is_valid():
		_prepare.call()
	else:
		apply_profile(view, "live")


func apply_profile(view: Node, sky: String, join_edges := false, tuning: Dictionary = {}) -> String:
	_version = Reflection.version
	var note := Reflection.apply_sky(rig, sky, view, join_edges)
	var capture := Reflection.surroundings(view)
	if capture != null and not capture.get("legacy"):
		var environment: Environment = rig.view_environment()
		if not tuning.is_empty():
			capture.set_meta(&"view_capture_tuning", tuning)
			environment.sky.radiance_size = Reflection.LIVE_RADIANCE[tuning.radiance]
		elif capture.has_meta(&"view_capture_tuning"):
			capture.remove_meta(&"view_capture_tuning")
			environment.sky.radiance_size = Reflection.LIVE_RADIANCE[int(Reflection.live_tunable("radiance_size"))]
	Reflection.follow(view)
	return note


func advance() -> void:
	if not _prepare.is_valid() and _version != Reflection.version:
		apply_profile(_view, "live")
	else:
		Reflection.follow(_view)


func deactivate() -> void:
	Reflection.release(_view)
	rig.set_view_follow(null, null)
	_view = null
