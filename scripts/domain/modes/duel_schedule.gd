# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived Duel scheduler: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_main.c -- CheckDuel
# (:3154-3443), SetupNextRound (:3021-3085), SetupSession (:2902-3014),
# CountWinners (:2881-2893), ClearClients (:2719-2740), ClearMedals (:2742-2766),
# ClearDuelData (:2768-2790), CreateSpawnlist (:2793-2815), ChooseNextSpawn
# (:2817-2856), Du_UsedMapparts (:3087-3097), Du_PrintVSMessage (:3099-3143) --
# code/game/g_active.c (the dead duellist's SetTeam "s" :1793-1825 and the medalled
# winner's press :1833-1845), code/game/g_local.h mappart_t/clientmappart_t
# (:1190-1203), code/game/bg_public.h DU_MIN_MONEY (:114).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## Ports `CheckDuel` (`g_main.c:3154-3443`) without presentation, inventory or entities. A
## session is one part's duel, a wave is the sessions that start together, and a round runs to five wins.

const DuelIntro = preload("res://scripts/domain/modes/duel_intro.gd")
const DuelRules = preload("res://scripts/domain/modes/duel_rules.gd")
const DuelSeating = preload("res://scripts/domain/modes/duel_seating.gd")

## `ent->mappart` is one-based (`:3000`), and so is every part on this object's surface.
const NO_PART := 0

## `mappart_t.players[4]` (`g_local.h:1192`); Duel fills at most three.
const MAX_SESSION_PLAYERS := 4

## The source tests `count < 3` before the increment, counting from 1 (`:2947`). `current` is never initialised
## (`:2721-2726`), so a first session in part 1 allows only two.
const PART_REPEAT_LIMIT := 3

const WINS_PER_ROUND := DuelRules.WINS_PER_ROUND

## `:3193`: before a match's first wave, once two players are present.
const FIRST_WAVE_DELAY_MS := 8000

## `DU_SETUPTIME` (`:3145`): the assignment is made this long before a wave starts.
const DU_SETUPTIME_MS := 3000

## `:3394`: after a wave that did not close the round.
const NEXT_WAVE_DELAY_MS := 5000

## `:3435`: after a wave that closed the round, won or tied; overwrites the 5000.
const NEXT_ROUND_DELAY_MS := 10000

## `DU_VS_MESSAGE` (`:3099`), after the scheduled wave start.
const DU_VS_MESSAGE_MS := 2000

## `bg_public.h:114`; the caller applies it (see `wave_resets_loadout`).
const DU_MIN_MONEY := 20

## The source uses 0 (`:3172`), but this port's match clock can be 0.
const NO_WONTIME := -1

## Bounds the source's unbounded pick loop (`:2915-2944`). An ascending scan follows it.
const MAX_PICK_ATTEMPTS := 64

const EV_NONE := 0
## Fewer than two players (`:3176-3190`). Reported once, on entry.
const EV_WARMUP := 1 << 0
## `:3192-3201`.
const EV_PREPARING := 1 << 1
## `SetupNextRound` ran (`:3203-3206`): `part_players`, `part_of`, `is_trio` and
## `intro_end_ms` are valid.
const EV_WAVE_SETUP := 1 << 2
## `:3099-3106`; the caller builds the message from `part_players`.
const EV_VS_MESSAGE := 1 << 3
## (`:3212-3310`) The caller releases the spawn claims and places the bodies.
const EV_WAVE_START := 1 << 4
## (`:3347-3386`) A `part_survivor` of -1 is the all-dead tie.
const EV_SESSION_END := 1 << 5
## `:3389-3396`.
const EV_WAVE_END := 1 << 6
## (`:3417-3426`) The caller credits `round_winner()` with one round win.
const EV_ROUND_WON := 1 << 7
## Two or more players are at five wins (`:3427-3430`), so nobody is credited.
const EV_ROUND_TIED := 1 << 8
const EV_MEDAL := 1 << 9

## Seeded, not randomized, so an unseeded schedule is still reproducible.
var rng := RandomNumberGenerator.new()

var _actor_count: int = 0
var _part_count: int = 0
var _enable_trio: int = DuelRules.DEFAULT_DU_ENABLETRIO
var _force_trio: int = DuelRules.DEFAULT_DU_FORCETRIO

## `pers.connected == CON_CONNECTED`.
var _connected := PackedByteArray()
var _real_spectator := PackedByteArray()
var _in_play := PackedByteArray()

var _client_won := PackedByteArray()
var _client_inuse := PackedByteArray()
var _client_current := PackedInt32Array()
var _client_count := PackedInt32Array()
var _client_wins := PackedInt32Array()
var _client_trio := PackedByteArray()
var _client_part := PackedInt32Array()
var _client_wontime := PackedInt32Array()
## `client->won`, the scoreboard star, not `du_clientmapparts[].won`.
var _client_star := PackedByteArray()
var _client_medal := PackedByteArray()

var _part_inuse := PackedByteArray()
var _part_numplayers := PackedInt32Array()
## Not reset by `ClearDuelData(qfalse)` (`:2778-2779`).
var _part_used := PackedInt32Array()
var _part_players := PackedInt32Array()
var _part_survivor := PackedInt32Array()

var _spawnlist := PackedInt32Array()
var _winner_count: int = 0
var _valid_round: bool = false
## 0 is the source's "unscheduled" sentinel (`:3212`), as for `_setup_time_ms` (`:3203`).
var _next_wave_start_ms: int = 0
var _setup_time_ms: int = 0
## The scheduled wave start, not the actual one. The intro clock and the VS message are
## measured from it (`:3084`, `:3101`).
var _intro_anchor_ms: int = 0
var _vs_message_sent: bool = false
var _clear_medals_pending: bool = false
var _loadout_reset: bool = false
var _waiting_for_players: bool = true
var _round_index: int = 0
var _wave_index: int = 0
var _spectator_part: int = NO_PART

var _settled_parts := PackedInt32Array()
var _medalled := PackedInt32Array()
var _wave_spawn := PackedInt32Array()
var _wave_spectate := PackedInt32Array()
var _round_winner: int = -1


func _init() -> void:
	rng.seed = 0


func configure(actor_count: int, part_count: int, enable_trio: int = DuelRules.DEFAULT_DU_ENABLETRIO, force_trio: int = DuelRules.DEFAULT_DU_FORCETRIO) -> void:
	_actor_count = maxi(actor_count, 0)
	_part_count = maxi(part_count, 0)
	_enable_trio = enable_trio
	_force_trio = force_trio

	_connected = _filled_bytes(_actor_count, 1)
	_real_spectator = _filled_bytes(_actor_count, 0)
	_in_play = _filled_bytes(_actor_count, 0)
	_client_won = _filled_bytes(_actor_count, 0)
	_client_inuse = _filled_bytes(_actor_count, 0)
	_client_trio = _filled_bytes(_actor_count, 0)
	_client_star = _filled_bytes(_actor_count, 0)
	_client_medal = _filled_bytes(_actor_count, 0)
	# As the original's static array and `ClearClients(qtrue)` (`:2723`) leave them.
	_client_current = _filled_ints(_actor_count, 0)
	_client_count = _filled_ints(_actor_count, 1)
	_client_wins = _filled_ints(_actor_count, 0)
	_client_part = _filled_ints(_actor_count, NO_PART)
	_client_wontime = _filled_ints(_actor_count, NO_WONTIME)

	_part_inuse = _filled_bytes(_part_count, 0)
	_part_numplayers = _filled_ints(_part_count, 0)
	_part_used = _filled_ints(_part_count, 0)
	_part_survivor = _filled_ints(_part_count, -1)
	_part_players = _filled_ints(_part_count * MAX_SESSION_PLAYERS, -1)

	_spawnlist = PackedInt32Array()
	_winner_count = 0
	_valid_round = false
	_next_wave_start_ms = 0
	_setup_time_ms = 0
	_intro_anchor_ms = 0
	_vs_message_sent = false
	_clear_medals_pending = false
	_loadout_reset = false
	_waiting_for_players = true
	_round_index = 0
	_wave_index = 0
	_spectator_part = NO_PART
	_settled_parts = PackedInt32Array()
	_medalled = PackedInt32Array()
	_wave_spawn = PackedInt32Array()
	_wave_spectate = PackedInt32Array()
	_round_winner = -1


func set_seed(value: int) -> void:
	rng = RandomNumberGenerator.new()
	rng.seed = value


## A disconnect keeps the player in their session's slots, and the survivor count treats them as dead (`:3328-3331`).
func set_connected(actor: int, value: bool) -> void:
	if not _is_actor(actor):
		return
	_connected[actor] = 1 if value else 0
	if not value:
		_in_play[actor] = 0
		_client_inuse[actor] = 0
		_client_won[actor] = 0
		_client_wontime[actor] = NO_WONTIME
		_client_medal[actor] = 0


## `client->realspec`: never picked and never counted as a player (`:2933`, `:3032`).
func set_real_spectator(actor: int, value: bool) -> void:
	if not _is_actor(actor):
		return
	_real_spectator[actor] = 1 if value else 0
	if value:
		_in_play[actor] = 0


## `SetTeam(ent, "s")`, called from `duel_intro.spectate_due` or the medal press. It is never
## called at the death, because that would end every session seven seconds early.
func notify_out_of_play(actor: int) -> void:
	if not _is_actor(actor):
		return
	_in_play[actor] = 0
	# The press clears the flag as it goes (`g_active.c:1844`), and a corpse has none.
	_client_medal[actor] = 0


func is_in_play(actor: int) -> bool:
	return _is_actor(actor) and _in_play[actor] != 0


## `CheckDuel`, one call at any cadence; `now_ms` is the match clock's `level.time`.
func tick(now_ms: int) -> int:
	var events: int = EV_NONE
	_settled_parts.clear()
	_medalled.clear()
	_round_winner = -1

	# `:3164-3174`. This runs before the player-count guard, as in the source, so a winner
	# still gets their medal on the call that drops the match to warmup.
	for actor: int in _actor_count:
		if _connected[actor] == 0:
			continue
		var won_at: int = _client_wontime[actor]
		if won_at == NO_WONTIME:
			continue
		if DuelIntro.medal_elapsed(now_ms - won_at):
			_client_wontime[actor] = NO_WONTIME
			_client_medal[actor] = 1
			_medalled.append(actor)
	if not _medalled.is_empty():
		events |= EV_MEDAL

	if _playing_count() < 2:
		if not _waiting_for_players:
			_waiting_for_players = true
			_valid_round = false
			_next_wave_start_ms = 0
			_setup_time_ms = 0
			events |= EV_WARMUP
		return events

	# The source returns here too, so no other branch runs on this call.
	if not _valid_round and _next_wave_start_ms == 0 and _setup_time_ms == 0:
		_next_wave_start_ms = now_ms + FIRST_WAVE_DELAY_MS
		_setup_time_ms = _next_wave_start_ms - DU_SETUPTIME_MS
		_clear_clients(true)
		_waiting_for_players = false
		return events | EV_PREPARING
	_waiting_for_players = false

	if not _valid_round and _setup_time_ms != 0 and _setup_time_ms <= now_ms:
		_setup_wave()
		_setup_time_ms = 0
		events |= EV_WAVE_SETUP

	if _vs_due(now_ms):
		_vs_message_sent = true
		events |= EV_VS_MESSAGE

	if not _valid_round and _next_wave_start_ms != 0 and _next_wave_start_ms <= now_ms:
		_start_wave()
		events |= EV_WAVE_START

	# `:3313-3441`, reached on the same call as the wave start, as in the source.
	if _valid_round and _next_wave_start_ms == 0:
		events |= _check_sessions(now_ms)

	return events


func part_of(actor: int) -> int:
	return _client_part[actor] if _is_actor(actor) else NO_PART


func is_trio(actor: int) -> bool:
	return _is_actor(actor) and _client_trio[actor] != 0


## `sess.wins`, which count toward five stars. These are not round wins.
func wins(actor: int) -> int:
	return _client_wins[actor] if _is_actor(actor) else 0


## Triggers no settlement.
func set_wins(actor: int, value: int) -> void:
	if _is_actor(actor):
		_client_wins[actor] = maxi(value, 0)


## Picked first for the next wave (`:2913-2944`).
func is_standing_winner(actor: int) -> bool:
	return _is_actor(actor) and _client_won[actor] != 0


func has_star(actor: int) -> bool:
	return _is_actor(actor) and _client_star[actor] != 0


func medal_pending(actor: int) -> bool:
	return _is_actor(actor) and _client_wontime[actor] != NO_WONTIME


func medal_started_ms(actor: int) -> int:
	return _client_wontime[actor] if _is_actor(actor) else NO_WONTIME


## `SF_DU_WON` (`g_active.c:1836-1845`); never set for a wave's last winner.
func has_medal(actor: int) -> bool:
	return _is_actor(actor) and _client_medal[actor] != 0


func medalled_actors() -> PackedInt32Array:
	return _medalled.duplicate()


## In slot order, the order the VS message names them (`:3117-3138`).
func part_players(part: int) -> PackedInt32Array:
	var result := PackedInt32Array()
	if not _is_part(part):
		return result
	var base: int = (part - 1) * MAX_SESSION_PLAYERS
	for slot: int in _part_numplayers[part - 1]:
		var actor: int = _part_players[base + slot]
		if actor >= 0:
			result.append(actor)
	return result


func part_numplayers(part: int) -> int:
	return _part_numplayers[part - 1] if _is_part(part) else 0


func part_in_use(part: int) -> bool:
	return _is_part(part) and _part_inuse[part - 1] != 0


func part_use_count(part: int) -> int:
	return _part_used[part - 1] if _is_part(part) else 0


func used_parts() -> int:
	var total: int = 0
	for value: int in _part_inuse:
		if value != 0:
			total += 1
	return total


func settled_parts() -> PackedInt32Array:
	return _settled_parts.duplicate()


func part_survivor(part: int) -> int:
	return _part_survivor[part - 1] if _is_part(part) else -1


func round_winner() -> int:
	return _round_winner


## Each needs `match_state.release_held_out` if held out, then a `duel_parts.claim_spawn`.
func wave_spawn_actors() -> PackedInt32Array:
	return _wave_spawn.duplicate()


## Connected players not picked, previous winners included (`:3286-3300`).
func wave_spectate_actors() -> PackedInt32Array:
	return _wave_spectate.duplicate()


## `newround` (`:3214`): the caller resets money to `DU_MIN_MONEY` and the loadout to
## Remington and knife (`ClearMedals`, `:2749-2756`).
func wave_resets_loadout() -> bool:
	return _loadout_reset


## `client->specmappart` (`:3284`, `:3296`): the highest-numbered part in use.
func spectator_part() -> int:
	return _spectator_part


## `g_round`.
func round_index() -> int:
	return _round_index


## `g_session`.
func wave_index() -> int:
	return _wave_index


func is_wave_running() -> bool:
	return _valid_round


func is_waiting_for_players() -> bool:
	return _waiting_for_players


## 0 when none is scheduled, as for `setup_time_ms`.
func next_wave_start_ms() -> int:
	return _next_wave_start_ms


func setup_time_ms() -> int:
	return _setup_time_ms


func intro_end_ms() -> int:
	return _intro_anchor_ms + DuelIntro.INTRO_END_MS


## From the scheduled start, so a wave that started late is part-way through its intro.
func round_elapsed_ms(now_ms: int) -> int:
	return now_ms - _intro_anchor_ms


func playing_count() -> int:
	return _playing_count()


func spawn_queue() -> PackedInt32Array:
	return _spawnlist.duplicate()


func winner_count() -> int:
	return _winner_count


## `:3101-3102`; fires once before the first wave, with no part in use, as in the source.
func _vs_due(now_ms: int) -> bool:
	if _vs_message_sent:
		return false
	return _intro_anchor_ms + DU_VS_MESSAGE_MS <= now_ms


## `SetupNextRound` (`:3021-3085`).
func _setup_wave() -> void:
	_clear_duel_data(false)
	_winner_count = _count_winners()
	var players: int = _playing_count()
	for numplayers: int in DuelSeating.session_sizes(players, _part_count, _enable_trio, _force_trio):
		_setup_session(numplayers)

	_intro_anchor_ms = _next_wave_start_ms


## `SetupSession` (`:2902-3014`). Returns the one-based part, or `NO_PART`.
func _setup_session(numplayers: int) -> int:
	var players := PackedInt32Array()
	var winner: int = -1

	# `:2913-2944`: winners first, then the spawn queue, then at random.
	for _slot: int in numplayers:
		var picked: int = _pick_player()
		if picked < 0:
			# The source hangs instead of reaching this. Release the taken slots.
			for taken: int in players:
				_client_inuse[taken] = 0
			return NO_PART
		if _client_won[picked] != 0:
			winner = picked
			_winner_count -= 1
		_client_inuse[picked] = 1
		players.append(picked)

	var part: int = _pick_part(winner)
	if part < 0:
		for taken: int in players:
			_client_inuse[taken] = 0
		return NO_PART

	_part_inuse[part] = 1
	_part_numplayers[part] = numplayers
	_part_used[part] += 1
	var base: int = part * MAX_SESSION_PLAYERS
	for slot: int in players.size():
		var actor: int = players[slot]
		if _client_current[actor] != part:
			_client_count[actor] = 1
		else:
			_client_count[actor] += 1
		_client_current[actor] = part
		_part_players[base + slot] = actor
		_client_part[actor] = part + 1
		_client_trio[actor] = 1 if numplayers == 3 else 0
	return part + 1


func _pick_player() -> int:
	for _attempt: int in MAX_PICK_ATTEMPTS:
		var candidate: int = -1
		if _winner_count == 0:
			candidate = _choose_next_spawn()
			if candidate < 0:
				candidate = _random_actor()
		else:
			candidate = _random_actor()
		if _is_eligible(candidate):
			return candidate
	for actor: int in _actor_count:
		if _is_eligible(actor):
			return actor
	return -1


## The pick loop's rejection test (`:2941-2944`), inverted.
func _is_eligible(actor: int) -> bool:
	if not _is_actor(actor):
		return false
	if _client_inuse[actor] != 0:
		return false
	if _connected[actor] == 0:
		return false
	if _real_spectator[actor] != 0:
		return false
	if _client_won[actor] == 0 and _winner_count > 0:
		return false
	return true


## `rand()%level.maxclients` (`:2923`) over the roster. The distribution is the same; the sequence is not.
func _random_actor() -> int:
	if _actor_count <= 0:
		return -1
	return int(rng.randi() % _actor_count)


## `ChooseNextSpawn` (`:2817-2856`) without its off-by-one compaction; same selection.
func _choose_next_spawn() -> int:
	while not _spawnlist.is_empty():
		var actor: int = _spawnlist[0]
		_spawnlist.remove_at(0)
		if _in_play[actor] != 0 or _real_spectator[actor] != 0 or _connected[actor] == 0:
			continue
		return actor
	return -1


## `:2947-2979`. Returns a zero-based part or -1. As in the source, the winner's part is not
## checked for being free, because winners' sessions are set up first.
func _pick_part(winner: int) -> int:
	if winner >= 0 and _client_count[winner] < PART_REPEAT_LIMIT:
		return _client_current[winner]
	var candidates: PackedInt32Array = DuelSeating.least_used_free_parts(_part_count, _part_inuse, _part_used)
	if candidates.size() == 1:
		return candidates[0]
	if candidates.size() > 1:
		return candidates[int(rng.randi() % candidates.size())]
	return -1


func _start_wave() -> void:
	# `:3214`, captured before ClearMedals spends the flag.
	_loadout_reset = _clear_medals_pending
	_clear_medals()

	_next_wave_start_ms = 0
	_valid_round = true
	_vs_message_sent = false
	_wave_index += 1

	_wave_spawn.clear()
	_wave_spectate.clear()
	var last_part: int = 0
	for part: int in _part_count:
		if _part_inuse[part] == 0:
			continue
		last_part = part
		var base: int = part * MAX_SESSION_PLAYERS
		for slot: int in _part_numplayers[part]:
			var actor: int = _part_players[base + slot]
			if actor < 0:
				continue
			_in_play[actor] = 1
			_client_part[actor] = part + 1
			_wave_spawn.append(actor)

	# `:3266-3300`. Only the last branch has a connected guard, as in the source.
	for actor: int in _actor_count:
		_client_star[actor] = 0
		_client_medal[actor] = 0
		if _in_play[actor] == 0:
			if _real_spectator[actor] != 0:
				continue
			_client_won[actor] = 0
			_client_inuse[actor] = 0
			_client_part[actor] = last_part + 1
		elif _client_inuse[actor] == 0 and _connected[actor] != 0:
			# Last wave's winner, who was not picked this time.
			_client_won[actor] = 0
			_in_play[actor] = 0
			_client_part[actor] = last_part + 1
			_wave_spectate.append(actor)
	_spectator_part = last_part + 1

	_create_spawnlist()


func _check_sessions(now_ms: int) -> int:
	var events: int = EV_NONE

	# `:3316-3346`: disconnected or out of their session counts as dead.
	for part: int in _part_count:
		if _part_inuse[part] == 0:
			continue
		var numplayers: int = _part_numplayers[part]
		var base: int = part * MAX_SESSION_PLAYERS
		var dead: int = 0
		var survivor: int = -1
		for slot: int in numplayers:
			var actor: int = _part_players[base + slot]
			if actor < 0 or _connected[actor] == 0:
				dead += 1
				continue
			if _in_play[actor] == 0:
				dead += 1
				continue
			survivor = actor
		if dead == numplayers - 1:
			_part_inuse[part] = 0
			_part_survivor[part] = survivor
			_settled_parts.append(part + 1)
			events |= EV_SESSION_END
			for slot: int in numplayers:
				var actor: int = _part_players[base + slot]
				if actor < 0:
					continue
				if actor != survivor:
					_client_won[actor] = 0
					continue
				# `:3357-3361`: a medal window only while another part still fights;
				# read after this part was cleared, as the source does.
				if used_parts() > 0 and _connected[actor] != 0:
					_client_wontime[actor] = now_ms
				_client_won[actor] = 1
				_client_star[actor] = 1
				_client_wins[actor] += 1
		elif dead == numplayers:
			_part_inuse[part] = 0
			_part_survivor[part] = -1
			_settled_parts.append(part + 1)
			events |= EV_SESSION_END
			for slot: int in numplayers:
				var actor: int = _part_players[base + slot]
				if actor >= 0:
					_client_won[actor] = 0

	if used_parts() > 0:
		return events
	events |= EV_WAVE_END
	_next_wave_start_ms = now_ms + NEXT_WAVE_DELAY_MS

	# `:3399-3412`: exactly five wins. A second holder still ends the round, as a tie.
	var five_star: int = -1
	var sole_holder: bool = true
	for actor: int in _actor_count:
		if _connected[actor] == 0:
			continue
		if _client_wins[actor] == WINS_PER_ROUND:
			if five_star != -1:
				sole_holder = false
				break
			five_star = actor

	if five_star != -1:
		_round_index += 1
		_wave_index = 0
		if sole_holder:
			_round_winner = five_star
			events |= EV_ROUND_WON
		else:
			events |= EV_ROUND_TIED
		_clear_clients(true)
		_clear_medals_pending = true
		_next_wave_start_ms = now_ms + NEXT_ROUND_DELAY_MS

	_setup_time_ms = _next_wave_start_ms - DU_SETUPTIME_MS
	_valid_round = false
	return events


## `ClearClients` (`:2719-2740`). Leaves `current` alone, as the source does.
func _clear_clients(all: bool) -> void:
	for actor: int in _actor_count:
		if all:
			_client_count[actor] = 1
			_client_won[actor] = 0
		if _connected[actor] != 0:
			_client_wontime[actor] = NO_WONTIME
		_client_inuse[actor] = 0
	if all:
		_spawnlist.clear()


## `ClearMedals` (`:2742-2766`): the `sess.wins` half; see `wave_resets_loadout`.
func _clear_medals() -> void:
	if not _clear_medals_pending:
		return
	for actor: int in _actor_count:
		if _connected[actor] == 0:
			continue
		_client_wins[actor] = 0
	_clear_medals_pending = false


## `ClearDuelData` (`:2768-2790`).
func _clear_duel_data(all: bool) -> void:
	for part: int in _part_count:
		_part_inuse[part] = 0
		_part_numplayers[part] = 0
		var base: int = part * MAX_SESSION_PLAYERS
		for slot: int in MAX_SESSION_PLAYERS:
			_part_players[base + slot] = -1
		if all:
			_part_used[part] = 0
	_clear_clients(all)


## `CreateSpawnlist` (`:2793-2815`): every non-permanent spectator, in roster order.
func _create_spawnlist() -> void:
	_spawnlist.clear()
	for actor: int in _actor_count:
		if _in_play[actor] == 0 and _real_spectator[actor] == 0:
			_spawnlist.append(actor)


## `CountWinners` (`:2881-2893`), with its side effect: a disconnected winner loses the flag.
func _count_winners() -> int:
	var total: int = 0
	for actor: int in _actor_count:
		if _client_won[actor] != 0 and _connected[actor] != 0:
			total += 1
		else:
			_client_won[actor] = 0
	return total


## `TeamCount(-1, TEAM_SPECTATOR) + TeamCount(-1, TEAM_FREE)` (`:3032`).
func _playing_count() -> int:
	var total: int = 0
	for actor: int in _actor_count:
		if _connected[actor] != 0 and _real_spectator[actor] == 0:
			total += 1
	return total


func _is_actor(actor: int) -> bool:
	return actor >= 0 and actor < _actor_count


func _is_part(part: int) -> bool:
	return part > 0 and part <= _part_count


static func _filled_bytes(size: int, value: int) -> PackedByteArray:
	var result := PackedByteArray()
	result.resize(size)
	result.fill(value)
	return result


static func _filled_ints(size: int, value: int) -> PackedInt32Array:
	var result := PackedInt32Array()
	result.resize(size)
	result.fill(value)
	return result
