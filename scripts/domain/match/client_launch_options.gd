# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What a network client's own command line asks of it, by the client's member names.

const LaunchArguments = preload("res://scripts/domain/launch/launch_arguments.gd")


## Only those the arguments name. The client's rules are not the server's: numbers are read
## leniently and clamped, never refused. A home scene that is not a project scene is ignored,
## so a stray argument cannot send the player outside the game.
static func from_arguments(arguments: PackedStringArray) -> Dictionary:
	var line: LaunchArguments = LaunchArguments.new(arguments)
	var options: Dictionary = {}
	for text_option: Array in [["--address", "address"], ["--name", "player_name"], ["--bot-difficulty", "bot_difficulty"],
			["--net-preset", "net_preset"], ["--report", "report_path"]]:
		if line.has_value(text_option[0]):
			options[text_option[1]] = line.value(text_option[0])
	for switch_off: Array in [["--no-predict", "predict"], ["--no-predict-weapon", "predict_weapon"],
			["--no-predict-aim", "predict_aim"], ["--no-predict-switch", "predict_weapon_switch"],
			["--no-door-prediction", "predict_door_press"], ["--fixed-view-delay", "adaptive_view_delay"]]:
		if line.has_flag(switch_off[0]):
			options[switch_off[1]] = false
	for switch_on: Array in [["--fullscreen", "fullscreen"], ["--diagnose", "diagnose"], ["--shot-debug", "shot_debug"],
			["--prediction-debug", "prediction_debug"], ["--drive", "drive"], ["--bot", "bot"]]:
		if line.has_flag(switch_on[0]):
			options[switch_on[1]] = true
	for whole_option: Array in [["--watch", "watch_slot"], ["--bot-seed", "bot_seed"], ["--net-seed", "net_seed"]]:
		if line.has_value(whole_option[0]):
			options[whole_option[1]] = line.int_value(whole_option[0])
	if line.has_value("--port"):
		options["port"] = clampi(line.int_value("--port"), 1, 65535)
	if line.has_value("--bot-view-cone"):
		options["bot_view_cone_degrees"] = line.float_value("--bot-view-cone")
	if line.has_value("--latency-ms"):
		options["net_latency_ms"] = maxf(0.0, line.float_value("--latency-ms"))
	if line.has_value("--jitter-ms"):
		options["net_jitter_ms"] = maxf(0.0, line.float_value("--jitter-ms"))
	if line.has_value("--loss"):
		options["net_loss_percent"] = clampf(line.float_value("--loss"), 0.0, 100.0)
	for wanted_home: String in line.values("--home-scene"):
		if wanted_home.begins_with("res://") and wanted_home.ends_with(".tscn"):
			options["home_scene"] = wanted_home
	if line.has_value("--map") or line.has_value("--fixture"):
		options["expected_map"] = line.value_of_any(PackedStringArray(["--map", "--fixture"]))
	return options
