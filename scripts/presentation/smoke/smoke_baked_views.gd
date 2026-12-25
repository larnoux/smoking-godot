extends Node3D
## Keep resolution, march and offset settings on both views, including ones built later.
## The match view chooses what to draw.

const BakedPassView = preload("res://scripts/presentation/smoke/smoke_baked_pass_view.gd")
const LowresView = preload("res://scripts/presentation/smoke/smoke_baked_lowres_view.gd")
const SmokeFieldScript = preload("res://scripts/domain/smoke/smoke_field.gd")

const STEPS_MIN: int = 8
const STEPS_MAX: int = 64
const DEFAULT_STEPS: int = BakedPassView.DEFAULT_STEPS
## The volume's box must cover this share of the screen for the lean march.
const LEAN_COVER: float = 0.5
const LEAN_STEPS: int = 16
const JITTER_TILE: Image = preload("res://scripts/presentation/smoke/smoke_blue_noise_tile.res")
## The match draws at half resolution above this many viewport pixels: 1920x1200 is the largest full-resolution screen.
const HALF_ABOVE_PIXELS: int = 1920 * 1200
const DEFAULT_RESOLUTION: String = "full"
const RESOLUTIONS: Array[String] = ["full", "half"]
const INSIDE_MARGIN_M: float = 0.1
const PUFF_REACH_SIGMAS: float = 3.0
## Off: the lattice saved no clear time and changes the noise's pattern.
const DEFAULT_NOISE_LATTICE: bool = false
## Tuned in the lab.
const LOOK_COLOR: Color = Color(0.92, 0.92, 0.94)
const LOOK_NOISE: float = 1.0
const LOOK_SHADING: float = 0.45
const LIGHT_STRENGTH: float = 1.0
const LIGHT_RIM: float = 0.8
const DEFAULT_SUN: Vector3 = Vector3(0.35, 0.8, 0.5)


## BakedPassView.set_shot's arguments, plus the shot's light.
class VolumeShot:
	extends RefCounted
	var origin: Vector3
	var frame: Basis
	var mass: float
	var age_s: float
	var weight: float
	var pivot: Vector3
	var light: float

	func _init(shot_origin: Vector3, shot_frame: Basis, shot_mass: float, shot_age_s: float, shot_weight: float, shot_pivot: Vector3,
			shot_light: float) -> void:
		origin = shot_origin
		frame = shot_frame
		mass = shot_mass
		age_s = shot_age_s
		weight = shot_weight
		pivot = shot_pivot
		light = shot_light


var _view: BakedPassView = null
var _lowres: LowresView = null
var _steps: int = DEFAULT_STEPS
var _resolution: String = DEFAULT_RESOLUTION
var _sun: Vector3 = DEFAULT_SUN.normalized()
var _light_all: bool = false
var _light_floor: float = 0.0
var _light_sampler: Callable = Callable()
var _noise_lattice: bool = DEFAULT_NOISE_LATTICE
var _lean_enabled: bool = true
var _lean: bool = false
var _lean_switches: int = 0
static var _jitter_texture: ImageTexture = null
var _half: bool = false
var _switches: int = 0
var _shot_light: float = 1.0
var _puffs := PackedFloat32Array()
var _shot: VolumeShot = null
var _draws: int = 0
var _cover_key: Array = []
var _cover: float = 0.0


func _init() -> void:
	name = "SmokeBakedViews"


## Once; a second call does nothing.
func build() -> void:
	if is_instance_valid(_view):
		return
	_view = BakedPassView.new()
	add_child(_view)
	_view.top_level = true
	_view.transform = Transform3D.IDENTITY
	_lowres = LowresView.new()
	add_child(_lowres)
	_lowres.top_level = true
	_lowres.transform = Transform3D.IDENTITY
	for view: BakedPassView in _pass_views():
		view.set_look(LOOK_COLOR, LOOK_NOISE)
		view.set_additive(true)
		view.set_tuning("vol_steps", _steps)
		view.set_shading(LOOK_SHADING)
		view.set_lighting(LIGHT_STRENGTH, _sun, LIGHT_RIM)
		view.set_light_mode(_light_all, _light_floor)
		view.set_noise_lattice(_noise_lattice)
		view.set_light_sampler(_light_sampler)
	_apply_hatch_fix()


func is_built() -> bool:
	return is_instance_valid(_view)


func pass_view() -> BakedPassView:
	return _view


func lowres_view() -> LowresView:
	return _lowres


## The one place a setting is fanned out to both views.
func _pass_views() -> Array[BakedPassView]:
	if not is_instance_valid(_view):
		return []
	return [_view, _lowres.pass_view()]


func set_volume(volume: Dictionary) -> void:
	for view: BakedPassView in _pass_views():
		view.set_volume(volume)


## `puffs` holds SmokeField.STRIDE floats a puff; `volume_shot` may be null.
func draw(puffs: PackedFloat32Array, volume_shot: VolumeShot) -> void:
	if not is_instance_valid(_view):
		return
	_puffs = puffs
	_shot = volume_shot
	_draws += 1
	if _shot != null:
		_set_shot_light(_shot.light)
	redraw()


func volume_shot() -> VolumeShot:
	return _shot


func _set_shot_light(light: float) -> void:
	if light == _shot_light:
		return
	_shot_light = light
	for view: BakedPassView in _pass_views():
		view.set_shot_light(light)


## Also puts the views back after a capture changed one by hand.
func redraw() -> void:
	if not is_instance_valid(_view):
		return
	if _shot == null:
		_view.clear_volume()
		_lowres.clear_volume()
	else:
		# The pass is given the shot either way (at weight 0 when the other view draws it), so its box is always current.
		_pass_shot(_shot.weight)
	_apply_lean()
	if _shot == null and _puffs.is_empty():
		_half = false
		_view.set_puffs(_puffs)
		_lowres.set_puffs(_puffs)
		return
	var half: bool = _resolution == "half"
	if half != _half:
		_switches += 1
		_half = half
	if _half:
		if _view.puff_count > 0:
			_view.set_puffs(PackedFloat32Array())
		_lowres.set_puffs(_puffs)
		if _shot != null:
			_pass_shot(0.0)
			_lowres.set_shot(_shot.origin, _shot.frame, _shot.mass, _shot.age_s, _shot.weight, Vector3.ONE, _shot.pivot)
	else:
		_view.set_puffs(_puffs)
		if _lowres.pass_view().puff_count > 0:
			_lowres.set_puffs(PackedFloat32Array())
		_lowres.clear_volume()


func _pass_shot(weight: float) -> void:
	_view.set_shot(_shot.origin, _shot.frame, _shot.mass, _shot.age_s, weight, Vector3.ONE, _shot.pivot)


# The setters below return whether they took and change nothing when they did not.

func set_march_steps(steps: int) -> bool:
	if steps < STEPS_MIN or steps > STEPS_MAX:
		return false
	_steps = steps
	for view: BakedPassView in _pass_views():
		view.set_tuning("vol_steps", steps)
	return true


func march_steps() -> int:
	return _steps


static func resolution_for_pixels(pixels: int) -> String:
	return "half" if pixels > HALF_ABOVE_PIXELS else "full"


## With no smoke, `half_resolution()` reads false until the next smoke.
func set_resolution(mode: String) -> bool:
	if not mode in RESOLUTIONS:
		return false
	_resolution = mode
	redraw()
	return true


func resolution() -> String:
	return _resolution


func half_resolution() -> bool:
	return _half


func resolution_switches() -> int:
	return _switches


func reset_resolution_switches() -> void:
	_switches = 0


func set_noise_lattice(enabled: bool) -> bool:
	_noise_lattice = enabled
	var took: bool = true
	for view: BakedPassView in _pass_views():
		var took_here: bool = view.set_noise_lattice(enabled) == enabled
		took = took_here and took
	return took


## The lattice asked for last, whether or not the views took it.
func noise_lattice() -> bool:
	return _noise_lattice


func set_light_sampler(sampler: Callable) -> void:
	_light_sampler = sampler
	for view: BakedPassView in _pass_views():
		view.set_light_sampler(sampler)


func set_sun(direction: Vector3) -> void:
	_sun = direction
	for view: BakedPassView in _pass_views():
		view.set_lighting(LIGHT_STRENGTH, _sun, LIGHT_RIM)


## The light tint: roofed puffs only (false), or every puff by the map's light, never darker than `floor_value`.
func set_light_mode(all_puffs: bool, floor_value: float) -> void:
	_light_all = all_puffs
	_light_floor = floor_value
	for view: BakedPassView in _pass_views():
		view.set_light_mode(all_puffs, floor_value)


## The camera may move between two draws: the lean march follows it every frame.
func _process(_delta: float) -> void:
	follow_camera()


func follow_camera() -> void:
	if _shot != null:
		_apply_lean()


func _apply_lean() -> void:
	var lean: bool = _lean_enabled and _shot != null and volume_cover() >= LEAN_COVER
	if lean == _lean:
		return
	_lean = lean
	_lean_switches += 1
	_view.set_lean(lean)


## Off marches every volume in the full steps, the reference.
func set_lean_march(enabled: bool) -> bool:
	_lean_enabled = enabled
	if is_instance_valid(_view):
		_apply_lean()
	return true


func lean_march_enabled() -> bool:
	return _lean_enabled


## Whether the lean march is engaged now.
func lean_march() -> bool:
	return _lean


func lean_switches() -> int:
	return _lean_switches


static func jitter_texture() -> ImageTexture:
	if _jitter_texture == null:
		_jitter_texture = ImageTexture.create_from_image(JITTER_TILE)
	return _jitter_texture


## The one place the game sets the start offsets; the half-resolution pass keeps the shader's defaults.
func _apply_hatch_fix() -> void:
	_view.set_start_offsets(true, jitter_texture(), float(JITTER_TILE.get_width()), true)
	_view.set_lean_steps(LEAN_STEPS)
	_lowres.set_blur(true)


## The share 0..1 of the screen the smoke's bounding rectangle takes; 1 with the camera inside or a corner behind it.
## Unlike the pass's quad, which cuts the box in front of the eye, it answers 1 for any corner behind.
func smoke_cover() -> float:
	if not is_inside_tree():
		return 0.0
	var viewport: Viewport = get_viewport()
	var camera: Camera3D = viewport.get_camera_3d() if viewport != null else null
	if camera == null or (_shot == null and _puffs.is_empty()):
		return 0.0
	# A caller may ask more than once a frame.
	var key: Array = [_draws, camera.get_instance_id(), camera.global_transform, camera.fov, viewport.get_visible_rect().size]
	if key == _cover_key:
		return _cover
	_cover_key = key
	_cover = _smoke_cover_of(viewport, camera)
	return _cover


func _smoke_cover_of(viewport: Viewport, camera: Camera3D) -> float:
	var eye: Vector3 = camera.global_position
	var lo := Vector3(INF, INF, INF)
	var hi := Vector3(-INF, -INF, -INF)
	var stride: int = SmokeFieldScript.STRIDE
	for at: int in range(0, _puffs.size(), stride):
		var centre := Vector3(_puffs[at], _puffs[at + 1], _puffs[at + 2])
		var reach: float = PUFF_REACH_SIGMAS * maxf(_puffs[at + 3], 0.001)
		if eye.distance_to(centre) < reach * 1.25 + 0.25:
			return 1.0
		lo = lo.min(centre - Vector3.ONE * reach)
		hi = hi.max(centre + Vector3.ONE * reach)
	if _shot != null:
		var cover: float = volume_cover()
		if cover >= 1.0:
			return 1.0
		for corner: Vector3 in _volume_box_corners():
			lo = lo.min(corner)
			hi = hi.max(corner)
	var corners := PackedVector3Array()
	for k: int in 8:
		corners.append(Vector3(lo.x if (k & 1) == 0 else hi.x, lo.y if (k & 2) == 0 else hi.y, lo.z if (k & 4) == 0 else hi.z))
	return _screen_share(viewport, camera, corners)


## As `smoke_cover`, for the volume's box alone; 1 within INSIDE_MARGIN_M of the box.
func volume_cover() -> float:
	if _shot == null or not is_inside_tree():
		return 0.0
	var viewport: Viewport = get_viewport()
	var camera: Camera3D = viewport.get_camera_3d() if viewport != null else null
	if camera == null:
		return 0.0
	var eye: Vector3 = _shot.frame.inverse() * (camera.global_position - _shot.origin)
	var margin := Vector3.ONE * (INSIDE_MARGIN_M + camera.near)
	if AABB(_view.pair_lo - margin, _view.pair_size + 2.0 * margin).has_point(eye):
		return 1.0
	return _screen_share(viewport, camera, _volume_box_corners())


func _volume_box_corners() -> PackedVector3Array:
	var lo: Vector3 = _view.pair_lo
	var size: Vector3 = _view.pair_size
	var corners := PackedVector3Array()
	for k: int in 8:
		corners.append(_shot.origin + _shot.frame * (lo + size * Vector3(float(k & 1), float((k >> 1) & 1), float((k >> 2) & 1))))
	return corners


static func _screen_share(viewport: Viewport, camera: Camera3D, corners: PackedVector3Array) -> float:
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for corner: Vector3 in corners:
		if camera.is_position_behind(corner):
			return 1.0
		var p: Vector2 = camera.unproject_position(corner)
		low = low.min(p)
		high = high.max(p)
	var screen: Vector2 = viewport.get_visible_rect().size
	var rect := Rect2(low, high - low).intersection(Rect2(Vector2.ZERO, screen))
	return rect.get_area() / maxf(screen.x * screen.y, 1.0)
