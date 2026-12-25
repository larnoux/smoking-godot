# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The default skin takes colours from menu_look.gd and dimensions from ui_scale.gd.
## Keep screen structure outside the skin so the renderer can switch themes without
## knowing which one it received.

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")

const ID := "clean"


func id() -> String:
	return ID


## A skin that needs restricted-lane assets may never ship; this one is the required fallback.
func needs_restricted_assets() -> bool:
	return false


## Shared: never edit what it returns (the legacy skin duplicates it first).
func theme() -> Theme:
	return MenuLook.theme()


func title_font_size() -> int:
	return UiScale.font(38)


func subtitle_font_size() -> int:
	return UiScale.font(20)


## A row's label, and the text on a button.
func label_font_size() -> int:
	return UiScale.font(20)


## Help text and a slider's readout.
func help_font_size() -> int:
	return UiScale.font(16)


func row_separation() -> int:
	return UiScale.gap(10)


## Between a row's label and its control.
func control_separation() -> int:
	return UiScale.gap(16)


## Silent for licensing, not taste: the original's menu sounds are restricted-lane assets and
## this skin ships. The shape is `menu_audio.gd`'s pack.
func sounds() -> Dictionary:
	return {}


## In the 1280x720 base viewport: a row reads badly with its label and control a screen apart.
func column_width() -> float:
	return UiScale.space(640.0)


## Rows touching the window's edge read as overflowed content.
func screen_margin() -> int:
	return UiScale.gap(28)


## Equal to `match_setup.gd` SCREEN_WIDTH, so a settings page and the setup screen start their
## title and end their bar at the same x.
func fill_width() -> float:
	return UiScale.space(1840.0)


## The match setup Rules page uses the same gap.
func column_gap() -> int:
	return UiScale.gap(40)


## Without a floor a long readout crushes a slider to its bare grab handle.
func control_fraction() -> float:
	return 0.32


## Bounded so a long caption wraps instead of widening the screen.
func readout_fraction() -> float:
	return 0.30


## 4:3, as the original's levelshots are.
func preview_size() -> Vector2:
	return Vector2(UiScale.gap(176), UiScale.gap(132))
