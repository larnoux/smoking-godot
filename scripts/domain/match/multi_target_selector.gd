## Stable limited-information target selection for one bot.
## The host supplies current-LOS packets; this object has no world or navigation access.
extends RefCounted

const Command = preload("res://scripts/domain/participants/participant_command.gd")
const SearchState = preload("res://scripts/domain/ai/search_bot_state.gd")

const PACKET_FIELDS: Array[String] = [
	"id", "life", "position", "distance", "aim_yaw", "aim_pitch",
]

var actor_id: String = ""
var target_id: String = ""
var target_life: int = -1


func _init(new_actor_id: String = "") -> void:
	actor_id = new_actor_id


func select(visible: Array[Dictionary], memory: RefCounted) -> Dictionary:
	if actor_id.is_empty() or not memory is SearchState:
		return _result(false, false, {}, false, "invalid_context")
	var validation: String = _validate_visible(visible)
	if not validation.is_empty():
		return _result(false, false, {}, false, validation)
	var chosen: Dictionary = {}
	for packet: Dictionary in visible:
		if packet.id == target_id and int(packet.life) == target_life:
			chosen = packet
			break
	if chosen.is_empty() and not visible.is_empty():
		chosen = visible[0]
		for packet: Dictionary in visible:
			if _precedes(packet, chosen):
				chosen = packet
	if chosen.is_empty():
		return _result(true, false, {}, false, "remember" if not target_id.is_empty() else "none")
	var next_id: String = chosen.id
	var next_life: int = int(chosen.life)
	var changed: bool = not target_id.is_empty() and (next_id != target_id or next_life != target_life)
	if next_id != target_id or next_life != target_life:
		_clear_target_memory(memory)
		target_id = next_id
		target_life = next_life
	return _result(true, true, chosen, changed, "retarget" if changed else "visible")


## Public roster lifecycle event. It carries identity only, never an actor position.
func invalidate(participant_id: String, life: int, memory: RefCounted) -> bool:
	if participant_id != target_id or life != target_life:
		return false
	if memory is SearchState:
		_clear_target_memory(memory)
	target_id = ""
	target_life = -1
	return true


func reset(memory: RefCounted) -> void:
	if memory is SearchState:
		_clear_target_memory(memory)
	target_id = ""
	target_life = -1


func _validate_visible(visible: Array[Dictionary]) -> String:
	var identities: Dictionary = {}
	var participants: Dictionary = {}
	for packet: Dictionary in visible:
		if packet.size() != PACKET_FIELDS.size():
			return "invalid_visible_fields"
		for key: Variant in packet:
			if typeof(key) != TYPE_STRING or not PACKET_FIELDS.has(String(key)):
				return "invalid_visible_fields"
		if typeof(packet.id) != TYPE_STRING or String(packet.id).is_empty() or packet.id == actor_id:
			return "invalid_visible_identity"
		if typeof(packet.life) != TYPE_INT or int(packet.life) < 0:
			return "invalid_visible_life"
		if typeof(packet.position) != TYPE_VECTOR3 or not _finite_vector(packet.position):
			return "invalid_visible_position"
		if not _finite_number(packet.distance) or float(packet.distance) < 0.0 or not Vector2(float(packet.distance), 0.0).is_finite():
			return "invalid_visible_distance"
		if not _finite_number(packet.aim_yaw) or not Vector2(float(packet.aim_yaw), 0.0).is_finite():
			return "invalid_visible_aim"
		if not _finite_number(packet.aim_pitch) or Command.pitch_out_of_range(float(packet.aim_pitch)):
			return "invalid_visible_aim"
		var lifecycle_key: String = "%s:%d" % [packet.id, packet.life]
		if identities.has(lifecycle_key) or participants.has(packet.id):
			return "duplicate_visible_identity"
		identities[lifecycle_key] = true
		participants[packet.id] = true
	return ""


func _precedes(candidate: Dictionary, incumbent: Dictionary) -> bool:
	var candidate_distance: float = float(candidate.distance)
	var incumbent_distance: float = float(incumbent.distance)
	if candidate_distance != incumbent_distance:
		return candidate_distance < incumbent_distance
	var candidate_id: String = candidate.id
	var incumbent_id: String = incumbent.id
	if candidate_id != incumbent_id:
		return candidate_id < incumbent_id
	return int(candidate.life) < int(incumbent.life)


func _clear_target_memory(memory: RefCounted) -> void:
	# Target changes release held fire but preserve policy clocks, shot pacing and RNG.
	memory.set("has_location", false)
	memory.set("last_seen_position", Vector3.ZERO)
	memory.set("last_seen_ms", -1)
	memory.set("last_seen_tick", -1)
	memory.set("last_seen_enemy_id", "")
	memory.set("last_seen_aim_yaw", 0.0)
	memory.set("last_seen_aim_pitch", 0.0)
	memory.set("acquired_tick", -1)
	memory.set("acquisition_ms", -1)
	memory.set("search_started_ms", -1)
	memory.set("was_visible", false)
	memory.set("aim_offset", Vector2.ZERO)
	memory.set("aim_offset_ms", -1)
	memory.set("primary_held", false)


func _result(valid: bool, is_visible: bool, packet: Dictionary, changed: bool, reason: String) -> Dictionary:
	return {
		"valid": valid,
		"visible": is_visible,
		"packet": packet.duplicate(true),
		"target_id": target_id,
		"target_life": target_life,
		"changed": changed,
		"reason": reason,
	}


func _finite_number(value: Variant) -> bool:
	return (typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT) and is_finite(float(value))


func _finite_vector(value: Vector3) -> bool:
	return is_finite(value.x) and is_finite(value.y) and is_finite(value.z)
