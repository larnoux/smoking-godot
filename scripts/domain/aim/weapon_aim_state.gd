extends RefCounted
## Mutable state for one stable weapon instance. Recovery is simulation time only.

const PhysicalRecoil = preload("res://scripts/domain/aim/physical_recoil_profile.gd")

var instance_id: String = ""
var definition_id: String = ""
var ads_blend: float = 0.0
var recoil_events: Array[RecoilEvent] = []
## Null means no recoil. Set with the definition, since a rebind may change hands.
var physical_profile: RecoilProfile = null
var last_shot_sequence: int = 0


func _init(in_instance_id: String = "", in_definition_id: String = "", in_physical_profile: RecoilProfile = null) -> void:
	instance_id = in_instance_id
	definition_id = in_definition_id
	physical_profile = in_physical_profile


func advance(definition: Dictionary, ads_target: bool, elapsed_ms: int) -> bool:
	if elapsed_ms < 0 or not is_finite(ads_blend):
		return false
	if not recoil_events.is_empty():
		var life := physical_profile.max_life_ms
		var kept := 0
		for event: RecoilEvent in recoil_events:
			event.age_ms += elapsed_ms
			if event.age_ms < life:
				recoil_events[kept] = event
				kept += 1
		recoil_events.resize(kept)
	var goal := 1.0 if ads_target else 0.0
	var transition_ms: int = definition["ads_transition_ms"]
	ads_blend = goal if transition_ms == 0 else move_toward(ads_blend, goal, float(elapsed_ms) / float(transition_ms))
	return true


func add_discharge_recoil(alternate: bool) -> void:
	if _is_physical():
		recoil_events.append(RecoilEvent.new(0, alternate))
		if recoil_events.size() > PhysicalRecoil.MAX_EVENTS:
			recoil_events.remove_at(0)


func physical_recoil_transform(strength: float = 1.0, recovery: float = 1.0) -> Transform3D:
	if not _is_physical():
		return Transform3D.IDENTITY
	return PhysicalRecoil.transform_for(physical_profile, recoil_events, strength, recovery)


func _is_physical() -> bool:
	return physical_profile != null


func snapshot() -> Dictionary:
	return {
		"instance_id": instance_id,
		"definition_id": definition_id,
		"ads_blend": ads_blend,
		"recoil_events": RecoilEvent.list_to_dicts(recoil_events),
		"last_shot_sequence": last_shot_sequence,
	}


func restore(data: Dictionary) -> bool:
	if str(data.get("instance_id", "")) != instance_id or str(data.get("definition_id", "")) != definition_id:
		return false
	var blend: Variant = data.get("ads_blend", null)
	var sequence: Variant = data.get("last_shot_sequence", null)
	# Required: a missing history must not silently erase live recoil.
	var events: Variant = data.get("recoil_events", null)
	if not (blend is float or blend is int) or not is_finite(float(blend)) or float(blend) < 0.0 or float(blend) > 1.0:
		return false
	if not (sequence is int) or sequence < 0:
		return false
	if not (events is Array) or (events as Array).size() > PhysicalRecoil.MAX_EVENTS:
		return false
	var parsed: Variant = RecoilEvent.list_from_dicts(events)
	if parsed == null:
		return false
	var checked_events: Array[RecoilEvent] = parsed
	for event: RecoilEvent in checked_events:
		if event.age_ms < 0 or not _is_physical() or event.age_ms >= physical_profile.max_life_ms:
			return false
	ads_blend = float(blend)
	recoil_events = checked_events
	last_shot_sequence = sequence
	return true
