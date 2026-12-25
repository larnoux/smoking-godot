# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed underwater view: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/cgame/cg_view.c:668-669, 741-765.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later.
extends RefCounted
## The original's whole underwater effect: `CG_CalcFovs` adds a one-degree 0.4 Hz sine to
## the horizontal fov and subtracts it from the vertical while the eye is in a liquid; no
## tint or fog. Godot has one `fov`, so only one of the two terms is reproduced.

const WAVE_AMPLITUDE: float = 1.0
const WAVE_FREQUENCY: float = 0.4


static func fov_offset(elapsed_ms: int, eye_submerged: bool) -> float:
	if not eye_submerged:
		return 0.0
	var phase := float(elapsed_ms) / 1000.0 * WAVE_FREQUENCY * PI * 2.0
	return WAVE_AMPLITUDE * sin(phase)


## A vertical `fov` takes the source's negative term, a KEEP_WIDTH camera the positive.
static func apply(camera: Camera3D, base_fov: float, elapsed_ms: int, eye_submerged: bool) -> void:
	if camera == null:
		return
	var offset := fov_offset(elapsed_ms, eye_submerged)
	if camera.keep_aspect == Camera3D.KEEP_WIDTH:
		camera.fov = base_fov + offset
	else:
		camera.fov = base_fov - offset
