extends RefCounted
## The ambient light of a point in a map, from the map's light grid. Smoke has no surface to face a light, so it takes the
## ambient plus a share of the directed light, clamped to 1. Also the shot's light of the simulated smoke.

const MapLightGrid = preload("res://scripts/adapters/maps/map_light_grid.gd")

const MODEL_LIGHTING_NAME := "MapModelLighting"
const DIRECTED_SHARE := 0.4


static func find_grid(root: Node) -> RefCounted:
	if root == null:
		return null
	var found: Array[Node] = root.find_children(MODEL_LIGHTING_NAME, "", true, false)
	for node: Node in found:
		var grid: Variant = node.get("grid")
		if grid is RefCounted:
			return grid as RefCounted
	return null


## A null grid gives the white sampler.
static func sampler(grid: RefCounted) -> Callable:
	if grid == null:
		return Callable()
	return func(point: Vector3) -> Color:
		return colour_at(grid, point)


static func colour_at(grid: RefCounted, point: Vector3) -> Color:
	var light: Dictionary = grid.call("sample", point)
	var ambient: Color = light["ambient"]
	var directed: Color = light["directed"]
	return Color(minf(ambient.r + DIRECTED_SHARE * directed.r, 1.0), minf(ambient.g + DIRECTED_SHARE * directed.g, 1.0),
		minf(ambient.b + DIRECTED_SHARE * directed.b, 1.0))


## The lit level falls in the gap between the map's sunlit and unlit luma; the narrow range there needs the high power.
const LIT_QUANTILE := 0.8
const SHOT_LIGHT_POWER := 6.0
## The grid cannot tell outdoor shade from a dark room, so a deeper floor would blacken smoke in ordinary shade.
const DARK_LIGHT := 0.5
## Rec. 709.
const LUMA := Vector3(0.2126, 0.7152, 0.0722)


## The LIT_QUANTILE of the cells' luma, skipping cells inside a wall; 0 for a null or invalid grid. Once per map.
static func lit_level(grid: RefCounted) -> float:
	if grid == null or not bool(grid.call("is_valid")):
		return 0.0
	var data: PackedByteArray = grid.get("data")
	var lumas := PackedFloat32Array()
	lumas.resize(data.size() / 8)
	var count: int = 0
	for base: int in range(0, data.size() - 7, 8):
		if int(data[base]) + int(data[base + 1]) + int(data[base + 2]) == 0:
			continue  # inside a wall, as `sample` skips it
		var light := Vector3.ZERO
		for c: int in 3:
			var ambient: float = minf(float(data[base + c]) * MapLightGrid.AMBIENT_SCALE + MapLightGrid.MINIMUM_AMBIENT_BYTE, 255.0)
			var directed: float = float(data[base + 3 + c]) * MapLightGrid.DIRECTED_SCALE
			light[c] = minf((ambient + DIRECTED_SHARE * directed) / 255.0, 1.0)
		lumas[count] = light.dot(LUMA)
		count += 1
	if count == 0:
		return 0.0
	lumas.resize(count)
	lumas.sort()
	return lumas[clampi(int(LIT_QUANTILE * float(count - 1)), 0, count - 1)]


## 1 at or above the lit level, else (luma / lit)^SHOT_LIGHT_POWER, at least DARK_LIGHT.
static func shot_light(grid: RefCounted, point: Vector3, lit: float) -> float:
	if grid == null or lit <= 0.0:
		return 1.0
	var colour: Color = colour_at(grid, point)
	var ratio: float = Vector3(colour.r, colour.g, colour.b).dot(LUMA) / lit
	return 1.0 if ratio >= 1.0 else maxf(DARK_LIGHT, pow(ratio, SHOT_LIGHT_POWER))


const FALLBACK_SUN := Vector3(0.35, 0.8, 0.5)
## In the largest channel; dimmer is taken for no sun at all.
const MIN_DIRECTED := 0.08


## Towards the map's directed light at `point`, or FALLBACK_SUN where there is no real directed light.
static func sun_direction(grid: RefCounted, point: Vector3) -> Vector3:
	if grid == null:
		return FALLBACK_SUN.normalized()
	var light: Dictionary = grid.call("sample", point)
	var directed: Color = light["directed"]
	var direction: Vector3 = light["direction"]
	if maxf(directed.r, maxf(directed.g, directed.b)) < MIN_DIRECTED or direction.length_squared() < 0.5:
		return FALLBACK_SUN.normalized()
	return direction.normalized()
