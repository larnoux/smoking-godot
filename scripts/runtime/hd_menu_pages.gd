# SPDX-License-Identifier: GPL-2.0-or-later
extends TextureRect

const Router := preload("res://scripts/presentation/menu/menu_router.gd")
const Layout := preload("res://scripts/runtime/hd_menu_layout.gd")
const ClassicArt = preload("res://scripts/presentation/ui/classic_menu_art.gd")
const Assets = preload("res://scripts/presentation/ui/table_menu_assets.gd")
const Style := preload("res://scripts/presentation/ui/table_menu_theme.gd")
const VIEWS := {
	"setup": "singleplayer",
	"multiplayer": "multiplayer", "create_server": "multiplayer",
	"server_console": "multiplayer", "join": "multiplayer",
	"graphics": "settings", "audio": "settings", "controls": "settings",
	"gameplay": "settings", "player": "settings", "graphics_confirm": "settings",
	"quit_confirm": "singleplayer",
}
const DIGESTS := {
	"singleplayer": "c1f02fb7079f25d6740846d6b17dd019f9d02f07e50dc304d70454d206128349",
	"multiplayer": "c300c6e01c7ae53b828ec6fad0fda2a02210caf6b88d5788a3a2b7c79f3c93cc",
	"settings": "6f53e2a2465b9767bffac95beb0ee13a421b8ecfaad7e028e77e5d555e931141",
	"previous": "c470530859cfafdccc0e02b98ecbbf70b8e27f5e2e0e5a21fc3f6de4eaee81cd",
	"next": "fcd860f61ab9579a880c016b9d2c17f120b70a3cf3490eee0171ae7487d798d9",
	"previous_hover": "78ad63acd1f0ea31ed9e94ed05749b4bb7fec059ecf97970ba6aec359086f054",
	"next_hover": "d3164a02c6b138d27ea060c708e88cbc319bc1a6bcb9e1bb361c43cf7138518c",
}

const ORIGINAL_ARROWS := {"previous": "menu_back", "previous_hover": "menu_back_h", "next": "menu_go", "next_hover": "menu_go_h"}

var original_only := false
var _cache: Dictionary = {}
var _task := -1
var _stop: Semaphore
var _prepared: Dictionary = {}
var _frame: ScrollContainer
var _layout: Layout
var _theme: Theme
var _previous_aspect := Window.CONTENT_SCALE_ASPECT_KEEP


func _ready() -> void:
	name = "HDMenuBackdrop"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hide()


func present(router: Router, page: String, classic := false) -> void:
	var view: String = VIEWS.get(page, "")
	var background := ClassicArt.texture("bg/" + view) if classic and not view.is_empty() else null
	# Original square textures stretch to the window. HD plates crop from 16:9.
	stretch_mode = TextureRect.STRETCH_SCALE if background else TextureRect.STRETCH_KEEP_ASPECT_COVERED
	if background == null and not view.is_empty():
		background = _image(view)
	if background == null:
		cover()
		return
	var frame := router.frame_for(page)
	if frame == null:
		cover()
		return
	var renderer := router.renderer_for(page)
	if frame == _frame:
		# The router may have repainted the same frame after a stack reset.
		frame.self_modulate = Color.TRANSPARENT
		return
	_restore_controls()
	if not visible:
		_previous_aspect = get_window().content_scale_aspect
		get_window().content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
	_frame = frame
	texture = background
	set_meta("view", view)
	_frame.self_modulate = Color.TRANSPARENT
	if _theme == null:
		_theme = Style.make(frame.theme)
	_layout = Layout.new()
	if page in ["quit_confirm", "graphics_confirm"]:
		_layout.dialog(self, router.body_for(page), _theme)
	elif renderer != null:
		_layout.apply(self, renderer, page, _theme)
		_layout.decorate(renderer.row_control(renderer.screen.leave_row()) as Button,
				"previous", _arrow("previous"), _arrow("previous_hover"))
		_layout.decorate(renderer.row_control(renderer.screen.primary) as Button,
				"next", _arrow("next"), _arrow("next_hover"))
	show()
	queue_redraw()


func _draw() -> void:
	if _layout:
		_layout.paint()


func _restore_controls() -> void:
	if is_instance_valid(_frame):
		_frame.self_modulate = Color.WHITE
	_frame = null
	if _layout:
		_layout.restore()
		_layout = null


func cover() -> void:
	if visible:
		get_window().content_scale_aspect = _previous_aspect
		hide()
	_restore_controls()


func discard() -> void:
	cover()
	texture = null
	_cache.clear()
	_finish_preparation()
	_prepared.clear()
	_theme = null


func _exit_tree() -> void:
	_finish_preparation()
	_prepared.clear()
	if visible:
		get_window().content_scale_aspect = _previous_aspect


## Runs only after the HD home archive has passed verification. A single
## low-priority worker overlaps CPU decoding with the home scene build.
func prepare() -> void:
	if not ProjectSettings.get_setting("hd_menu/preload_pages", true):
		return
	if _task >= 0 or not _prepared.is_empty() or not _cache.is_empty():
		return
	_stop = Semaphore.new()
	_task = WorkerThreadPool.add_task(_decode_set.bind(_stop, _prepared), false, "menu pages")


static func _decode_set(stop: Semaphore, images: Dictionary) -> void:
	for key: String in DIGESTS:
		if stop.try_wait():
			break
		images[key] = _decode_image(key)


func _finish_preparation() -> void:
	if _task >= 0:
		# Finish only the image in flight; the rest decode on demand.
		_stop.post()
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_stop = null


func _arrow(key: String) -> Texture2D:
	return ClassicArt.texture("wq3_assets/" + str(ORIGINAL_ARROWS[key])) if original_only else _image(key)


func _image(key: String) -> Texture2D:
	_finish_preparation()
	if not _cache.has(key):
		_cache[key] = _read_image(key, _prepared)
		_prepared.erase(key)
	return _cache[key]


static func _read_image(key: String, prepared: Dictionary = {}) -> Texture2D:
	var image: Image = prepared[key] if prepared.has(key) else _decode_image(key)
	return ImageTexture.create_from_image(image) if image != null else null


## CPU only. A caller preparing artwork off-thread must upload on the main thread.
static func _decode_image(key: String) -> Image:
	if not DIGESTS.has(key):
		return null
	return Assets.backdrop(key, DIGESTS[key])
