extends Node

const Rig = preload("res://scripts/presentation/weapons/weapon_view_lighting.gd")

var _rig: Rig
var _eye: Camera3D
var _forced: String
var _current := ""


func configure(view: Node3D, eye: Camera3D, forced: String) -> void:
	_rig = view.get("lighting") as Rig
	_eye = eye
	_forced = forced
	call_deferred("_sync")


func _process(_delta: float) -> void:
	_sync()


func _sync() -> void:
	if not is_inside_tree() or not is_instance_valid(_eye):
		return
	var wanted := _forced
	if wanted.is_empty():
		var choices: Dictionary = _eye.get_meta(&"weapon_lighting_modes", {})
		wanted = choices.get("vanilla", "")
	if wanted.is_empty() or wanted == _current:
		return
	_current = wanted
	match wanted:
		"original":
			_rig.select_mode(_rig.original)
		"enhanced":
			_rig.select_mode(_rig.enhanced)


func _exit_tree() -> void:
	_rig.select_mode(null)
	_current = ""
