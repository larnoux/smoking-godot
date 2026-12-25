extends RefCounted
## Draw aggression, patience and curiosity once per bot per match, independently of
## difficulty. At the neutral value of 0.5 each multiplier must be exactly one so the
## plan table retains its original weights.

const NEUTRAL: Dictionary = {"aggression": 0.5, "patience": 0.5, "curiosity": 0.5}


## Three draws, in this order: aggression, patience, curiosity. The generator is the bot's own
## "temperament" stream (`PlanDraw.stream_seed`), so the same seed gives the same bot.
static func draw(rng: RandomNumberGenerator) -> Dictionary:
	var aggression: float = rng.randf()
	var patience: float = rng.randf()
	var curiosity: float = rng.randf()
	return {"aggression": aggression, "patience": patience, "curiosity": curiosity}


## What a temperament multiplies a plan's table weight by: 0.5 to 1.5 for the plan its trait
## favours, 1.0 for a plan no trait speaks to.
static func weight_multiplier(plan: String, t: Dictionary) -> float:
	match plan:
		"explore":
			return 0.5 + _trait(t, "curiosity")
		"hunt":
			return 0.5 + _trait(t, "aggression")
		"hold":
			return 0.5 + _trait(t, "patience")
	return 1.0


static func duration_multiplier(plan: String, t: Dictionary) -> float:
	if plan == "hold":
		return 0.75 + 0.5 * _trait(t, "patience")
	return 1.0


## "A0.72 P0.20 C0.55", for the label.
static func text(t: Dictionary) -> String:
	return "A%.2f P%.2f C%.2f" % [_trait(t, "aggression"), _trait(t, "patience"), _trait(t, "curiosity")]


## One trait, clamped to [0, 1]; a missing one is neutral.
static func _trait(t: Dictionary, key: String) -> float:
	return clampf(float(t.get(key, 0.5)), 0.0, 1.0)
