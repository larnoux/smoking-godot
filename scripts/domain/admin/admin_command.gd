extends RefCounted
## Validate admin commands against the state they change. Closed slots reopen only as
## their roster kind (bot_ or player_). Imbalance never causes a refusal here and
## only the match can report full.

const BOT_PREFIX := "bot_"
const HUMAN_PREFIX := "player_"

## The exact keys besides `op`; an extra or missing key is `bad_field`. `TYPE_NIL` is any
## type, checked by the op's own rule.
const SHAPES: Dictionary = {
	"move": {"slot": TYPE_INT, "side": TYPE_STRING},
	"add_bot": {"side": TYPE_STRING},
	"remove_bot": {"slot": TYPE_INT},
	"open_seat": {"side": TYPE_STRING},
	"close_seat": {"slot": TYPE_INT},
	"set_model": {"slot": TYPE_INT, "model": TYPE_STRING},
	"set_skill": {"slot": TYPE_INT, "skill": TYPE_STRING},
	"set_option": {"id": TYPE_STRING, "value": TYPE_NIL},
	"set_map": {"map": TYPE_STRING},
	"restart_match": {},
	"apply": {"when": TYPE_STRING},
	"cancel_apply": {},
	"discard": {},
}

const SIDES: Array[String] = ["red", "blue", "free", "spectator"]
const WHEN: Array[String] = ["now", "match_end"]


## "" when the command may go ahead.
static func refusal(command: Dictionary, state: Dictionary) -> String:
	var op: Variant = command.get("op")
	if typeof(op) != TYPE_STRING or not SHAPES.has(op):
		return "bad_op"
	var shape: Dictionary = SHAPES[op]
	for key: Variant in command:
		if typeof(key) != TYPE_STRING:
			return "bad_field"
		if key != "op" and not shape.has(key):
			return "bad_field"
	for key: String in shape:
		if not command.has(key):
			return "bad_field"
		var want: int = shape[key]
		if want != TYPE_NIL and typeof(command[key]) != want:
			return "bad_field"
	match op:
		"move":
			return _move(command, state)
		"add_bot":
			return _add(command, state, false)
		"open_seat":
			return _add(command, state, true)
		"remove_bot":
			return _remove_bot(command, state)
		"close_seat":
			return _close_seat(command, state)
		"set_model":
			return _set_model(command, state)
		"set_skill":
			return _set_skill(command, state)
		"set_option":
			return _set_option(command, state)
		"set_map":
			return _set_map(command, state)
		"apply":
			return _apply(command, state)
		"cancel_apply":
			if int(state.get("apply_countdown_ms", 0)) <= 0 and str(state.get("apply_when", "")).is_empty():
				return "nothing_pending"
		"discard":
			if (state.get("pending", []) as Array).is_empty():
				return "nothing_pending"
	return ""


static func refusal_text(reason: String) -> String:
	match reason:
		"":
			return ""
		"bad_op":
			return "That command is not known."
		"bad_field":
			return "That command is malformed."
		"bad_slot":
			return "That seat does not exist or has nobody in it."
		"bad_side":
			return "That side is not available here."
		"no_teams":
			return "This match has no teams."
		"not_a_bot":
			return "That seat is not a bot."
		"not_open":
			return "Only an empty seat can be closed."
		"full":
			return "That side has no free seat."
		"no_bot_slot":
			return "No bot slot is left on this server."
		"no_human_slot":
			return "No player slot is left on this server."
		"no_seats":
			return "A solo match has no other seats for people."
		"same_side":
			return "Already on that side."
		"unbalanced":
			return "That would leave the teams uneven."
		"map_missing":
			return "Somebody connected does not have that map."
		"gametype_unavailable_on_map", "unknown_gametype", "unimplemented_gametype":
			return "That mode cannot be played on that map."
		"too_soon":
			return "Wait a few seconds before switching again."
		"bad_model":
			return "That body is not available."
		"bad_skill":
			return "That skill level is not available."
		"bad_option":
			return "That option does not exist."
		"bad_value":
			return "That value is not allowed here."
		"bad_map":
			return "That map is not in the list."
		"map_unplayable":
			return "That map cannot be played right now."
		"nothing_pending":
			return "Nothing is waiting to be applied."
		"not_playing":
			return "That cannot be changed once the match is over."
		"too_fast":
			return "Too many changes at once. Wait a moment."
		"unsupported":
			return "That change is not available yet."
		"not_host":
			return "Only the player who started this server can change it."
		"not_connected":
			return "You are not connected to the server."
	return "The server refused that change (%s)." % reason


static func seat_for(state: Dictionary, slot: int) -> Dictionary:
	for seat: Variant in (state.get("seats", []) as Array):
		if seat is Dictionary and int((seat as Dictionary).get("slot", -1)) == slot:
			return seat as Dictionary
	return {}


## "bot" or "human" from a closed seat's roster id; "" for any other id or a seat not closed.
static func closed_kind(seat: Dictionary) -> String:
	if str(seat.get("kind", "")) != "closed":
		return ""
	var id: String = str(seat.get("id", ""))
	if id.begins_with(BOT_PREFIX):
		return "bot"
	if id.begins_with(HUMAN_PREFIX):
		return "human"
	return ""


## The lowest closed slot that can become `kind`, or -1.
static func first_closed_slot(state: Dictionary, kind: String) -> int:
	var lowest: int = -1
	for seat: Variant in (state.get("seats", []) as Array):
		var held: Dictionary = seat as Dictionary
		if not kind.is_empty() and closed_kind(held) == kind:
			var slot: int = int(held.get("slot", -1))
			if lowest < 0 or slot < lowest:
				lowest = slot
	return lowest


static func option_for(state: Dictionary, id: String) -> Dictionary:
	for option: Variant in (state.get("options", []) as Array):
		if option is Dictionary and str((option as Dictionary).get("id", "")) == id:
			return option as Dictionary
	return {}


static func map_for(state: Dictionary, id: String) -> Dictionary:
	for map_row: Variant in (state.get("maps", []) as Array):
		if map_row is Dictionary and str((map_row as Dictionary).get("id", "")) == id:
			return map_row as Dictionary
	return {}


static func _ids_of(rows: Variant) -> Array[String]:
	var ids: Array[String] = []
	for row: Variant in (rows as Array):
		if row is Dictionary:
			ids.append(str((row as Dictionary).get("id", "")))
	return ids


## `allow_spectator` is false for a seat that is made rather than moved.
static func _side_refusal(side: String, state: Dictionary, allow_spectator: bool) -> String:
	if not SIDES.has(side):
		return "bad_side"
	if side == "spectator":
		return "" if allow_spectator else "bad_side"
	var has_teams: bool = bool(state.get("has_teams", false))
	if has_teams and side == "free":
		return "bad_side"
	if not has_teams and (side == "red" or side == "blue"):
		return "no_teams"
	return ""


static func _move(command: Dictionary, state: Dictionary) -> String:
	var seat: Dictionary = seat_for(state, int(command["slot"]))
	if seat.is_empty() or not bool(seat.get("occupied", false)):
		return "bad_slot"
	var side: String = command["side"]
	var bad_side: String = _side_refusal(side, state, true)
	if not bad_side.is_empty():
		return bad_side
	# Only a person can spectate.
	if side == "spectator" and str(seat.get("kind", "")) == "bot":
		return "bad_side"
	if str(seat.get("side", "")) == side:
		return "same_side"
	return ""


static func _add(command: Dictionary, state: Dictionary, open_seat: bool) -> String:
	var bad_side: String = _side_refusal(str(command["side"]), state, false)
	if not bad_side.is_empty():
		return bad_side
	if open_seat:
		return "" if first_closed_slot(state, "human") >= 0 else "no_human_slot"
	return "" if first_closed_slot(state, "bot") >= 0 else "no_bot_slot"


static func _remove_bot(command: Dictionary, state: Dictionary) -> String:
	var seat: Dictionary = seat_for(state, int(command["slot"]))
	if seat.is_empty():
		return "bad_slot"
	if str(seat.get("kind", "")) != "bot":
		return "not_a_bot"
	return ""


static func _close_seat(command: Dictionary, state: Dictionary) -> String:
	var seat: Dictionary = seat_for(state, int(command["slot"]))
	if seat.is_empty():
		return "bad_slot"
	if str(seat.get("kind", "")) != "human" or bool(seat.get("occupied", false)):
		return "not_open"
	return ""


static func _set_model(command: Dictionary, state: Dictionary) -> String:
	var seat: Dictionary = seat_for(state, int(command["slot"]))
	if seat.is_empty() or not bool(seat.get("occupied", false)):
		return "bad_slot"
	if not _ids_of(state.get("models", [])).has(str(command["model"])):
		return "bad_model"
	return ""


static func _set_skill(command: Dictionary, state: Dictionary) -> String:
	var seat: Dictionary = seat_for(state, int(command["slot"]))
	if seat.is_empty():
		return "bad_slot"
	if str(seat.get("kind", "")) != "bot":
		return "not_a_bot"
	if not _ids_of(state.get("skills", [])).has(str(command["skill"])):
		return "bad_skill"
	return ""


static func _set_option(command: Dictionary, state: Dictionary) -> String:
	var option: Dictionary = option_for(state, str(command["id"]))
	if option.is_empty():
		return "bad_option"
	var value: Variant = command["value"]
	match str(option.get("kind", "")):
		"choice":
			if not _ids_of(option.get("choices", [])).has(str(value)) or typeof(value) != TYPE_STRING:
				return "bad_value"
		"range":
			if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
				return "bad_value"
			if float(value) < float(option.get("min", 0)) or float(value) > float(option.get("max", 0)):
				return "bad_value"
		"toggle":
			if typeof(value) != TYPE_BOOL:
				return "bad_value"
		_:
			return "bad_option"
	return ""


static func _set_map(command: Dictionary, state: Dictionary) -> String:
	var map_row: Dictionary = map_for(state, str(command["map"]))
	if map_row.is_empty():
		return "bad_map"
	if not bool(map_row.get("playable", false)):
		return "map_unplayable"
	return ""


static func _apply(command: Dictionary, state: Dictionary) -> String:
	if not WHEN.has(str(command["when"])):
		return "bad_value"
	if (state.get("pending", []) as Array).is_empty():
		return "nothing_pending"
	return ""
