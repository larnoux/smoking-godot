extends RefCounted
## Key names to key codes and back, the one place the platform is asked what a key is called:
## the engine's keyboard table, which the domain takes as callables. `""` and an unknown name
## are both `KEY_NONE` (0), as `OS.find_keycode_from_string` answers.


static func find_keycode(key_name: String) -> Key:
	return OS.find_keycode_from_string(key_name)


static func keycode_name(code: Key) -> String:
	return OS.get_keycode_string(code)


## An empty bind is dealt with before this is asked.
static func is_known_key_name(key_name: String) -> bool:
	return OS.find_keycode_from_string(key_name) != 0
