extends RefCounted
## `deformVertexes wave`, the wind the original blows through a shader's own vertices
## (the lake maps' pine branches carry `deformVertexes wave 128 sin .75 .75 .5 .3`).
##
## tr_shade_calc.c RB_CalcDeformVertexes: for a wave with a non-zero frequency, every
## vertex takes `scale = WAVEVALUE(table, base, amplitude, phase + off, frequency)` with
## `off = (x + y + z) * deformationSpread`, and moves by `normal * scale`. Only `sin` is
## ported, and only for a shader whose sole deform is the wave: `RB_DeformTessGeometry`
## applies its deforms in order, and the others (bulge, move, normal, autosprites) are not.

## `tr.sinTable` and friends, tr_local.h FUNCTABLE_SIZE / FUNCTABLE_MASK.
const FUNCTABLE_SIZE := 1024
const FUNCTABLE_MASK := 1023
## The uniform a deforming surface is told the original's `tess.shaderTime` through.
const TIME_UNIFORM := "deform_time"
## The clock of a stage that runs in a match: Godot's `TIME`, until `set_time` poses the
## material at a capture's level time. The same uniform as the wind, so both are posed
## alike, but negative by default where the wind's is 0.
const CLOCK_CODE := "uniform float deform_time = -1.0;\nfloat stage_time() { return deform_time < 0.0 ? TIME : deform_time; }\n"

## Held weakly: a reference capture loads one map after another in the one process and
## nothing else would ever let the old map's materials go.
static var _posed: Array[WeakRef] = []


## The wave `name`'s surfaces are deformed by, or null when this file does not account
## for the shader's deforms and the caller should leave its geometry alone.
static func wave_for(resolver: RefCounted, name: String) -> Variant:
	if not resolver.has_method("deforms_for"):
		return null
	var deforms: Array = resolver.call("deforms_for", name) as Array
	if deforms.size() != 1:
		return null
	return wave_from(deforms[0] as Dictionary)


## One `deformVertexes` line read the way tr_shader.c ParseDeform reads it: a zero `div`
## only warns and spreads by 100. An unparseable wave, or any function but `sin`, is null.
static func wave_from(deform: Dictionary) -> Variant:
	if str(deform.get("mode", "")).to_lower() != "wave":
		return null
	var values: Array = deform.get("values", [])
	if values.size() < 6:
		return null
	var division := float(values[0])
	if str(values[1]).to_lower() != "sin":
		return null
	return {
		"spread": (1.0 / division) if division != 0.0 else 100.0,
		"base": float(values[2]),
		"amplitude": float(values[3]),
		"phase": float(values[4]),
		"frequency": float(values[5]),
	}


## `tr.sinTable[index]` as tr_init.c R_InitFuncTable fills it: a turn over
## `FUNCTABLE_SIZE - 1` steps, so entry 1023 is a full 360 degrees. The stretch is kept:
## over minutes a wave drifts against a clean sine by a whole step.
static func sin_table(index: int) -> float:
	return sin(deg_to_rad(float(index) * 360.0 / float(FUNCTABLE_SIZE - 1)))


## How far along its normal one vertex moves, in source units. `source_position` is in the
## original's own coordinates (`tess.xyz`); `time_seconds` is `tess.shaderTime`, the frame's
## `cg.time` in seconds with no offset. The index truncates toward zero and wraps, as
## `myftol` and FUNCTABLE_MASK do.
static func scale_at(wave: Dictionary, source_position: Vector3, time_seconds: float) -> float:
	var spread := (source_position.x + source_position.y + source_position.z) * float(wave["spread"])
	var turns := float(wave["phase"]) + spread + time_seconds * float(wave["frequency"])
	var index := int(turns * float(FUNCTABLE_SIZE)) & FUNCTABLE_MASK
	return float(wave["base"]) + sin_table(index) * float(wave["amplitude"])


## The `vertex()` the generated surface shader deforms with. `unit_scale` is source units
## per Godot unit: the spread is measured in the original's coordinates (`tech3_to_gd` is
## `(-x, z, y) / unit_scale`). GLSL's `int()` truncates toward zero and its `&` is two's
## complement, so the index is `myftol(...) & FUNCTABLE_MASK` exactly.
static func vertex_code(wave: Dictionary, unit_scale: float) -> String:
	var code := "uniform float %s = 0.0;\n" % TIME_UNIFORM
	code += "void vertex(){"
	code += "vec3 q=vec3(-VERTEX.x,VERTEX.z,VERTEX.y)*%s;" % _number(unit_scale)
	code += "float off=(q.x+q.y+q.z)*%s;" % _number(float(wave["spread"]))
	code += "int i=int((%s+off+%s*%s)*%.1f)&%d;" % [
		_number(float(wave["phase"])), TIME_UNIFORM, _number(float(wave["frequency"])),
		float(FUNCTABLE_SIZE), FUNCTABLE_MASK]
	code += "float s=%s+sin(radians(float(i)*%s))*%s;" % [
		_number(float(wave["base"])), _number(360.0 / float(FUNCTABLE_SIZE - 1)),
		_number(float(wave["amplitude"]))]
	code += "VERTEX+=NORMAL*(s/%s);" % _number(unit_scale)
	code += "}"
	return code


## For a material built with `vertex_code` or `CLOCK_CODE`.
static func remember(material: ShaderMaterial) -> void:
	_posed.append(weakref(material))


## Poses every remembered material at a capture's `cg.time`. Returns how many were
## posed; freed ones are dropped.
static func set_time(time_seconds: float) -> int:
	var live: Array[WeakRef] = []
	for reference: WeakRef in _posed:
		var material := reference.get_ref() as ShaderMaterial
		if material == null:
			continue
		material.set_shader_parameter(TIME_UNIFORM, time_seconds)
		live.append(reference)
	_posed = live
	return live.size()


## `str()` can produce `1e-05`, which a shader will not compile, and a bare integer needs
## its point to stay a float literal.
static func _number(value: float) -> String:
	var text := String.num(value, 9)
	return text if "." in text else text + ".0"
