extends VBoxContainer
## The owner's hits, top left: whom they hit, where and for how much, newest on top.
##
## Not in the original, which only logs this to the server with g_debugDamage
## (g_combat.c G_Damage). The damage is what the victim lost, after the location
## multiplier. Every pellet of a shotgun blast is its own event in the same match
## tick, so hits on one victim with one `time_ms` fold into one line.

const HitLocations = preload("res://scripts/domain/combat/hit_locations.gd")

const LIFETIME_MS: float = 3000.0
## The last part of the lifetime, over which a line fades out.
const FADE_MS: float = 500.0
const MAX_LINES: int = 6
const FONT_SIZE: int = 16
const HIT_COLOR := Color(1.0, 0.93, 0.78)
const HEAD_COLOR := Color(1.0, 0.78, 0.35)
const KILL_COLOR := Color(1.0, 0.55, 0.45)

## Newest first: {label, victim, time_ms, parts: Array of [name, count, damage],
## total, killed, head, remaining_ms}.
var _entries: Array[Dictionary] = []


func _init() -> void:
	name = "HitReport"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_constant_override("separation", 2)


## A hit for `damage` on `victim_name`. `location` is a HitLocations index, or -1
## for harm with no body part (a blast, a fire). `time_ms` < 0 never folds.
func add_hit(victim_id: String, victim_name: String, location: int, damage: int, killed: bool, time_ms: int = -1) -> void:
	var part: String = part_name(location)
	var entry: Dictionary = {}
	if time_ms >= 0 and not _entries.is_empty():
		var newest: Dictionary = _entries[0]
		if str(newest.victim) == victim_id and int(newest.time_ms) == time_ms:
			entry = newest
	if entry.is_empty():
		var label := Label.new()
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		label.add_theme_font_size_override("font_size", FONT_SIZE)
		label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
		label.add_theme_constant_override("outline_size", 4)
		add_child(label)
		move_child(label, 0)
		entry = {"label": label, "victim": victim_id, "name": victim_name, "time_ms": time_ms, "parts": [], "total": 0, "killed": false, "head": false}
		_entries.push_front(entry)
		while _entries.size() > MAX_LINES:
			_remove(_entries.size() - 1)
	var parts: Array = entry.parts
	var found := false
	for row: Array in parts:
		if str(row[0]) == part:
			row[1] = int(row[1]) + 1
			row[2] = int(row[2]) + damage
			found = true
			break
	if not found:
		parts.append([part, 1, damage])
	entry.total = int(entry.total) + damage
	entry.killed = bool(entry.killed) or killed
	entry.head = bool(entry.head) or location == HitLocations.HEAD
	entry.remaining_ms = LIFETIME_MS
	var label: Label = entry.label
	label.text = line_text(entry)
	label.modulate = KILL_COLOR if bool(entry.killed) else (HEAD_COLOR if bool(entry.head) else HIT_COLOR)


## "right upper arm" for upper_arm_r; "" for no location.
static func part_name(location: int) -> String:
	var id: String = str(HitLocations.id_of(location))
	if id.is_empty():
		return ""
	var side: String = ""
	if id.ends_with("_r"):
		side = "right "
	elif id.ends_with("_l"):
		side = "left "
	if not side.is_empty():
		id = id.left(-2)
	return side + id.replace("_", " ")


## "Bot 01 · head · 44", or for several hits "Bot 01 · 68 (head 44, chest ×2 24)".
static func line_text(entry: Dictionary) -> String:
	var parts: Array = entry.parts
	var text: String
	if parts.size() == 1 and int(parts[0][1]) == 1:
		var part: String = str(parts[0][0])
		text = "%s · %s%d" % [entry.name, part + " · " if not part.is_empty() else "", int(entry.total)]
	else:
		var pieces: PackedStringArray = []
		for row: Array in parts:
			var part_label: String = str(row[0]) if not str(row[0]).is_empty() else "body"
			if int(row[1]) > 1:
				part_label += " ×%d" % int(row[1])
			pieces.append("%s %d" % [part_label, int(row[2])])
		text = "%s · %d (%s)" % [entry.name, int(entry.total), ", ".join(pieces)]
	if bool(entry.killed):
		text += " · killed"
	return text


func advance_visual(delta_ms: float) -> void:
	for index: int in range(_entries.size() - 1, -1, -1):
		var entry: Dictionary = _entries[index]
		entry.remaining_ms = float(entry.remaining_ms) - delta_ms
		if float(entry.remaining_ms) <= 0.0:
			_remove(index)
			continue
		(entry.label as Label).self_modulate.a = clampf(float(entry.remaining_ms) / FADE_MS, 0.0, 1.0)


func get_messages() -> Array[String]:
	var messages: Array[String] = []
	for entry: Dictionary in _entries:
		messages.append((entry.label as Label).text)
	return messages


func reset_report() -> void:
	while not _entries.is_empty():
		_remove(0)


func _remove(index: int) -> void:
	var label: Label = _entries[index].label
	_entries.remove_at(index)
	remove_child(label)
	label.queue_free()
