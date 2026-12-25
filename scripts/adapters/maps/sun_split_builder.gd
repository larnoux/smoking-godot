extends "res://scripts/adapters/maps/sun/sun_trace_job.gd"
## The "live sun shadows" data for one map: the baked lightmap split into the sun's full
## contribution T, fitted per channel from texel pairs across sun edges, and a two-sided
## static sun visibility V2. The live pass draws `L - T * max(0, V2 - S_live)`. A map whose
## fit is weak keeps the original lighting. Off by default.

const _SplitCache = preload("res://scripts/adapters/maps/sun_split_cache.gd")

const PAIR_DV := 0.5
const PAIR_NORMAL := 0.98
const PAIR_DISTANCE := 1.2
## The verdict's thresholds: below any of them the map is "weak_sun".
const LIVE_EXPLAINED := 0.5
const LIVE_PAIRS := 200
const LIVE_T_MAX := 32.0

## When set, with `split_cache_header` holding the cache's key and inputs, the driver
## writes the result there after the fit, "weak_sun" included.
var split_cache_path := ""
var split_cache_header: Dictionary = {}

var _result: Dictionary = {}


## Every triangle appended again with reverse winding.
static func two_sided_faces(one_sided: PackedVector3Array) -> PackedVector3Array:
	var out: PackedVector3Array = one_sided.duplicate()
	for start: int in range(0, one_sided.size() - 2, 3):
		out.append(one_sided[start])
		out.append(one_sided[start + 2])
		out.append(one_sided[start + 1])
	return out


## The cache inputs for a build of `gathered` (from `gather`, with or without faces) under `sun`
## ({degrees, elevation, deviance}) and `ray_reach`, for sun_split_cache.gd's key_for.
static func cache_inputs(bsp_sha256: String, sun: Dictionary, ray_reach: float, gathered: Dictionary) -> Dictionary:
	return {"trace_algorithm": ALGORITHM_VERSION, "bsp_sha256": bsp_sha256, "degrees": float(sun["degrees"]),
		"elevation": float(sun["elevation"]), "deviance": float(sun["deviance"]), "reach": ray_reach,
		"geometry_digest": geometry_digest(gathered)}


func configure(gathered: Dictionary, sun: Dictionary, ray_reach: float) -> void:
	super.configure(gathered, sun, ray_reach)
	faces = two_sided_faces(gathered["faces"] as PackedVector3Array)


## {} until done, and after an error.
func result() -> Dictionary:
	if not is_done() or not error.is_empty():
		return {}
	return _result


func _page_work(page: Dictionary) -> void:
	var query := _new_query()
	var t0 := Time.get_ticks_usec()
	_bake_page(page, query)
	if is_cancelled():
		return
	var t1 := Time.get_ticks_usec()
	_pair_page(page)
	page["bake_us"] = t1 - t0
	page["pairs_us"] = Time.get_ticks_usec() - t1


## Leaves on the page: "ns" (N.S per texel, 0 where invalid), "coverage", "fit_pairs"
## (texel index pairs), "fit_x" (NS_pair * dV), "fit_d" (dL per channel, lit minus
## shaded), "ns_max" and the rejection counters.
func _pair_page(page: Dictionary) -> void:
	var w: int = page["w"]
	var h: int = page["h"]
	var light: PackedByteArray = page["light"]
	var valid: PackedByteArray = page["lo_valid"]
	var pos: PackedVector3Array = page["lo_pos"]
	var nrm: PackedVector3Array = page["lo_nrm"]
	var v: PackedFloat32Array = page["vlo"]
	var s := _sun
	var ns := PackedFloat32Array()
	ns.resize(w * h)
	var clip := PackedByteArray()
	clip.resize(w * h)
	var ns_max := 0.0
	for y: int in h:
		for x: int in w:
			var index := y * w + x
			if light[index * 3] == 255 or light[index * 3 + 1] == 255 or light[index * 3 + 2] == 255:
				clip[index] = 1
			if valid[index] == 0:
				continue
			var n: Vector3 = nrm[index]
			ns[index] = n.dot(s)
			if ns[index] > 0.0:
				ns_max = maxf(ns_max, ns[index])
	# The page's texel size: the median distance of 4-adjacent valid same-plane pairs.
	var distances := PackedFloat32Array()
	for y: int in h:
		for x: int in w:
			var index := y * w + x
			if valid[index] == 0:
				continue
			if x + 1 < w and valid[index + 1] == 1 and nrm[index].dot(nrm[index + 1]) >= PAIR_NORMAL:
				distances.append(pos[index].distance_to(pos[index + 1]))
			if y + 1 < h and valid[index + w] == 1 and nrm[index].dot(nrm[index + w]) >= PAIR_NORMAL:
				distances.append(pos[index].distance_to(pos[index + w]))
	var texel_world := 0.0
	if not distances.is_empty():
		distances.sort()
		texel_world = distances[distances.size() >> 1]
	var limit := PAIR_DISTANCE * texel_world
	var coverage := coverage_of(page)
	var full_cover := SCALE * SCALE
	var candidates := 0
	var rejected_clip := 0
	var rejected_normal := 0
	var rejected_distance := 0
	var rejected_partial := 0
	var geometric := 0
	var fit_pairs := PackedInt32Array()
	var fit_x := PackedFloat64Array()
	var fit_d := PackedFloat64Array()
	for y: int in h:
		for x: int in w:
			var index := y * w + x
			if valid[index] == 0:
				continue
			for step: int in 2:
				var other := index + 1 if step == 0 else index + w
				if step == 0 and x + 1 >= w:
					continue
				if step == 1 and y + 1 >= h:
					continue
				if valid[other] == 0:
					continue
				candidates += 1
				if clip[index] == 1 or clip[other] == 1:
					rejected_clip += 1
					continue
				if nrm[index].dot(nrm[other]) < PAIR_NORMAL:
					rejected_normal += 1
					continue
				if pos[index].distance_to(pos[other]) > limit:
					rejected_distance += 1
					continue
				if coverage[index] < full_cover or coverage[other] < full_cover:
					rejected_partial += 1
					continue
				geometric += 1
				# The lab's _fit selection, on this pair.
				var na: float = ns[index]
				var nb: float = ns[other]
				if na <= 0.0 or nb <= 0.0:
					continue
				var dv: float = v[index] - v[other]
				if absf(dv) < PAIR_DV:
					continue
				var lit := index
				var shade := other
				if dv < 0.0:
					lit = other
					shade = index
					dv = -dv
				fit_pairs.append(index)
				fit_pairs.append(other)
				fit_x.append(0.5 * (na + nb) * dv)
				for c: int in 3:
					fit_d.append(float(light[lit * 3 + c]) - float(light[shade * 3 + c]))
	page["ns"] = ns
	page["ns_max"] = ns_max
	page["coverage"] = coverage
	page["texel_world"] = texel_world
	page["fit_pairs"] = fit_pairs
	page["fit_x"] = fit_x
	page["fit_d"] = fit_d
	page["pair_counts"] = {"candidates": candidates, "rejected_clip": rejected_clip, "rejected_normal": rejected_normal,
		"rejected_distance": rejected_distance, "rejected_partial": rejected_partial, "geometric": geometric}


## Per texel, how many of its SCALE x SCALE sub-samples a lightmapped triangle owns, by
## `_bake_page`'s rasterisation (same centres, same tolerance). Below 16 is a chart border.
static func coverage_of(page: Dictionary) -> PackedByteArray:
	var scale := SCALE
	var w: int = page["w"]
	var h: int = page["h"]
	var nw := w * scale
	var nh := h * scale
	var uv: PackedVector2Array = page["uv"]
	var owned := PackedByteArray()
	owned.resize(nw * nh)
	var tolerance := 1e-4
	for triangle: int in floori(uv.size() / 3.0):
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
		var x0 := maxi(0, ceili(minf(a.x, minf(b.x, c.x)) - 0.5))
		var x1 := mini(nw - 1, floori(maxf(a.x, maxf(b.x, c.x)) - 0.5))
		var y0 := maxi(0, ceili(minf(a.y, minf(b.y, c.y)) - 0.5))
		var y1 := mini(nh - 1, floori(maxf(a.y, maxf(b.y, c.y)) - 0.5))
		var dw1 := e2.y * inverse
		var dw2 := -e1.y * inverse
		for y: int in range(y0, y1 + 1):
			var fy := float(y) + 0.5 - a.y
			var fx := float(x0) + 0.5 - a.x
			var w1 := (fx * e2.y - fy * e2.x) * inverse
			var w2 := (fy * e1.x - fx * e1.y) * inverse
			var row := y * nw
			for x: int in range(x0, x1 + 1):
				if w1 >= -tolerance and w2 >= -tolerance and w1 + w2 <= 1.0 + tolerance:
					owned[row + x] = 1
				w1 += dw1
				w2 += dw2
	var counts := PackedByteArray()
	counts.resize(w * h)
	for y: int in nh:
		var low_row := (y / scale) * w
		for x: int in nw:
			if owned[y * nw + x] == 1:
				counts[low_row + x / scale] += 1
	return counts


## Map-wide, in page order: the fit, the verdict, T and the product, then the cache.
## Checks the cancel flag once per page in every pass.
func _finish_map() -> void:
	var fit_started := Time.get_ticks_usec()
	var sxy := PackedFloat64Array([0.0, 0.0, 0.0])
	var sxx := PackedFloat64Array([0.0, 0.0, 0.0])
	var sse_before := 0.0
	var count := 0
	var totals := {"candidates": 0, "rejected_clip": 0, "rejected_normal": 0, "rejected_distance": 0, "rejected_partial": 0, "geometric": 0}
	var rays := 0
	var refine_rays := 0
	for page: Dictionary in pages:
		if is_cancelled():
			_cancel_out()
			return
		var xs: PackedFloat64Array = page["fit_x"]
		var ds: PackedFloat64Array = page["fit_d"]
		for p: int in xs.size():
			for c: int in 3:
				var x: float = xs[p]
				var d: float = ds[p * 3 + c]
				sxy[c] += d * x
				sxx[c] += x * x
				sse_before += d * d
		count += xs.size()
		var counts: Dictionary = page["pair_counts"]
		for key: Variant in counts.keys():
			totals[key] = int(totals[key]) + int(counts[key])
		rays += int(page["rays"])
		refine_rays += int(page["refine_rays"])
	var k_rgb: Array = []
	for c: int in 3:
		k_rgb.append(sxy[c] / sxx[c] if sxx[c] > 0.0 else 0.0)
	var sse_after := 0.0
	var max_t := 0.0
	for page: Dictionary in pages:
		if is_cancelled():
			_cancel_out()
			return
		var xs: PackedFloat64Array = page["fit_x"]
		var ds: PackedFloat64Array = page["fit_d"]
		for p: int in xs.size():
			for c: int in 3:
				var residual: float = ds[p * 3 + c] - float(k_rgb[c]) * xs[p]
				sse_after += residual * residual
		var ns_max: float = page["ns_max"]
		if ns_max > 0.0:
			for c: int in 3:
				max_t = maxf(max_t, float(k_rgb[c]) * ns_max)
	var explained := 1.0 - sse_after / sse_before if sse_before > 0.0 else 0.0
	var t_scale := maxf(1.0, max_t / 255.0)
	var verdict := "live"
	if explained < LIVE_EXPLAINED or count < LIVE_PAIRS or max_t < LIVE_T_MAX:
		verdict = "weak_sun"
	var out_pages: Array[Dictionary] = []
	var t_clamped := 0
	if verdict == "live":
		for page: Dictionary in pages:
			if is_cancelled():
				_cancel_out()
				return
			var w: int = page["w"]
			var h: int = page["h"]
			var ns: PackedFloat32Array = page["ns"]
			var valid: PackedByteArray = page["lo_valid"]
			var t_bytes := PackedByteArray()
			t_bytes.resize(w * h * 3)
			for index: int in w * h:
				if valid[index] == 0 or ns[index] <= 0.0:
					continue
				for c: int in 3:
					var t: float = float(k_rgb[c]) * ns[index]
					var t_level := roundi(t / t_scale)
					if t_level > 255:
						t_clamped += 1
					t_bytes[index * 3 + c] = clampi(t_level, 0, 255)
			out_pages.append({"key": page["key"], "w": w, "h": h, "t": t_bytes, "v2": page["hi"]})
	product.clear()
	product.assign(out_pages)
	_result = {"verdict": verdict, "k_rgb": k_rgb, "explained": explained, "pairs": count, "t_scale": t_scale, "pages": out_pages}
	lines.append("SPLIT verdict=%s k_rgb=(%.4f, %.4f, %.4f) explained=%.4f pairs=%d t_max=%.3f t_scale=%.4f t_clamped=%d pages=%d" % [
		verdict, float(k_rgb[0]), float(k_rgb[1]), float(k_rgb[2]), explained, count, max_t, t_scale, t_clamped, pages.size()])
	lines.append("PAIRS candidates=%d rejected_clip=%d rejected_normal=%d rejected_distance=%d rejected_partial=%d geometric=%d fitted=%d" % [
		int(totals["candidates"]), int(totals["rejected_clip"]), int(totals["rejected_normal"]), int(totals["rejected_distance"]),
		int(totals["rejected_partial"]), int(totals["geometric"]), count])
	report["fit_us"] = Time.get_ticks_usec() - fit_started
	report["pair_counts"] = totals
	report["rays"] = rays
	report["refine_rays"] = refine_rays
	report["t_max"] = max_t
	report["t_clamped"] = t_clamped
	_drop_bake_fields()
	if not split_cache_path.is_empty():
		var cache_started := Time.get_ticks_usec()
		var written: Dictionary = _SplitCache.write(split_cache_path, split_cache_header, _result)
		report["cache_write_us"] = Time.get_ticks_usec() - cache_started
		report["cache_bytes"] = int(written.get("bytes", 0))
		if not bool(written.get("ok", false)):
			report["cache_error"] = str(written.get("error", ""))


func _cancel_out() -> void:
	error = "cancelled"
	product.clear()
	_result = {}
	_drop_bake_fields()


## The bake and pair fields are of no use after the product (v2 keeps its own reference to "hi").
func _drop_bake_fields() -> void:
	for page: Dictionary in pages:
		for field: String in ["hi", "vlo", "lo_valid", "lo_pos", "lo_nrm", "ns", "coverage", "fit_pairs", "fit_x", "fit_d"]:
			page.erase(field)
