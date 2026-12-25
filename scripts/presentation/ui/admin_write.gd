extends RefCounted
## The one way the admin panel changes a Control: compare first, write only when it differs,
## and count the write. Blind writes on every refresh would reset a scroll position, an open
## popup or a half-pressed button. `writes` proves an unchanged refresh touched nothing.

const Picker = preload("res://scripts/presentation/ui/admin_picker.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")

var writes: int = 0


func text(control: Control, value: String) -> bool:
	if control.get("text") == value:
		return false
	control.set("text", value)
	writes += 1
	return true


func shown(control: CanvasItem, value: bool) -> bool:
	if control.visible == value:
		return false
	control.visible = value
	writes += 1
	return true


func disabled(button: BaseButton, value: bool) -> bool:
	if button.disabled == value:
		return false
	button.disabled = value
	writes += 1
	return true


func tooltip(control: Control, value: String) -> bool:
	if control.tooltip_text == value:
		return false
	control.tooltip_text = value
	writes += 1
	return true


func colour(control: Control, item: String, value: Color) -> bool:
	if control.has_theme_color_override(item) and control.get_theme_color(item) == value:
		return false
	control.add_theme_color_override(item, value)
	writes += 1
	return true


## Through `MenuLook.set_tone`: a variation, not a colour.
func tone(label: Label, value: StringName) -> bool:
	if label.theme_type_variation == value:
		return false
	MenuLook.set_tone(label, value)
	writes += 1
	return true


func modulate_to(item: CanvasItem, value: Color) -> bool:
	if item.modulate == value:
		return false
	item.modulate = value
	writes += 1
	return true


func pressed(button: BaseButton, value: bool) -> bool:
	if button.button_pressed == value:
		return false
	button.set_pressed_no_signal(value)
	writes += 1
	return true


func texture(rect: TextureRect, value: Texture2D) -> bool:
	if rect.texture == value:
		return false
	rect.texture = value
	writes += 1
	return true


func stylebox(control: Control, item: String, value: StyleBox) -> bool:
	if control.has_theme_stylebox_override(item) and control.get_theme_stylebox(item) == value:
		return false
	control.add_theme_stylebox_override(item, value)
	writes += 1
	return true


## `entries` is [{"id", "label"}].
func items(picker: Picker, entries: Array, signature: String) -> bool:
	if not picker.set_entries(entries, signature):
		return false
	writes += 1
	return true


func selected_id(picker: Picker, id: String) -> bool:
	if not picker.select_id(id):
		return false
	writes += 1
	return true


## "present": shown and live. "ghost": keeps its room so columns stay in line, but invisible
## and inert. "collapsed": gives its room up.
func presence(control: Control, mode: String) -> bool:
	var before: int = writes
	if mode == "collapsed":
		shown(control, false)
	else:
		var live: bool = mode == "present"
		shown(control, true)
		modulate_to(control, Color(1, 1, 1, 1) if live else Color(1, 1, 1, 0))
		property(control, "mouse_filter", Control.MOUSE_FILTER_STOP if live else Control.MOUSE_FILTER_IGNORE)
		property(control, "focus_mode", Control.FOCUS_ALL if live else Control.FOCUS_NONE)
	return writes != before


func slider(range_control: Range, value: float) -> bool:
	if is_equal_approx(range_control.value, value):
		return false
	range_control.set_value_no_signal(value)
	writes += 1
	return true


func property(target: Object, key: String, value: Variant) -> bool:
	if target.get(key) == value:
		return false
	target.set(key, value)
	writes += 1
	return true


static func button_view(button: Button) -> Dictionary:
	if button == null:
		return {"visible": false, "enabled": false, "tooltip": "", "text": ""}
	return {"visible": button.visible, "enabled": button.visible and not button.disabled,
		"tooltip": button.tooltip_text, "text": button.text}
