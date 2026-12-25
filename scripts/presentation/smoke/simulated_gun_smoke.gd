class_name SimulatedGunSmoke
extends Node3D
## Keep smoke local to each view. Baked shots fade from their volume to splats, while
## other shots use splats throughout. Smoke cannot affect gameplay visibility.

const SmokeFieldScript = preload("res://scripts/domain/smoke/smoke_field.gd")
const SmokeProfilesScript = preload("res://scripts/domain/smoke/smoke_profiles.gd")
const BakedJet = preload("res://scripts/presentation/smoke/smoke_baked_jet.gd")
const BakedViews = preload("res://scripts/presentation/smoke/smoke_baked_views.gd")
const SmokeLight = preload("res://scripts/presentation/smoke/smoke_light.gd")
const Volume = preload("res://scripts/presentation/smoke/smoke_baked_volume.gd")
const SplatCloud = preload("res://scripts/presentation/smoke/smoke_splat_cloud.gd")
const SplatBuffer = preload("res://scripts/presentation/smoke/smoke_splat_buffer.gd")

const STANDIN: String = "splats"
## Written by tools/smoke/pack_splat_tables.gd.
const SPLAT_TABLES: Dictionary = {
	"revolver": "res://scripts/presentation/smoke/baked/smoke_splat_revolver.res",
	"pistol": "res://scripts/presentation/smoke/baked/smoke_splat_pistol.res",
	"rifle": "res://scripts/presentation/smoke/baked/smoke_splat_rifle.res",
	"shotgun": "res://scripts/presentation/smoke/baked/smoke_splat_shotgun.res",
}
const SPLAT_CAPACITY: int = 40
const SPLAT_RESERVE: int = 10
const SPLAT_LOWRES: int = 3

## Tables are written by tools/smoke/muzzle_puff_bake.py, volumes by tools/smoke/pack_volume_resources.gd; the comment
## names the shot a bake was simulated from. A "holds_gap" bake includes the cylinder gap's side jets.
const CLASS_BAKES: Dictionary = {
	"revolver": {
		"table": "res://scripts/presentation/smoke/baked/smoke_baked_revolver.gd",
		"volume": "res://scripts/presentation/smoke/baked/smoke_volume_revolver.res",  # the .45 Colt revolver, with its gap
		"holds_gap": true,
	},
	"pistol": {
		"table": "res://scripts/presentation/smoke/baked/smoke_baked_colt.gd",
		"volume": "res://scripts/presentation/smoke/baked/smoke_volume_pistol.res",  # the .45 Colt
	},
	"rifle": {
		"table": "res://scripts/presentation/smoke/baked/smoke_baked_sharps.gd",
		"volume": "res://scripts/presentation/smoke/baked/smoke_volume_rifle.res",  # the .45-90 Sharps
	},
	"shotgun": {
		"table": "res://scripts/presentation/smoke/baked/smoke_baked_shotgun.gd",
		"volume": "res://scripts/presentation/smoke/baked/smoke_volume_shotgun.res",  # the 12 gauge
	},
}

## Any fixed number: the field's seeds are a hash of it and its shot counter.
const DEFAULT_FIELD_SEED: int = 1858
## The end of the bake's table.
const FIELD_HANDOVER_S: float = 2.0
const DEFAULT_STEPS: int = BakedViews.DEFAULT_STEPS
const HALF_ABOVE_PIXELS: int = BakedViews.HALF_ABOVE_PIXELS
## Any negative roll means "the one the shot's seed gives" and is stored as exactly this.
const SEED_ROLL: float = -1.0
const KEY_MEMORY: int = 256

var _field: SmokeFieldScript = SmokeFieldScript.new()
var _views: BakedViews = BakedViews.new()
## A suite may replace these before `configure`.
var bakes: Dictionary = CLASS_BAKES
## Per class: the centre of the table's last frame (shot frame, m), the pivot the volume grows about; or why it is unusable.
var _pivots: Dictionary = {}
var _table_notes: Dictionary = {}
var _volumes: Dictionary = {}
var _view_volume_class: String = ""
var _probe: Callable = Callable()
var _wind: Vector3 = Vector3.ZERO
## Named so that the lightmap pages' grid (map_lightmap_pages.gd GRID_PROPERTIES) reaches the smoke as it reaches every
## other holder.
var light_grid: RefCounted = null:
	set(value):
		light_grid = value
		_apply_light_grid()
var _light_sampler: Callable = Callable()
var _lit_level: float = 0.0
var _configured: bool = false
var _paused: bool = false
## {class, origin, direction, birth_ms (the field's jet clock), mass, roll, splat_slot, light}, or {} for none.
var _volume_shot: Dictionary = {}
var _seen_keys: Dictionary = {}
var _seen_order: Array[String] = []
var _last: Dictionary = {"route": "", "weapon_id": "", "reason": ""}
var _counts: Dictionary = {"shots": 0, "baked": 0, "fallback_weapon": 0, "fallback_place": 0, "fallback_parts": 0}
var _gap_puffs: int = 0
var _roll_deg: float = SEED_ROLL
var _step_usec: int = 0
var _draw_usec: int = 0
## Microseconds: the volume shot's weight, the field's puffs, the volume and routing.
var _draw_parts := PackedInt64Array([0, 0, 0])
var _buffer := PackedFloat32Array()
var _splat_clouds: Dictionary = {}
var _splat_buffer: Node3D = null
var _splat_counts: Dictionary = {}
## The `_volume_shot` fields plus seed7 and route ("volume" or "splats"); what `shots()` answers.
var _splat_records: Array[Dictionary] = []


func _init() -> void:
	name = "SimulatedGunSmoke"
	add_child(_views)


## `volumes` maps a smoke class to a loaded volume; a class without one draws its shots as splats alone. `probe(from, to)`
## answers the free fraction 0..1 of the segment (an invalid Callable is open air). Returns "" or why something given
## could not be used (the rest is in force either way). Calling it again clears every shot.
func configure(volumes: Dictionary, probe: Callable, grid: RefCounted, wind: Vector3, field_seed: int = DEFAULT_FIELD_SEED) -> String:
	_probe = probe
	_wind = wind
	# The shots go first: a draw before the final `clear` would otherwise read a class whose table is gone.
	_volume_shot = {}
	_splat_records.clear()
	_field.configure(field_seed, wind, probe)
	_field.jet_mode = true
	_field.jet_silent = true
	var problems: Array[String] = []
	_load_tables(problems)
	_views.build()
	set_light_grid(grid)
	_volumes.clear()
	_view_volume_class = ""
	for smoke_class: Variant in volumes:
		var problem: String = set_volume(str(smoke_class), volumes[smoke_class] as Dictionary if volumes[smoke_class] is Dictionary else {"ok": false})
		if not problem.is_empty():
			problems.append(problem)
	_seen_keys.clear()
	_seen_order.clear()
	_last = {"route": "", "weapon_id": "", "reason": ""}
	_counts = {"shots": 0, "baked": 0, "fallback_weapon": 0, "fallback_place": 0, "fallback_parts": 0}
	_views.reset_resolution_switches()
	_gap_puffs = 0
	_splat_counts = {"volume": 0, "whole": 0, "crossed": 0, "dropped": 0, "refused_full": 0}
	_configure_splats(problems)
	_configured = true
	clear()
	return "; ".join(problems)


## The stand-in is always STANDIN; anything else is refused.
func set_standin(mode: String) -> bool:
	return mode == STANDIN


func standin() -> String:
	return STANDIN


func _configure_splats(problems: Array[String]) -> void:
	for cloud: Variant in _splat_clouds.values():
		(cloud as Node).queue_free()
	_splat_clouds.clear()
	if is_instance_valid(_splat_buffer):
		_splat_buffer.queue_free()
	_splat_buffer = SplatBuffer.new()
	add_child(_splat_buffer)
	_splat_buffer.set_factor(SPLAT_LOWRES)
	_splat_buffer.set_float(true)
	_splat_buffer.set_occlusion(true)
	for smoke_class: Variant in SPLAT_TABLES:
		var loaded: Dictionary = SplatCloud.load_shipped_table(str(SPLAT_TABLES[smoke_class]))
		var cloud: Node3D = SplatCloud.new()
		cloud.half_table = true
		var refused: String = cloud.configure(loaded, SPLAT_CAPACITY, SplatCloud.outdoor_placement)
		if not refused.is_empty():
			cloud.free()
			problems.append("the %s splat table: %s" % [str(smoke_class), refused])
			continue
		add_child(cloud)
		cloud.top_level = true
		cloud.transform = Transform3D.IDENTITY
		cloud.set_wind(_wind, SmokeFieldScript.TAU_DRAG_S)
		cloud.use_buffer(_splat_buffer)
		_splat_clouds[str(smoke_class)] = cloud


## Tables are loaded here by path, so a match that never configures the component never loads them. A suite may give the
## script itself.
func _load_tables(problems: Array[String]) -> void:
	_pivots.clear()
	_table_notes.clear()
	for smoke_class: Variant in bakes:
		var bake: Dictionary = bakes[smoke_class]
		var named: Variant = bake.get("table")
		var script: Script = named as Script if named is Script else null
		if named is String and ResourceLoader.exists(str(named)):
			script = load(str(named)) as Script
		var table: Variant = script.get("TABLE") if script != null else null
		if table is PackedFloat32Array and BakedJet.valid(table as PackedFloat32Array):
			_pivots[str(smoke_class)] = _last_centroid(table as PackedFloat32Array)
		else:
			var why: String = "the %s bake's bead table %s" % [str(smoke_class), "is missing" if script == null else "has not the shape the replay needs"]
			_table_notes[str(smoke_class)] = why
			problems.append(why)


## Shot frame, metres.
static func _last_centroid(table: PackedFloat32Array) -> Vector3:
	var local := PackedFloat32Array()
	var count: int = BakedJet.sample(table, BakedJet.age_of(table, BakedJet.sample_count(table) - 1), local)
	return BakedJet.moments(local, count)["centroid"]


## An empty Dictionary takes the class's volume away, and a shot it was drawing crosses to its splats at once. Returns ""
## or why it was refused, changing nothing.
func set_volume(smoke_class: String, volume: Dictionary) -> String:
	if volume.is_empty():
		_volumes.erase(smoke_class)
		if _view_volume_class == smoke_class:
			_view_volume_class = ""
		if not _volume_shot.is_empty() and str(_volume_shot["class"]) == smoke_class:
			_cross_volume_shot(_field.jet_now_ms() / 1000.0)
		_draw()
		return ""
	if not _pivots.has(smoke_class):
		return "no volume for %s: the class has no usable bead table" % smoke_class
	if not bool(volume.get("ok", false)):
		return "the %s volume did not load (%s)" % [smoke_class, str(volume.get("error", "?"))]
	_volumes[smoke_class] = volume
	if _view_volume_class == smoke_class:
		_view_volume_class = ""
	_draw()
	return ""


## Megabytes of video memory each: a match calls it once at build, and only in the simulated mode.
static func load_shipped_volumes() -> Dictionary:
	var volumes: Dictionary = {}
	var problems: Array[String] = []
	for smoke_class: Variant in CLASS_BAKES:
		var volume: Dictionary = Volume.load_shipped(str((CLASS_BAKES[smoke_class] as Dictionary)["volume"]))
		if bool(volume.get("ok", false)):
			volumes[str(smoke_class)] = volume
		else:
			problems.append("%s: %s" % [str(smoke_class), str(volume.get("error", "?"))])
	return {"volumes": volumes, "problems": "; ".join(problems)}


func set_light_grid(grid: RefCounted) -> void:
	light_grid = grid


## 1 with no light grid and in open daylight, under 1 in a dark place, quantized as the splats draw it.
func shot_light_at(origin: Vector3) -> float:
	return SplatCloud.quantized_light(SmokeLight.shot_light(light_grid, origin, _lit_level))


func _apply_light_grid() -> void:
	_light_sampler = SmokeLight.sampler(light_grid) if light_grid != null else Callable()
	_lit_level = SmokeLight.lit_level(light_grid)
	_views.set_light_sampler(_light_sampler)


func set_sun(direction: Vector3) -> void:
	_views.set_sun(direction)


## The light tint: roofed puffs only (false), or every puff by the map's light, never darker than `floor_value`.
func set_light_mode(all_puffs: bool, floor_value: float) -> void:
	_views.set_light_mode(all_puffs, floor_value)


# The setters below return whether they took and change nothing when they did not.

## 0 to 360 degrees, for the shots that follow; any negative number is SEED_ROLL. A bake that holds the gap is drawn at 0.
func set_roll(degrees: float) -> bool:
	if not is_finite(degrees) or degrees > 360.0:
		return false
	_roll_deg = SEED_ROLL if degrees < 0.0 else degrees
	return true


func set_march_steps(steps: int) -> bool:
	return _views.set_march_steps(steps)


static func resolution_for_pixels(pixels: int) -> String:
	return BakedViews.resolution_for_pixels(pixels)


func set_resolution(mode: String) -> bool:
	return _views.set_resolution(mode)


func set_noise_lattice(enabled: bool) -> bool:
	return _views.set_noise_lattice(enabled)


func set_lean_march(enabled: bool) -> bool:
	return _views.set_lean_march(enabled)


func options() -> Dictionary:
	return {"steps": _views.march_steps(), "roll_deg": _roll_deg, "resolution": _views.resolution()}


## `shot`: {key, weapon_id, origin, direction, barrel_index, seed7}. `key` names a trigger pull and barrel (a shotgun's
## pellets share it); a key seen before adds nothing, an empty one is never deduplicated. `seed7` (0..127) gives the roll,
## the splats' variant and mirror; a negative one takes the field's seed. Returns the puffs the field added, 0 when none.
func present_shot(shot: Dictionary) -> int:
	if not _configured:
		return 0
	var weapon_id: String = str(shot.get("weapon_id", ""))
	var smoke_class: String = SmokeProfilesScript.smoke_class(weapon_id)
	if smoke_class.is_empty() or not _splat_clouds.has(smoke_class):
		return 0
	var origin_value: Variant = shot.get("origin")
	var direction_value: Variant = shot.get("direction")
	if not origin_value is Vector3 or not direction_value is Vector3:
		return 0
	var origin: Vector3 = origin_value
	var direction: Vector3 = direction_value
	if not origin.is_finite() or not direction.is_finite() or direction.length_squared() < 0.0000001:
		return 0
	var key: String = str(shot.get("key", ""))
	if not key.is_empty():
		if _seen_keys.has(key):
			return 0
		_seen_keys[key] = true
		_seen_order.append(key)
		if _seen_order.size() > KEY_MEMORY:
			_seen_keys.erase(_seen_order.pop_front())
	var refusal: Dictionary = _bake_refusal(weapon_id, smoke_class, origin, direction.normalized())
	var whole: bool = _holds_gap(smoke_class)
	var added: int = _field.emit_shot(weapon_id, origin, direction, 1, not whole)
	if added <= 0:
		return 0
	if not whole and float(SmokeProfilesScript.profile(weapon_id).get("gap_fraction", 0.0)) > 0.0:
		_gap_puffs += 1
	var field_seed: int = _field.last_jet_seed()
	var seed7: int = int(shot.get("seed7", -1))
	seed7 = field_seed if seed7 < 0 else seed7 & 127
	_counts["shots"] = int(_counts["shots"]) + 1
	_splat_shot(weapon_id, smoke_class, origin, direction.normalized(), seed7, refusal, shot_light_at(origin))
	_draw()
	return added


## The volume and then its late splats for a baked shot of a class with a volume, else its splats for its whole life.
func _splat_shot(weapon_id: String, smoke_class: String, origin: Vector3, direction: Vector3, seed7: int, refusal: Dictionary,
		light: float) -> void:
	var mass: float = _drawn_mass(weapon_id, smoke_class)
	var roll: float = _drawn_roll(smoke_class, seed7)
	var frame: Basis = BakedJet.frame(direction, roll)
	_field.set_last_jet_handover(FIELD_HANDOVER_S, PackedFloat32Array([origin.x, origin.y, origin.z, 0.1, 0.0]))
	var cloud: Node3D = _splat_clouds[smoke_class]
	var birth_s: float = _field.jet_now_ms() / 1000.0
	cloud.set_time(birth_s)
	var variant: int = seed7 % maxi(int(cloud.variants), 1)
	var baked: bool = refusal.is_empty() and _volumes.has(smoke_class)
	if baked:
		_cross_volume_shot(birth_s)
	_splat_room(cloud)
	# A volume shot is never mirrored: its bake is drawn as simulated.
	var slot: int = cloud.add_shot(origin, frame, birth_s, variant, false if baked else ((seed7 >> 3) & 1) == 1, mass, baked,
		str(refusal.get("cause", "")) == "place", light)
	if slot < 0:
		_splat_counts["refused_full"] = int(_splat_counts["refused_full"]) + 1
	else:
		# A slot is reused only once its shot has ended: that shot's record goes with it.
		for i: int in range(_splat_records.size() - 1, -1, -1):
			if str(_splat_records[i]["class"]) == smoke_class and int(_splat_records[i]["splat_slot"]) == slot:
				_splat_records.remove_at(i)
		_splat_records.append({"class": smoke_class, "origin": origin, "direction": direction, "birth_ms": _field.jet_now_ms(),
			"seed7": seed7, "mass": mass, "roll": roll, "route": "volume" if baked else "splats", "splat_slot": slot,
			"light": light})
	if baked:
		_counts["baked"] = int(_counts["baked"]) + 1
		_splat_counts["volume"] = int(_splat_counts["volume"]) + 1
		_last = {"route": "volume", "weapon_id": weapon_id, "reason": ""}
		_volume_shot = {"class": smoke_class, "origin": origin, "direction": direction, "birth_ms": _field.jet_now_ms(),
			"mass": mass, "roll": roll, "splat_slot": slot, "light": light}
	else:
		_splat_counts["whole"] = int(_splat_counts["whole"]) + 1
		if not refusal.is_empty():
			var counter: String = "fallback_" + str(refusal["cause"])
			_counts[counter] = int(_counts[counter]) + 1
		_last = {"route": "splats", "weapon_id": weapon_id, "reason": str(refusal.get("reason", "no volume for the %s class" % smoke_class))}


## While the volume still draws the shot, its splats come in at once, at its age. `now_s` is on the field's jet clock.
func _cross_volume_shot(now_s: float) -> void:
	if _volume_shot.is_empty():
		return
	if _splat_volume_weight(_volume_shot, now_s * 1000.0) > 0.0:
		var cloud: Node3D = _splat_clouds[str(_volume_shot["class"])]
		cloud.set_time(now_s)
		if cloud.cross_now(int(_volume_shot["splat_slot"])):
			_splat_counts["crossed"] = int(_splat_counts["crossed"]) + 1
	_volume_shot = {}


## The oldest staying shot fades out over SplatCloud.DROP_S; a new shot is refused while all SPLAT_CAPACITY are live.
func _splat_room(cloud: Node3D) -> void:
	var staying: Array[int] = []
	for s: int in cloud.live_slots():
		if not cloud.is_going(s):
			staying.append(s)
	if staying.size() >= SPLAT_CAPACITY - SPLAT_RESERVE:
		if cloud.drop(staying[0]):
			_splat_counts["dropped"] = int(_splat_counts["dropped"]) + 1


func _holds_gap(smoke_class: String) -> bool:
	return bool((bakes.get(smoke_class, {}) as Dictionary).get("holds_gap", false))


## Without the gap, the field's own gap puff carries the gap share.
func _drawn_mass(weapon_id: String, smoke_class: String) -> float:
	var prof: Dictionary = SmokeProfilesScript.profile(weapon_id)
	return float(prof["mass"]) if _holds_gap(smoke_class) else SmokeFieldScript.jet_beads_mass(prof, 1)


## A bake that holds the gap keeps its side fans level.
func _drawn_roll(smoke_class: String, seed7: int) -> float:
	if _holds_gap(smoke_class):
		return 0.0
	return deg_to_rad(_roll_deg) if _roll_deg >= 0.0 else BakedJet.roll_for_seed(seed7)


## Must mirror the `late` ramp of smoke_splat_cloud.gdshader, so the volume fades as the splats come in.
func _splat_volume_weight(shot: Dictionary, now_ms: float) -> float:
	var age: float = (now_ms - float(shot["birth_ms"])) / 1000.0
	var from: float = float(SplatCloud.LOOK["handover_from"])
	var length: float = float(SplatCloud.LOOK["handover_len"])
	return 1.0 - smoothstep(from, from + length, age)


func _splat_time(now_ms: float) -> void:
	for cloud: Variant in _splat_clouds.values():
		(cloud as Node3D).set_time(now_ms / 1000.0)


## {"cause": "parts" | "weapon" | "place", "reason": a sentence}, or {} when the shot can be baked.
func _bake_refusal(weapon_id: String, smoke_class: String, origin: Vector3, direction: Vector3) -> Dictionary:
	if _table_notes.has(smoke_class):
		return {"cause": "parts", "reason": str(_table_notes[smoke_class])}
	if not _pivots.has(smoke_class):
		return {"cause": "weapon", "reason": "weapon is %s, whose %s class has no bake" % [weapon_id, smoke_class]}
	var prof: Dictionary = SmokeProfilesScript.profile(weapon_id)
	var around: PackedFloat64Array = SmokeFieldScript.jet_surroundings(_probe, origin, direction, float(prof["jet_s1_m"]), 1)
	if around[1] > 0.5 or around[0] < 1.0e8:
		# The bake was made for open air.
		var why: Array[String] = []
		if around[0] < 1.0e8:
			# `around[0]` is backed off from the surface by BACKOFF_M.
			why.append("a surface %.1f m ahead, inside the jet's reach" % (around[0] + SmokeFieldScript.BACKOFF_M))
		if around[1] > 0.5:
			why.append("a roof overhead")
		return {"cause": "place", "reason": " and ".join(why)}
	return {}


## The field moves in 50 ms substeps and keeps the rest.
func advance(elapsed_ms: int) -> void:
	if _paused or elapsed_ms <= 0 or not _configured:
		return
	var started: int = Time.get_ticks_usec()
	_field.step(elapsed_ms)
	var stepped: int = Time.get_ticks_usec()
	_draw()
	_step_usec = stepped - started
	_draw_usec = Time.get_ticks_usec() - stepped


func set_paused(paused: bool) -> void:
	_paused = paused


func is_paused() -> bool:
	return _paused


## Also forgets the shot keys: a restarted match may number its shots again.
func clear() -> void:
	_field.clear()
	_volume_shot = {}
	_splat_records.clear()
	_seen_keys.clear()
	_seen_order.clear()
	for cloud: Variant in _splat_clouds.values():
		(cloud as Node3D).clear()
	_draw()


## `route` is "volume", "splats" or "" before any shot; `reason` says why a shot was not baked.
func last_route() -> Dictionary:
	return _last.duplicate()


## Must read the same twice for the same scene; CPU times go in `timings()`.
func stats() -> Dictionary:
	var classes: Array[String] = []
	for smoke_class: Variant in _volumes:
		classes.append(str(smoke_class))
	return {"puffs": _field.puff_count(), "mass": _field.total_mass(), "live_jets": _field.live_jets(),
		"volume_classes": classes, "shots": int(_counts["shots"]), "baked": int(_counts["baked"]),
		"fallback_weapon": int(_counts["fallback_weapon"]), "fallback_place": int(_counts["fallback_place"]),
		"fallback_parts": int(_counts["fallback_parts"]), "half_resolution": _views.half_resolution(),
		"resolution_switches": _views.resolution_switches(), "noise_lattice": _views.noise_lattice(),
		"forced_merges": _field.forced_merge_count(), "lean_march": _views.lean_march(), "lean_switches": _views.lean_switches(),
		"splat_classes": _splat_clouds.keys(), "splat_live": _splat_live(), "splat_volume": int(_splat_counts.get("volume", 0)),
		"splat_whole": int(_splat_counts.get("whole", 0)), "splat_crossed": int(_splat_counts.get("crossed", 0)),
		"splat_dropped": int(_splat_counts.get("dropped", 0)), "splat_refused_full": int(_splat_counts.get("refused_full", 0)),
		"gap_puffs": _gap_puffs}


## Fading shots included.
func _splat_live() -> int:
	var n: int = 0
	for cloud: Variant in _splat_clouds.values():
		n += ((cloud as Node3D).live_slots() as Array).size()
	return n


func splat_cloud(smoke_class: String) -> Node3D:
	return _splat_clouds.get(smoke_class, null)


func splat_buffer() -> Node3D:
	return _splat_buffer


## The last `advance`'s CPU time in microseconds.
func timings() -> Dictionary:
	return {"step_usec": _step_usec, "draw_usec": _draw_usec, "draw_parts_usec": _draw_parts.duplicate()}


## Copies of every shot the clouds still draw, in the order taken.
func shots() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for shot: Dictionary in _splat_records:
		var cloud: Node3D = _splat_clouds.get(str(shot["class"]))
		if cloud != null and (cloud.live_slots() as Array).has(int(shot["splat_slot"])):
			out.append(shot.duplicate())
	return out


func half_resolution() -> bool:
	return _views.half_resolution()


func views() -> BakedViews:
	return _views


func volume_cover() -> float:
	return _views.volume_cover()


func smoke_cover() -> float:
	return _views.smoke_cover()


## 0..1 for a record of `shots()`; 0 for one that lost the volume or never had it.
func baked_weight(shot: Dictionary) -> float:
	if _volume_shot.is_empty() or int(_volume_shot["splat_slot"]) != int(shot["splat_slot"]) \
			or str(_volume_shot["class"]) != str(shot["class"]) or float(_volume_shot["birth_ms"]) != float(shot["birth_ms"]):
		return 0.0
	return _splat_volume_weight(_volume_shot, _field.jet_now_ms())


## A volume shot whose weight has reached 0 is let go.
func _draw() -> void:
	if not _views.is_built() or not _configured:
		return
	var t0: int = Time.get_ticks_usec()
	var now: float = _field.jet_now_ms()
	_splat_time(now)
	var weight: float = 0.0
	if not _volume_shot.is_empty():
		weight = _splat_volume_weight(_volume_shot, now)
		if weight <= 0.0:
			_volume_shot = {}
	var t1: int = Time.get_ticks_usec()
	_buffer = _drawn_field_puffs()
	var t2: int = Time.get_ticks_usec()
	var drawn: BakedViews.VolumeShot = null
	if not _volume_shot.is_empty() and _volumes.has(str(_volume_shot["class"])):
		var smoke_class: String = str(_volume_shot["class"])
		if _view_volume_class != smoke_class:
			_views.set_volume(_volumes[smoke_class])
			_view_volume_class = smoke_class
		var age: float = (now - float(_volume_shot["birth_ms"])) / 1000.0
		var frame: Basis = BakedJet.frame(_volume_shot["direction"], float(_volume_shot["roll"]))
		var shot_origin: Vector3 = (_volume_shot["origin"] as Vector3) + BakedJet.drift_of(age, _wind, false)
		drawn = BakedViews.VolumeShot.new(shot_origin, frame, float(_volume_shot["mass"]) * BakedJet.dilution_of(age, false), age,
			weight, _pivots[smoke_class], float(_volume_shot["light"]))
	_views.draw(_buffer, drawn)
	var t3: int = Time.get_ticks_usec()
	_draw_parts = PackedInt64Array([t1 - t0, t2 - t1, t3 - t2])


## Between two 50 ms substeps every array puff is carried on by the wind, or a cloud jumps 10 cm at 20 Hz in 2 m/s wind.
func _drawn_field_puffs() -> PackedFloat32Array:
	var pending: int = _field.pending_ms()
	var buffer: PackedFloat32Array = _field.puffs_at(pending) if pending > 0 else _field.puffs()
	if pending <= 0 or _wind.length_squared() <= 0.0:
		return buffer
	var shift: Vector3 = _wind * (float(pending) / 1000.0)
	var stride: int = SmokeFieldScript.STRIDE
	for index: int in _field.array_puff_count():
		buffer[index * stride] += shift.x
		buffer[index * stride + 1] += shift.y
		buffer[index * stride + 2] += shift.z
	return buffer
