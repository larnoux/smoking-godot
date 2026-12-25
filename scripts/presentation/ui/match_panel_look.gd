# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Apply the menu look to each panel root. Leave the parent theme alone because the
## original HUD and buy menu depend on it. Preload this helper locally.

const MenuLook := preload("res://scripts/presentation/ui/menu_look.gd")
const UiScale := preload("res://scripts/presentation/ui/ui_scale.gd")

## A small in-match menu's column, in base units; the panel's padding goes round it.
const COLUMN_WIDTH := 540.0
const COLUMN_GAP := 14
const TITLE_SIZE := 38
const LINE_SIZE := 18
const ROW_HEIGHT := 42.0
## Sets the rows that end the match apart by space, never a rule (G1). Base units.
const WAY_OUT_GAP := 14
const WAY_OUT_GAP_NAME := "WayOutGap"


static func dress_panel(panel: PanelContainer) -> void:
	MenuLook.dress(panel, MenuLook.MENU_PANEL)


## Title and optional line left-aligned, as a small menu's head is; the line muted (G8).
static func dress_head(title: Label, line: Label) -> void:
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	if line != null:
		line.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		MenuLook.set_tone(line, MenuLook.MUTED_LABEL)


static func way_out_gap() -> Control:
	var gap := Control.new()
	gap.name = WAY_OUT_GAP_NAME
	gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	gap.custom_minimum_size.y = UiScale.gap(WAY_OUT_GAP)
	return gap
