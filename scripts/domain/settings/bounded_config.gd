# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Lays a `[default, minimum, maximum]` declaration onto the object that declared it. An
## out-of-bounds value is reported and replaced by the default; a missing key or file is not
## an error.

## A declaration's optional fourth element; a key with none is a float.
const TYPES: Array[String] = ["float", "int", "bool"]


## Sets the same-named property on `into`; returns the rejections in declaration order.
static func apply(file: ConfigFile, section: String, bounds: Dictionary,
		into: Object) -> Array[String]:
	var rejected: Array[String] = []
	if file == null or into == null:
		return rejected
	for key: Variant in bounds:
		var name := str(key)
		var declared: Array = bounds[key]
		into.set(name, _value(file, section, name, declared, rejected))
	return rejected


## Keys naming a property `into` lacks: `Object.set` on one drops the value silently.
static func undeclared(bounds: Dictionary, into: Object) -> Array[String]:
	var missing: Array[String] = []
	if into == null:
		return missing
	var known := {}
	for property: Dictionary in into.get_property_list():
		known[str(property["name"])] = true
	for key: Variant in bounds:
		if not known.has(str(key)):
			missing.append(str(key))
	return missing


static func type_of(declared: Array) -> String:
	if declared.size() < 4:
		return "float"
	var named := str(declared[3])
	return named if TYPES.has(named) else "float"


static func _value(file: ConfigFile, section: String, key: String, declared: Array,
		rejected: Array[String]) -> Variant:
	var fallback: float = float(declared[0])
	var kind := type_of(declared)
	var value: Variant = file.get_value(section, key, fallback)
	if not (value is int or value is float or value is bool):
		rejected.append("%s is not a number; using %s" % [key, _shown(fallback, kind)])
		return _as(fallback, kind)
	# A `bool` key may say `true` or `1`: the table shows 1.0.
	var number: float = 1.0 if (value is bool and bool(value)) else (
		0.0 if value is bool else float(value))
	if not is_finite(number) or number < float(declared[1]) or number > float(declared[2]):
		rejected.append("%s is outside %s..%s; using %s"
			% [key, declared[1], declared[2], _shown(fallback, kind)])
		return _as(fallback, kind)
	return _as(number, kind)


static func _as(number: float, kind: String) -> Variant:
	match kind:
		"bool":
			return number > 0.5
		"int":
			return int(round(number))
		_:
			return number


static func _shown(number: float, kind: String) -> String:
	return str(_as(number, kind))
