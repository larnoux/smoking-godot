@abstract
extends RefCounted

var rig: Node3D


func _init(owner_rig: Node3D) -> void:
	rig = owner_rig


@abstract func activate(view: Node3D) -> void
@abstract func advance() -> void
@abstract func deactivate() -> void
