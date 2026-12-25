extends RefCounted
## The sun trace of the baked-lightmap builders and the job that runs it. A builder extends this
## and supplies `_page_work`, `_finish_map` and optionally `_write_cache`. Rays go against a
## private, never-stepped physics space; float sums stay inside a page and map-wide sums run in
## page order, so the output does not depend on the thread count. Until `is_done()` the driver
## owns the pages, `product`, `lines`, `report` and `error`; drop a build with `cancel()` then
## `reap_later`, never by dropping the last reference before `join()`.

const _Gather = preload("res://scripts/adapters/maps/sun/sun_page_gather.gd")

const OCCLUDER_LAYER := 1 << 19
const BIAS := 0.02
const REACH := _Gather.REACH
const REFINE_RAYS := 16
const SCALE := 4
## In both caches' keys. Bump it whenever a change to the trace or the edge product could alter a
## byte of a product: the builder suites pin this file's sha256 and fail until you do.
const ALGORITHM_VERSION := "g3q-1"
## Seconds.
const REAP_INTERVAL := 0.25
const BLEND_SIGNATURE := _Gather.BLEND_SIGNATURE
const BLEND_FRONT_GUARD := _Gather.BLEND_FRONT_GUARD
const BLEND_BACK_GUARD := _Gather.BLEND_BACK_GUARD
const NO_OCCLUDER_META := _Gather.NO_OCCLUDER_META

## Spaces `prepare` made and `release` has not freed, for every builder; main thread only.
static var live_spaces: int = 0

var pages: Array[Dictionary] = []
var faces := PackedVector3Array()
var sun_degrees := 0.0
var sun_elevation := 90.0
var sun_deviance := 1.5
var reach := REACH

## Outputs, read only once `is_done()`. One entry per page, in page order.
var product: Array[Dictionary] = []
## Deterministic parts only.
var lines: PackedStringArray = PackedStringArray()
## Microseconds, and counters.
var report: Dictionary = {}
## "cancelled" after a cancel.
var error := ""

var _sun := Vector3.UP
var _directions: Array[Vector3] = []
var _offsets: Array[Vector2] = []
var _space := RID()
var _body := RID()
var _shape := RID()
var _direct: PhysicsDirectSpaceState3D = null

var _mutex := Mutex.new()
var _order := PackedInt32Array()
var _next := 0
var _pages_done := 0
var _cancelled := false
var _done := false
var _threads: Array[Thread] = []
var _driver: Thread = null
var _keepalive: RefCounted = null
var _thread_count := 1
var _started_us := 0


## Unit vector towards the sun, in Godot space.
static func sun_vector(degrees: float, elevation: float) -> Vector3:
	var d := deg_to_rad(degrees)
	var e := deg_to_rad(elevation)
	var source := Vector3(cos(d) * cos(e), sin(d) * cos(e), sin(e))
	return Vector3(-source.x, source.z, source.y).normalized()


static func gather(geometry: Node3D, want_faces: bool = true) -> Dictionary:
	return _Gather.gather(geometry, want_faces)


static func add_faces(geometry: Node3D, gathered: Dictionary) -> void:
	_Gather.add_faces(geometry, gathered)


static func geometry_digest(gathered: Dictionary) -> String:
	return _Gather.geometry_digest(gathered)


static func reach_for(world_bounds: AABB) -> float:
	return _Gather.reach_for(world_bounds)


static func page_key(width: int, height: int, data: PackedByteArray) -> String:
	return _Gather.page_key(width, height, data)


static func _page_key(width: int, height: int, data: PackedByteArray) -> String:
	return _Gather.page_key(width, height, data)


static func _occluder_sides(material: Material) -> String:
	return _Gather._occluder_sides(material)


static func _mesh_instances(node: Node, into: Array[MeshInstance3D]) -> void:
	_Gather._mesh_instances(node, into)


static func _is_entity_mesh(mesh: MeshInstance3D, geometry: Node3D) -> bool:
	return _Gather._is_entity_mesh(mesh, geometry)


## The pages are shared, not copied: the caller must not change them, nor read them during a build.
func configure(gathered: Dictionary, sun: Dictionary, ray_reach: float) -> void:
	pages.assign(gathered["pages"] as Array)
	faces = gathered["faces"]
	sun_degrees = float(sun["degrees"])
	sun_elevation = float(sun["elevation"])
	sun_deviance = float(sun["deviance"])
	reach = ray_reach


## Main thread. The refine directions keep the lab's seed. Returns "" or an error.
func prepare() -> String:
	var started := Time.get_ticks_usec()
	if faces.size() < 3:
		error = "no occluder faces"
		return error
	_sun = sun_vector(sun_degrees, sun_elevation)
	_directions.clear()
	_offsets.clear()
	var random := RandomNumberGenerator.new()
	random.seed = 20261011
	var grid := 4
	for index: int in REFINE_RAYS:
		var da := 0.0
		var de := 0.0
		while true:
			da = random.randf_range(-1.0, 1.0) * sun_deviance
			de = random.randf_range(-1.0, 1.0) * sun_deviance
			if da * da + de * de <= sun_deviance * sun_deviance:
				break
		_directions.append(sun_vector(sun_degrees + da, sun_elevation + de))
		_offsets.append(Vector2((float(index % grid) + random.randf()) / float(grid),
			(float(index / grid) + random.randf()) / float(grid)))
	_space = PhysicsServer3D.space_create()
	live_spaces += 1
	PhysicsServer3D.space_set_active(_space, false)
	_shape = PhysicsServer3D.concave_polygon_shape_create()
	PhysicsServer3D.shape_set_data(_shape, {"faces": faces, "backface_collision": false})
	_body = PhysicsServer3D.body_create()
	PhysicsServer3D.body_set_mode(_body, PhysicsServer3D.BODY_MODE_STATIC)
	PhysicsServer3D.body_add_shape(_body, _shape)
	PhysicsServer3D.body_set_collision_layer(_body, OCCLUDER_LAYER)
	PhysicsServer3D.body_set_collision_mask(_body, 0)
	PhysicsServer3D.body_set_space(_body, _space)
	_direct = PhysicsServer3D.space_get_direct_state(_space)
	var created := Time.get_ticks_usec()
	if _direct == null:
		error = "no direct state for the private space"
		return error
	# Jolt optimises a space's broad phase on the first query after a body is added: do that
	# here, on this thread, before any worker queries the space.
	var query := _new_query()
	var top := Vector3.ZERO
	if not faces.is_empty():
		top = faces[0] + Vector3.UP * 1000.0
		query.from = top
		query.to = faces[0] - Vector3.UP * 1.0
		_direct.intersect_ray(query)
	report["prepare_us"] = Time.get_ticks_usec() - started
	report["space_create_us"] = created - started
	report["prime_query_us"] = Time.get_ticks_usec() - created
	return ""


func _new_query() -> PhysicsRayQueryParameters3D:
	var query := PhysicsRayQueryParameters3D.new()
	query.collision_mask = OCCLUDER_LAYER
	query.hit_back_faces = false
	query.hit_from_inside = false
	return query


## Only after the build has finished, or was cancelled and joined.
func release() -> void:
	if _body.is_valid():
		PhysicsServer3D.free_rid(_body)
	if _shape.is_valid():
		PhysicsServer3D.free_rid(_shape)
	if _space.is_valid():
		PhysicsServer3D.free_rid(_space)
		live_spaces -= 1
	_body = RID()
	_shape = RID()
	_space = RID()
	_direct = null


func run_sync() -> void:
	_thread_count = 1
	_begin()
	_build_all()


## Above one `thread_count`, the driver only waits on its workers. The builder holds itself until
## `join()`, so the Thread never outlives its data.
func start(thread_count: int = 1) -> void:
	_thread_count = maxi(1, thread_count)
	_begin()
	_keepalive = self
	_driver = Thread.new()
	_driver.start(_build_all, Thread.PRIORITY_LOW)


func _begin() -> void:
	_started_us = Time.get_ticks_usec()
	_done = false
	_next = 0
	_pages_done = 0
	product.clear()
	lines.clear()
	error = ""
	# Largest pages first, so the one 1024 x 1024 page does not start last.
	var sizes: Array[Array] = []
	for index: int in pages.size():
		sizes.append([int(pages[index]["w"]) * int(pages[index]["h"]), index])
	sizes.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) > int(b[0]) or (int(a[0]) == int(b[0]) and int(a[1]) < int(b[1])))
	_order.resize(sizes.size())
	for slot: int in sizes.size():
		_order[slot] = int(sizes[slot][1])


## [pages done, pages in all, seconds since the start]; any thread.
func progress() -> Array:
	_mutex.lock()
	var done_pages := _pages_done
	_mutex.unlock()
	return [done_pages, pages.size(), float(Time.get_ticks_usec() - _started_us) / 1e6]


## Safe before `start` too (the build then ends at once); a builder builds once.
func cancel() -> void:
	_mutex.lock()
	_cancelled = true
	_mutex.unlock()


func is_cancelled() -> bool:
	_mutex.lock()
	var value := _cancelled
	_mutex.unlock()
	return value


func is_done() -> bool:
	_mutex.lock()
	var value := _done
	_mutex.unlock()
	return value


## Once `is_done()`: joining earlier blocks the caller.
func join() -> void:
	if _driver != null:
		_driver.wait_to_finish()
		_driver = null
	_keepalive = null


## Main thread; never blocks, so an `_exit_tree` drops a build with `cancel()` then this. A
## prepared builder that never started is released at the first tick. It holds itself until then:
## a timer's Callable keeps only the object id, so an owner letting go would lose the release.
func reap_later(tree: SceneTree) -> void:
	if tree == null:
		return
	_keepalive = self
	var timer: SceneTreeTimer = tree.create_timer(REAP_INTERVAL, true, false, true)
	timer.timeout.connect(_reap.bind(tree))


## For a caller that holds the builder as a RefCounted.
static func reap(builder: RefCounted, tree: SceneTree) -> void:
	if builder != null and tree != null:
		builder.call(&"reap_later", tree)


func _reap(tree: SceneTree) -> void:
	# This reference keeps the builder alive to the end of the function, whoever else lets go.
	var hold: RefCounted = self
	if hold == null:
		return
	if _driver != null and not is_done():
		reap_later(tree)
		return
	join()
	release()
	_keepalive = null


func _claim() -> int:
	_mutex.lock()
	var slot := _next
	_next += 1
	var cancelled := _cancelled
	_mutex.unlock()
	if cancelled or slot >= _order.size():
		return -1
	return _order[slot]


func _worker() -> void:
	while true:
		var index := _claim()
		if index < 0:
			return
		_page_work(pages[index])
		_mutex.lock()
		_pages_done += 1
		_mutex.unlock()


func _build_all() -> void:
	var phase_a := Time.get_ticks_usec()
	if _thread_count <= 1:
		_worker()
	else:
		_threads.clear()
		for _index: int in _thread_count:
			var thread := Thread.new()
			thread.start(_worker, Thread.PRIORITY_LOW)
			_threads.append(thread)
		for thread: Thread in _threads:
			thread.wait_to_finish()
		_threads.clear()
	report["phase_a_us"] = Time.get_ticks_usec() - phase_a
	if is_cancelled():
		error = "cancelled"
		report["total_us"] = Time.get_ticks_usec() - _started_us
		_mutex.lock()
		_done = true
		_mutex.unlock()
		return
	var phase_b := Time.get_ticks_usec()
	_finish_map()
	report["phase_b_us"] = Time.get_ticks_usec() - phase_b
	report["build_us"] = Time.get_ticks_usec() - _started_us
	_write_cache()
	report["total_us"] = Time.get_ticks_usec() - _started_us
	_mutex.lock()
	_done = true
	_mutex.unlock()


## On a worker thread.
func _page_work(_page: Dictionary) -> void:
	pass


## On the driver, after every page, in page order.
func _finish_map() -> void:
	pass


## On the driver right after `_finish_map` and its timings, before `total_us`.
func _write_cache() -> void:
	pass


## The lab's _bake_page (sun_edge_capture.gd), with its query object passed in.
func _bake_page(page: Dictionary, query: PhysicsRayQueryParameters3D) -> void:
	var scale := SCALE
	var w: int = page["w"]
	var h: int = page["h"]
	var nw := w * scale
	var nh := h * scale
	var uv: PackedVector2Array = page["uv"]
	var pos: PackedVector3Array = page["pos"]
	var nrm: PackedVector3Array = page["nrm"]
	var triangle_count := uv.size() / 3

	# 1. Which triangle owns each high-res texel centre, and its affine maps.
	var own := PackedInt32Array()
	own.resize(nw * nh)
	var pa := PackedVector3Array()
	var pb := PackedVector3Array()
	var pc := PackedVector3Array()
	var na := PackedVector3Array()
	var nb := PackedVector3Array()
	var nc := PackedVector3Array()
	pa.resize(triangle_count + 1)
	pb.resize(triangle_count + 1)
	pc.resize(triangle_count + 1)
	na.resize(triangle_count + 1)
	nb.resize(triangle_count + 1)
	nc.resize(triangle_count + 1)
	var tolerance := 1e-4
	for triangle: int in triangle_count:
		var base := triangle * 3
		var a := Vector2(uv[base].x * nw, uv[base].y * nh)
		var b := Vector2(uv[base + 1].x * nw, uv[base + 1].y * nh)
		var c := Vector2(uv[base + 2].x * nw, uv[base + 2].y * nh)
		var e1 := b - a
		var e2 := c - a
		var area := e1.x * e2.y - e1.y * e2.x
		if absf(area) < 1e-7:
			continue
		var inverse := 1.0 / area
		var d1: Vector3 = pos[base + 1] - pos[base]
		var d2: Vector3 = pos[base + 2] - pos[base]
		var dpdu: Vector3 = (d1 * e2.y - d2 * e1.y) * inverse
		var dpdv: Vector3 = (d2 * e1.x - d1 * e2.x) * inverse
		pa[triangle + 1] = pos[base] - dpdu * a.x - dpdv * a.y
		pb[triangle + 1] = dpdu
		pc[triangle + 1] = dpdv
		var m1: Vector3 = nrm[base + 1] - nrm[base]
		var m2: Vector3 = nrm[base + 2] - nrm[base]
		var dndu: Vector3 = (m1 * e2.y - m2 * e1.y) * inverse
		var dndv: Vector3 = (m2 * e1.x - m1 * e2.x) * inverse
		na[triangle + 1] = nrm[base] - dndu * a.x - dndv * a.y
		nb[triangle + 1] = dndu
		nc[triangle + 1] = dndv
		var x0 := maxi(0, ceili(minf(a.x, minf(b.x, c.x)) - 0.5))
		var x1 := mini(nw - 1, floori(maxf(a.x, maxf(b.x, c.x)) - 0.5))
		var y0 := maxi(0, ceili(minf(a.y, minf(b.y, c.y)) - 0.5))
		var y1 := mini(nh - 1, floori(maxf(a.y, maxf(b.y, c.y)) - 0.5))
		var dw1 := e2.y * inverse
		var dw2 := -e1.y * inverse
		var owner_id := triangle + 1
		for y: int in range(y0, y1 + 1):
			var fy := float(y) + 0.5 - a.y
			var fx := float(x0) + 0.5 - a.x
			var w1 := (fx * e2.y - fy * e2.x) * inverse
			var w2 := (fy * e1.x - fx * e1.y) * inverse
			var row := y * nw
			for x: int in range(x0, x1 + 1):
				if w1 >= -tolerance and w2 >= -tolerance and w1 + w2 <= 1.0 + tolerance:
					own[row + x] = owner_id
				w1 += dw1
				w2 += dw2

	# 2. One ray per valid texel centre along the sun.
	var hi := PackedByteArray()
	hi.resize(nw * nh)
	var facing := PackedByteArray()
	facing.resize(nw * nh)
	var lo_count := PackedInt32Array()
	lo_count.resize(w * h)
	var lo_pos := PackedVector3Array()
	lo_pos.resize(w * h)
	var lo_nrm := PackedVector3Array()
	lo_nrm.resize(w * h)
	var sun := _sun
	var space := _direct
	var rays := 0
	var valid := 0
	for y: int in nh:
		if y % 64 == 0 and is_cancelled():
			return
		var row := y * nw
		var low_row := (y / scale) * w
		var cy := float(y) + 0.5
		for x: int in nw:
			var owner_id: int = own[row + x]
			if owner_id == 0:
				continue
			valid += 1
			var cx := float(x) + 0.5
			var p: Vector3 = pa[owner_id] + pb[owner_id] * cx + pc[owner_id] * cy
			var n: Vector3 = (na[owner_id] + nb[owner_id] * cx + nc[owner_id] * cy).normalized()
			var low := low_row + x / scale
			lo_count[low] += 1
			lo_pos[low] += p
			lo_nrm[low] += n
			if n.dot(sun) <= 0.0:
				continue
			facing[row + x] = 1
			var from: Vector3 = p + n * BIAS + sun * BIAS
			query.from = from
			query.to = from + sun * reach
			rays += 1
			if space.intersect_ray(query).is_empty():
				hi[row + x] = 255

	# 3. Jittered rays around every change of the one-ray mask.
	var marked := PackedByteArray()
	marked.resize(nw * nh)
	var seeds := PackedInt32Array()
	for y: int in nh:
		var row := y * nw
		for x: int in nw:
			var index := row + x
			if own[index] == 0:
				continue
			var value: int = hi[index]
			if x + 1 < nw and own[index + 1] != 0 and hi[index + 1] != value:
				seeds.append(index)
				seeds.append(index + 1)
			if y + 1 < nh and own[index + nw] != 0 and hi[index + nw] != value:
				seeds.append(index)
				seeds.append(index + nw)
	var reach_texels := maxi(1, scale / 2)
	var refine := PackedInt32Array()
	for seed_index: int in seeds:
		var sx := seed_index % nw
		var sy := seed_index / nw
		for y: int in range(maxi(0, sy - reach_texels), mini(nh, sy + reach_texels + 1)):
			for x: int in range(maxi(0, sx - reach_texels), mini(nw, sx + reach_texels + 1)):
				var index := y * nw + x
				if marked[index] == 0 and facing[index] == 1:
					marked[index] = 1
					refine.append(index)
	var refine_rays := 0
	for index: int in refine:
		if refine_rays % 65536 == 0 and is_cancelled():
			return
		var owner_id: int = own[index]
		var x := index % nw
		var y := index / nw
		var n: Vector3 = (na[owner_id] + nb[owner_id] * (float(x) + 0.5) + nc[owner_id] * (float(y) + 0.5)).normalized()
		var clear := 0
		for sample: int in REFINE_RAYS:
			var offset: Vector2 = _offsets[sample]
			var direction: Vector3 = _directions[sample]
			var p: Vector3 = pa[owner_id] + pb[owner_id] * (float(x) + offset.x) + pc[owner_id] * (float(y) + offset.y)
			var from: Vector3 = p + n * BIAS + direction * BIAS
			query.from = from
			query.to = from + direction * reach
			if space.intersect_ray(query).is_empty():
				clear += 1
		refine_rays += REFINE_RAYS
		hi[index] = roundi(255.0 * float(clear) / float(REFINE_RAYS))

	# 4. Grow the valid texels outward, then box-downsample.
	var filled := PackedByteArray()
	filled.resize(nw * nh)
	for index: int in nw * nh:
		if own[index] != 0:
			filled[index] = 1
	for _pass: int in maxi(1, scale / 2):
		var grown := PackedInt32Array()
		var values := PackedByteArray()
		for y: int in nh:
			var row := y * nw
			for x: int in nw:
				var index := row + x
				if filled[index] == 1:
					continue
				var source := -1
				if x > 0 and filled[index - 1] == 1:
					source = index - 1
				elif x + 1 < nw and filled[index + 1] == 1:
					source = index + 1
				elif y > 0 and filled[index - nw] == 1:
					source = index - nw
				elif y + 1 < nh and filled[index + nw] == 1:
					source = index + nw
				elif x > 0 and y > 0 and filled[index - nw - 1] == 1:
					source = index - nw - 1
				elif x + 1 < nw and y > 0 and filled[index - nw + 1] == 1:
					source = index - nw + 1
				elif x > 0 and y + 1 < nh and filled[index + nw - 1] == 1:
					source = index + nw - 1
				elif x + 1 < nw and y + 1 < nh and filled[index + nw + 1] == 1:
					source = index + nw + 1
				if source >= 0:
					grown.append(index)
					values.append(hi[source])
		for item: int in grown.size():
			hi[grown[item]] = values[item]
			filled[grown[item]] = 1
	var vlo := PackedFloat32Array()
	vlo.resize(w * h)
	var lo_valid := PackedByteArray()
	lo_valid.resize(w * h)
	var lo_filled := PackedByteArray()
	lo_filled.resize(w * h)
	var block := scale * scale
	for ly: int in h:
		for lx: int in w:
			var low := ly * w + lx
			if lo_count[low] > 0:
				lo_valid[low] = 1
				lo_pos[low] = lo_pos[low] / float(lo_count[low])
				lo_nrm[low] = lo_nrm[low].normalized()
			var count := 0
			var sum := 0
			for y: int in range(ly * scale, ly * scale + scale):
				var row := y * nw
				for x: int in range(lx * scale, lx * scale + scale):
					if filled[row + x] == 1:
						count += 1
						sum += hi[row + x]
			if count == 0:
				continue
			lo_filled[low] = 1
			if count < block:
				var mean := roundi(float(sum) / float(count))
				for y: int in range(ly * scale, ly * scale + scale):
					var row := y * nw
					for x: int in range(lx * scale, lx * scale + scale):
						if filled[row + x] == 0:
							hi[row + x] = mean
							sum += mean
			vlo[low] = float(sum) / float(block) / 255.0
	for _pass: int in 2:
		var grown := PackedInt32Array()
		var values := PackedByteArray()
		for ly: int in h:
			for lx: int in w:
				var low := ly * w + lx
				if lo_filled[low] == 1:
					continue
				var count := 0
				var sum := 0.0
				for dy: int in range(-1, 2):
					for dx: int in range(-1, 2):
						var nx := lx + dx
						var ny := ly + dy
						if nx < 0 or ny < 0 or nx >= w or ny >= h or lo_filled[ny * w + nx] == 0:
							continue
						count += 1
						sum += vlo[ny * w + nx]
				if count > 0:
					grown.append(low)
					values.append(roundi(255.0 * sum / float(count)))
		for item: int in grown.size():
			var low: int = grown[item]
			lo_filled[low] = 1
			vlo[low] = float(values[item]) / 255.0
			var lx := low % w
			var ly := low / w
			for y: int in range(ly * scale, ly * scale + scale):
				for x: int in range(lx * scale, lx * scale + scale):
					hi[y * nw + x] = values[item]
	page["hi"] = hi
	page["vlo"] = vlo
	page["lo_valid"] = lo_valid
	page["lo_pos"] = lo_pos
	page["lo_nrm"] = lo_nrm
	page["valid"] = valid
	page["rays"] = rays
	page["refined"] = refine.size()
	page["refine_rays"] = refine_rays
