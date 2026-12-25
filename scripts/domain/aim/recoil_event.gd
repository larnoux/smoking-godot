class_name RecoilEvent
extends RefCounted
## One live discharge of one weapon instance; only the physical profile gives it meaning.
## `to_dict` is the snapshot wire form, which peers and replays compare byte for byte.

var age_ms: int = 0
var alternate: bool = false


func _init(in_age_ms: int = 0, in_alternate: bool = false) -> void:
	age_ms = in_age_ms
	alternate = in_alternate


func copy() -> RecoilEvent:
	return RecoilEvent.new(age_ms, alternate)


func to_dict() -> Dictionary:
	return {"age_ms": age_ms, "alternate": alternate}


## Null when malformed. Range checks against a profile are the caller's.
static func from_dict(data: Variant) -> RecoilEvent:
	if not (data is Dictionary):
		return null
	var age: Variant = (data as Dictionary).get("age_ms", null)
	var alternate_value: Variant = (data as Dictionary).get("alternate", null)
	if not (age is int) or not (alternate_value is bool):
		return null
	return RecoilEvent.new(int(age), bool(alternate_value))


static func list_to_dicts(events: Array[RecoilEvent]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for event: RecoilEvent in events:
		out.append(event.to_dict())
	return out


## Null when any record is malformed.
static func list_from_dicts(data: Variant) -> Variant:
	if not (data is Array):
		return null
	var out: Array[RecoilEvent] = []
	for item: Variant in data:
		var event := RecoilEvent.from_dict(item)
		if event == null:
			return null
		out.append(event)
	return out
