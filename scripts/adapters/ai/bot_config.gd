extends RefCounted
## Authored difficulty overrides; the domain presets work without this file read.

const Difficulty = preload("res://scripts/domain/ai/bot_difficulty.gd")

const TIMER_KEYS: Array[String] = ["reaction_ms", "aim_time_ms", "shot_interval_ms"]
const RATE_KEYS: Array[String] = ["yaw_rate", "pitch_rate"]
const ALLOWED_KEYS: Array[String] = ["reaction_ms", "aim_time_ms", "shot_interval_ms", "yaw_rate", "pitch_rate", "aim_error"]

var errors: Array[String] = []

func load_profile(id: String, path: String = "res://config/bots.cfg") -> RefCounted:
	errors.clear()
	var profile: RefCounted = Difficulty.preset(id)
	if profile == null:
		errors.append("Unknown bot difficulty profile '%s'." % id)
		return null
	if not FileAccess.file_exists(path):
		# No diagnostic: the file is optional.
		return profile
	var config := ConfigFile.new()
	var load_error: Error = config.load(path)
	if load_error != OK:
		errors.append("Could not load bot configuration '%s' (%s); using built-in defaults." % [path, error_string(load_error)])
		return profile
	for section: String in config.get_sections():
		if not Difficulty.IDS.has(section):
			errors.append("Unknown bot configuration section '[%s]' ignored." % section)
			continue
		for key: String in config.get_section_keys(section):
			if not ALLOWED_KEYS.has(key):
				errors.append("Unknown bot configuration key '%s' in [%s] ignored." % [key, section])
				continue
			var value: Variant = config.get_value(section, key)
			if section == id:
				_apply_value(profile, key, value, section)
			else:
				_validate_value(key, value, section)
	return profile

func _apply_value(profile: RefCounted, key: String, value: Variant, section: String) -> void:
	var expected := _expected_value(key, value)
	if not expected.is_empty():
		_invalid(section, key, expected)
		return
	if TIMER_KEYS.has(key):
		profile.set(key, int(value))
		return
	if RATE_KEYS.has(key):
		profile.set(key, float(value))
		return
	if key == "aim_error":
		profile.aim_error = float(value)

func _validate_value(key: String, value: Variant, section: String) -> void:
	var expected := _expected_value(key, value)
	if not expected.is_empty():
		_invalid(section, key, expected)

func _expected_value(key: String, value: Variant) -> String:
	if TIMER_KEYS.has(key):
		return "" if typeof(value) == TYPE_INT and int(value) >= 0 and int(value) <= 10000 else "an integer from 0 to 10000 milliseconds"
	if RATE_KEYS.has(key):
		return "" if _is_finite_number(value) and float(value) >= 0.05 and float(value) <= 10.0 else "a finite number from 0.05 to 10"
	return "" if _is_finite_number(value) and float(value) >= 0.0 and float(value) <= 0.5 else "a finite number from 0 to 0.5 radians"

func _is_finite_number(value: Variant) -> bool:
	var value_type: int = typeof(value)
	return (value_type == TYPE_INT or value_type == TYPE_FLOAT) and is_finite(float(value))

func _invalid(section: String, key: String, expected: String) -> void:
	errors.append("Invalid bot configuration '%s' in [%s]; expected %s. Built-in value retained." % [key, section, expected])
