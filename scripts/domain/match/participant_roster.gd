## Validated stable participant identities for local Deathmatch; no actors and no score.
extends RefCounted

const MIN_PARTICIPANTS: int = 2
const MAX_PARTICIPANTS: int = 21
const MIN_BOTS: int = 1
const MAX_BOTS: int = 20
const PLAYER_ID: String = "player"

var participant_ids: Array[String] = []


func configure(bot_count: Variant, include_player: Variant = true) -> String:
	if typeof(bot_count) != TYPE_INT or int(bot_count) < MIN_BOTS or int(bot_count) > MAX_BOTS:
		return "invalid_bot_count"
	if typeof(include_player) != TYPE_BOOL:
		return "invalid_include_player"
	var next_ids: Array[String] = []
	if include_player:
		next_ids.append(PLAYER_ID)
	for index: int in int(bot_count):
		next_ids.append("bot_%02d" % (index + 1))
	return configure_ids(next_ids)


func configure_ids(ids: Variant) -> String:
	if not ids is Array:
		return "invalid_roster"
	if ids.size() < MIN_PARTICIPANTS or ids.size() > MAX_PARTICIPANTS:
		return "invalid_roster_size"
	var next_ids: Array[String] = []
	var seen: Dictionary = {}
	for value: Variant in ids:
		if typeof(value) != TYPE_STRING or String(value).is_empty():
			return "invalid_participant_id"
		var participant_id: String = String(value)
		if seen.has(participant_id):
			return "duplicate_participant_id"
		seen[participant_id] = true
		next_ids.append(participant_id)
	participant_ids = next_ids
	return ""


func ids() -> Array[String]:
	return participant_ids.duplicate()
