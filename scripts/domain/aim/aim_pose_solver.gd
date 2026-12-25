extends RefCounted
## Pure composition of lead, held calibration and physical recoil.

const Contracts = preload("res://scripts/domain/aim/aim_contracts.gd")


## `physical_recoil` is the rigid recoil motion in the first calibrated bore's
## local frame (PhysicalRecoil.transform_for); identity at rest.
static func solve(definition: Dictionary, lead: Vector2, ads_blend: float, physical_recoil: Transform3D = Transform3D.IDENTITY) -> Dictionary:
	var error := Contracts.definition_error(definition)
	if not error.is_empty():
		return {"ok": false, "error": error}
	return solve_validated(definition, lead, ads_blend, physical_recoil)


## Only for a definition that passed `Contracts.definition_error` and cannot have changed
## since; revalidating cost half of every pose.
static func solve_validated(definition: Dictionary, lead: Vector2, ads_blend: float, physical_recoil: Transform3D = Transform3D.IDENTITY) -> Dictionary:
	if not Contracts.finite_vector2(lead) or not Contracts.rigid_transform(physical_recoil) or not is_finite(ads_blend) or ads_blend < 0.0 or ads_blend > 1.0:
		return {"ok": false, "error": "invalid pose input"}
	var hip: Transform3D = definition["hip_sight_in_eye"]
	var ads: Transform3D = definition["ads_sight_in_eye"]
	var sight_to_eye := hip.interpolate_with(ads, ads_blend)
	var lead_transform := Transform3D(Basis(Vector3.UP, lead.x) * Basis(Vector3.RIGHT, lead.y), Vector3.ZERO)
	var sight_in_metric: Transform3D = definition["sight_in_metric"]
	# Recoil moves from the first bore's frame into metric space so the gun turns about its
	# approximate grip, not the camera origin. Presentation and every emitter derive from
	# this one pose.
	var first_bore: Transform3D = definition["bores_metric"][0]
	var recoil_in_metric := first_bore * physical_recoil * first_bore.affine_inverse()
	var metric_to_eye := lead_transform * sight_to_eye * sight_in_metric.inverse() * recoil_in_metric
	var metric_from_asset: Transform3D = definition["metric_from_asset"]
	var bores_eye: Array[Transform3D] = []
	for bore: Transform3D in definition["bores_metric"]:
		bores_eye.append(metric_to_eye * bore)
	return {
		"ok": true,
		"asset_to_eye": metric_to_eye * metric_from_asset,
		"bores_eye": bores_eye,
		"ads_blend": ads_blend,
		"fov_scale": lerpf(1.0, float(definition["fov_scale"]), ads_blend),
		"near_clip_m": lerpf(0.01, maxf(0.01, float(definition["near_clip_m"])), ads_blend),
		"hold_frame": float(definition["hold_frame"]),
	}
