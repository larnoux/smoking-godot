## Read aim without the toggle latch. With two pistols, attack and aim are independent
## triggers and neither raises sights. With one gun, aim raises sights only in free aim.
extends RefCounted

const Command = preload("res://scripts/domain/participants/participant_command.gd")
const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const PressLatch = preload("res://scripts/adapters/input/press_latch.gd")

## A press made while the weapon buttons were shut must not count: the HUD consumes it as an
## event (the click that confirms the picker or recaptures the mouse) while this reads the
## device. Every control goes through the latch, so nothing stays swallowed once let go.
static var _swallowed: Dictionary = {}


## `buttons` false: a paused match, an open inventory, an actor not on local input.
static func sample(actor: CharacterBody3D, buttons: bool, dual_wield: bool = false) -> RefCounted:
	var command := Command.new()
	# Sights belong to free aim and one gun. Set before `authoritative_aim_intent`, which
	# reads it back as `ads_held`.
	actor.set_iron_sight_allowed(not dual_wield and actor.is_boxed_aim_enabled())
	var movement: RefCounted = actor.sample_local_movement()
	var aim: Vector2 = actor.get_aim()
	var aim_intent: Dictionary = actor.authoritative_aim_intent()
	command.move = movement.move
	command.jump_held = movement.jump_held
	command.crouch_held = movement.crouch_held
	command.walk_held = movement.walk_held
	command.lean = movement.lean
	command.aim_yaw = aim.x
	command.aim_pitch = aim.y
	command.aim_mode = int(aim_intent.get("mode", Command.AIM_VANILLA))
	command.gun_lead = aim_intent.get("lead", Vector2.ZERO) if command.aim_mode == Command.AIM_V2 else Vector2.ZERO
	# The presentation box can be wider than the calibrated V2 command box; a cosmetic
	# setting must not make every V2 command invalid.
	command.gun_lead = Vector2(
		clampf(command.gun_lead.x, -Command.MAX_GUN_LEAD_YAW, Command.MAX_GUN_LEAD_YAW),
		clampf(command.gun_lead.y, -Command.MAX_GUN_LEAD_PITCH, Command.MAX_GUN_LEAD_PITCH)
	)
	command.ads_held = buttons and not dual_wield and bool(aim_intent.get("ads_held", false))
	var held: Dictionary = _read_controls(buttons, actor.get_instance_id())
	command.primary_held = bool(held.left)
	command.alternate_held = bool(held.right if dual_wield else held.middle)
	command.reload_held = bool(held.reload)
	# Activate rides the command, so a server acts on a remote player's press too.
	command.use_held = bool(held.use)
	# BUTTON_USE_HOLDABLE, the source's Enter: the Sharps' scope.
	command.holdable_held = bool(held.holdable)
	return command


## `sample(actor, false)`'s latch bookkeeping, for a host that stops sampling while its
## picker is open (the network client sends a held-still command).
static func hold_buttons() -> void:
	var _shut: Dictionary = _read_controls(false)


static func _read_controls(open: bool, body_id: int = 0) -> Dictionary:
	ControlBindings.ensure_installed()
	var latch: PressLatch = PressLatch.shared() as PressLatch
	latch.begin_read(open, body_id)
	var held: Dictionary = {}
	for control: String in PressLatch.ACTIONS:
		held[control] = _armed(control, Input.is_action_pressed(PressLatch.ACTIONS[control]), latch.take(control), open)
	return held


## Armed again only after release, which a new press proves too.
static func _armed(control: String, down: bool, pressed: bool, open: bool) -> bool:
	if pressed or not down:
		_swallowed.erase(control)
	if down and not open:
		_swallowed[control] = true
	return open and (pressed or (down and not _swallowed.has(control)))
