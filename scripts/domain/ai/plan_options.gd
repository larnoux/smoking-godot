extends RefCounted
## The session option `bot_plans`: whether bots draw plans where the mode has a table.

const DEFAULT_ENABLED: bool = true


## "" when the value is usable; the session's `configure` returns it as is.
static func config_error(value: Variant) -> String:
	if not value is bool:
		return "invalid_bot_plans"
	return ""
