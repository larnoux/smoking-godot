# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The values of the two movement match rules, "Movement rules" and "Movement steps", as a
## match config, a server command line and the settings spell them. What a body runs for
## each is `movement_match_rules.gd`'s.

## `movement_model`: the original's rules ported line by line ("Smokin' Guns 1.1"), or the
## port's hand-tuned approximation ("Port approximation").
const MODEL_ORIGINAL: String = "original"
const MODEL_LEGACY: String = "legacy"
const MODEL_CHOICES: Array[String] = [MODEL_ORIGINAL, MODEL_LEGACY]
## No model named. A session resolves it to `config/movement.cfg` `[model] original`.
const MODEL_UNSAID: String = ""

## `velocity_step_msec`: Vanilla is the original's command length and every surface's
## default; Per tick is one velocity step a 60 Hz tick.
const VELOCITY_STEP_VANILLA_MSEC: int = 8
const VELOCITY_STEP_PER_TICK_MSEC: int = 16
const VELOCITY_STEP_CHOICES: Array[int] = [VELOCITY_STEP_VANILLA_MSEC, VELOCITY_STEP_PER_TICK_MSEC]


## A non-String is refused, not coerced.
static func is_model_value(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING and (str(value) == MODEL_UNSAID or MODEL_CHOICES.has(str(value)))


static func is_velocity_step_value(value: Variant) -> bool:
	return typeof(value) == TYPE_INT and VELOCITY_STEP_CHOICES.has(int(value))
