## Inspectable policy output. The host still validates and consumes the command.
extends RefCounted

var command: RefCounted
var reason: String = "idle"


func _init(new_command: RefCounted = null, new_reason: String = "idle") -> void:
	command = new_command
	reason = new_reason
