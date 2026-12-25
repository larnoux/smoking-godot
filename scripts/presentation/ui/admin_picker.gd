extends Button
## A drop-down that is only a Button. An OptionButton owns a PopupMenu window, and the panel
## has a couple of hundred pickers, so the panel opens one shared popup and calls `choose`.
## The picker keeps no authority: it shows whatever the last `select_id` said.

signal chosen(index: int)

const Glyph = preload("res://scripts/presentation/ui/admin_glyph.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")

var ids: Array[String] = []
var labels: Array[String] = []
var selected_id: String = ""
## So an unchanged list is not rebuilt.
var entry_signature: String = ""
var _has_entries: bool = false


func _init() -> void:
	theme_type_variation = MenuLook.PICKER_BUTTON
	alignment = HORIZONTAL_ALIGNMENT_LEFT
	clip_text = true
	text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	icon = Glyph.texture("caret")
	icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	focus_mode = Control.FOCUS_ALL


## Replaces the entries ([{"id", "label"}]) when `signature` differs. Answers whether it did.
func set_entries(entries: Array, signature: String) -> bool:
	if _has_entries and signature == entry_signature:
		return false
	_has_entries = true
	entry_signature = signature
	ids.clear()
	labels.clear()
	for entry_value: Variant in entries:
		var entry: Dictionary = entry_value
		ids.append(str(entry.get("id", "")))
		labels.append(str(entry.get("label", entry.get("id", ""))))
	_show_selection()
	return true


## Shows the entry whose id is `id` (nothing when there is none). Answers whether it changed.
func select_id(id: String) -> bool:
	if id == selected_id:
		return false
	selected_id = id
	_show_selection()
	return true


func selected_index() -> int:
	return ids.find(selected_id)


func choose(index: int) -> void:
	if index >= 0 and index < ids.size():
		chosen.emit(index)


func _show_selection() -> void:
	var index: int = selected_index()
	text = labels[index] if index >= 0 else ""
