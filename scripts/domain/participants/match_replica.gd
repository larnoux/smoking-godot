## The observer view of the match itself for one tick, keyed by slot so a wire record needs no
## names. Local session and network client fill the same record. A per-slot dictionary leaves
## a slot out rather than store 0 or false.
extends RefCounted

const FIELDS: Array[String] = [
	"phase", "generation", "elapsed_ms", "overtime", "paused", "frag_limit",
	"time_limit_ms", "scores", "deaths", "respawn_remaining_ms", "winner_slot",
	"reason", "gametype",
	"duel_stars", "duel_part", "duel_part_order", "duel_arena_name",
	"duel_round_elapsed_ms", "duel_medalled",
	"duel_print_kind", "duel_print_winner", "duel_print_ms",
	"teams", "red_score", "blue_score",
	"round_index", "round_start_ms", "round_end_ms", "round_frozen",
	"spectating",
	"robber_side", "bag_slot", "buy_zone",
	"round_waiting",
	"verdict_event", "verdict_side", "verdict_timeout", "verdict_ms",
	# The Bank Robbery wave variant, a port invention.
	"br_respawns", "tickets_red", "tickets_blue", "next_wave_ms",
]

const SCRIPT_PATH: String = "res://scripts/domain/participants/match_replica.gd"

## "idle", "playing" or "finished".
var phase: String = "idle"
## A rematch increments it, so a late snapshot of the previous match is dropped.
var generation: int = 0
var elapsed_ms: int = 0
var overtime: bool = false
var paused: bool = false
var frag_limit: int = 0
var time_limit_ms: int = 0
var scores: Dictionary = {}
var deaths: Dictionary = {}
## 0 when the slot may return now.
var respawn_remaining_ms: Dictionary = {}
var winner_slot: int = -1
## "frag_limit", "score_limit" (a round mode), "duel_limit", "time_limit", "overtime" or empty.
var reason: String = ""
## The effective mode, from the welcome: it never changes while a match runs.
var gametype: int = 0

# --- Duel: empty, absent or -1 in every other mode.

## `ps.stats[STAT_WINS]`: the stars `CG_DrawHoldables` draws (`cg_newdraw.c:1740`).
var duel_stars: Dictionary = {}
## `ent->mappart`, one-based; absent for a slot not in a session.
var duel_part: Dictionary = {}
## Index in `du_mapparts[part].players`: the `Du_PrintVSMessage` order (`g_main.c:3115-3138`),
## which is assignment order, not slot order.
var duel_part_order: Dictionary = {}
## `intermission_names[part - 1]`, already truncated to 19 characters as `Q_strncpyz` does.
## Empty, and printed by nobody, for a part with no name (`g_main.c:3242`).
var duel_arena_name: Dictionary = {}
## `level.time - du_nextroundstart`: since the wave's **scheduled** start, the zero
## `du_introend` counts from. -1 when no wave runs.
var duel_round_elapsed_ms: int = -1
## `SF_DU_WON`: the medal, whose holder's attack press leaves their session
## (`g_main.c:3170-3173`, `g_active.c:1836-1845`).
var duel_medalled: Dictionary = {}

## No Duel result print (`g_main.c:3349-3352`, `:3378-3380`, `:3419-3428`).
const DUEL_PRINT_NONE: int = 0
## "`X` won the Duel!": one session ended with a survivor. Sent to the players of that part only.
const DUEL_PRINT_SESSION_WON: int = 1
## "Duel was tied!": a session ended with nobody left. Sent to the players of that part only.
const DUEL_PRINT_SESSION_TIED: int = 2
## "`X` WON THE ROUND!": the last session of a wave left one player on five stars. Sent to everybody.
const DUEL_PRINT_ROUND_WON: int = 3
## "ROUND WAS TIED!": it left two or more on five stars. Sent to everybody.
const DUEL_PRINT_ROUND_TIED: int = 4

## The newest result `cp` each slot was sent; a later `cp` replaces the print on screen. Kind
## is a `DUEL_PRINT_*`, winner the slot named (-1 or absent for a tie), ms on [member elapsed_ms].
var duel_print_kind: Dictionary = {}
var duel_print_winner: Dictionary = {}
var duel_print_ms: Dictionary = {}

## `sess.spectatorState`, FREE or FOLLOW, in every mode: `team s` precedes any gametype test
## (`g_cmds.c:656`).
var spectating: Dictionary = {}


# --- Teams and rounds: empty, zero or false in a mode without teams.

## `team_state.gd` side, 1 to 5. The team spectator sides stay distinct: a dead player between
## rounds stays on the scoreboard under their side, a player who asked to watch does not.
var teams: Dictionary = {}
## Rounds won. `scores` stays per player: a round-mode kill never moves the team's (`g_combat.c:70`).
var red_score: int = 0
var blue_score: int = 0
## From 1; 0 in a mode without rounds.
var round_index: int = 0
## Match-elapsed, so a client subtracts its own clock. `round_end_ms` 0 is `g_roundtime` 0.
var round_start_ms: int = 0
var round_end_ms: int = 0
## The no-move window (`g_active.c:1597-1604`); whether it holds this viewer is the viewer's own business.
var round_frozen: bool = false


# --- Bank Robbery: 0, -1 or empty in every other mode.

## `g_robteam` at round setup, not the live one the verdict rotates (`g_main.c:2657-2685`):
## `PERS_ROBBER` is this against [member teams] (`g_main.c:2305-2307`). 0 before round one.
var robber_side: int = 0
## Carrying `PW_GOLD`, or -1. Public, as in the original (`bg_misc.c:2936-2953`,
## `cg_players.c:4263`).
var bag_slot: int = -1
## `SF_CANBUY` (`g_active.c:497`, `:520`). A network client holds only its own entry, as a
## Quake client gets only its own playerState; every slot would show enemies at their spawn.
var buy_zone: Dictionary = {}


# --- The facts behind a round's centre prints; `round_announcements.gd` alone words them.

const VERDICT_NONE: int = 0
## `CheckRound` (`g_main.c:2534-2630`); `verdict_side` 0 is a tie.
const VERDICT_DECIDED: int = 1
## `BankRobbed` (`g_main.c:2343-2358`); `verdict_side` is `g_robteam` at that instant.
const VERDICT_ROBBED: int = 2

## `level.warmupTime == -1` (`g_main.c:2508-2509`): "Waiting for players" (`cg_draw.c:3427-3435`).
var round_waiting: bool = false
## The newest announcement; the source can send two in a round, because a bag carrier reaching
## the door during the gap still triggers `BankRobbed` (`g_main.c:2519-2528`).
var verdict_event: int = VERDICT_NONE
var verdict_side: int = 0
## A tie with the clock run out (`g_main.c:2620`): "Time Out", not "Round was tied!".
var verdict_timeout: bool = false
## On [member round_start_ms]'s clock; -1 with VERDICT_NONE.
var verdict_ms: int = -1


# --- The Bank Robbery wave variant: a port invention, not derived from the source.

## `"none"` or `"waves"` (`WaveRespawns.RESPAWNS_WAVES`); the three below mean something only
## under `"waves"`.
var br_respawns: String = "none"
## -1 is an unlimited pool (`br_tickets` 0).
var tickets_red: int = -1
var tickets_blue: int = -1
## On [member round_start_ms]'s clock; -1 before round one, while waiting and after the verdict.
var next_wave_ms: int = -1


func duplicate_replica() -> RefCounted:
	var copy: RefCounted = load(SCRIPT_PATH).new()
	for field: String in FIELDS:
		var value: Variant = get(field)
		copy.set(field, (value as Dictionary).duplicate(true) if value is Dictionary else value)
	return copy


func to_dictionary() -> Dictionary:
	var result: Dictionary = {}
	for field: String in FIELDS:
		var value: Variant = get(field)
		result[field] = (value as Dictionary).duplicate(true) if value is Dictionary else value
	return result


## A missing field keeps its default; a field of the wrong type is refused, not coerced.
static func from_dictionary(data: Dictionary) -> RefCounted:
	var replica: RefCounted = load(SCRIPT_PATH).new()
	for field: String in FIELDS:
		if not data.has(field):
			continue
		var value: Variant = data[field]
		var expected: int = typeof(replica.get(field))
		if typeof(value) == expected:
			replica.set(field, (value as Dictionary).duplicate(true) if value is Dictionary else value)
		elif expected == TYPE_FLOAT and typeof(value) == TYPE_INT:
			replica.set(field, float(value))
	return replica
