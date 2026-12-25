# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The theme of the panels over a running match (the server admin and debug panels): the menu
## look with larger body text and sized label variations, and nothing else. Every box and
## colour stays the look's; every size comes from `UiScale`. Menus never take this theme.

const UiScale := preload("res://scripts/presentation/ui/ui_scale.gd")
const MenuLook := preload("res://scripts/presentation/ui/menu_look.gd")

const TITLE_LABEL := &"Title"
const COLUMN_TITLE_RED := &"ColumnTitleRed"
const COLUMN_TITLE_BLUE := &"ColumnTitleBlue"
const COLUMN_TITLE_FREE := &"ColumnTitleFree"
const DIM_LABEL := &"Dim"
const NOTICE_LABEL := &"Notice"
const SMALL_LABEL := &"Small"

## Base units for `UiScale.font`.
const BODY_SIZE := 22
const TOOLTIP_SIZE := 18
const LABEL_SIZES: Dictionary = {
	TITLE_LABEL: 32, COLUMN_TITLE_RED: 30, COLUMN_TITLE_BLUE: 30, COLUMN_TITLE_FREE: 30,
	DIM_LABEL: 20, NOTICE_LABEL: 20, SMALL_LABEL: 17,
}


## A duplicate of the look's theme, so these sizes never reach a menu.
static func build() -> Theme:
	var theme := MenuLook.theme().duplicate() as Theme
	theme.default_font_size = UiScale.font(BODY_SIZE)
	var bases: Dictionary = {
		TITLE_LABEL: &"Label", COLUMN_TITLE_FREE: &"Label",
		COLUMN_TITLE_RED: &"Label", COLUMN_TITLE_BLUE: &"Label",
		DIM_LABEL: MenuLook.MUTED_LABEL, SMALL_LABEL: MenuLook.MUTED_LABEL,
		NOTICE_LABEL: MenuLook.WARNING_LABEL,
	}
	for variation: StringName in bases:
		theme.set_type_variation(variation, bases[variation] as StringName)
		theme.set_font_size("font_size", variation, UiScale.font(int(LABEL_SIZES[variation])))
	theme.set_color("font_color", COLUMN_TITLE_RED, MenuLook.TEAM_RED)
	theme.set_color("font_color", COLUMN_TITLE_BLUE, MenuLook.TEAM_BLUE)
	theme.set_font_size("font_size", "TooltipLabel", UiScale.font(TOOLTIP_SIZE))
	return theme


## Anything but "red" or "blue" is the one column of a match without teams.
static func column_title(column: String) -> StringName:
	return {"red": COLUMN_TITLE_RED, "blue": COLUMN_TITLE_BLUE}.get(column, COLUMN_TITLE_FREE)
