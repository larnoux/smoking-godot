extends RefCounted
## The admin panel's small pictures. Drawn, not typed: the default font has no arrows or
## people, and a missing glyph is a hollow box. Each is a white SVG rasterised once at twice
## its size, cached for the process, and tinted by the theme or `self_modulate`.

const SVG_HEAD := '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="white">'
const SVG_TAIL := "</svg>"
const STROKE := ' fill="none" stroke="white" '

const SHAPES: Dictionary = {
	"person": '<circle cx="12" cy="7" r="4.2"/><path d="M3.5 22 A8.5 8.5 0 0 1 20.5 22 Z"/>',
	"open_seat": '<circle cx="12" cy="7" r="4"' + STROKE + 'stroke-width="1.6" stroke-dasharray="2.2 1.5"/>'
		+ '<path d="M4 21.5 A8 8 0 0 1 20 21.5"' + STROKE + 'stroke-width="1.6" stroke-dasharray="2.4 1.6"/>',
	"bot": '<path fill-rule="evenodd" d="M5 8h14v11H5z M8 12h2.6v2.6H8z M13.4 12h2.6v2.6h-2.6z"/>'
		+ '<rect x="2.5" y="12" width="2" height="4"/><rect x="19.5" y="12" width="2" height="4"/>'
		+ '<rect x="11.2" y="3" width="1.6" height="5"/><circle cx="12" cy="3" r="1.8"/>',
	"arrow_right": '<path d="M3 12h14"' + STROKE + 'stroke-width="2.2"/><path d="M15 6.5 L21.5 12 L15 17.5 Z"/>',
	"arrow_left": '<path d="M21 12h-14"' + STROKE + 'stroke-width="2.2"/><path d="M9 6.5 L2.5 12 L9 17.5 Z"/>',
	"eye": '<path d="M2 12 Q12 3 22 12 Q12 21 2 12 Z"' + STROKE + 'stroke-width="1.8"/><circle cx="12" cy="12" r="3.2"/>',
	"cross": '<path d="M6 6 L18 18 M18 6 L6 18"' + STROKE + 'stroke-width="2.2" stroke-linecap="round"/>',
	"undo": '<path d="M4.5 9.5 H14 A5 5 0 0 1 14 19.5 H8"' + STROKE + 'stroke-width="2.2"/><path d="M9.5 4 L3 9.5 L9.5 15 Z"/>',
	"no_entry": '<circle cx="12" cy="12" r="8.5"' + STROKE + 'stroke-width="2"/><path d="M8 12h8"' + STROKE + 'stroke-width="2.2"/>',
	"caret": '<path d="M5 9 L12 16 L19 9 Z"/>',
}

static var _cache: Dictionary = {}


## Null when this build cannot rasterise SVG; the caller then shows `fallback_text`.
static func texture(kind: String) -> Texture2D:
	if _cache.has(kind):
		return _cache[kind] as Texture2D
	var made: Texture2D = null
	if SHAPES.has(kind):
		var image := Image.new()
		if image.load_svg_from_string(SVG_HEAD + str(SHAPES[kind]) + SVG_TAIL, 2.0) == OK and not image.is_empty():
			made = ImageTexture.create_from_image(image)
	_cache[kind] = made
	return made


static func fallback_text(kind: String) -> String:
	match kind:
		"arrow_right":
			return ">"
		"arrow_left":
			return "<"
		"cross":
			return "x"
		"undo":
			return "<"
		"no_entry":
			return "-"
		"eye":
			return "o"
	return "?"
