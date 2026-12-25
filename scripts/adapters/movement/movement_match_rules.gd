# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Resolve movement rules once, preferring environment overrides to match values and
## then defaults. Clients must predict with the server's values to avoid repeated corrections.

const Controller = preload("res://scripts/adapters/movement/player_body.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")
const Choices = preload("res://scripts/domain/movement/movement_rule_choices.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")

const MODEL_ORIGINAL: String = Choices.MODEL_ORIGINAL
const MODEL_LEGACY: String = Choices.MODEL_LEGACY
const MODEL_CHOICES: Array[String] = Choices.MODEL_CHOICES
## Resolves to the file's default on a server; leaves a client's body as it was built.
const MODEL_UNSAID: String = Choices.MODEL_UNSAID
const MODEL_ENVIRONMENT: String = MovementSettingsLoader.MODEL_ENVIRONMENT

const VELOCITY_STEP_VANILLA_MSEC: int = Choices.VELOCITY_STEP_VANILLA_MSEC
const VELOCITY_STEP_PER_TICK_MSEC: int = Choices.VELOCITY_STEP_PER_TICK_MSEC
const VELOCITY_STEP_CHOICES: Array[int] = Choices.VELOCITY_STEP_CHOICES
## So a 60 Hz tick always holds one command. The welcome carries a body's value, 0 (off) to this.
const MAX_BODY_VELOCITY_STEP_MSEC: int = 16
## A welcome without `velocity_step_msec`: the client's body keeps what it was built with.
const VELOCITY_STEP_UNSAID: int = -1
const VELOCITY_STEP_ENVIRONMENT: String = DevSwitches.VELOCITY_STEP_MSEC

## Never unsaid once resolved.
var movement_model: String = MODEL_ORIGINAL
## What a body runs, 0 for off: the rule's Per tick 16 is 0 here.
var velocity_step_msec: int = VELOCITY_STEP_VANILLA_MSEC


## The file's `[model] original`. The environment variable overrides the rule, not this default.
static func default_model() -> String:
	return MODEL_ORIGINAL if (MovementSettingsLoader.shared() as MovementSettings).model.original else MODEL_LEGACY


## This process's environment overrides both rules. With no argument: what a match nobody
## configured runs.
func _init(rule_model: String = MODEL_UNSAID, rule_step_msec: int = VELOCITY_STEP_VANILLA_MSEC) -> void:
	movement_model = model_for(rule_model, DevSwitches.text(DevSwitches.MOVEMENT_MODEL))
	velocity_step_msec = velocity_step_for(rule_step_msec, DevSwitches.text(DevSwitches.VELOCITY_STEP_MSEC))


## The override when it says "original" or "legacy" (any case, padded, as the body's own
## loader reads it); else a valid rule; else the file's default.
static func model_for(rule_model: String, override: String) -> String:
	var said := override.strip_edges().to_lower()
	if said in MODEL_CHOICES:
		return said
	if rule_model in MODEL_CHOICES:
		return rule_model
	return default_model()


## A non-blank override, read as the body reads it; else the rule.
static func velocity_step_for(rule_msec: int, override: String) -> int:
	if not override.strip_edges().is_empty():
		return Controller.velocity_step_msec_from(override)
	return body_velocity_step_msec(rule_msec)


## Per tick's 16 is 0: one velocity step a tick, the split off. Anything else, a hand-built
## `MatchConfig`'s 0 included, is Vanilla.
static func body_velocity_step_msec(rule_msec: int) -> int:
	if rule_msec == VELOCITY_STEP_PER_TICK_MSEC:
		return 0
	return VELOCITY_STEP_VANILLA_MSEC


## For a match's report, as the menu spells it: 16 for a body's 0, else 8, including a
## developer's other length the menu has no word for.
func menu_velocity_step_msec() -> int:
	return VELOCITY_STEP_PER_TICK_MSEC if velocity_step_msec == 0 else VELOCITY_STEP_VANILLA_MSEC


func original() -> bool:
	return movement_model == MODEL_ORIGINAL


## Before its first command. A body already on the model is left alone, so its state stays
## bit for bit as built.
func apply_to(body: Controller) -> void:
	apply_said(body, movement_model, velocity_step_msec)


func welcome_fields() -> Dictionary:
	return {"movement_model": movement_model, "velocity_step_msec": velocity_step_msec}


## Each only if said: `MODEL_UNSAID` and `VELOCITY_STEP_UNSAID` leave the body as built.
static func apply_said(body: Controller, model: String, step_msec: int) -> void:
	if model in MODEL_CHOICES and body.uses_original_rules() != (model == MODEL_ORIGINAL):
		body.set_original_rules(model == MODEL_ORIGINAL)
	if step_msec != VELOCITY_STEP_UNSAID:
		body.set_velocity_step_msec(step_msec)


## "" when acceptable. Each field may be absent; if present, the model must be a String id and
## the step an int 0..`MAX_BODY_VELOCITY_STEP_MSEC` (a float or a String is refused).
static func welcome_refusal(data: Dictionary) -> String:
	if data.has("movement_model") and (typeof(data.movement_model) != TYPE_STRING or not (str(data.movement_model) in MODEL_CHOICES)):
		return "invalid_movement_model"
	if data.has("velocity_step_msec") and (typeof(data.velocity_step_msec) != TYPE_INT
			or int(data.velocity_step_msec) < 0 or int(data.velocity_step_msec) > MAX_BODY_VELOCITY_STEP_MSEC):
		return "invalid_velocity_step_msec"
	return ""
