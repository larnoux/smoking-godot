extends RefCounted
## Mass is relative to a 40 gr .45 Colt charge per shot, per shotgun barrel or per
## Gatling round. The other smoke parameters are visual estimates.

const PROFILES: Dictionary = {
	"wp_rem58": {
		"mass": 0.70, "jet_puffs": 2, "jet_length_m": 0.9, "jet_sigma_m": 0.14,
		"jet_speed_mps": 5.0, "gap_fraction": 0.12,
		"jet_s1_m": 2.65, "jet_alpha": 0.22, "jet_head_share": 0.40, "jet_sigma0_m": 0.12,
	},
	"wp_schofield": {
		"mass": 0.70, "jet_puffs": 2, "jet_length_m": 0.9, "jet_sigma_m": 0.14,
		"jet_speed_mps": 5.0, "gap_fraction": 0.10,
		"jet_s1_m": 2.65, "jet_alpha": 0.22, "jet_head_share": 0.40, "jet_sigma0_m": 0.12,
	},
	"wp_peacemaker": {
		"mass": 1.00, "jet_puffs": 2, "jet_length_m": 0.9, "jet_sigma_m": 0.14,
		"jet_speed_mps": 5.0, "gap_fraction": 0.10,
		"jet_s1_m": 2.9, "jet_alpha": 0.22, "jet_head_share": 0.40, "jet_sigma0_m": 0.12,
	},
	"wp_winchester66": {
		"mass": 0.70, "jet_puffs": 3, "jet_length_m": 1.4, "jet_sigma_m": 0.14,
		"jet_speed_mps": 7.0, "gap_fraction": 0.0,
		"jet_s1_m": 2.9, "jet_alpha": 0.22, "jet_head_share": 0.40, "jet_sigma0_m": 0.12,
	},
	"wp_lightning": {
		"mass": 1.00, "jet_puffs": 3, "jet_length_m": 1.4, "jet_sigma_m": 0.14,
		"jet_speed_mps": 7.0, "gap_fraction": 0.0,
		"jet_s1_m": 3.2, "jet_alpha": 0.22, "jet_head_share": 0.40, "jet_sigma0_m": 0.13,
	},
	"wp_sharps": {
		"mass": 2.25, "jet_puffs": 3, "jet_length_m": 2.0, "jet_sigma_m": 0.18,
		"jet_speed_mps": 8.0, "gap_fraction": 0.0,
		"jet_s1_m": 3.8, "jet_alpha": 0.22, "jet_head_share": 0.45, "jet_sigma0_m": 0.14,
	},
	"wp_remington_gauge": {
		"mass": 2.20, "jet_puffs": 3, "jet_length_m": 1.1, "jet_sigma_m": 0.22,
		"jet_speed_mps": 5.0, "gap_fraction": 0.0,
		"jet_s1_m": 3.55, "jet_alpha": 0.26, "jet_head_share": 0.35, "jet_sigma0_m": 0.11,
	},
	"wp_sawedoff": {
		"mass": 2.10, "jet_puffs": 3, "jet_length_m": 0.8, "jet_sigma_m": 0.28,
		"jet_speed_mps": 5.0, "gap_fraction": 0.0,
		"jet_s1_m": 2.9, "jet_alpha": 0.32, "jet_head_share": 0.35, "jet_sigma0_m": 0.13,
	},
	"wp_winch97": {
		"mass": 2.00, "jet_puffs": 3, "jet_length_m": 1.1, "jet_sigma_m": 0.22,
		"jet_speed_mps": 5.0, "gap_fraction": 0.0,
		"jet_s1_m": 3.45, "jet_alpha": 0.26, "jet_head_share": 0.35, "jet_sigma0_m": 0.11,
	},
	"wp_gatling": {
		"mass": 1.75, "jet_puffs": 3, "jet_length_m": 1.4, "jet_sigma_m": 0.18,
		"jet_speed_mps": 7.0, "gap_fraction": 0.0,
		"jet_s1_m": 3.55, "jet_alpha": 0.22, "jet_head_share": 0.40, "jet_sigma0_m": 0.14,
	},
}


## Which baked shot simulation a firearm's smoke is drawn from; the only place a weapon's class is decided.
const SMOKE_CLASSES: Dictionary = {
	"wp_rem58": "revolver",
	"wp_schofield": "revolver",
	"wp_peacemaker": "revolver",
	"wp_winchester66": "pistol",
	"wp_lightning": "pistol",
	"wp_sharps": "rifle",
	"wp_gatling": "rifle",
	"wp_remington_gauge": "shotgun",
	"wp_sawedoff": "shotgun",
	"wp_winch97": "shotgun",
}


## {} for anything that is not a firearm. The returned dictionary is shared; do not modify it.
static func profile(weapon_id: String) -> Dictionary:
	return PROFILES.get(weapon_id, {})


## "" for anything that is not a firearm.
static func smoke_class(weapon_id: String) -> String:
	return str(SMOKE_CLASSES.get(weapon_id, ""))
