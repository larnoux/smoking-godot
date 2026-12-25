# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The original's Z-up source units against the port's Y-up metres: the swap (-x, z, y) is its
## own inverse, so both directions differ only in the scale.
## Bit-exact by contract: `to_port` divides and `to_source` multiplies, because `v / 32.0` and
## `v * (1.0 / 32.0)` differ and movement replays, baked spawn pools and prediction compare bits.
## The `.map` brush readers, culler frustum planes and item box roll use
## their own swaps and do not call here.


static func to_port(source: Vector3, units_per_metre: float) -> Vector3:
	return Vector3(-source.x, source.z, source.y) / units_per_metre


static func to_source(point: Vector3, units_per_metre: float) -> Vector3:
	return Vector3(-point.x, point.z, point.y) * units_per_metre


## Also for any unscaled vector.
static func to_port_direction(source: Vector3) -> Vector3:
	return Vector3(-source.x, source.z, source.y)


static func to_source_direction(point: Vector3) -> Vector3:
	return Vector3(-point.x, point.z, point.y)
