# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived item presentation: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a; code/cgame/cg_ents.c CG_Item and its
# `#ifndef SMOKINGUNS` bob/rotate block, cg_weapons.c CG_RegisterWeapon's
# midpoint, g_sg_utils.c G_SetItemBox.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends Node3D
## Keep world items still because CG_Item excludes rotation under SMOKINGUNS.
## Use map_items.gd poses in Godot space. The light grid approximates the original
## lighting without reproducing per-vertex diffuse shading.

const Catalogue = preload("res://scripts/domain/items/item_catalogue.gd")
const Model = preload("res://scripts/presentation/weapons/registered_weapon_model.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const MapModelLightingTags = preload("res://scripts/presentation/maps/map_model_lighting_tags.gd")
const MapItemRules = preload("res://scripts/domain/maps/map_item_rules.gd")
const LyingModelPose = preload("res://scripts/presentation/weapons/lying_model_pose.gd")

const SOURCE_PACKAGE: String = "pkg:smokinguns/sg_pak0.pk3::"
const WEAPON_SCALE: float = LyingModelPose.WEAPON_SCALE
const DYNAMITE_SHRINK: float = LyingModelPose.DYNAMITE_SHRINK
## cg_ents.c, on top of the weapon scale.
const MOLOTOV_SHRINK: float = 0.65
const LYING_ROLL_DEGREES: float = LyingModelPose.LYING_ROLL_DEGREES
## An item is lit where it lies, not raised to a chest like a player.
const LIGHT_HEIGHT: float = 0.0

var item_class: String = ""
## Compared as well as the class: money is three models, so the class alone cannot say
## which was built.
var world_model: String = ""
var status: String = "Not loaded"

var _pivot: Node3D = null
var _model: Node3D = null


func present(record: Dictionary) -> void:
	var record_class := str(record.get("item_class", ""))
	var model_path := _model_for(record_class, int(record.get("count", 0)))
	if record_class != item_class or model_path != world_model:
		_build(record_class, model_path)
	position = SourceSpace.godot_point(record.get("origin", Vector3.ZERO))


## FinishSpawningItem draws money as coins, bills or the bag by its dollars. A record's
## `count` is one above the quantity; money with no authored count carries ten dollars. The
## robbery bag (`item_money`) is always the bag: it reads no count.
static func _model_for(record_class: String, count: int) -> String:
	if record_class != "pickup_money":
		return Catalogue.world_model(record_class)
	var dollars: int = count - 1 if count > 0 else MapItemRules.DEFAULT_MONEY
	return MapItemRules.money_model(dollars)


func _build(record_class: String, model_path: String) -> void:
	item_class = record_class
	world_model = model_path
	if is_instance_valid(_pivot):
		_pivot.queue_free()
	_pivot = null
	_model = null
	if world_model.is_empty():
		# Two ammo rows, placed only by a map spawner, have no verified world model;
		# nothing is guessed.
		status = "No world model for " + record_class
		return
	_pivot = Node3D.new()
	_pivot.name = &"ItemPivot"
	add_child(_pivot)
	var model := Model.new()
	model.name = &"ItemModel"
	_pivot.add_child(model)
	if not model.load_export(SOURCE_PACKAGE + world_model):
		status = str(model.status)
		_pivot.queue_free()
		_pivot = null
		return
	_model = model
	_pose(record_class, model)
	# The match scene has no ambient light: unlit by the light grid, the model is black.
	add_to_group(MapModelLightingTags.GROUP)
	set_meta(MapModelLightingTags.META_LIGHT_HEIGHT, LIGHT_HEIGHT)
	status = "Loaded"


func _pose(record_class: String, model: Node3D) -> void:
	var scale_factor := 1.0
	if Catalogue.kind(record_class) == "weapon":
		if record_class == "weapon_dynamite":
			scale_factor = DYNAMITE_SHRINK
		elif record_class == "weapon_molotov":
			scale_factor = MOLOTOV_SHRINK
		scale_factor *= WEAPON_SCALE
		if record_class != "weapon_knife":
			_pivot.rotation = Vector3(deg_to_rad(LYING_ROLL_DEGREES), 0.0, 0.0)
	# The catalogue GLBs are in source units; without this an item is 32 times life size.
	_pivot.scale = Vector3.ONE * scale_factor / SourceSpace.UNITS_PER_METRE
	# CG_RegisterWeapon/CG_Item: the origin is the box midpoint, not the hand point.
	var bounds := LyingModelPose.bounds_of(model)
	if bounds.size.is_zero_approx():
		return
	model.position = -bounds.get_center()
