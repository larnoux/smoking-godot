# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived Round Teamplay / Bank Robbery round lifecycle: Smokin' Guns v1.1
# commit 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_main.c --
# Setup_NewRound (:2248-2341), SetSpawnPos (:2167-2192), Countdown (:2425-2486),
# CheckRound (:2494-2695), BankRobbed's gap and role swap (:2341-2420), the
# sg_rtppoints scan in G_InitGame (:862-893) and the cvar table (:259, :364-365) --
# code/game/g_active.c (the round freeze :1593-1605, the dead-to-team-spectator
# promotion :1793-1825), code/game/g_team.c (SelectRandomTeamSpawnPoint's index ->
# classname mapping :1071-1117), code/game/g_client.c (TeamCount :937, ClientSpawn's
# takedamage :2195) and code/game/bg_public.h (team_t :1122-1133).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## `CheckRound` and `Setup_NewRound` without entities, roster, money or presentation.

const Gametype = preload("res://scripts/domain/modes/gametype.gd")

## `team_t` (`bg_public.h:1122-1133`). `SIDE_NONE` is also the tie's `winner`
## (`g_main.c:2535`) and `g_robteam` in Round Teamplay, which the gap rule depends on.
const SIDE_NONE := 0
const SIDE_RED := 1
const SIDE_BLUE := 2

## `respawnTime` (`g_combat.c:944`); the promotion is 4000 ms after it (`g_active.c:1793`).
const DEATH_RESPAWN_DELAY_MS := 3000
const DEAD_TO_TEAM_SPECTATOR_MS := 4000
## Or from 3001 ms on an attack press (`g_active.c:1779`, `:1809`); the session applies it.
const TEAM_EXIT_AFTER_DEATH_MS := DEATH_RESPAWN_DELAY_MS + DEAD_TO_TEAM_SPECTATOR_MS

## `g_roundtime` (`g_main.c:364`), in minutes and read as a float, so 0.5 is legal.
const DEFAULT_ROUND_TIME_MINUTES := 4.0

## `g_roundNoMoveTime` (`g_main.c:259`), truncated to milliseconds (`:2265`).
const DEFAULT_NO_MOVE_SECONDS := 3.0

const MS_PER_MINUTE := 60000

## `g_main.c:2255-2256`: a negative `g_roundtime`.
const FALLBACK_ROUND_TIME_MS := 4 * MS_PER_MINUTE

## `g_roundtime 0` (`g_main.c:2261-2262`); `&& g_roundendtime` (`:2532`) reads it as no clock.
const NO_ROUND_CLOCK := 0

## `g_main.c:2264`; the settle branch (`:2534`) tells "just won" from "gap running" by it.
const NO_NEXT_ROUND := -1

## `i_sNextCount` (`g_main.c:2321`), `Countdown`'s step (`:2517`) and terminal window (`:2445`).
const COUNTDOWN_OFFSET_MS := 3000
const COUNTDOWN_STEP_MS := 1000
const COUNTDOWN_TERMINAL_WINDOW_MS := 500

## `g_main.c:2650-2653`, `:2414-2417` and `:2690`.
const GAP_LONG_MS := 8000
const GAP_SHORT_MS := 6000

const COUNTDOWN_NONE := 0
const COUNTDOWN_THREE := 3
const COUNTDOWN_TWO := 2
const COUNTDOWN_ONE := 1
const COUNTDOWN_TERMINAL := -1

## `Countdown`'s zero mark (`g_main.c:2450-2473`): "FIGHT!" (`:2470`), "DRAW!" in Duel
## (`:2465`), or one message per client in Bank Robbery (`:2451-2460`).
const TERMINAL_NONE := 0
const TERMINAL_FIGHT := 1
const TERMINAL_DRAW := 2
const TERMINAL_PER_CLIENT := 3

const BR_MESSAGE_NONE := 0
const BR_MESSAGE_ROB_THE_BANK := 1
const BR_MESSAGE_DEFEND_THE_BANK := 2

## One table for both colours (`g_team.c:1081-1115`), so a team can get the other's class.
const SPAWN_CLASS_RED_PLAYER := 0
const SPAWN_CLASS_BLUE_PLAYER := 1
const SPAWN_CLASS_RED_SPAWN := 2
const SPAWN_CLASS_BLUE_SPAWN := 3
const SPAWN_CLASS_NAMES: Array[String] = [
	"team_CTF_redplayer",
	"team_CTF_blueplayer",
	"team_CTF_redspawn",
	"team_CTF_bluespawn",
]

## `g_main.c:883-886`. At 1 point `SetSpawnPos`'s `while(i1 == i2)` (`:2172-2174`) hangs.
const MIN_RTP_POINTS := 2
const MAX_RTP_POINTS := 4

## Zeroed by `g_active.c:1597-1604`, with speed and velocity; the session applies it.
const FROZEN_COMMAND_FIELDS: Array[String] = [
	"forwardmove",
	"rightmove",
	"upmove",
	"buttons",
]

## The Duel freeze (`g_active.c:1585-1588`) clears the weapon; the round freeze does not.
const FREEZE_CLEARS_WEAPON := false

## The Duel camera lock is a separate flag, `SF_DU_INTRO`.
const FREEZE_CLEARS_VIEW_ANGLES := false

const EV_NONE := 0
## `g_main.c:2508-2513`: a side, team spectators included, fell to zero. Edge-triggered.
const EV_WAITING_FOR_PLAYERS := 1 << 0
## `g_main.c:2687-2690`: leaving the wait; the next round is 8000 ms out. Edge-triggered.
const EV_PLAYERS_READY := 1 << 1
## `g_main.c:2534-2653`; the caller settles the money and, in Bank Robbery, the roles.
const EV_ROUND_WON := 1 << 2
## `g_main.c:2519-2523`: the caller runs `BankRobbed`; the gap (`:2414-2417`) is set.
const EV_BANK_ROBBED := 1 << 3
## `g_main.c:2525` or `:2692`: the caller respawns everyone and reads the spawn classes.
const EV_ROUND_SETUP := 1 << 4

## `SetSpawnPos`'s draws (`g_main.c:2168-2173`); seeded, so an unseeded run is reproducible.
var rng := RandomNumberGenerator.new()

var _gametype: int = Gametype.GT_RTP
var _round_time_minutes: float = DEFAULT_ROUND_TIME_MINUTES
var _no_move_seconds: float = DEFAULT_NO_MOVE_SECONDS
var _rtp_points: int = MIN_RTP_POINTS

## `g_robteam` / `g_defendteam` (`g_main.c:72-73`): 0 throughout Round Teamplay.
var _robber_side: int = SIDE_NONE
var _defender_side: int = SIDE_NONE

## `g_round` (`g_main.c:2313`); 0 before the first `Setup_NewRound`.
var _round_index: int = 0
## `g_roundstarttime` (`g_main.c:2259`) and `g_roundendtime` (`g_main.c:2258`).
var _round_start_ms: int = 0
var _round_end_ms: int = NO_ROUND_CLOCK
## 0 at the memset: without `begin_lead_in()` round 1 starts on the first round-over test.
var _next_round_start_ms: int = 0
var _no_move_ms: int = int(DEFAULT_NO_MOVE_SECONDS * 1000.0)
var _countdown_anchor_ms: int = COUNTDOWN_OFFSET_MS

## `level.warmupTime == -1`: only "waiting for players" here (`g_main.c:2502-2503`, `:3519`).
var _waiting_for_players: bool = false

## `g_goldescaped` / `g_robbed` (`:2325-2326`, `:2519-2522`).
var _robbed: bool = false

## `BankRobbed`'s `level.nextroundstart <= level.time` (`g_main.c:2346`, `:2386`).
var _robbery_was_live: bool = true

var _winner_side: int = SIDE_NONE
var _tied: bool = false

## `sg_bluespawn` / `sg_redspawn` (`g_main.c:2190-2191`). Round Teamplay only.
var _blue_spawn_index: int = SPAWN_CLASS_RED_PLAYER
var _red_spawn_index: int = SPAWN_CLASS_BLUE_PLAYER


func _init() -> void:
	rng.seed = 0


## Clamps `rtp_points` again: the clamp keeps `spawn_indices_for_round` terminating.
func configure(gametype: int, rtp_points: int = MIN_RTP_POINTS, round_time_minutes: float = DEFAULT_ROUND_TIME_MINUTES, no_move_seconds: float = DEFAULT_NO_MOVE_SECONDS) -> void:
	_gametype = gametype
	_rtp_points = clampi(rtp_points, MIN_RTP_POINTS, MAX_RTP_POINTS)
	_round_time_minutes = round_time_minutes
	_no_move_seconds = no_move_seconds

	_robber_side = SIDE_NONE
	_defender_side = SIDE_NONE
	_round_index = 0
	_round_start_ms = 0
	_round_end_ms = NO_ROUND_CLOCK
	_next_round_start_ms = 0
	_no_move_ms = no_move_ms_from_seconds(no_move_seconds)
	_countdown_anchor_ms = COUNTDOWN_OFFSET_MS
	_waiting_for_players = false
	_robbed = false
	_robbery_was_live = true
	_winner_side = SIDE_NONE
	_tied = false
	_blue_spawn_index = SPAWN_CLASS_RED_PLAYER
	_red_spawn_index = SPAWN_CLASS_BLUE_PLAYER


## A fresh server's first empty frames (`g_main.c:2506-2514`); roles and settings stay.
func begin_lead_in() -> void:
	_round_index = 0
	_round_start_ms = 0
	_round_end_ms = NO_ROUND_CLOCK
	_no_move_ms = no_move_ms_from_seconds(_no_move_seconds)
	_countdown_anchor_ms = COUNTDOWN_OFFSET_MS
	_robbed = false
	_robbery_was_live = true
	_winner_side = SIDE_NONE
	_tied = false
	_waiting_for_players = true
	_next_round_start_ms = NO_NEXT_ROUND


func set_seed(value: int) -> void:
	rng = RandomNumberGenerator.new()
	rng.seed = value


## `g_main.c:2193-2212`. Round Teamplay never calls it.
func set_roles(robber_side: int, defender_side: int) -> void:
	_robber_side = robber_side
	_defender_side = defender_side


## `Setup_NewRound` (`g_main.c:2248-2341`) less the client loop and `ClearItems()`.
## `SetSpawnPos` precedes `g_round++`: the two-point alternation keys on the round that ended.
func begin_round(now_ms: int) -> void:
	var msec: int = round_length_ms(_round_time_minutes)
	_round_end_ms = now_ms + msec
	_round_start_ms = now_ms
	if msec == 0:
		_round_end_ms = NO_ROUND_CLOCK

	_next_round_start_ms = NO_NEXT_ROUND
	_no_move_ms = no_move_ms_from_seconds(_no_move_seconds)

	if _gametype == Gametype.GT_RTP:
		var pair: Vector2i = spawn_indices_for_round(_rtp_points, _round_index, rng)
		_blue_spawn_index = pair.x
		_red_spawn_index = pair.y

	_round_index += 1

	_countdown_anchor_ms = _round_start_ms + COUNTDOWN_OFFSET_MS

	_robbed = false
	_winner_side = SIDE_NONE
	_tied = false


## `CheckRound` (`g_main.c:2494-2695`). Counts are `TeamCount` (`g_client.c:937`), never liveness.
func evaluate(now_ms: int, red_team_membership: int, blue_team_membership: int, red_team_spectators: int, blue_team_spectators: int, gold_escaped: bool = false) -> int:
	if _gametype < Gametype.GT_RTP:
		return EV_NONE

	if is_waiting_state(red_team_membership, blue_team_membership, red_team_spectators, blue_team_spectators):
		if not _waiting_for_players:
			_waiting_for_players = true
			_next_round_start_ms = NO_NEXT_ROUND
			return EV_WAITING_FOR_PLAYERS
		return EV_NONE

	if gold_escaped and _gametype == Gametype.GT_BR:
		if not _robbed:
			_robbed = true
			# :2346, :2386. Read above the write below, or it always says a gap is pending.
			_robbery_was_live = _next_round_start_ms <= now_ms
			# :2414-2417, outside BankRobbed's own guard.
			_next_round_start_ms = now_ms + escape_gap_ms(_round_index)
			return EV_BANK_ROBBED
		if not _waiting_for_players and _next_round_start_ms != NO_NEXT_ROUND and now_ms > _next_round_start_ms:
			# :2524-2526. `warmupTime != -1` is not implied by the early return above:
			# the waiting state outlives it until the `:2687` branch.
			begin_round(now_ms)
			return EV_ROUND_SETUP

	if not is_round_over(red_team_membership, blue_team_membership, now_ms):
		return EV_NONE

	if _next_round_start_ms == NO_NEXT_ROUND and not _waiting_for_players:
		# :2534. Both halves: leaving the wait, `nextroundstart` is also -1.
		_winner_side = round_winner(red_team_membership, blue_team_membership, timeout_winner_side())
		_tied = _winner_side == SIDE_NONE
		_next_round_start_ms = now_ms + next_round_gap_ms(_round_index, _winner_side, _robber_side)
		return EV_ROUND_WON

	if _waiting_for_players:
		_waiting_for_players = false
		_next_round_start_ms = now_ms + GAP_LONG_MS
		return EV_PLAYERS_READY

	# :2691. Strict `>`: at `now_ms == nextroundstart` the round has not started yet.
	if _next_round_start_ms != NO_NEXT_ROUND and now_ms > _next_round_start_ms:
		begin_round(now_ms)
		return EV_ROUND_SETUP

	return EV_NONE


## `g_main.c:2254-2262`: truncated; negative becomes four minutes, zero is no clock.
static func round_length_ms(round_time_minutes: float) -> int:
	var msec: int = int(round_time_minutes * float(MS_PER_MINUTE))
	if msec < 0:
		return FALLBACK_ROUND_TIME_MS
	return msec


## `g_main.c:2258-2262`.
static func round_end_time_for(round_start_ms: int, round_time_minutes: float) -> int:
	var msec: int = round_length_ms(round_time_minutes)
	if msec == 0:
		return NO_ROUND_CLOCK
	return round_start_ms + msec


static func no_move_ms_from_seconds(seconds: float) -> int:
	return int(seconds * 1000.0)


## `g_active.c:1593-1594`, `:1596`; the gametype test is the caller's. A `dont_telefrag` player
## moves clear and can shoot during the countdown, since only the freeze zeroes `buttons`.
static func is_frozen_at(elapsed_since_round_start_ms: int, no_move_ms: int, is_playing_team_member: bool, dont_telefrag: bool) -> bool:
	if not is_playing_team_member:
		return false
	if dont_telefrag:
		return false
	return elapsed_since_round_start_ms < no_move_ms


func is_frozen(now_ms: int, is_playing_team_member: bool, dont_telefrag: bool = false) -> bool:
	return is_frozen_at(now_ms - _round_start_ms, _no_move_ms, is_playing_team_member, dont_telefrag)


## `Countdown` (`g_main.c:2425-2486`); no damage gate, as `takedamage` (`:2480`) is redundant.
static func countdown_at(elapsed_since_round_start_ms: int) -> int:
	if elapsed_since_round_start_ms < 0:
		return COUNTDOWN_NONE
	if elapsed_since_round_start_ms < COUNTDOWN_STEP_MS:
		return COUNTDOWN_THREE
	if elapsed_since_round_start_ms < 2 * COUNTDOWN_STEP_MS:
		return COUNTDOWN_TWO
	if elapsed_since_round_start_ms < COUNTDOWN_OFFSET_MS:
		return COUNTDOWN_ONE
	if elapsed_since_round_start_ms < COUNTDOWN_OFFSET_MS + COUNTDOWN_TERMINAL_WINDOW_MS:
		return COUNTDOWN_TERMINAL
	return COUNTDOWN_NONE


static func terminal_at(elapsed_since_round_start_ms: int, gametype: int) -> int:
	if countdown_at(elapsed_since_round_start_ms) != COUNTDOWN_TERMINAL:
		return TERMINAL_NONE
	if gametype == Gametype.GT_BR:
		return TERMINAL_PER_CLIENT
	if gametype == Gametype.GT_DUEL:
		return TERMINAL_DRAW
	return TERMINAL_FIGHT


## `g_main.c:2456-2459`, by `sessionTeam`; team spectators (4, 5) never equal a role.
static func br_terminal_for_side(side: int, robber_side: int, defender_side: int) -> int:
	if side == robber_side:
		return BR_MESSAGE_ROB_THE_BANK
	if side == defender_side:
		return BR_MESSAGE_DEFEND_THE_BANK
	return BR_MESSAGE_NONE


func countdown_now(now_ms: int) -> int:
	return countdown_at(now_ms - _round_start_ms)


func terminal_now(now_ms: int) -> int:
	return terminal_at(now_ms - _round_start_ms, _gametype)


## `g_main.c:2506-2507`: team spectators count as present.
static func is_waiting_state(red_team_membership: int, blue_team_membership: int, red_team_spectators: int, blue_team_spectators: int) -> bool:
	if red_team_membership + red_team_spectators == 0:
		return true
	return blue_team_membership + blue_team_spectators == 0


## `g_main.c:2531-2532`. A living count would end rounds early and turn the mutual-kill
## tie (`:2544`) into a false win.
func is_round_over(red_team_membership: int, blue_team_membership: int, now_ms: int) -> bool:
	if red_team_membership == 0 or blue_team_membership == 0:
		return true
	if _round_end_ms == NO_ROUND_CLOCK:
		return false
	return now_ms >= _round_end_ms


## `g_main.c:2538-2555`: both empty is a tie (`:2544`); both non-empty is the clock.
static func round_winner(red_team_membership: int, blue_team_membership: int, timeout_winner_side: int) -> int:
	if red_team_membership > 0 and blue_team_membership == 0:
		return SIDE_RED
	if blue_team_membership > 0 and red_team_membership == 0:
		return SIDE_BLUE
	if red_team_membership == 0 and blue_team_membership == 0:
		return SIDE_NONE
	return timeout_winner_side


## `g_main.c:2549-2554`.
func timeout_winner_side() -> int:
	if _gametype == Gametype.GT_BR:
		return _defender_side
	return SIDE_NONE


## `g_main.c:2650-2653`, read before the role rotation; a Round Teamplay tie gets 8000.
static func next_round_gap_ms(round_index: int, winner_side: int, robber_side: int) -> int:
	if round_index == 0 or winner_side == robber_side:
		return GAP_LONG_MS
	return GAP_SHORT_MS


## `g_main.c:2414-2417` has no `winner == g_robteam` arm: 6000 ms after round 0.
static func escape_gap_ms(round_index: int) -> int:
	if round_index == 0:
		return GAP_LONG_MS
	return GAP_SHORT_MS


## `g_main.c:862-893`, a sequential scan: bluespawn without redspawn scores 2, not 3.
static func derive_rtp_points(class_counts: Dictionary) -> int:
	var startpoints: int = 0
	if _class_count(class_counts, SPAWN_CLASS_NAMES[SPAWN_CLASS_RED_PLAYER]) > 0:
		startpoints = 1
	if startpoints == 1 and _class_count(class_counts, SPAWN_CLASS_NAMES[SPAWN_CLASS_BLUE_PLAYER]) > 0:
		startpoints = 2
	if startpoints == 2 and _class_count(class_counts, SPAWN_CLASS_NAMES[SPAWN_CLASS_RED_SPAWN]) > 0:
		startpoints = 3
	if startpoints == 3 and _class_count(class_counts, SPAWN_CLASS_NAMES[SPAWN_CLASS_BLUE_SPAWN]) > 0:
		startpoints = 4
	if startpoints < MIN_RTP_POINTS or startpoints > MAX_RTP_POINTS:
		return MIN_RTP_POINTS
	return startpoints


static func _class_count(class_counts: Dictionary, classname: String) -> int:
	if not class_counts.has(classname):
		return 0
	var value: Variant = class_counts[classname]
	var kind: int = typeof(value)
	if kind != TYPE_INT and kind != TYPE_FLOAT:
		return 0
	return int(value)


## `SetSpawnPos` (`g_main.c:2167-2191`), (blue, red); `round_index` is the round that ended.
static func spawn_indices_for_round(points: int, round_index: int, generator: RandomNumberGenerator) -> Vector2i:
	var count: int = clampi(points, MIN_RTP_POINTS, MAX_RTP_POINTS)
	var i1: int = int(generator.randi() % count)
	var i2: int = int(generator.randi() % count)
	while i1 == i2:
		i2 = int(generator.randi() % count)
	# At exactly two points the draws are discarded (:2176-2188), but still consume rng.
	if count == MIN_RTP_POINTS:
		if round_index % 2 == 0:
			i1 = 0
			i2 = 1
		else:
			i1 = 1
			i2 = 0
	return Vector2i(i1, i2)


## Out of range falls to the source's `case 3: default:` (`g_team.c:1081-1095`).
static func spawn_class_name(index: int) -> String:
	if index < 0 or index >= SPAWN_CLASS_NAMES.size():
		return SPAWN_CLASS_NAMES[SPAWN_CLASS_BLUE_SPAWN]
	return SPAWN_CLASS_NAMES[index]


## Bank Robbery ignores the rotation (`g_team.c:1071-1077`), whichever colour robs.
static func br_spawn_class_name(is_robber: bool) -> String:
	if is_robber:
		return SPAWN_CLASS_NAMES[SPAWN_CLASS_BLUE_PLAYER]
	return SPAWN_CLASS_NAMES[SPAWN_CLASS_RED_PLAYER]


func round_index() -> int:
	return _round_index


func round_start_ms() -> int:
	return _round_start_ms


func round_end_ms() -> int:
	return _round_end_ms


func has_round_clock() -> bool:
	return _round_end_ms != NO_ROUND_CLOCK


func next_round_start_ms() -> int:
	return _next_round_start_ms


func no_move_ms() -> int:
	return _no_move_ms


func countdown_anchor_ms() -> int:
	return _countdown_anchor_ms


func is_waiting_for_players() -> bool:
	return _waiting_for_players


func is_robbed() -> bool:
	return _robbed


## After `EV_BANK_ROBBED`: false if it came during a gap, which still pays the money
## (`g_main.c:2360-2384`) but adds no point and rotates nothing. True before any robbery.
func robbery_was_live() -> bool:
	return _robbery_was_live


func winner_side() -> int:
	return _winner_side


## The source's `tied` (`g_main.c:2536`, `:2545`, `:2553`).
func was_tied() -> bool:
	return _tied


func robber_side() -> int:
	return _robber_side


func defender_side() -> int:
	return _defender_side


func rtp_points() -> int:
	return _rtp_points


func blue_spawn_index() -> int:
	return _blue_spawn_index


func red_spawn_index() -> int:
	return _red_spawn_index


func blue_spawn_class() -> String:
	return spawn_class_name(_blue_spawn_index)


func red_spawn_class() -> String:
	return spawn_class_name(_red_spawn_index)
