# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, commit 633725a6276cf2ab1be878d37fde0c953e79668a:
# game/g_active.c:2077-2095 (ClientEndFrame, smooth clients #1) and game/g_unlagged.c:440-702
# (G_PredictPlayerClipVelocity to G_PredictPlayerMove), based on Unlagged 2.01 code by Neil "haste" Toronto.
# Copyright (C) 1999-2005 Id Software, Inc.; 2005-2010 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
## Where the others are shown a player whose commands are late: carried on along his velocity, sliding and
## stepping, without gravity as in the source. Only the answer moves, never the body.
extends RefCounted

const SourcePmove = preload("res://scripts/domain/movement/source_pmove.gd")

## The source's two frames at sv_fps 20; past it the player stands at the last guess.
const MAX_GUESS_MS: int = 100
const METRES_PER_UNIT: float = 1.0 / 32.0
## g_unlagged.c's own, not the movement's step of 22.
const STEP_HEIGHT: float = 18.0 * METRES_PER_UNIT
const OVERCLIP: float = 1.001
const MAX_BUMPS: int = 4
const MAX_CLIP_PLANES: int = 5
const ENTERS_PLANE: float = 0.1 * METRES_PER_UNIT

var counters: Dictionary = {"guesses": 0, "usec": 0}

var _tick_rate: int
var _contact := KinematicCollision3D.new()


func _init(tick_rate: int) -> void:
	_tick_rate = tick_rate


func max_ticks() -> int:
	@warning_ignore("integer_division")
	return MAX_GUESS_MS * _tick_rate / 1000


## `sources`: body id -> the remote player's command provider. Answers body id -> guessed place, late ones only.
func places(session: Node3D, sources: Dictionary) -> Dictionary:
	var result: Dictionary = {}
	for id: String in sources:
		var ticks: int = mini(int(sources[id].starved_ticks()), max_ticks())
		if ticks <= 0 or not _may_guess(session, id):
			continue
		var began: int = Time.get_ticks_usec()
		result[id] = advance(session.actors[id], float(ticks) / float(_tick_rate))
		counters.guesses += 1
		counters.usec += Time.get_ticks_usec() - began
	return result


## A mounted gunner is held by position and has no velocity.
func _may_guess(session: Node3D, id: String) -> bool:
	if session.match_state.phase != "playing" or session.vacant.has(id) or session.dormant.has(id) \
			or not bool(session.match_state.alive.get(id, false)):
		return false
	if (session.actors[id] as CharacterBody3D).velocity.is_zero_approx():
		return false
	if session._round_rules != null and session._round_rules.is_frozen(session.match_state.elapsed_ms, true):
		return false
	return not session._duel_intro_frozen(id)


## G_PredictPlayerStepSlideMove. Always from where the body really is, so guesses never add up.
func advance(actor: CharacterBody3D, seconds: float) -> Vector3:
	var start: Vector3 = actor.global_position
	var slid: Array = _slide(actor, start, seconds)
	if not bool(slid[1]):
		return slid[0]
	var lift: float = maxf(0.0, _sweep(actor, start, Vector3.UP * STEP_HEIGHT).y)
	if lift <= 0.0:
		return slid[0]
	var raised: Vector3 = _slide(actor, start + Vector3.UP * lift, seconds)[0]
	return raised + _sweep(actor, raised, Vector3.DOWN * lift)


## G_PredictPlayerSlideMove: [where it ends, whether anything was met].
func _slide(actor: CharacterBody3D, from: Vector3, seconds: float) -> Array:
	var velocity: Vector3 = actor.velocity
	var place: Vector3 = from
	var time_left: float = seconds
	var planes: Array[Vector3] = []
	for bump: int in MAX_BUMPS:
		var motion: Vector3 = velocity * time_left
		if motion.is_zero_approx():
			return [place, bump != 0]
		var travel: Vector3 = _sweep(actor, place, motion)
		place += travel
		if travel == motion:
			return [place, bump != 0]
		time_left -= time_left * clampf(travel.dot(motion) / motion.length_squared(), 0.0, 1.0)
		if planes.size() >= MAX_CLIP_PLANES:
			return [place, true]
		var normal: Vector3 = _contact.get_normal()
		var met_before: bool = planes.any(func(plane: Vector3) -> bool: return normal.dot(plane) > 0.99)
		if met_before:
			velocity += normal * METRES_PER_UNIT
			continue
		planes.append(normal)
		velocity = _clip_to_planes(velocity, planes)
		if velocity == Vector3.ZERO:
			return [place, true]
	return [place, true]


static func _clip_to_planes(velocity: Vector3, planes: Array[Vector3]) -> Vector3:
	for i: int in planes.size():
		if velocity.dot(planes[i]) >= ENTERS_PLANE:
			continue
		var clipped: Vector3 = SourcePmove.clip_velocity(velocity, planes[i], OVERCLIP)
		for j: int in planes.size():
			if j == i or clipped.dot(planes[j]) >= ENTERS_PLANE:
				continue
			clipped = SourcePmove.clip_velocity(clipped, planes[j], OVERCLIP)
			if clipped.dot(planes[i]) >= 0.0:
				continue
			var crease: Vector3 = planes[i].cross(planes[j]).normalized()
			clipped = crease * crease.dot(velocity)
			for k: int in planes.size():
				if k != i and k != j and clipped.dot(planes[k]) < ENTERS_PLANE:
					return Vector3.ZERO
		return clipped
	return velocity


## How far the body's own box gets along `motion`; exactly `motion` when nothing is met.
func _sweep(actor: CharacterBody3D, from: Vector3, motion: Vector3) -> Vector3:
	if not actor.test_move(Transform3D(actor.global_basis, from), motion, _contact, actor.safe_margin):
		return motion
	return _contact.get_travel()
