# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The goal the host has offered one bot, held in its brain until withdrawn or finished by the
## policy, and handed to the policy's observation at every think.

var point: Vector3 = Vector3.ZERO
## One of `NavigationObservation.OFFERED_GOAL_KINDS`.
var kind: String = ""
## True: the bot stays at the point, watching, until withdrawn. False: it looks round once.
var hold: bool = false
## The goal carries the bag focus (`BagFocus`).
var focus: bool = false
## A holding bot's facing, in the yaw of `self_aim_yaw`; NAN for none.
var yaw: float = NAN


func _init(at: Vector3 = Vector3.ZERO, of_kind: String = "", holds: bool = false, focused: bool = false) -> void:
	point = at
	kind = of_kind
	hold = holds
	focus = focused


func is_offer(of_kind: String, at: Vector3) -> bool:
	return kind == of_kind and point == at


## A finished offer is erased rather than handed to the policy again.
func finished_by(memory: RefCounted) -> bool:
	return not bool(memory.goal_active) and str(memory.goal_outcome) != "" and memory.goal_point == point and str(memory.goal_kind) == kind


## For readers that want a Dictionary: `focus` and `yaw` appear only when set.
func to_dictionary() -> Dictionary:
	var shape: Dictionary = {"point": point, "kind": kind, "hold": hold}
	if focus:
		shape["focus"] = true
	if not is_nan(yaw):
		shape["yaw"] = yaw
	return shape
