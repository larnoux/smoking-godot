class_name RecoilProfile
extends RefCounted
## One weapon's decoded physical recoil for one hand, already validated and mirrored for
## a left-hand gun; `physical_recoil_profile.gd` decodes and samples it.

class Action:
	extends RefCounted
	var duration_ms: int = 0
	var fade_ms: int = 0
	## [v0 deg/s, zeta, wn rad/s, onset s] of the underdamped wrist spring.
	var spring: Array = []
	## Gaussian handling terms [deg, centre s, width s].
	var bumps: Array = []
	var yaw_bumps: Array = []
	var roll_bumps: Array = []
	## [yaw, roll] ratios that follow pitch.
	var coupling: Array = []
	## The most displaced millisecond of the clip; recovery speeds time after it.
	var peak_ms: int = 0

const PRIMARY := "primary"
const ALTERNATE := "alternate"

var pivot_bore_m := Vector3.ZERO
var angle_limit_rad := Vector3.ZERO
## Action name -> Action. `primary` always exists.
var actions: Dictionary = {}
## Events older than this contribute nothing at any recovery setting.
var max_life_ms: int = 0


func action_for(alternate: bool) -> Action:
	return actions[ALTERNATE] if alternate and actions.has(ALTERNATE) else actions[PRIMARY]
