extends RefCounted
## Specify full-scale dimensions in the 1280×720 base viewport. Canvas stretch already
## accounts for window size. The loading screen, original HUD and buy menu each have
## their own scale.

## Menus, settings screens, the pause menu, the scoreboard, the results panel.
const MENU_SCALE: float = 0.65
## The performance overlay, the frame breakdown and the aim debug readout.
const DEBUG_SCALE: float = 0.55
## Readability floors, judged at 1280x720 where a base unit is a device pixel.
const MIN_MENU_FONT: int = 11
const MIN_DEBUG_FONT: int = 9


static func font(base_size: int) -> int:
	return maxi(MIN_MENU_FONT, int(round(float(base_size) * MENU_SCALE)))


## Separate from `font` so the overlays can shrink without the menus.
static func debug_font(base_size: int) -> int:
	return maxi(MIN_DEBUG_FONT, int(round(float(base_size) * DEBUG_SCALE)))


## Padding, separation, widths and heights, which must shrink with the text.
static func space(base: float) -> float:
	return maxf(1.0, round(base * MENU_SCALE))


## `space` for integer theme constants.
static func gap(base: int) -> int:
	return maxi(1, int(round(float(base) * MENU_SCALE)))


## Shared by every host that draws these panels, so they cannot drift apart.
static func menu_theme() -> Theme:
	var theme := Theme.new()
	theme.default_font_size = font(20)
	theme.set_color("font_color", "Label", Color("eedfc5"))
	theme.set_color("font_color", "Button", Color("f7e8cf"))
	var panel := StyleBoxFlat.new()
	panel.bg_color = Color("29221bdd")
	panel.border_color = Color("82623b")
	panel.set_border_width_all(1)
	panel.content_margin_left = space(28.0)
	panel.content_margin_right = space(28.0)
	panel.content_margin_top = space(20.0)
	panel.content_margin_bottom = space(20.0)
	theme.set_stylebox("panel", "PanelContainer", panel)
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color("493724")
	normal.set_corner_radius_all(3)
	normal.content_margin_top = space(10.0)
	normal.content_margin_bottom = space(10.0)
	normal.content_margin_left = space(18.0)
	normal.content_margin_right = space(18.0)
	theme.set_stylebox("normal", "Button", normal)
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = Color("745231")
	theme.set_stylebox("hover", "Button", hover)
	theme.set_stylebox("pressed", "Button", hover)
	var focus := StyleBoxFlat.new()
	focus.bg_color = Color(0, 0, 0, 0)
	focus.border_color = Color("e4bc7a")
	focus.set_border_width_all(2)
	theme.set_stylebox("focus", "Button", focus)
	return theme
