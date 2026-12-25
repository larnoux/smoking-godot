extends RefCounted
## Resolve targets on demand because bodies and views can disappear before the panel.
## Use the viewed body for aim controls. With no target, display no match and leave
## the controls inert.

const AimDebugViews = preload("res://scripts/domain/aim/aim_debug_views.gd")

const NO_MATCH := "no match"


static func add_aim_rows(panel: Control, body: Callable) -> void:
	var unavailable: Callable = func() -> String: return "" if _usable(body, &"set_aim_visuals_visible") != null else NO_MATCH
	panel.call("add_toggle", &"aim_overlay", "Free-aim overlay",
		func() -> bool: return AimDebugViews.overlay_shown(),
		func(on: bool) -> void: _set_aim_overlay(body, on),
		unavailable)
	panel.call("add_cycle", &"gun_indicators", "Gun indicators",
		func() -> String: return AimDebugViews.cycle_caption().trim_prefix("Gun indicators: "),
		func() -> void: _cycle_gun_indicators(body),
		unavailable)


static func add_bot_label_row(panel: Control, labels: Callable) -> void:
	panel.call("add_toggle", &"bot_labels", "Bot labels",
		func() -> bool: return _labels_on(labels),
		func(on: bool) -> void: _set_labels(labels, on),
		func() -> String: return "" if _usable(labels, &"set_enabled") != null else NO_MATCH)


static func _set_aim_overlay(body: Callable, on: bool) -> void:
	var found: Object = _usable(body, &"set_aim_visuals_visible")
	if found != null:
		found.call(&"set_aim_visuals_visible", on)


static func _cycle_gun_indicators(body: Callable) -> void:
	var found: Object = _usable(body, &"refresh_aim_debug_views")
	if found == null:
		return
	AimDebugViews.cycle()
	found.call(&"refresh_aim_debug_views")


static func _labels_on(labels: Callable) -> bool:
	var found: Object = _usable(labels, &"is_enabled")
	return found != null and bool(found.call(&"is_enabled"))


static func _set_labels(labels: Callable, on: bool) -> void:
	var found: Object = _usable(labels, &"set_enabled")
	if found != null:
		found.call(&"set_enabled", on)


## What `source` answers when it is a live object offering `method`; null otherwise.
static func _usable(source: Callable, method: StringName) -> Object:
	if not source.is_valid():
		return null
	var found: Variant = source.call()
	if not (found is Object) or not is_instance_valid(found) or not (found as Object).has_method(method):
		return null
	return found as Object
