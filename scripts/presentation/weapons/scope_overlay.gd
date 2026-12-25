extends CanvasLayer
## Draw the Sharps scope and crosshair at virtual 640×480 with insets of 118 and 38
## when weapon state places the eye at the glass (cg_draw.c:2690-2715). Centre the
## 4:3 image between black bars to keep the aperture round.

const Optics = preload("res://scripts/domain/weapons/scope_optics.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const ART_ROOT := "res://assets/_restricted_upstream/sg_pak0/gfx/2d/"
const SCOPE_IMAGE := "scope.tga"
const CROSSHAIR_IMAGE := "scopecrosshair.tga"

## Every opaque texel of scope.tga is pure black, so the bars beside it are too.
const BAR_COLOR := Color.BLACK
## How far each bar reaches into the picture's black border, so no sliver of the
## world shows where they meet on a fractional pixel.
const BAR_OVERLAP := 1.0

## Above the weapon view's overlay (layer 0) and below the HUD, as the original.
@export var overlay_layer := 1

var status := "Not initialized"
var _scope: TextureRect
var _crosshair: TextureRect
var _bar_left: ColorRect
var _bar_right: ColorRect
var _bar_top: ColorRect
var _bar_bottom: ColorRect


func _ready() -> void:
	layer = overlay_layer
	visible = false
	_scope = _picture("ScopePicture", SCOPE_IMAGE)
	_crosshair = _picture("ScopeCrosshair", CROSSHAIR_IMAGE)
	if _scope == null or _crosshair == null:
		status = "Original scope art is unavailable"
		return
	status = "Original scope art"
	_bar_left = _bar("ScopeBarLeft")
	_bar_right = _bar("ScopeBarRight")
	_bar_top = _bar("ScopeBarTop")
	_bar_bottom = _bar("ScopeBarBottom")
	_lay_out()
	get_viewport().size_changed.connect(_lay_out)


func set_scoped(scoped: bool) -> void:
	visible = scoped and _scope != null and _crosshair != null
	if visible:
		_lay_out()


func _picture(node_name: String, file: String) -> TextureRect:
	var path := ART_ROOT + file
	# Both pictures were imported with `fix_alpha_border`, so the helper does the same.
	var texture: Texture2D = ContentImage.load_texture(path, true)
	if texture == null:
		return null
	var rect := TextureRect.new()
	rect.name = node_name
	rect.texture = texture
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_SCALE
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(rect)
	return rect


func _bar(node_name: String) -> ColorRect:
	var bar := ColorRect.new()
	bar.name = node_name
	bar.color = BAR_COLOR
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar.visible = false
	add_child(bar)
	return bar


func _lay_out() -> void:
	if _scope == null or _crosshair == null:
		return
	var size: Vector2 = Vector2(get_viewport().get_visible_rect().size)
	if size.x <= 0.0 or size.y <= 0.0:
		return
	var picture: Rect2 = Optics.scope_rect(size)
	_scope.position = picture.position
	_scope.size = picture.size
	_lay_bar(_bar_left, Rect2(0.0, 0.0, picture.position.x, size.y), SIDE_RIGHT)
	_lay_bar(_bar_right, Rect2(picture.end.x, 0.0, size.x - picture.end.x, size.y), SIDE_LEFT)
	_lay_bar(_bar_top, Rect2(0.0, 0.0, size.x, picture.position.y), SIDE_BOTTOM)
	_lay_bar(_bar_bottom, Rect2(0.0, picture.end.y, size.x, size.y - picture.end.y), SIDE_TOP)
	var inset: Rect2 = Optics.crosshair_rect(size)
	_crosshair.position = inset.position
	_crosshair.size = inset.size


## A strip with no area is not drawn.
func _lay_bar(bar: ColorRect, strip: Rect2, toward_picture: Side) -> void:
	bar.visible = strip.has_area()
	var area: Rect2 = strip.grow_side(toward_picture, BAR_OVERLAP) if bar.visible else strip
	bar.position = area.position
	bar.size = area.size
