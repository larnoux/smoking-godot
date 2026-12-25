extends "res://scripts/domain/modes/bank_robbery_rules.gd"
## The port adds tickets and respawn waves. Smokin' Guns 1.1 never respawns players
## during a GT_BR round. Source citations describe inherited rules only.

const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")

var waves: WaveRespawns = WaveRespawns.new()

## The elapsed the last [method on_tick] was handed: [method respawn_delay_ms] has no clock.
var _now_ms: int = 0

## Each roster index's last spawn this round on the match clock, -1 for none.
var _spawn_ms := PackedInt64Array()


## `WaveRespawns.UNLIMITED_TICKETS` (0) never runs out. A new pool size takes effect at the
## next round's setup.
func configure_waves(wave_seconds: int = WaveRespawns.DEFAULT_WAVE_SECONDS, tickets: int = WaveRespawns.DEFAULT_TICKETS) -> void:
	waves.configure(wave_seconds, tickets)


func resize_roster(count: int) -> void:
	super(count)
	var wanted: int = maxi(count, 0)
	var previous: int = _spawn_ms.size()
	_spawn_ms.resize(wanted)
	for index: int in range(previous, wanted):
		_spawn_ms[index] = -1


func begin_round(now_ms: int) -> void:
	_now_ms = now_ms
	super(now_ms)
	_start_waves()


## No wave is due until round one opens.
func open_lead_in() -> void:
	super()
	waves.stop()


func on_tick(elapsed_ms: int, alive_count: int) -> int:
	_now_ms = elapsed_ms
	var outcome: int = super(elapsed_ms, alive_count)
	if (last_events & RoundState.EV_ROUND_SETUP) != 0:
		_start_waves()
	if (last_events & (RoundState.EV_ROUND_WON | RoundState.EV_BANK_ROBBED)) != 0:
		# A player still waiting keeps their corpse; the next round's setup spawns them.
		waves.stop()
	return outcome


func _start_waves() -> void:
	waves.begin_round(round_state.round_start_ms())
	for index: int in _spawn_ms.size():
		_spawn_ms[index] = -1


## `next_round_start_ms` is `NO_NEXT_ROUND` only while a round runs, not in the gap.
func _round_is_live() -> bool:
	return round_state.round_index() >= 1 and not round_state.is_waiting_for_players() \
			and round_state.next_round_start_ms() == RoundState.NO_NEXT_ROUND and not waves.is_stopped()


## Spends a ticket. Without a live round or a ticket, the parent's standard death.
func death_disposition(victim: int) -> int:
	if not _round_is_live():
		return super(victim)
	var side: int = team_state.team_of(victim)
	if not TeamState.is_side(side):
		return super(victim)
	if not waves.spend_ticket(side):
		return super(victim)
	return DEATH_RESPAWN


## To the first wave at least `DEATH_RESPAWN_DELAY_MS` away, measured from the last tick:
## the caller adds it to its own later clock, so a respawn is up to one mode cadence late,
## never early and never inside the lockout.
func respawn_delay_ms(victim: int) -> int:
	var wave: int = waves.next_wave_ms(_now_ms, _now_ms + RoundState.DEATH_RESPAWN_DELAY_MS)
	if wave == WaveRespawns.NO_WAVE:
		return super(victim)
	return maxi(wave - _now_ms, RoundState.DEATH_RESPAWN_DELAY_MS)


## Every spawn, round-start placements included: it opens the player's personal buy window.
func note_spawn(index: int, now_ms: int) -> void:
	if index < 0 or index >= _spawn_ms.size():
		return
	_spawn_ms[index] = now_ms


## The buy window runs from the buyer's own last spawn this round; with none noted, the parent's.
func may_buy(actor: int, elapsed_ms: int) -> bool:
	if actor < 0 or actor >= _spawn_ms.size() or _spawn_ms[actor] < 0:
		return super(actor, elapsed_ms)
	if not is_in_buy_zone(actor):
		return false
	return elapsed_ms - int(_spawn_ms[actor]) <= BUY_TIME_MS


## For the view; -1 outside a live round. A dead player inside this wave's lockout returns on
## the wave after it.
func next_wave_ms(now_ms: int) -> int:
	if not _round_is_live():
		return WaveRespawns.NO_WAVE
	return waves.next_wave_ms(now_ms, now_ms)


## -1 for an unlimited pool.
func tickets_of(side: int) -> int:
	return waves.tickets_of(side)


func tickets_spent_of(side: int) -> int:
	return waves.tickets_spent_of(side)


## `br_respawns` is not a key here: it is what chose this object.
func config_schema() -> Dictionary:
	var schema: Dictionary = super()
	schema["br_tickets"] = {"type": TYPE_INT, "min": WaveRespawns.MIN_TICKETS, "max": WaveRespawns.MAX_TICKETS,
		"default": WaveRespawns.DEFAULT_TICKETS, "error": "invalid_br_tickets"}
	schema["br_wave_seconds"] = {"type": TYPE_INT, "min": WaveRespawns.MIN_WAVE_SECONDS, "max": WaveRespawns.MAX_WAVE_SECONDS,
		"default": WaveRespawns.DEFAULT_WAVE_SECONDS, "error": "invalid_br_wave_seconds"}
	return schema
