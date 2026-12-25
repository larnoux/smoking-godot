@abstract
extends RefCounted
## Each state must supply loaded, reserve, reloading, cooldown_ms and shots_fired.
## Declaring them on the contract would prevent state-specific defaults.


## One command: `elapsed_ms` of the gun's clocks, then the buttons as held. Events in order.
@abstract func step(elapsed_ms: int, primary: bool, alternate: bool, reload_held: bool) -> Array[Dictionary]


## Full load, catalogue reserve, nothing running, no button latched.
@abstract func reset() -> void


## 0 to 1 through the current reload phase; 0 when not reloading.
@abstract func get_reload_progress() -> float


## "" when not reloading or when the reload has no phases.
func get_reload_phase() -> String:
	return ""


## Moves no cartridge; ammunition, shots, latches and scope stay. Nothing when not reloading.
@abstract func cancel_reload() -> void


## Switching away mid-reload cancels it rather than locking the switch. The port's progress,
## not the original's rule: the source's weapon change clears every gun's reload.
func can_cancel_reload() -> bool:
	return false


## "" when nothing holds the gun.
func busy_reason() -> String:
	return ""
