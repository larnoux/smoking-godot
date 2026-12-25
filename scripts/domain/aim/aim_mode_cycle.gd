extends RefCounted
## Cycle Original, Free and Dynamic in saved aim_mode order. Dynamic is wire mode 2 and
## applies pose stages to the simulated gun. Keep the last change for the HUD because
## the body cannot update it directly. In a match the debug panel owns F1.

const ORIGINAL := "original"
const FREE_AIM := "free_aim"
const DYNAMIC := "dynamic"
const MODES: Array[String] = [ORIGINAL, FREE_AIM, DYNAMIC]
const LABELS := {ORIGINAL: "Original", FREE_AIM: "Free aim", DYNAMIC: "Dynamic aim"}

static var _sequence := 0
static var _last := ""


## An unknown mode goes to free aim.
static func next(mode: String) -> String:
	var index := MODES.find(mode)
	return MODES[(index + 1) % MODES.size()] if index >= 0 else FREE_AIM


static func label(mode: String) -> String:
	return str(LABELS.get(mode, mode))


static func announce(mode: String) -> void:
	_sequence += 1
	_last = mode


## {"sequence", "mode"} of the last announcement (sequence 0: none yet).
static func last_announcement() -> Dictionary:
	return {"sequence": _sequence, "mode": _last}
