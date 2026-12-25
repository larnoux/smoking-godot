extends RefCounted
## Dynamic aim's part of every local command: queued mouse turns become the view's share, the
## gun lead and the stock angle. Any other command passes untouched and resets the rule.

const Command = preload("res://scripts/domain/participants/participant_command.gd")
const DynamicAimMotion = preload("res://scripts/domain/aim/dynamic_aim_motion.gd")
const DynamicAimLoader = preload("res://scripts/adapters/aim/dynamic_aim_loader.gd")
const AimSettings = preload("res://scripts/adapters/aim/aim_settings_loader.gd")

## False for the lab, which steps its own rule: commands pass untouched and nothing is queued.
var enabled := true
var motion: RefCounted = DynamicAimMotion.new(DynamicAimLoader.shared().motion_settings())
## Radians, +yaw left, +pitch up.
var stock := Vector2.ZERO
## In the client predictor's shape; empty when the last command was not dynamic.
var last_intent: Dictionary = {}
## For a trace.
var last_step: Dictionary = {}


func reset() -> void:
	motion.reset()
	stock = Vector2.ZERO
	last_intent = {}
	last_step = {}


## `input_state` is the device state the body reads its mouse from.
func apply(actor: Object, command: RefCounted, buttons_open: bool, dual_wield: bool, input_state: RefCounted) -> void:
	var dynamic: bool = enabled and motion.is_configured() and actor != null and actor.has_method(&"aim_mode_name") \
		and str(actor.call(&"aim_mode_name")) == "dynamic"
	var queued: Vector2 = Vector2.ZERO
	if input_state != null and input_state.has_method(&"take_queued_turn"):
		queued = input_state.call(&"take_queued_turn")
		# Set for the events of the next tick: while dynamic, the body takes no mouse turn itself.
		input_state.set(&"queue_turns", dynamic)
	if not dynamic:
		reset()
		# Turns queued before the body left dynamic aim still turn it.
		if queued != Vector2.ZERO and buttons_open and actor != null and actor.has_method(&"apply_mouse_turn"):
			_turn_body(actor, command, _scaled(actor, queued))
		return
	var turn: Vector2 = _scaled(actor, queued)
	if not buttons_open or int(command.aim_mode) != Command.AIM_V2:
		# No firearm in free aim (a knife, two pistols' vanilla, a menu): ordinary look.
		reset()
		_turn_body(actor, command, turn if buttons_open else Vector2.ZERO)
		return
	var delta := 1.0 / float(Engine.physics_ticks_per_second)
	# The simulation-owned blend, not the held button: lowering the sights must not collapse
	# the wide sights box into the hip box in one camera-jumping tick.
	var ads := 0.0
	if not dual_wield and actor.has_method(&"authoritative_aim_pose"):
		ads = clampf(float((actor.call(&"authoritative_aim_pose") as Dictionary).get("ads_blend", 0.0)), 0.0, 1.0)
	var advanced: Dictionary = motion.advance(turn, delta, ads)
	var camera: Vector2 = actor.call(&"get_aim") + (advanced.camera_delta as Vector2)
	actor.call(&"apply_aim", camera.x, camera.y)
	var view: Vector2 = actor.call(&"get_aim")
	command.aim_yaw = view.x
	command.aim_pitch = view.y
	command.aim_mode = Command.AIM_DYNAMIC
	command.gun_lead = Vector2(
		clampf(motion.lead.x, -Command.lead_limit_yaw(Command.AIM_DYNAMIC), Command.lead_limit_yaw(Command.AIM_DYNAMIC)),
		clampf(motion.lead.y, -Command.lead_limit_pitch(Command.AIM_DYNAMIC), Command.lead_limit_pitch(Command.AIM_DYNAMIC)))
	stock = motion.stock
	# On the wire's step already, so this client poses with exactly what its server decodes.
	command.stock = Command.wire_stock(stock)
	last_intent = {"mode": Command.AIM_DYNAMIC, "lead": command.gun_lead, "stock": command.stock, "ads_held": bool(command.ads_held)}
	last_step = {"turn": turn, "ads": ads, "camera_delta": advanced.camera_delta, "camera": view,
		"lead": command.gun_lead, "stock": command.stock}


## Radians, scaled as the body scales a mouse turn: radians per pixel times scope sensitivity.
static func _scaled(actor: Object, queued: Vector2) -> Vector2:
	if queued == Vector2.ZERO:
		return Vector2.ZERO
	var scope := float(actor.call(&"scope_sensitivity")) if actor.has_method(&"scope_sensitivity") else 1.0
	return queued * AimSettings.shared().mouse_sensitivity_radians_per_pixel * scope


static func _turn_body(actor: Object, command: RefCounted, turn: Vector2) -> void:
	if turn != Vector2.ZERO:
		actor.call(&"apply_mouse_turn", turn)
	var view: Vector2 = actor.call(&"get_aim")
	command.aim_yaw = view.x
	command.aim_pitch = view.y
