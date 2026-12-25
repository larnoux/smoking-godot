extends "res://scripts/adapters/weapons/projectile_world.gd"
## Pairs a projectile world with its view for the range, captures and missile_world_view.gd.
## The network view calls these methods by name without stepping physics. The authoritative
## match builds the simulation alone.

const ProjectileView = preload("res://scripts/presentation/weapons/projectile_world_view.gd")

var _drawn: ProjectileView = ProjectileView.new()


func _init() -> void:
	_drawn.name = "ProjectileWorldView"
	_drawn.attach(self)


static func sample_burning_dynamite(visual: Node3D, age_ms: int, burn_end_ms: int) -> float:
	return ProjectileView.sample_burning_dynamite(visual, age_ms, burn_end_ms)


func pose_missile(item: Dictionary) -> void:
	_drawn.pose_missile(item)


func advance_drawn_pools(elapsed_ms: int) -> void:
	_drawn.advance_drawn_pools(elapsed_ms)


func present_pool(origin: Vector3, lit: bool, normal: Vector3 = Vector3.UP) -> Node3D:
	return _drawn.present_pool(origin, lit, normal)


func present_pool_ignited(position: Vector3, radius: float = 0.25) -> bool:
	return _drawn.present_pool_ignited(position, radius)


func drawn_pools() -> Array[Node3D]:
	return _drawn.drawn_pools()
