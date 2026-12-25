# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The setup screen's progress rows without their nodes: the download's steps as last polled,
## `{step: {"state", "done", "total"}}`, and the tone each row is drawn in.

const ContentSetupText := preload("res://scripts/domain/content/content_setup_text.gd")

## Each step's share of the main bar: the download is nearly all of the time.
const DOWNLOAD_WEIGHTS := {"download": 0.9, "scan": 0.03, "unpack": 0.07}
const STEP_PENDING := "pending"
const STEP_RUNNING := "running"
const STEP_DONE := "done"
const TONE_RUNNING := "running"
const TONE_FINISHED := "finished"
const TONE_WAITING := "waiting"


static func fresh_steps() -> Dictionary:
	var steps := {}
	for step: String in ContentSetupText.DOWNLOAD_STEPS:
		steps[step] = {"state": STEP_PENDING, "done": 0, "total": -1}
	return steps


static func mark_all_done(steps: Dictionary) -> void:
	for step: String in steps:
		steps[step]["state"] = STEP_DONE


static func note_progress(steps: Dictionary, seen: Dictionary) -> void:
	var current := ContentSetupText.DOWNLOAD_STEPS.find(String(seen.get("phase", "")))
	if current < 0:
		return
	for index: int in ContentSetupText.DOWNLOAD_STEPS.size():
		var row: Dictionary = steps[ContentSetupText.DOWNLOAD_STEPS[index]]
		if index < current:
			row["state"] = STEP_DONE
		elif index == current:
			row["state"] = STEP_RUNNING
			row["done"] = int(seen.get("done", 0))
			row["total"] = int(seen.get("total", -1))
		else:
			row["state"] = STEP_PENDING


## `{"current", "whole", "known", "rows"}`: `whole` is the main bar's 0..1, `known` is false while a
## running step has no total, and `rows` holds each step's state, counts, fraction and tone.
static func download_summary(steps: Dictionary) -> Dictionary:
	var current := ""
	var whole := 0.0
	var known := true
	var rows := {}
	for step: String in ContentSetupText.DOWNLOAD_STEPS:
		var seen: Dictionary = steps.get(step, {"state": STEP_PENDING, "done": 0, "total": -1})
		var weight := float(DOWNLOAD_WEIGHTS[step])
		var step_state := String(seen["state"])
		var total := int(seen["total"])
		var fraction := 0.0
		if step_state == STEP_DONE:
			fraction = 1.0
		elif step_state == STEP_RUNNING:
			current = step
			if total > 0:
				fraction = clampf(float(seen["done"]) / float(total), 0.0, 1.0)
			elif total < 0:
				known = false
		whole += weight * fraction
		var tone := TONE_WAITING
		if step_state == STEP_RUNNING:
			tone = TONE_RUNNING
		elif step_state == STEP_DONE:
			tone = TONE_FINISHED
		rows[step] = {"state": step_state, "done": int(seen["done"]), "total": total, "fraction": fraction,
			"tone": tone, "indeterminate": step_state == STEP_RUNNING and total < 0}
	return {"current": current, "whole": whole, "known": known, "rows": rows}


static func group_tone(busy: bool, done: int, total: int) -> String:
	var tone := TONE_WAITING
	if busy:
		tone = TONE_RUNNING
	elif total > 0 and done >= total:
		tone = TONE_FINISHED
	return tone
