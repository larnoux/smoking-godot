extends RefCounted
## Applies server admin commands and exposes match state for solo and dedicated hosts.
## This port adds a panel to the original console model. Probe each optional host method.

const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")
const AdminPending = preload("res://scripts/domain/admin/admin_pending.gd")
const SeatPlan = preload("res://scripts/domain/admin/seat_plan.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const DeathmatchRules = preload("res://scripts/domain/modes/deathmatch_rules.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")
const ModeMaps = preload("res://scripts/domain/match/mode_maps.gd")
const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const EconomyRules = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const CharacterRoster = preload("res://scripts/domain/characters/character_roster.gd")

const OPTION_TEAM_BALANCE := "team_balance"
const OPTION_FRAG_LIMIT := "frag_limit"
const OPTION_SCORE_LIMIT := "score_limit"
const OPTION_DUEL_LIMIT := "duel_limit"
const OPTION_TIME_LIMIT := "time_limit"
const OPTION_FRIENDLY_FIRE := "friendly_fire"
const OPTION_AUTO_REMATCH := "auto_rematch"
const OPTION_BOTS := "bots"
## A state holds at most one of these.
const LIMIT_OPTION_IDS: Array[String] = [OPTION_FRAG_LIMIT, OPTION_SCORE_LIMIT, OPTION_DUEL_LIMIT]
const TIME_LIMIT_MAX_SECONDS := 1800
const TIME_LIMIT_STEP_SECONDS := 30
const BALANCE_ENFORCED := "enforced"
const BALANCE_FREE := "free"
## The non-live rows of a host that can rebuild; the ids are the demo admin source's.
const OPTION_GAMETYPE := "gametype"
const OPTION_LOADOUT := "loadout"
const REASON_UNSUPPORTED := "unsupported"
const REASON_NO_SEATS := "no_seats"
## Not an `AdminCommand` rule: the map row is playable, it is the people who lack it.
const REASON_MAP_MISSING := "map_missing"
const REASON_BAD_VALUE := "bad_value"
## `NetProtocol.MAX_CONFIG_MAPS`, `MAX_ACTORS`, `MAX_CONFIG_TEXT`: this layer may not import
## that adapter, so the numbers are copied and a suite asserts they agree.
const MAX_MAP_ROWS := 96
const MAX_MISSING_NAMES := 32
const MAX_TEXT := 96


## `viewer_slot` is -1 for nobody. `revision` is the caller's change counter, stored as given.
static func state(session: Object, viewer_slot: int, revision: int = 0, host: Object = null) -> Dictionary:
	return _state(session, viewer_slot, revision, host, false)


## What a command is checked against, never sent: its `maps` also holds the worlds `state` hides.
static func state_for_judging(session: Object, host: Object) -> Dictionary:
	return _state(session, -1, 0, host, true)


static func _state(session: Object, viewer_slot: int, revision: int, host: Object, with_hidden_maps: bool) -> Dictionary:
	var ids: Array = session.call("participant_ids")
	var humans: Array = session.get("human_ids")
	var vacant: Dictionary = session.get("vacant")
	var dormant: Dictionary = session.get("dormant")
	var teams: Dictionary = session.call("admin_teams")
	var has_teams: bool = not teams.is_empty()
	var seats: Array[Dictionary] = []
	for slot: int in ids.size():
		var id: String = ids[slot]
		var is_human: bool = humans.has(id)
		if dormant.has(id):
			# A sleeping bot slot or a closed player slot keeps its roster id.
			seats.append({
				"slot": slot, "kind": "closed", "occupied": false, "id": id, "name": "",
				"side": "free", "model": "", "skill": "",
			})
			continue
		var occupied: bool = not vacant.has(id)
		seats.append({
			"slot": slot,
			"kind": "human" if is_human else "bot",
			"occupied": occupied,
			"id": id if occupied else "",
			"name": str(session.call("display_name", id)) if occupied else "",
			"side": str(session.call("admin_side_of", id)),
			"model": str(session.call("admin_model_of", id)),
			"skill": str(session.call("admin_skill_of", id)),
		})
	var options: Array[Dictionary] = _options(session, has_teams, host)
	var names: Dictionary = teams.get("names", {"red": SeatPlan.DEFAULT_RED_NAME, "blue": SeatPlan.DEFAULT_BLUE_NAME})
	var scores: Dictionary = teams.get("scores", {"red": 0, "blue": 0})
	var map_id: String = _map_id(session)
	var match_state: Object = session.get("match_state")
	var live_mode: String = Gametype.catalogue_id_for(int(match_state.call("gametype")))
	var holder: AdminPending = _pending_of(host)
	var staged_fields: Dictionary = {"pending": [], "apply_countdown_ms": 0, "apply_when": ""}
	var flags: Dictionary = _reconfigurable(host, holder != null)
	var maps: Array[Dictionary] = []
	if holder != null:
		staged_fields = holder.fields()
		var staged: Dictionary = _staged_of(staged_fields["pending"])
		var next_mode: String = str(staged["mode"]) if not str(staged["mode"]).is_empty() else live_mode
		if bool(flags["map"]):
			maps = _catalogue_maps(map_id, next_mode, host, with_hidden_maps)
		if bool(flags["gametype"]):
			options.append(_gametype_option(live_mode, maps if bool(flags["map"]) else [_current_map_row(map_id)]))
		if bool(flags["loadout"]):
			options.append(_loadout_option(str(session.get("loadout_profile"))))
	if maps.is_empty() and not map_id.is_empty():
		maps.append(_current_map_row(map_id))
	return {
		"revision": revision,
		"gametype": live_mode,
		"has_teams": has_teams,
		"map_id": map_id,
		"capacity": ids.size(),
		"viewer_slot": viewer_slot,
		"team_names": {"red": str(names["red"]), "blue": str(names["blue"])},
		"scores": {"red": int(scores["red"]), "blue": int(scores["blue"])},
		"seats": seats,
		"models": body_choices(),
		"skills": session.call("admin_skills"),
		"options": options,
		"maps": maps,
		"pending": staged_fields["pending"],
		"apply_countdown_ms": staged_fields["apply_countdown_ms"],
		"apply_when": staged_fields["apply_when"],
		"bot_names": [],
	}


## Answers `{"accepted", "reason"}`: `reason` is "" when accepted, an `AdminCommand` token when
## refused against the state as it stands, a `SWITCH_*` token when the session refuses a move, and
## `unsupported` for an operation with no live effect. `by` is the author of a staged change.
static func apply(session: Object, command: Dictionary, by: String, host: Object = null) -> Dictionary:
	var op: String = str(command.get("op", ""))
	# A solo match has no seat for anybody else, whatever the rules would say.
	if (op == "open_seat" or op == "close_seat") and _is_solo(session):
		return {"accepted": false, "reason": REASON_NO_SEATS}
	var live: Dictionary = state_for_judging(session, host)
	var refused: String = AdminCommand.refusal(command, live)
	if not refused.is_empty():
		return {"accepted": false, "reason": refused}
	var holder: AdminPending = _pending_of(host)
	if holder != null:
		var staged: Variant = _staging_verdict(holder, op, command, by, live, host)
		if staged != null:
			return staged as Dictionary
	match op:
		"move":
			var seat: Dictionary = AdminCommand.seat_for(state(session, -1), int(command["slot"]))
			return session.call("admin_move", str(seat["id"]), str(command["side"]))
		"set_option":
			return _set_option(session, command, host)
		"set_model":
			var model_seat: Dictionary = AdminCommand.seat_for(state(session, -1), int(command["slot"]))
			return session.call("admin_set_model", str(model_seat["id"]), str(command["model"]))
		"set_skill":
			var skill_seat: Dictionary = AdminCommand.seat_for(state(session, -1), int(command["slot"]))
			return session.call("admin_set_skill", str(skill_seat["id"]), str(command["skill"]))
		"restart_match":
			return _restart_match(session, host)
		"add_bot":
			return session.call("admin_add_bot", str(command["side"]))
		"remove_bot":
			return session.call("admin_remove_bot", _roster_id(session, int(command["slot"])))
		"open_seat":
			return session.call("admin_open_seat", str(command["side"]))
		"close_seat":
			return session.call("admin_close_seat", _roster_id(session, int(command["slot"])))
	return {"accepted": false, "reason": REASON_UNSUPPORTED}


static func _pending_of(host: Object) -> AdminPending:
	if host == null or not host.has_method("admin_pending"):
		return null
	return host.call("admin_pending") as AdminPending


## All false without a holder to stage in: a row with nowhere to stage would be a dead control.
static func _reconfigurable(host: Object, has_holder: bool) -> Dictionary:
	var flags: Dictionary = {OPTION_GAMETYPE: false, OPTION_LOADOUT: false, "map": false}
	if not has_holder or not host.has_method("admin_reconfigurable"):
		return flags
	var held: Variant = host.call("admin_reconfigurable")
	if held is Dictionary:
		for key: String in flags:
			flags[key] = bool((held as Dictionary).get(key, false))
	return flags


## "" for each of map and mode that no staged change names.
static func _staged_of(pending: Variant) -> Dictionary:
	var staged: Dictionary = {"map": "", "mode": ""}
	for entry: Variant in (pending as Array):
		var command: Dictionary = (entry as Dictionary).get("command", {})
		if str(command.get("op", "")) == "set_map":
			staged["map"] = str(command.get("map", ""))
		elif str(command.get("op", "")) == "set_option" and str(command.get("id", "")) == OPTION_GAMETYPE:
			staged["mode"] = str(command.get("value", ""))
	return staged


## Its value is the live mode, as every row's is; a staged change shows in `pending`.
static func _gametype_option(live_mode: String, maps: Array) -> Dictionary:
	var choices: Array[Dictionary] = []
	for mode: String in ModeMaps.modes(maps, live_mode):
		choices.append({"id": mode, "label": ModeChoice.label_for(mode)})
	return _non_live_choice(OPTION_GAMETYPE, "Mode", live_mode, choices)


## Labels are the Single Player setup row's (`match.loadout_profile`).
static func _loadout_option(profile: String) -> Dictionary:
	var choices: Array[Dictionary] = [
		{"id": EconomyRules.PROFILE_ECONOMY, "label": "Buy with money"},
		{"id": EconomyRules.PROFILE_SANDBOX, "label": "Everything from the start"},
	]
	return _non_live_choice(OPTION_LOADOUT, "Loadout", profile, choices)


static func _non_live_choice(id: String, label: String, value: String, choices: Array[Dictionary]) -> Dictionary:
	return {
		"id": id, "label": label, "kind": "choice", "value": value,
		"choices": choices, "min": 0, "max": 1, "step": 1, "live": false,
	}


## The map being played is always playable: nobody connected lacks it.
static func _current_map_row(map_id: String) -> Dictionary:
	return {"id": map_id, "label": map_id, "levelshot_path": "", "playable": true, "reason": "", "missing_for": []}


## Capped for the wire with the map being played always kept. A row is playable only when the
## mode the map would run for `next_mode` is not refused by it.
static func _catalogue_maps(map_id: String, next_mode: String, host: Object, with_hidden_maps: bool) -> Array[Dictionary]:
	var catalogue: MapCatalogue = null
	if host != null and host.has_method("admin_catalogue"):
		catalogue = host.call("admin_catalogue") as MapCatalogue
	if catalogue == null:
		catalogue = MapCatalogueSource.shared()
	var played: MapCatalogue.Entry = catalogue.entry(map_id)
	var in_a_box: bool = map_id.is_empty() or (played != null and played.is_box())
	var rows: Array[Dictionary] = []
	var current_at: int = -1
	for entry: MapCatalogue.Entry in catalogue.offered(with_hidden_maps or in_a_box):
		if entry.id == map_id:
			current_at = rows.size()
			var current: Dictionary = _current_map_row(map_id)
			current["label"] = entry.label()
			current["levelshot_path"] = entry.levelshot_path
			rows.append(current)
			continue
		var playable: bool = entry.playable
		var reason: String = "" if playable else entry.reason_text()
		if playable:
			var running: String = ModeChoice.effective_gametype(entry.id, next_mode)
			if not ModeChoice.error(entry.id, running).is_empty():
				playable = false
				reason = ModeMaps.MODE_BLOCK_PREFIX + ModeChoice.label_for(running)
		rows.append({
			"id": entry.id, "label": entry.label(), "levelshot_path": entry.levelshot_path,
			"playable": playable, "reason": reason.left(MAX_TEXT), "missing_for": _missing_for(host, entry.id),
		})
	# A map the catalogue does not know (a fixture's own name) is still the one being played.
	if current_at < 0 and not map_id.is_empty():
		rows.push_front(_current_map_row(map_id))
		current_at = 0
	if not with_hidden_maps and rows.size() > MAX_MAP_ROWS:
		var kept: Dictionary = rows[current_at]
		rows.resize(MAX_MAP_ROWS)
		if current_at >= MAX_MAP_ROWS:
			rows[MAX_MAP_ROWS - 1] = kept
	return rows


static func _missing_for(host: Object, map_id: String) -> Array:
	var names: Array = []
	if host == null or not host.has_method("admin_missing_for"):
		return names
	var held: Variant = host.call("admin_missing_for", map_id)
	for person: Variant in held:
		if names.size() < MAX_MISSING_NAMES:
			names.append(str(person).left(MAX_TEXT))
	return names


## Null when the command is not the holder's (a live option, a move, a seat): the caller carries on.
static func _staging_verdict(holder: AdminPending, op: String, command: Dictionary, by: String,
		live: Dictionary, host: Object) -> Variant:
	match op:
		"set_map":
			return _stage_map(holder, command, by, live)
		"set_option":
			var option: Dictionary = AdminCommand.option_for(live, str(command["id"]))
			if bool(option.get("live", true)):
				return null
			return _stage_option(holder, command, by, live, host)
		"apply":
			var asked: Dictionary = holder.request_apply(str(command["when"]))
			if not bool(asked["accepted"]):
				return {"accepted": false, "reason": str(asked["reason"])}
			if bool(asked["due"]) and host.has_method("admin_apply_due"):
				var landed: Variant = host.call("admin_apply_due")
				if landed is Dictionary and not bool((landed as Dictionary).get("accepted", true)):
					return {"accepted": false, "reason": str((landed as Dictionary).get("reason", ""))}
			return {"accepted": true, "reason": ""}
		"cancel_apply":
			return holder.cancel()
		"discard":
			return holder.discard()
	return null


## Refused while somebody connected lacks the map, except the map being played. A map that would
## run another mode than the next match has also stages that mode.
static func _stage_map(holder: AdminPending, command: Dictionary, by: String, live: Dictionary) -> Dictionary:
	var map_id: String = str(command["map"])
	if map_id != str(live["map_id"]) and not (AdminCommand.map_for(live, map_id).get("missing_for", []) as Array).is_empty():
		return {"accepted": false, "reason": REASON_MAP_MISSING}
	var staged: Dictionary = _staged_of(live["pending"])
	var before: String = str(staged["mode"]) if not str(staged["mode"]).is_empty() else str(live["gametype"])
	var running: String = before
	if ModeChoice.effective_gametype(map_id, before) != before:
		# Back to the live mode when this map runs it, so a staged `br_` map dropped for the map
		# being played does not leave Bank Robbery behind; otherwise the mode the map brings.
		running = str(live["gametype"]) if ModeChoice.offers(map_id, str(live["gametype"])) \
				else ModeChoice.effective_gametype(map_id, before)
	var verdict: Dictionary = holder.stage(command, live, by)
	if bool(verdict["accepted"]) and running != before:
		var mode_command: Dictionary = {"op": "set_option", "id": OPTION_GAMETYPE, "value": running}
		holder.stage(mode_command, live, by)
	return verdict


## A mode the next match's map cannot run also stages a map that can: the one being played, else
## the first the players are shown. A loadout is already checked by the row's choices.
static func _stage_option(holder: AdminPending, command: Dictionary, by: String, live: Dictionary,
		host: Object) -> Dictionary:
	if str(command["id"]) != OPTION_GAMETYPE:
		return holder.stage(command, live, by)
	var mode: String = str(command["value"])
	var live_map: String = str(live["map_id"])
	var staged_map: String = str(_staged_of(live["pending"])["map"])
	var is_live_mode: bool = mode == str(live["gametype"])
	if (is_live_mode and staged_map.is_empty()) \
			or ModeChoice.offers(live_map if staged_map.is_empty() else staged_map, mode):
		return holder.stage(command, live, by)
	var row: Dictionary = _current_map_row(live_map)
	if not is_live_mode and not ModeChoice.offers(live_map, mode):
		var shown: Array[Dictionary] = _catalogue_maps(live_map, mode, host, false)
		row = AdminCommand.map_for({"maps": shown}, ModeMaps.map_for(shown, mode))
		if row.is_empty():
			return {"accepted": false, "reason": REASON_BAD_VALUE}
	var verdict: Dictionary = holder.stage(command, live, by)
	if bool(verdict["accepted"]):
		# The rows of `live` are judged for the mode this one replaces.
		var judged: Dictionary = live.duplicate(false)
		judged["maps"] = [row]
		holder.stage({"op": "set_map", "map": row["id"]}, judged, by)
	return verdict


static func _roster_id(session: Object, slot: int) -> String:
	var ids: Array = session.call("participant_ids")
	return str(ids[slot]) if slot >= 0 and slot < ids.size() else ""


## A server's `human_id` is empty: only a solo match has a local keyboard human.
static func _is_solo(session: Object) -> bool:
	return not str(session.get("human_id")).is_empty()


## Already passed by `AdminCommand.refusal`. The wire may turn a range value into a float.
static func _set_option(session: Object, command: Dictionary, host: Object) -> Dictionary:
	var id: String = str(command["id"])
	var value: Variant = command["value"]
	match id:
		OPTION_TEAM_BALANCE:
			session.call("set_team_balance_enforced", str(value) == BALANCE_ENFORCED)
			return {"accepted": true, "reason": ""}
		OPTION_FRAG_LIMIT, OPTION_SCORE_LIMIT, OPTION_DUEL_LIMIT:
			return session.call("admin_set_limit", "score", _whole(value))
		OPTION_TIME_LIMIT:
			return session.call("admin_set_limit", "time", _whole(value))
		OPTION_BOTS:
			return session.call("admin_set_bots_option", str(value))
		OPTION_FRIENDLY_FIRE:
			return session.call("admin_set_friendly_fire", bool(value))
		OPTION_AUTO_REMATCH:
			if host == null or not host.has_method("admin_set_auto_rematch"):
				return {"accepted": false, "reason": REASON_UNSUPPORTED}
			host.call("admin_set_auto_rematch", bool(value))
			return {"accepted": true, "reason": ""}
	return {"accepted": false, "reason": REASON_UNSUPPORTED}


## Null for a fraction, which the session refuses as `bad_value`.
static func _whole(value: Variant) -> Variant:
	if typeof(value) == TYPE_INT:
		return value
	if typeof(value) == TYPE_FLOAT and is_finite(float(value)) and float(value) == floorf(float(value)):
		return int(value)
	return null


## The host's restart is the server's rematch path, which tells every client. In place,
## `restart_match` ends by unpausing, so the pause the solo panel holds is put back.
static func _restart_match(session: Object, host: Object) -> Dictionary:
	if host != null and host.has_method("admin_restart_match"):
		return host.call("admin_restart_match")
	if not bool(session.get("initialized")):
		return {"accepted": false, "reason": "not_playing"}
	var was_paused: bool = bool(session.get("paused"))
	session.call("restart_match")
	if was_paused:
		session.call("pause_match", true)
	return {"accepted": true, "reason": ""}


static func _options(session: Object, has_teams: bool, host: Object) -> Array[Dictionary]:
	var options: Array[Dictionary] = []
	var limit_id: String = str(session.call("admin_limit_id"))
	# The one ceiling `configure` validates all three limits against.
	options.append(_range_option(limit_id, _limit_label(limit_id), int(session.call("admin_limit")),
			DeathmatchRules.MAX_SCORE_LIMIT, 1))
	options.append(_range_option(OPTION_TIME_LIMIT, "Time limit (seconds)", int(session.call("admin_time_limit_seconds")),
			TIME_LIMIT_MAX_SECONDS, TIME_LIMIT_STEP_SECONDS))
	if has_teams:
		options.append(_toggle_option(OPTION_FRIENDLY_FIRE, "Friendly fire", bool(session.get("friendly_fire"))))
		options.append(_team_balance_option(bool(session.get("team_balance_enforced"))))
	if not _is_solo(session):
		options.append(_bots_option(str(session.call("admin_bots_option"))))
	if host != null and host.has_method("admin_auto_rematch"):
		options.append(_toggle_option(OPTION_AUTO_REMATCH, "Automatic rematch", bool(host.call("admin_auto_rematch"))))
	return options


## The Create Server screen's labels (`settings.json`).
static func _limit_label(limit_id: String) -> String:
	match limit_id:
		OPTION_DUEL_LIMIT:
			return "Duel limit"
		OPTION_SCORE_LIMIT:
			return "Score limit"
	return "Frag limit"


static func _range_option(id: String, label: String, value: int, max_value: int, step: int) -> Dictionary:
	return {
		"id": id, "label": label, "kind": "range", "value": value,
		"choices": [], "min": 0, "max": max_value, "step": step, "live": true,
	}


static func _toggle_option(id: String, label: String, value: bool) -> Dictionary:
	return {
		"id": id, "label": label, "kind": "toggle", "value": value,
		"choices": [], "min": 0, "max": 1, "step": 1, "live": true,
	}


static func _team_balance_option(enforced: bool) -> Dictionary:
	return {
		"id": OPTION_TEAM_BALANCE, "label": "Team balance", "kind": "choice",
		"value": BALANCE_ENFORCED if enforced else BALANCE_FREE,
		"choices": [{"id": BALANCE_ENFORCED, "label": "Enforced"}, {"id": BALANCE_FREE, "label": "Free"}],
		"min": 0, "max": 1, "step": 1, "live": true,
	}


## `fixed`: bots hold their own seats. `fill`: a bot plays an open seat until a joiner takes it.
## `make_room`: a joiner who needs a seat on a full side takes a bot's.
static func _bots_option(value: String) -> Dictionary:
	return {
		"id": OPTION_BOTS, "label": "Bots", "kind": "choice", "value": value,
		"choices": [{"id": "fixed", "label": "Fixed"}, {"id": "fill", "label": "Fill"}, {"id": "make_room", "label": "Make room"}],
		"min": 0, "max": 1, "step": 1, "live": true,
	}


static func _map_id(session: Object) -> String:
	var arena: Object = session.get("arena")
	if arena == null or not ("map_id" in arena):
		return ""
	return str(arena.get("map_id"))


## `{"id": "wq_male1", "label": "Male 1"}`. The Player settings page's Body offers this same list,
## so the panel and the settings cannot offer different bodies or name one two ways.
static func body_choices() -> Array[Dictionary]:
	var choices: Array[Dictionary] = []
	for model: String in CharacterRoster.CHARACTER_IDS:
		choices.append({"id": model, "label": _model_label(model)})
	return choices


## There is no label table for the ids; an id that does not fit the pattern reads as itself.
static func _model_label(model: String) -> String:
	var bare: String = model.trim_prefix("wq_")
	var cut: int = bare.length()
	while cut > 0 and bare[cut - 1] >= "0" and bare[cut - 1] <= "9":
		cut -= 1
	if cut == 0 or cut == bare.length():
		return bare.capitalize()
	return "%s %s" % [bare.substr(0, cut).capitalize(), bare.substr(cut)]
