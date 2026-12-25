## Derive weapon time from command sequence to keep client and server events on the same
## command. At 60 Hz the 16, 17, 17 ms cycle gives exactly one second per 60 commands.
extends RefCounted


## Never below 1.
@warning_ignore("integer_division")
static func ms_for(seq: int, tick_rate: int) -> int:
	var rate: int = maxi(1, tick_rate)
	var from_ms: int = (maxi(0, seq) * 1000) / rate
	var to_ms: int = ((maxi(0, seq) + 1) * 1000) / rate
	return maxi(1, to_ms - from_ms)
