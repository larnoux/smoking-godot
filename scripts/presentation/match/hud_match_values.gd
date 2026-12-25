extends RefCounted
## What the match HUD reads off the cached match and the owner's replica: the status bar's own
## values before the mode policies add theirs, the running clock, and when the match is due a re-read.

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const RoundAnnouncements = preload("res://scripts/presentation/hud/round_announcements.gd")

## How stale the cached match may grow while a clock or a countdown is on screen.
const MATCH_POLL_MS: float = 250.0
## The same, in a round mode: a new round and a verdict arrive only in a fresh replica, and the
## centre print and its bang must not trail the event by a quarter of a second.
const ROUND_POLL_MS: float = 100.0
## The phase a match replica would carry during a warmup; the original keeps the table down
## for a death in warmup (cg_draw.c 3180-3183). No port mode has one.
const PHASE_WARMUP: String = "warmup"


static func status_values(replica: ParticipantReplica, inventory: Dictionary, match_now: MatchReplica, roster: Array[String], owner_id: String, has_economy: bool, crosshair_visible: bool) -> Dictionary:
	var status: Dictionary = {
		"weapon": inventory.get("selected_weapon", "remington"),
		"player_health": replica.health,
		"ammo_loaded": replica.ammo,
		"ammo_reserve": replica.reserve,
		"reloading": replica.reloading,
		"score1": replica.score,
		"score2": best_opponent_score(match_now, roster, owner_id),
		"crosshair_visible": crosshair_visible,
	}
	# OriginalHUD gates its equipment row on the spawn-key name.
	status["gametype"] = Gametype.spawn_key_for(int(match_now.gametype) if match_now != null else Gametype.GT_FFA)
	if bool(inventory.get("dual_wield", false)):
		var dual: Dictionary = replica.dual
		var right: Dictionary = dual.get("right", {})
		var left: Dictionary = dual.get("left", {})
		# OriginalHUD's primary panel is on the right; the common reserve shows once.
		status["weapon"] = right.get("id", "")
		status["ammo_loaded"] = right.get("loaded", 0)
		status["ammo_reserve"] = dual.get("reserve", 0)
		status["weapon_secondary"] = left.get("id", "")
		status["ammo_loaded_secondary"] = left.get("loaded", 0)
	if has_economy:
		status["money"] = replica.money
		status["armor"] = replica.armor
		status["belt"] = replica.belt > 0
		status["can_buy"] = replica.alive
	return status


static func best_opponent_score(match_now: MatchReplica, roster: Array[String], owner_id: String) -> int:
	var best: int = -2147483648
	if match_now == null:
		return best
	for slot: Variant in match_now.scores:
		var index: int = int(slot)
		if index >= 0 and index < roster.size() and roster[index] == owner_id:
			continue
		best = maxi(best, int(match_now.scores[slot]))
	return best


static func running_ms(match_now: MatchReplica, since_read_ms: float) -> int:
	if match_now == null or match_now.paused or match_now.phase != "playing":
		return 0
	return int(since_read_ms)


static func round_now_ms(match_now: MatchReplica, since_read_ms: float) -> int:
	return int(match_now.elapsed_ms) + running_ms(match_now, since_read_ms)


static func clock_shown(match_now: MatchReplica) -> bool:
	return match_now != null and (match_now.time_limit_ms > 0 or match_now.overtime)


static func in_warmup(match_now: MatchReplica) -> bool:
	return match_now != null and match_now.phase == PHASE_WARMUP


static func match_read_due(match_now: MatchReplica, dirty: bool, since_read_ms: float, owner_dead: bool) -> bool:
	var timed: bool = clock_shown(match_now) or owner_dead
	var interval: float = MATCH_POLL_MS
	if match_now != null and RoundAnnouncements.is_round_mode(int(match_now.gametype)):
		timed = true
		interval = ROUND_POLL_MS
	elif match_now != null and int(match_now.gametype) == Gametype.GT_DUEL:
		# The medal (`SF_DU_WON`) is granted by the clock three seconds after the win, with no event
		# to mark the record dirty, and a living winner's record was last read at their kill.
		timed = true
	return match_now == null or dirty or (timed and since_read_ms >= interval)
