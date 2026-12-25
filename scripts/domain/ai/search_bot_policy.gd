extends RefCounted
## Authored local policy: legal commands, finite memory, seeded aim, host-owned time.
## A thin wrapper over `BotSelector`, keeping the surface the hosts and tests use: `profile`,
## `decide` and the constants below, each owned by the behaviour that reads it.
const Difficulty = preload("res://scripts/domain/ai/bot_difficulty.gd")
const Selector = preload("res://scripts/domain/ai/bot_selector.gd")
const Fight = preload("res://scripts/domain/ai/behaviours/fight_behaviour.gd")
const Go = preload("res://scripts/domain/ai/behaviours/go_behaviour.gd")
const Roam = preload("res://scripts/domain/ai/behaviours/roam_behaviour.gd")
const Steering = preload("res://scripts/domain/ai/behaviours/bot_steering.gd")
var profile: RefCounted = Difficulty.preset("normal")

const ARRIVAL_METRES: float = Go.ARRIVAL_METRES
const ROAM_GIVE_UP_MS: int = Roam.ROAM_GIVE_UP_MS
const FACE_GOAL_METRES: float = Go.FACE_GOAL_METRES
const CONTACT_REGOAL_METRES: float = Selector.CONTACT_REGOAL_METRES
const ROAM_DIRECT_MS: int = Roam.ROAM_DIRECT_MS
const CALM_METRES: float = Selector.CALM_METRES
const AIM_REDRAW_MS: int = Fight.AIM_REDRAW_MS
## The decisions in which no behaviour acted: the observation or its time was refused, or the bot is dead.
const NOT_ACTED_REASONS: Array[String] = ["invalid_observation", "stale_time", "invalid_time_delta", "dead"]


## A climb under way (`navigation_climb`) overrides what the behaviour decided, here and nowhere else, so that
## Fight, Retreat and the rest need not each know of it. Every bot of either host comes through this function.
func decide(observation: RefCounted, state: RefCounted) -> RefCounted:
	var decision: RefCounted = Selector.decide(profile, observation, state)
	if not NOT_ACTED_REASONS.has(decision.reason) and observation.navigation_climb:
		Steering.climb(profile, decision, observation, state)
	return decision
