#!/usr/bin/env python3
"""Build a navigation graph for one map, offline, from its BSP collision brushes.

MAPS-S3 slice 1. The port's navigation is rasterised at load over a hand-typed
rectangle at one floor height, which reaches about a third of `dm_canyon` and none of
any other map. This builds the graph instead as a precomputed artefact, off-line, from
the map's own collision hull, at every height a player can stand at.

**What it is built on.** `tools/reference_validation/bsp_trace.py`, the validated pure
Python `CM_BoxTrace`. Every waypoint this emits is a position the original's own
collision code says a player box comes to rest at, and every link is a sweep that code
says is clear. Nothing here re-implements collision: the one piece of geometry of its
own is `solid_spans`, which only *proposes* heights for the tracer to confirm.

**The hull is Smokin' Guns', not Quake 3's.** `bsp_trace.PLAYER_MINS/MAXS` are vanilla
Q3's box; `scripts/domain/movement/movement_profile.gd` has the port's, and the port's
is what a bot has to fit through. So the hull, the step height and the slope limit are
all passed in from `MOVEMENT` below, which is read from `config/movement.cfg` (the
file the profile is built from) and written into the file header so the runtime loader
can refuse a graph built against a different one.

**Bot routing parity with the original is a non-goal** (owner, 2026-09-23). The shipped
`.aas` files are a coverage yardstick, read by `tools/maps/aas_reader.py`, and never an
input here.

Slice 1 emits walk and walk-off-ledge links only. Jump, barrier-jump, swim and
waterjump are the later slices of the stream and have their own travel-type codes
reserved in `TRAVEL` so the file format does not move when they land.

A map with a ladder surface also gets ladder records (`--ladders auto`, AI-BR-CAMPAIGN-001,
`_ladder_links`): a trailing `SGNL` section, never in the main edge block or the islands, so
waypoints, links and components are what they are without it. A map with no ladder surface builds
byte for byte as it did before.

On a Bank Robbery map (`--bag-seats auto`, a `br_` id) every bag also gets a few off-grid stand
seats in its pickup's touch band, appended after the grid (MAP-BR-ROB-001 D8, `Builder.bag_seats`).
Any other map builds byte for byte as it did before seats existed.

Usage:
    python tools/maps/build_navgraph.py --bsp <path> --map-id dm_hangemhigh \
        --out assets/_restricted_derivatives/map_navigation/dm_hangemhigh.navgraph
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import struct
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Sequence

## `parents[2]` is the checkout root in the checkout layout (`tools/maps/<this file>`). A byte-identical
## copy in one flat folder has no such ancestor near a drive root, so the folder itself stands in; the
## repository-relative `sys.path` line then names a folder that is absent, which Python ignores. The
## file's own folder goes first, so a flat copy finds `bsp_trace` and `audit_map_inventory` beside it.
OWN_FOLDER = Path(__file__).resolve().parent
REPOSITORY = OWN_FOLDER.parents[1] if len(OWN_FOLDER.parents) > 1 else OWN_FOLDER
sys.path.insert(0, str(REPOSITORY / "tools" / "reference_validation"))
sys.path.insert(0, str(OWN_FOLDER))
import bsp_trace as bsp_trace_module  # noqa: E402
from bsp_trace import BspCollision, MASK_PLAYERSOLID, SURFACE_CLIP_EPSILON  # noqa: E402

## Bumped whenever a graph built by an older revision would be wrong rather than merely
## smaller. The runtime loader refuses a file whose builder version it does not know.
##
##   1  any builder before version 2. It covers two generations that cannot be told apart by this
##      number: the graphs written before the tracer's flush fix (9642f2e9) and the engine check's
##      conditional and door passes (b0f4e4b2, 3dfc27df, f774ddb3), and those written after.
##   2  flush-contact recovery in the trace (`confirm_flush_recovered`); written from this
##      revision on.
BUILDER_VERSION = 2
SCHEMA_VERSION = 1
MAGIC = b"SGNV"
## The optional section after the cost block (`write_raw`'s `conditional`).
CONDITIONAL_MAGIC = b"SGNC"
CONDITIONAL_SECTION_VERSION = 1
## The optional section `prune_navgraph.py` writes between the two (`DOOR_SWING_MAGIC` there). Named
## here because `_trailing_sections` has to step over it and the prune imports this module.
DOOR_SWING_SECTION_MAGIC = b"SGND"
## The last optional section (`ladder_section_bytes`). Each is optional; the order is SGNC, SGND, SGNL.
LADDER_MAGIC = b"SGNL"
LADDER_SECTION_VERSION = 1
LADDER_RECORD = "<iiifffff"
LADDER_RECORD_SIZE = struct.calcsize(LADDER_RECORD)

UNITS_PER_METRE = 32.0

## The text file the port's movement numbers live in (MOVE-ALIGN-001 stage 0). The game
## reads it through `scripts/adapters/movement/movement_settings_loader.gd`; this builder
## reads the same file, so the numbers a graph is built with and the numbers the game
## compares it against cannot come from two places.
##
## `SG_NAV_MOVEMENT_CONFIG`, when set, names the file instead (a copy of this builder that
## lives outside a checkout has no `config/` beside it). It is the same file, read through the
## same loader: a path that does not exist is `MovementConfigError`, never the defaults.
MOVEMENT_CONFIG_ENV = "SG_NAV_MOVEMENT_CONFIG"
MOVEMENT_CONFIG = (Path(os.environ[MOVEMENT_CONFIG_ENV]) if MOVEMENT_CONFIG_ENV in os.environ
                   else REPOSITORY / "config" / "movement.cfg")

## The header's name for each value -> the (section, key) of `config/movement.cfg` it is
## read from. All of them are in the original's units (Quake units, units per second), as
## the file is, and the header has always held them so.
MOVEMENT_KEYS = {
    "step_height": ("body", "step_height"),
    "max_walkable_normal_z": ("body", "min_walk_normal"),
    "standing_height": ("body", "standing_height"),
    "crouching_height": ("body", "crouching_height"),
    "body_width": ("body", "width"),
    "jump_speed": ("air", "jump_velocity"),
    "gravity": ("air", "gravity"),
}


class MovementConfigError(ValueError):
    """`config/movement.cfg` cannot give the builder a number it needs.

    There is deliberately no fallback to built-in values: a graph built with numbers the
    game does not use would be refused at load, one map at a time, instead of here.
    """


def parse_movement_config(text: str) -> dict[str, dict[str, str]]:
    """The sections and raw `key=value` strings of a Godot ConfigFile.

    Strict about what it understands and silent about the rest: `[section]` headers,
    `key=value` lines, blank lines, and `;` comments (a whole line, or the tail of a value
    line, as Godot allows). A later line for the same key wins, as it does in Godot. A line
    that is none of those is an error rather than skipped, since a skipped line is how a
    typo becomes a number nobody set.
    """
    sections: dict[str, dict[str, str]] = {}
    current: dict[str, str] | None = None
    for number, raw in enumerate(text.splitlines(), start=1):
        line = raw.strip().lstrip("\ufeff")
        if not line or line.startswith(";"):
            continue
        if line.startswith("["):
            name, closed, tail = line[1:].partition("]")
            if not closed or not name or (tail.strip() and not tail.strip().startswith(";")):
                raise MovementConfigError("line %d: malformed section header %r" % (number, raw))
            current = sections.setdefault(name, {})
            continue
        key, equals, value = line.partition("=")
        key = key.strip()
        if not equals or not key or current is None:
            raise MovementConfigError(
                "line %d: expected [section] or key=value, got %r" % (number, raw))
        current[key] = value.partition(";")[0].strip()
    return sections


def movement_from_config(text: str, source: str = "config/movement.cfg") -> dict[str, float]:
    """The seven values a navigation graph depends on, read from the config text.

    A missing section, a missing key or a value that is not a finite number raises
    `MovementConfigError` naming the file, the section and the key.
    """
    sections = parse_movement_config(text)
    movement: dict[str, float] = {}
    for name, (section, key) in MOVEMENT_KEYS.items():
        if section not in sections or key not in sections[section]:
            raise MovementConfigError("%s: [%s] %s is missing" % (source, section, key))
        raw = sections[section][key]
        try:
            value = float(raw)
        except ValueError:
            raise MovementConfigError(
                "%s: [%s] %s is %r, not a number" % (source, section, key, raw)) from None
        if not math.isfinite(value):
            raise MovementConfigError("%s: [%s] %s is not finite" % (source, section, key))
        movement[name] = value
    return movement


def load_movement(path: Path = MOVEMENT_CONFIG) -> dict[str, float]:
    """`movement_from_config` for the file at `path`; a missing file is an error too."""
    try:
        text = Path(path).read_text(encoding="utf-8")
    except OSError as error:
        raise MovementConfigError("cannot read %s: %s" % (path, error)) from error
    return movement_from_config(text, str(path))


## Every value is a line of `config/movement.cfg`, in legacy units. The runtime loader
## compares these against the live profile and refuses a mismatch, so a retuned profile
## invalidates every graph rather than silently mis-routing bots. The game replaces a
## value outside its allowed range by the default; this builder takes the file as written,
## so such a graph is refused at load, loudly, not used.
MOVEMENT = load_movement()

## `playerMins` / `playerMaxs` for Smokin' Guns: 28 units across, 52 tall, the origin 24
## above the feet (`bg_misc.c:31-32`, `bg_public.h:146`). Quake 3's 30-wide box, which
## `bsp_trace` defaults to, is not this game's.
HALF_WIDTH = MOVEMENT["body_width"] / 2.0
ORIGIN_BELOW = 24.0
STAND_MINS = (-HALF_WIDTH, -HALF_WIDTH, -ORIGIN_BELOW)
STAND_MAXS = (HALF_WIDTH, HALF_WIDTH, MOVEMENT["standing_height"] - ORIGIN_BELOW)
CROUCH_MAXS = (HALF_WIDTH, HALF_WIDTH, MOVEMENT["crouching_height"] - ORIGIN_BELOW)

HULL_STANDING = 0
HULL_CROUCHING = 1

## Travel types. 0 and 1 are built by this slice; the rest are reserved so the file
## format does not change when S3.2 and S3.4 add them. `ladder` is the code the `SGNL` section
## implies: it is never written in the edge block.
TRAVEL = {
    "walk": 0,
    "walk_off_ledge": 1,
    "jump": 2,
    "barrier_jump": 3,
    "ladder": 4,
    "swim": 5,
    "water_jump": 6,
}
## Set on a link the builder proved in both directions, so the file carries one record
## and the runtime one `connect_points` call instead of two. Halving the link records
## took dm_hangemhigh's graph load from 111 ms to inside S6's 100 ms budget.
BIDIRECTIONAL = 0x100

## A waypoint the graph offers but a bot must not be routed into.
CONTENT_DRY = 0
CONTENT_WATER = 1

## The classes whose brush models make a place unsafe to stand rather than unreachable.
## They are brush *models*, so they are absent from the world tree the floor scan reads,
## and have to be subtracted explicitly.
HAZARD_CLASSNAMES = ("trigger_hurt",)

## How far above a proposed floor the confirming trace starts, and how far past it the
## trace may run before the proposal is abandoned. The proposal comes from plane
## arithmetic and the confirmation from the tracer; they agreed within 0.3 units on
## 357 of 360 sampled columns of dm_hangemhigh, and this window covers the rest.
CONFIRM_ABOVE = 4.0
CONFIRM_BELOW = 12.0
## The offsets, in order, `_confirm` tries when a proposal's box is flush with a brush face.
## 0.01 units is 0.3 mm: far under `SURFACE_CLIP_EPSILON`, and enough for `d1 > 0`.
FLUSH_NUDGES = ((0.01, 0.0), (-0.01, 0.0), (0.0, 0.01), (0.0, -0.01))
## Two floors closer together than this in one column are the same floor found twice.
SAME_FLOOR_EPSILON = 2.0

## The eight-neighbourhood, deduplicated: each pair is linked once and connected both
## ways when both ends agree, so only half the offsets are visited.
NEIGHBOURS = ((1, 0), (0, 1), (1, 1), (1, -1))

## ---- bag stand seats (MAP-BR-ROB-001 D8)
##
## A robber takes the Bank Robbery bag where the pickup's touch box reaches it and the item
## service's sight ray is clear (`bank_robbery_facts.gd` `grabs_from` / `_stands_at`). The facts
## test graph waypoints only, and where a bag sits against a face the band in which a body fits
## and touches it can be a few centimetres deep, between two grid rows; then no waypoint touches
## the bag from the face the map means, and the robbery has nowhere to stand. So for each bag the
## builder seats a few extra waypoints in that band (`Builder.bag_seats`), and links them to the
## grid with the grid's own rules.
##
## The bag class, and the only mode it spawns in: `map_item_rules.gd` `spawns_in_gametype` (147:
## `item_money` only under GT_BR), and the port's mode of a map id (`capture_gametype`, 120:
## GT_BR for a `br_` id). The same BSP ships under a `dm_` id too (dm_alamo_2 is br_alamo_2), so
## the switch is the map id, not the entity: `auto` seats a `br_` map and nothing else.
BAG_CLASSNAME = "item_money"
BAG_SEAT_MODES = ("auto", "on", "off")
BAG_SEAT_MAP_PREFIX = "br_"
## `spawns_in_gametype` for GT_BR (`map_item_rules.gd` 131-158): `notteam` is the excluded key from
## GT_TEAM on, a `gametype` key must contain "br" (GAMETYPE_NAMES[5]), and a targeted item is
## refused.
BAG_GAMETYPE_NAME = "br"
## `BG_PlayerTouchesItem` as the port has it: `inventory_item_rules.gd` TOUCH_MAX_X 44, TOUCH_MIN_X
## -50, TOUCH_HALF_Y 36, TOUCH_HALF_Z 36 (32-35), tested inclusively on `player origin - item
## origin` in source axes, unrotated (`player_touches_item`, 65-74). The player origin is the feet
## plus 24 units (`source_space.gd` `actor_origin`, 52-54), which is a `Waypoint`'s own `z`.
TOUCH_MIN_X = -50.0
TOUCH_MAX_X = 44.0
TOUCH_HALF_Y = 36.0
TOUCH_HALF_Z = 36.0
## Where the bag comes to rest: `map_item_rules.gd` `rest_origin` (246-251), the PW_GOLD box of
## `POWERUP_BOXES` (64) dropped 4096 units (`map_item_brush_world.gd` `drop_to_floor`, 109-110)
## against MASK_SOLID, retried on `GOLD_RETRY_BOX` (69) when it starts solid; a bag that is still
## solid is freed (`G_FreeEntity`) and gets no seat.
BAG_DROP_BOX = ((-20.0, -20.0, -4.0), (20.0, 20.0, 21.63))
BAG_RETRY_BOX = ((-8.0, -8.0, -4.0), (8.0, 8.0, 21.63))
BAG_DROP_DISTANCE = 4096.0
## The brush entities that are already solid where the map put them when the bag drops
## (`map_item_rules.gd` `blocks_item_drop`, 220-236; `map_entity_items.gd` adds them, 54-59).
BAG_DROP_SOLID_CLASSES = ("func_static", "func_door", "func_door_rotating")
## `world_item_service.gd` SIGHT_SLACK (49), in source units: how far short of the bag the grab
## ray may stop (`_bag_out_of_sight`, 281-299).
BAG_SIGHT_SLACK = 0.01
## How far inside the touch box's edge a seat is put, and the step its depth search takes inward.
## Half a unit is 1.6 cm: past float32 rounding of a stored position, and inside a 2-unit band.
SEAT_INSET = 0.5
SEAT_DEPTH_STEP = 0.5
## How far past the first place the body fits a seat is moved when the search had to step past
## something to find it (`bag_seats`): a few times `SURFACE_CLIP_EPSILON`, and the engine check's
## `PROBE_SHRINK` (0.03 m) is about a unit too.
SEAT_CLEARANCE = 1.0

## ---- ladders (AI-BR-CAMPAIGN-001)
##
## `CheckLadder` (bg_pmove.c:3717-3755) sweeps the box 2 units along the flat view and grips when the
## side it hits has SURF_LADDER. The side's flag cannot be read from the BSP alone: an SG shader lump's
## flags field is a row index into the map's `.tex` sidecar (`bsp_test_reader.gd.template`
## `parse_textures`), so `flags & 8` is true of 62 of br_nonamecity's 126 shaders. And the importer may
## hand this tool a BSP copied away from its sidecar (`nav_pipeline`). So a ladder is named: these are
## all the shaders the sidecars of the 40 maps flag SURF_LADDER, and of the two only the first is on
## a player-solid world brush. A build then cannot depend on which folder the BSP was in.
LADDER_SHADERS = ("textures/common/ladder", "textures/joekari_q3map/auto_ladder")
LADDER_MODES = ("auto", "off")
## The gap between the box and the face, inside the 2 units of `CheckLadder`'s sweep.
LADDER_COLUMN_GAP = 1.0
LADDER_CONTACT_REACH = 2.0
## `CheckLadder` runs its sweep this much lower when no ground is within 30 units under the body
## (bg_pmove.c:3733-3738), so an airborne climber has contact until its feet are this far over the
## ladder's top. A ladder usually ends flush with the floor it serves (br_nonamecity #2880, #2979: that
## floor's feet are 0.125 over the top), and this is how a climber gets up onto it.
LADDER_AIR_REACH = 20.0
LADDER_COLUMN_STEP = 8.0
## How far under the ladder's bottom edge a floor may be and still be its foot.
LADDER_FOOT_BELOW = 64.0
LADDER_FOOT_RADIUS = 1.5 * UNITS_PER_METRE
LADDER_EXIT_RADIUS = 2.5 * UNITS_PER_METRE
## An exit waypoint is left to at its origin plus at least this, and `exit_y` is its feet plus as much.
LADDER_EXIT_LIFT = 4.0
## The most `exit_y` may stand over a level. Further than the follower's LADDER_FELL_M (0.5 m, 16 units)
## over it, a body that has landed there reads as fallen and goes back to the column: br_nonamecity's
## records 12 and 14 fell from 0.8 m over their level, and arrive from LADDER_EXIT_LIFT.
LADDER_EXIT_LIFT_MOST = 15.0
## What carries a climber who lets go across a flat gap (`_ladder_carry`), in units and seconds. Pressing
## into the face, PM_LadderMove's cap (pm_ladderScale 0.80 x speed 200 = 160, bg_pmove.c:54, :3690) points 45
## degrees up, because wishvel[2] takes the forward input (:3684): 113 flat and 113 up, measured at 3.56 m/s
## up on br_nonamecity #2862. Ladder friction 3000 (:67) leaves nothing else. In the air pm_airaccelerate
## 1.0 x wishspeed 200 adds 200 a second (:58, :837), and gravity takes MOVEMENT["gravity"], 900. So from rest
## at height h he has t = sqrt(2h / 900) and crosses 113 t + 100 t^2: 4 units carry 11.6 and 15 units 24.
LADDER_LEAVE_SPEED = 160.0 / math.sqrt(2.0)
LADDER_AIR_ACCELERATE = 200.0
## The gap is looked for in steps of this along the flat from the column to the waypoint.
LADDER_GAP_STEP = 2.0
## How much of an up link's gap may lie behind the climber. Measured, not derived: a move back has no flat
## part with nothing to stand on (:3678) and the same forward input takes him down (:3684), while the
## follower turns him as he goes, so no fall figure applies. Walked on five maps at LADDER_EXIT_LIFT, of
## the 9 up links with more than this behind him 6 fell, and of the 24 with this or less 1 fell and 2
## stalled. Along the face it does not count: he holds on there, with no gravity (cobber: 60 units).
LADDER_BACK_MOST = 20.0
## `Builder.ladder_exit`'s answer for a pair no fall carries; each such pair counts in `rejected`.
LADDER_TOO_FAR = -1.0
## Exit waypoints whose heights are within this of the level's lowest are one level.
LADDER_LEVEL_BAND = 16.0
LADDER_KEEP = 2


class NavGraphError(ValueError):
    """A map that cannot be built, as opposed to one that builds to nothing."""


@dataclass
class Waypoint:
    """One place a player box comes to rest, in source units.

    `z` is the box *origin*, which is what the tracer and every link test work in. The
    file stores the **feet**, `z + STAND_MINS[2]`, because that is what a Godot
    `CharacterBody3D`'s `global_position` is and what the path follower compares a bot's
    position against — `canyon_navigation.gd` puts the ray hit on the floor there too.
    """

    x: float
    y: float
    z: float
    cell: tuple[int, int]
    hull: int = HULL_STANDING
    content: int = CONTENT_DRY
    cluster: int = -1
    floor_normal_z: float = 1.0
    ## How far the box may be lifted before a horizontal sweep, capped at the step
    ## height: a low ceiling above a waypoint reduces the step it can make.
    lift: float = 0.0

    @property
    def feet_z(self) -> float:
        return self.z + STAND_MINS[2]


@dataclass
class Link:
    source: int
    target: int
    travel: int
    cost: float


@dataclass
class BuildStats:
    columns: int = 0
    floor_traces: int = 0
    link_traces: int = 0
    proposals: int = 0
    rejected_slope: int = 0
    rejected_hazard: int = 0
    rejected_liquid: int = 0
    rejected_outside: int = 0
    ## Proposals whose stock box trace was `start_solid`, and how many of those the
    ## flush retry in `_confirm` turned into waypoints.
    confirm_start_solid: int = 0
    confirm_flush_recovered: int = 0
    seconds_floor: float = 0.0
    seconds_links: float = 0.0


@dataclass
class NavGraph:
    map_id: str
    spacing: float
    origin: tuple[float, float]
    waypoints: list[Waypoint] = field(default_factory=list)
    links: list[Link] = field(default_factory=list)
    header: dict = field(default_factory=dict)
    stats: BuildStats = field(default_factory=BuildStats)
    ## Which undirected island each waypoint belongs to. Stored per waypoint so the
    ## runtime can answer "these two cannot possibly be connected" without a search:
    ## an A* that has to exhaust a 23,000-node island to say "unreachable" is the most
    ## expensive query there is, and on a fragmented map it is also the commonest.
    components: list[int] = field(default_factory=list)
    ## The `SGNL` records (`ladder_section_bytes`), Godot coordinates. Not in `links`, not in `components`.
    ladders: list[tuple] = field(default_factory=list)


# ---------------------------------------------------------------- geometry proposals


def plane_offset(normal: Sequence[float], mins: Sequence[float], maxs: Sequence[float]) -> float:
    """`-DotProduct(tw->offsets[signbits], normal)` from `CM_TraceThroughBrush`.

    This is the outward push that turns a box trace into a point trace against an
    expanded brush. It is reproduced here only to *propose* floor heights cheaply; the
    tracer itself, not this, decides where a waypoint goes.
    """
    total = 0.0
    for axis in range(3):
        total += -normal[axis] * (maxs[axis] if normal[axis] < 0.0 else mins[axis])
    return total


def solid_spans(bsp: BspCollision, x: float, y: float, brushes: Iterable[int],
                mins: Sequence[float], maxs: Sequence[float],
                mask: int = MASK_PLAYERSOLID) -> list[list[float]]:
    """The z intervals of the box *origin* for which the box overlaps solid, merged.

    The column is a vertical line, so clipping it against each expanded brush is one
    division per side. Every interval's top is a candidate floor.
    """
    spans: list[tuple[float, float]] = []
    for index in brushes:
        if not 0 <= index < len(bsp.brushes):
            continue
        brush = bsp.brushes[index]
        if not brush.contents & mask:
            continue
        low, high = -math.inf, math.inf
        missed = False
        for side in range(brush.first_side, brush.first_side + brush.side_count):
            if not 0 <= side < len(bsp.brushsides):
                continue
            plane = bsp.planes[bsp.brushsides[side].plane]
            normal = plane.normal
            distance = plane.dist + plane_offset(normal, mins, maxs) - SURFACE_CLIP_EPSILON
            remainder = distance - normal[0] * x - normal[1] * y
            if abs(normal[2]) < 1e-9:
                if remainder < 0.0:
                    missed = True
                    break
                continue
            crossing = remainder / normal[2]
            if normal[2] > 0.0:
                high = min(high, crossing)
            else:
                low = max(low, crossing)
        if missed or low >= high:
            continue
        spans.append((low, high))
    spans.sort()
    merged: list[list[float]] = []
    for low, high in spans:
        if merged and low <= merged[-1][1] + 1e-6:
            merged[-1][1] = max(merged[-1][1], high)
        else:
            merged.append([low, high])
    return merged


# ---------------------------------------------------------------- the bags


def bag_seats_wanted(mode: str, map_id: str) -> bool:
    """Whether a build seats bag stands: `on`, `off`, or `auto` (a Bank Robbery map id)."""
    if mode not in BAG_SEAT_MODES:
        raise NavGraphError(f"bag seat mode {mode!r} is not one of {BAG_SEAT_MODES}")
    if mode == "auto":
        return map_id.startswith(BAG_SEAT_MAP_PREFIX)
    return mode == "on"


def _bag_spawns(fields: dict) -> bool:
    """`map_item_rules.gd` `spawns_in_gametype(fields, GT_BR)` for an `item_money`."""
    def flag(key: str) -> int:
        try:
            return int(float(str(fields.get(key, "0")).strip() or "0"))
        except ValueError:
            return 0
    if flag("notteam") != 0:
        return False
    if "gametype" in fields and BAG_GAMETYPE_NAME not in str(fields["gametype"]):
        return False
    return not str(fields.get("targetname", ""))


def _drop_solids(bsp: BspCollision) -> list[dict]:
    """The brush entities `blocks_item_drop` counts as solid when the bag drops."""
    solids = []
    for entity in bsp.brush_model_entities(BAG_DROP_SOLID_CLASSES):
        fields = entity["fields"]
        if entity["classname"] != "func_static":
            try:
                spawnflags = int(float(str(fields.get("spawnflags", "0")).strip() or "0"))
            except ValueError:
                spawnflags = 0
            if spawnflags & 1:
                continue
            if entity["classname"] == "func_door_rotating":
                words = [word for key in ("angle", "angles")
                         for word in str(fields.get(key, "0")).split()]
                if any(abs(float(word)) > 1e-9 for word in words):
                    continue
        solids.append(entity)
    return solids


def _drop_trace(bsp: BspCollision, solids: Sequence[dict], start: Sequence[float],
                mins: Sequence[float], maxs: Sequence[float]) -> tuple[float, bool]:
    """`MapItemBrushWorld.trace` straight down: the world and every drop solid, the nearest stop."""
    end = (start[0], start[1], start[2] - BAG_DROP_DISTANCE)
    trace = bsp.trace_box(start, end, mins, maxs, bsp_trace_module.CONTENTS_SOLID)
    fraction, start_solid = trace.fraction, trace.start_solid
    for entity in solids:
        offset = entity["origin"]
        local_start = tuple(start[axis] - offset[axis] for axis in range(3))
        local_end = tuple(end[axis] - offset[axis] for axis in range(3))
        hit = bsp.trace_box(local_start, local_end, mins, maxs, bsp_trace_module.CONTENTS_SOLID,
                            bsp.model_brushes(entity["model"]))
        start_solid = start_solid or hit.start_solid
        fraction = min(fraction, hit.fraction)
    return (0.0 if start_solid else fraction), start_solid


def bag_origins(bsp: BspCollision) -> list[dict]:
    """Every Bank Robbery bag of the map where it comes to rest, in source units.

    `{entity_index, origin}` per `item_money` that spawns under GT_BR and does not start
    solid, in entity order. The rest is `map_item_rules.gd` `rest_origin`'s."""
    solids: list[dict] | None = None
    bags = []
    for entity in bsp.entities:
        if str(entity["classname"]).strip().lower() != BAG_CLASSNAME:
            continue
        fields = entity["fields"]
        if not _bag_spawns(fields):
            continue
        words = str(fields.get("origin", "")).split()
        try:
            origin = tuple(float(word) for word in words[:3]) if len(words) >= 3 else (0.0, 0.0, 0.0)
        except ValueError:
            origin = (0.0, 0.0, 0.0)
        if solids is None:
            solids = _drop_solids(bsp)
        fraction, start_solid = _drop_trace(bsp, solids, origin, *BAG_DROP_BOX)
        if start_solid:
            fraction, start_solid = _drop_trace(bsp, solids, origin, *BAG_RETRY_BOX)
        if start_solid:
            continue
        rest = (origin[0], origin[1], origin[2] - BAG_DROP_DISTANCE * fraction)
        bags.append({"entity_index": int(entity["index"]), "origin": rest})
    return bags


def touches_bag(origin: Sequence[float], bag: Sequence[float]) -> bool:
    """`InventoryItemRules.player_touches_item`: player origin against the bag's, source units."""
    dx, dy, dz = (origin[axis] - bag[axis] for axis in range(3))
    return (TOUCH_MIN_X <= dx <= TOUCH_MAX_X and -TOUCH_HALF_Y <= dy <= TOUCH_HALF_Y
            and -TOUCH_HALF_Z <= dz <= TOUCH_HALF_Z)


def bag_in_world_sight(bsp: BspCollision, origin: Sequence[float], bag: Sequence[float]) -> bool:
    """The grab ray of `_bag_out_of_sight` against the world's solid brushes alone.

    The muzzle is the player origin at the bag's height. A brush entity on the ray is not
    asked: a breakable is the very thing a seat exists to name. Only a seat the world itself
    hides the bag from is one no robbery can use."""
    muzzle = (origin[0], origin[1], bag[2])
    length = math.dist(muzzle, bag)
    if length <= BAG_SIGHT_SLACK:
        return True
    trace = bsp.trace_box(muzzle, bag, (0.0, 0.0, 0.0), (0.0, 0.0, 0.0),
                          bsp_trace_module.CONTENTS_SOLID)
    if trace.start_solid:
        return False
    return length * (1.0 - trace.fraction) <= BAG_SIGHT_SLACK


# ---------------------------------------------------------------- the ladder faces


def _side_bounds(bsp: BspCollision, brush, side: int, normal: Sequence[float], dist: float,
                 tangent: Sequence[float]) -> dict | None:
    """One brush side's extent (`along` the tangent, and in `z`): its plane cut down by the brush's
    other planes. None for a side that has no area, as a bevel plane has."""
    up = (normal[1] * tangent[2] - normal[2] * tangent[1],
          normal[2] * tangent[0] - normal[0] * tangent[2],
          normal[0] * tangent[1] - normal[1] * tangent[0])
    size = 131072.0
    centre = [normal[axis] * dist for axis in range(3)]
    points = [[centre[axis] + a * size * tangent[axis] + b * size * up[axis] for axis in range(3)]
              for a, b in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
    for offset in range(brush.first_side, brush.first_side + brush.side_count):
        if offset == side or len(points) < 3:
            continue
        plane = bsp.planes[bsp.brushsides[offset].plane]
        clipped = []
        for at, point in enumerate(points):
            following = points[(at + 1) % len(points)]
            here = sum(point[axis] * plane.normal[axis] for axis in range(3)) - plane.dist
            there = sum(following[axis] * plane.normal[axis] for axis in range(3)) - plane.dist
            if here <= 0.0:
                clipped.append(point)
            if (here < 0.0 < there) or (there < 0.0 < here):
                part = here / (here - there)
                clipped.append([point[axis] + part * (following[axis] - point[axis]) for axis in range(3)])
        points = clipped
    if len(points) < 3:
        return None
    along = [sum(point[axis] * tangent[axis] for axis in range(3)) for point in points]
    heights = [point[2] for point in points]
    if max(along) - min(along) < 0.01 or max(heights) - min(heights) < 0.01:
        return None
    return {"along": (min(along), max(along)), "z": (min(heights), max(heights))}


def ladder_faces(bsp: BspCollision) -> list[dict]:
    """Every ladder face of the world, in order of first brush side.

    A face is the unwalkable sides with a ladder shader (`LADDER_SHADERS`) of the player-solid world
    brushes, coplanar and touching sides merged. `flat` is its outward normal, flat and unit; the
    side's plane is `normal`, `dist`; `along` and `z` are its extent along `tangent` and in height."""
    shaders = {index for index, name in enumerate(bsp.shader_names) if name.lower() in LADDER_SHADERS}
    if not shaders:
        return []
    faces: list[dict] = []
    for index in bsp.model_brushes(0):
        brush = bsp.brushes[index]
        if not brush.contents & MASK_PLAYERSOLID:
            continue
        for side in range(brush.first_side, brush.first_side + brush.side_count):
            if bsp.brushsides[side].shader not in shaders:
                continue
            plane = bsp.planes[bsp.brushsides[side].plane]
            # `CheckLadder` asks no angle, and real ladders lean: br_nonamecity's #2964 by 0.03 of normal z,
            # 116 sides of the 40 maps by 0.1 or so, 12 by 0.2, ghosttown's by 0.67. The one side a
            # ladder cannot be is one a body stands on.
            if abs(plane.normal[2]) >= MOVEMENT["max_walkable_normal_z"]:
                continue
            length = math.hypot(plane.normal[0], plane.normal[1])
            flat = (plane.normal[0] / length, plane.normal[1] / length)
            tangent = (-flat[1], flat[0], 0.0)
            bounds = _side_bounds(bsp, brush, side, plane.normal, plane.dist, tangent)
            if bounds is None:
                continue
            faces.append({"first_side": side, "brushes": [index], "normal": plane.normal, "dist": plane.dist,
                          "flat": flat, "tangent": tangent, **bounds})
    merged = True
    while merged:
        merged = False
        for at, face in enumerate(faces):
            for other in faces[at + 1:]:
                if not _faces_touch(face, other):
                    continue
                face["along"] = (min(face["along"][0], other["along"][0]), max(face["along"][1], other["along"][1]))
                face["z"] = (min(face["z"][0], other["z"][0]), max(face["z"][1], other["z"][1]))
                face["brushes"] = sorted(set(face["brushes"]) | set(other["brushes"]))
                faces.remove(other)
                merged = True
                break
            if merged:
                break
    return faces


def _faces_touch(a: dict, b: dict) -> bool:
    """Same plane, and their rectangles meet (within half a unit)."""
    if abs(a["dist"] - b["dist"]) > 0.01 or any(abs(a["normal"][i] - b["normal"][i]) > 0.001 for i in range(3)):
        return False
    return (a["along"][0] <= b["along"][1] + 0.5 and b["along"][0] <= a["along"][1] + 0.5
            and a["z"][0] <= b["z"][1] + 0.5 and b["z"][0] <= a["z"][1] + 0.5)


# ---------------------------------------------------------------- the floor scan


class Builder:
    """One map's build. Holds the per-column brush cache the whole pass reuses."""

    def __init__(self, bsp: BspCollision, spacing: float, max_drop: float,
                 allow_crouch: bool = False) -> None:
        self.bsp = bsp
        self.step = spacing * UNITS_PER_METRE
        self.spacing = spacing
        self.max_drop = max_drop * UNITS_PER_METRE
        self.allow_crouch = allow_crouch
        self.stats = BuildStats()
        self._column_brushes: dict[tuple[int, int], list[int]] = {}
        ## `trigger_hurt` volumes. They are brush models, so they are absent from the
        ## world tree the floor scan reads and have to be subtracted explicitly.
        self.hazards = self.bsp.brush_model_entities(HAZARD_CLASSNAMES)

    # -- inputs -------------------------------------------------------------

    def column_brushes(self, cell: tuple[int, int], x: float, y: float,
                       low: float, high: float) -> list[int]:
        """Every world brush a full-height column of the map could touch, cached."""
        cached = self._column_brushes.get(cell)
        if cached is not None:
            return cached
        mins = (x + STAND_MINS[0] - 1.0, y + STAND_MINS[1] - 1.0, low + STAND_MINS[2] - 1.0)
        maxs = (x + STAND_MAXS[0] + 1.0, y + STAND_MAXS[1] + 1.0, high + STAND_MAXS[2] + 1.0)
        found = sorted(self.bsp._leaf_brushes_in_box(mins, maxs))  # noqa: SLF001
        self._column_brushes[cell] = found
        return found

    # -- the scan -----------------------------------------------------------

    def scan_column(self, cell: tuple[int, int], x: float, y: float,
                    low: float, high: float) -> list[Waypoint]:
        """Every height in this column a standing player box comes to rest at."""
        brushes = self.column_brushes(cell, x, y, low, high)
        self.stats.columns += 1
        found: list[Waypoint] = []
        for hull, maxs in self._hulls():
            for _span_low, span_high in solid_spans(self.bsp, x, y, brushes, STAND_MINS, maxs):
                if span_high < low - 64.0 or span_high > high + 64.0:
                    continue
                self.stats.proposals += 1
                waypoint = self._confirm(cell, x, y, span_high, hull, maxs, brushes)
                if waypoint is None:
                    continue
                if any(abs(waypoint.z - other.z) < SAME_FLOOR_EPSILON for other in found):
                    continue
                found.append(waypoint)
            if found and hull == HULL_STANDING:
                # Crouch spots are only wanted where standing has already failed, and
                # a column with a standing floor is served by it.
                break
        found.sort(key=lambda point: point.z)
        return found

    def _hulls(self) -> list[tuple[int, Sequence[float]]]:
        hulls: list[tuple[int, Sequence[float]]] = [(HULL_STANDING, STAND_MAXS)]
        if self.allow_crouch:
            hulls.append((HULL_CROUCHING, CROUCH_MAXS))
        return hulls

    def _confirm(self, cell: tuple[int, int], x: float, y: float, proposed: float,
                 hull: int, maxs: Sequence[float], brushes: Sequence[int],
                 nudged: bool = False) -> Waypoint | None:
        """Drop the real box onto a proposed floor and report where it actually rests.

        `nudged` marks the flush retry's own call, which does not retry again."""
        start = (x, y, proposed + CONFIRM_ABOVE)
        end = (x, y, proposed - CONFIRM_BELOW)
        trace = self.bsp.trace_box(start, end, STAND_MINS, maxs, brushes=brushes)
        self.stats.floor_traces += 1
        if trace.start_solid and not nudged:
            self.stats.confirm_start_solid += 1
            # `bsp_trace` marks `start_outside` only for `d1 > 0`, as `cm_trace.c` does,
            # so a box face exactly coplanar with a brush face is `start_solid` though
            # nothing overlaps. `solid_spans` shrinks every brush by
            # `SURFACE_CLIP_EPSILON`, so the proposal never saw that contact, and the
            # lattice origin (`mins + step/2`) with a 14-unit half-width lands box
            # faces on the 16-unit grid mapper geometry snaps to. Move the lattice point
            # 0.01 away from the contact instead: the waypoint is stored there, so the
            # `_lift` probe and every link sweep start clear of the face as well.
            for nudge_x, nudge_y in FLUSH_NUDGES:
                waypoint = self._confirm(cell, x + nudge_x, y + nudge_y, proposed, hull, maxs,
                                         brushes, nudged=True)
                if waypoint is not None:
                    self.stats.confirm_flush_recovered += 1
                    return waypoint
            return None
        if trace.start_solid or trace.fraction >= 1.0 or trace.plane_normal is None:
            return None
        if trace.plane_normal[2] < MOVEMENT["max_walkable_normal_z"]:
            self.stats.rejected_slope += 1
            return None
        rest = trace.end
        contents = self.bsp.box_contents(rest, STAND_MINS, maxs, brushes=brushes)
        if contents & (bsp_trace_module.CONTENTS_LAVA | bsp_trace_module.CONTENTS_SLIME):
            self.stats.rejected_liquid += 1
            return None
        content = CONTENT_WATER if contents & bsp_trace_module.CONTENTS_WATER else CONTENT_DRY
        if content == CONTENT_WATER:
            # Swimming is S3.4. A waypoint under water is withheld rather than offered
            # as dry ground a bot would drown walking to.
            self.stats.rejected_liquid += 1
            return None
        if any(self.bsp.box_touches_entity(hazard, rest, STAND_MINS, maxs)
               for hazard in self.hazards):
            self.stats.rejected_hazard += 1
            return None
        ## The map's outer hull is flat on top and its every column has a "floor" there.
        ## On dm_hangemhigh that roof was 4,839 waypoints and the second-largest island
        ## in the graph. A leaf outside the sealed world has no PVS cluster, so the
        ## compiler's own answer to "is this inside the map" is the one used here.
        cluster = self.bsp.point_cluster((rest[0], rest[1], rest[2]))
        if cluster < 0:
            self.stats.rejected_outside += 1
            return None
        return Waypoint(
            x=rest[0], y=rest[1], z=rest[2], cell=cell, hull=hull, content=content,
            cluster=cluster,
            floor_normal_z=trace.plane_normal[2],
            lift=self._lift(rest, maxs, brushes),
        )

    def _lift(self, origin: Sequence[float], maxs: Sequence[float],
              brushes: Sequence[int]) -> float:
        """How far the box can rise before a horizontal sweep, capped at the step height.

        `PM_StepSlideMove` lifts by `STEPSIZE` and slides; under a low ceiling it gets
        less, and so does the step it can make. Measuring it once per waypoint keeps the
        link test from promising a step that the ceiling forbids.
        """
        step = MOVEMENT["step_height"]
        above = (origin[0], origin[1], origin[2] + step)
        trace = self.bsp.trace_box(origin, above, STAND_MINS, maxs, brushes=brushes)
        self.stats.floor_traces += 1
        if trace.start_solid:
            return 0.0
        return step * max(0.0, min(1.0, trace.fraction))

    # -- links --------------------------------------------------------------

    def link(self, source: Waypoint, target: Waypoint,
             brushes: Sequence[int]) -> int | None:
        """The travel type from `source` to `target`, or None when it is not traversable."""
        rise = target.z - source.z
        step = MOVEMENT["step_height"]
        if rise > min(source.lift, step):
            return None
        if rise < -step:
            if -rise > self.max_drop:
                return None
            return TRAVEL["walk_off_ledge"] if self._walk_off(source, target, brushes) else None
        return TRAVEL["walk"] if self._walk(source, target, brushes) else None

    def _walk(self, source: Waypoint, target: Waypoint, brushes: Sequence[int]) -> bool:
        """A step or a flat run: the box lifted, slid across, and the floor under the middle.

        `PM_StepSlideMove` lifts the body by `STEPSIZE` from where it stands, so a body on
        the lower floor goes across at that floor plus what its ceiling lets it rise, and
        no higher. The sweep therefore sits at the highest height both ends allow, which is
        `min(z + lift)`. The sweep at the higher floor plus the smaller lift was wrong twice:
        under a low ceiling it started the lower end's box above the headroom that end had
        measured, so a clear step began solid; and it refused a rise larger than the higher
        end's headroom, although the body never passes under that ceiling at the low height.
        The sweep must still clear the higher floor, or the step is not one.
        """
        height = min(source.z + source.lift, target.z + target.lift)
        if height < max(source.z, target.z):
            return False
        start = (source.x, source.y, height)
        end = (target.x, target.y, height)
        sweep = self.bsp.trace_box(start, end, STAND_MINS, STAND_MAXS, brushes=brushes)
        self.stats.link_traces += 1
        if sweep.start_solid or sweep.fraction < 1.0:
            return False
        # A hole between two neighbouring floors is narrower than the grid but not
        # necessarily narrower than the box, so the midpoint is dropped as well.
        middle = ((source.x + target.x) * 0.5, (source.y + target.y) * 0.5, height)
        depth = min(source.z, target.z) - MOVEMENT["step_height"] - 4.0
        floor = self.bsp.trace_box(
            middle, (middle[0], middle[1], depth), STAND_MINS, STAND_MAXS, brushes=brushes)
        self.stats.link_traces += 1
        if floor.start_solid or floor.fraction >= 1.0 or floor.plane_normal is None:
            return False
        if floor.plane_normal[2] < MOVEMENT["max_walkable_normal_z"]:
            return False
        lowest = min(source.z, target.z) - MOVEMENT["step_height"]
        return lowest <= floor.end[2] <= max(source.z, target.z) + 1.0

    def _walk_off(self, source: Waypoint, target: Waypoint, brushes: Sequence[int]) -> bool:
        """A ledge the bot walks off and falls from. No jump, so no follower change."""
        lift = source.lift
        height = source.z + lift
        start = (source.x, source.y, height)
        over = (target.x, target.y, height)
        sweep = self.bsp.trace_box(start, over, STAND_MINS, STAND_MAXS, brushes=brushes)
        self.stats.link_traces += 1
        if sweep.start_solid or sweep.fraction < 1.0:
            return False
        landing = self.bsp.trace_box(
            over, (target.x, target.y, target.z - 2.0), STAND_MINS, STAND_MAXS, brushes=brushes)
        self.stats.link_traces += 1
        if landing.start_solid or landing.fraction >= 1.0:
            return False
        return abs(landing.end[2] - target.z) <= 2.0

    # -- bag stand seats (MAP-BR-ROB-001 D8) --------------------------------

    def area_brushes(self, points: Sequence[Waypoint | tuple[float, float]],
                     low: float, high: float) -> list[int]:
        """`column_brushes` for the footprint of several columns at once, uncached.

        A seat is off the lattice, so the cached per-cell sets (each a grid column's own
        footprint) are not its column; and a link from a seat is swept over the box both
        ends span, which is what this asks the tree for."""
        xs = [point.x if isinstance(point, Waypoint) else point[0] for point in points]
        ys = [point.y if isinstance(point, Waypoint) else point[1] for point in points]
        mins = (min(xs) + STAND_MINS[0] - 1.0, min(ys) + STAND_MINS[1] - 1.0, low + STAND_MINS[2] - 1.0)
        maxs = (max(xs) + STAND_MAXS[0] + 1.0, max(ys) + STAND_MAXS[1] + 1.0, high + STAND_MAXS[2] + 1.0)
        return sorted(self.bsp._leaf_brushes_in_box(mins, maxs))  # noqa: SLF001

    def seat_floors(self, cell: tuple[int, int], x: float, y: float, low: float, high: float,
                    window: tuple[float, float]) -> list[Waypoint]:
        """`scan_column` at an arbitrary (x, y): every floor whose box origin lies in `window`.

        The same proposal (`solid_spans`) and the same confirmation (`_confirm`: the box
        dropped onto it, the slope, liquid, hazard and outside-the-map rules), so a seat is
        floor by exactly the rule a grid waypoint is."""
        brushes = self.area_brushes([(x, y)], low, high)
        found: list[Waypoint] = []
        for hull, maxs in self._hulls():
            for _span_low, span_high in solid_spans(self.bsp, x, y, brushes, STAND_MINS, maxs):
                if span_high < window[0] - CONFIRM_BELOW or span_high > window[1] + CONFIRM_ABOVE:
                    continue
                waypoint = self._confirm(cell, x, y, span_high, hull, maxs, brushes)
                if waypoint is None or not window[0] <= waypoint.z <= window[1]:
                    continue
                if any(abs(waypoint.z - other.z) < SAME_FLOOR_EPSILON for other in found):
                    continue
                found.append(waypoint)
            if found and hull == HULL_STANDING:
                break
        found.sort(key=lambda point: point.z)
        return found

    def bag_seats(self, bag: Sequence[float], origin_x: float, origin_y: float,
                  by_cell: dict[tuple[int, int], list[Waypoint]], prior: Sequence[Waypoint],
                  low: float, high: float) -> dict:
        """The seats of one bag: waypoints in its touch band, a few along each face.

        The touch box (`touches_bag`) is a rectangle of player origins round the bag, x from
        -50 to +44 and y from -36 to +36 units, unrotated. Along each of its four edges the
        seats sit at the grid's own columns (an x edge) or rows (a y edge), `SEAT_INSET` inside
        the box. At each such place the search starts at the edge and steps inward, toward the
        bag, until a floor in the box's height (the bag's origin +-36 units) takes the body
        (`seat_floors`); the outermost such floor is the seat, because it is the one nearest the
        open floor in front of the face. When the search had to step past something to get there,
        the seat is taken `SEAT_CLEARANCE` further in if the same floors are still there, so that a
        link sweeping into it does not end against that face. The search stops at the bag's own
        line, where the opposite face's search takes over.

        A floor is not seated when the world's solid brushes hide the bag from it
        (`bag_in_world_sight`: no breakable can open that), when a waypoint already stands
        there (a grid waypoint, an earlier bag's seat in `prior` or this bag's, within a unit and
        on the same floor), or when the grid already serves
        it: a grid waypoint on the same floor within one step that touches the bag, sees it
        past the world, and is linked to the seat both ways (`redundant`).

        Breakables are brush models, absent from the world tree the floor scan reads, so a seat
        inside one is offered here like any grid waypoint inside one, and the engine check marks
        it conditional on that entity (`navgraph_conditional_check.gd` pass 2). Returns
        `{seats: [(Waypoint, face)], redundant, world_hidden}`; `face` names the side of the
        bag in Godot axes (`+x` is source -x)."""
        bx, by, bz = bag
        window = (bz - TOUCH_HALF_Z, bz + TOUCH_HALF_Z)
        step = self.step

        def lattice(start: float, first: float, last: float) -> list[float]:
            """The grid lines `start + k * step` strictly inside [first, last]."""
            k = math.ceil((first - start) / step)
            out = []
            while start + k * step <= last:
                out.append(start + k * step)
                k += 1
            return out

        along_x = lattice(origin_x, bx + TOUCH_MIN_X + SEAT_INSET, bx + TOUCH_MAX_X - SEAT_INSET)
        along_y = lattice(origin_y, by - TOUCH_HALF_Y + SEAT_INSET, by + TOUCH_HALF_Y - SEAT_INSET)
        ## (face, the edge's coordinate, the inward direction, the axis the edge is normal to).
        faces = (
            ("+x", bx + TOUCH_MIN_X + SEAT_INSET, 1.0, 0),
            ("-x", bx + TOUCH_MAX_X - SEAT_INSET, -1.0, 0),
            ("-z", by - TOUCH_HALF_Y + SEAT_INSET, 1.0, 1),
            ("+z", by + TOUCH_HALF_Y - SEAT_INSET, -1.0, 1),
        )
        seats: list[tuple[Waypoint, str]] = []
        redundant = 0
        world_hidden = 0
        for face, edge, inward, axis in faces:
            reach = abs(bag[axis] - edge)
            for along in (along_y if axis == 0 else along_x):

                def floors_at(depth: float) -> tuple[tuple[int, int], list[Waypoint], int]:
                    """The floors at this depth that touch the bag and see it past the world."""
                    normal = edge + inward * depth
                    x, y = (normal, along) if axis == 0 else (along, normal)
                    cell = (int(round((x - origin_x) / step)), int(round((y - origin_y) / step)))
                    floors = [w for w in self.seat_floors(cell, x, y, low, high, window)
                              if touches_bag((w.x, w.y, w.z), bag)]
                    seen = [w for w in floors if bag_in_world_sight(self.bsp, (w.x, w.y, w.z), bag)]
                    return cell, seen, len(floors) - len(seen)

                depth = 0.0
                while depth <= reach + 1e-9:
                    cell, floors, hidden = floors_at(depth)
                    world_hidden += hidden
                    if floors and depth > 0.0:
                        # The search stepped past something to get here, so the body is within a step
                        # of its face, and a sweep that ends within SURFACE_CLIP_EPSILON of a face
                        # stops short: links INTO the seat would fail. Take the seat a little further
                        # in when the same floors are still there.
                        for extra in (SEAT_CLEARANCE, SEAT_CLEARANCE * 0.5):
                            if depth + extra > reach + 1e-9:
                                continue
                            clear_cell, clear = floors_at(depth + extra)[:2]
                            if len(clear) == len(floors) and all(
                                    abs(a.z - b.z) < SAME_FLOOR_EPSILON for a, b in zip(clear, floors)):
                                cell, floors = clear_cell, clear
                                break
                    seated = bool(floors)
                    for waypoint in floors:
                        nearby = [other for dx in (-1, 0, 1) for dy in (-1, 0, 1)
                                  for other in by_cell.get((cell[0] + dx, cell[1] + dy), ())]
                        nearby += list(prior) + [seat for seat, _face in seats]
                        if any(math.dist((other.x, other.y), (waypoint.x, waypoint.y)) <= 1.0
                               and abs(other.z - waypoint.z) < SAME_FLOOR_EPSILON
                               for other in nearby):
                            continue
                        if self._served(waypoint, bag, cell, by_cell, low, high):
                            redundant += 1
                            continue
                        seats.append((waypoint, face))
                    if seated:
                        break
                    depth += SEAT_DEPTH_STEP
        return {"seats": seats, "redundant": redundant, "world_hidden": world_hidden}

    def _served(self, seat: Waypoint, bag: Sequence[float], cell: tuple[int, int],
                by_cell: dict[tuple[int, int], list[Waypoint]], low: float, high: float) -> bool:
        """Whether a grid waypoint within one step already takes the bag where this seat would."""
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for other in by_cell.get((cell[0] + dx, cell[1] + dy), ()):
                    if math.dist((other.x, other.y), (seat.x, seat.y)) > self.step + 1e-6:
                        continue
                    if abs(other.z - seat.z) > MOVEMENT["step_height"]:
                        continue
                    origin = (other.x, other.y, other.z)
                    if not touches_bag(origin, bag) or not bag_in_world_sight(self.bsp, origin, bag):
                        continue
                    brushes = self.area_brushes([seat, other], low, high)
                    if self.link(seat, other, brushes) is not None and self.link(other, seat, brushes) is not None:
                        return True
        return False

    # -- ladders (AI-BR-CAMPAIGN-001) ---------------------------------------

    def ladder_column(self, face: dict, along: float) -> dict:
        """Where a body climbs this face at `along` (tangent units from the face's middle).

        The box keeps `LADDER_COLUMN_GAP` off the side's plane at every height, the way
        `CM_TraceThroughBrush` pushes that plane out by the box. Real ladders lean (`ladder_faces`), so
        that is a slanted line and not a plumb one, and a climber pressing into the face follows it. The
        foot is the lowest floor on the line from `LADDER_FOOT_BELOW` under the ladder's bottom up to its
        top, by the same proposal and confirmation a grid waypoint gets, so a ladder whose brush runs down
        into the floor has its foot on that floor. Returns `{foot, reach, lean}` (`reach`: the highest
        origin the box clears, at most `LADDER_AIR_REACH` of feet over the ladder's top: no contact above;
        `lean`: the line's flat (x, y) per unit of height), or `{reason}`:

        - `no_foot`: no floor to stand on;
        - `column_blocked`: the box does not fit, or cannot rise a step;
        - `foot_out_of_reach`: the box at the foot does not overlap the ladder's height;
        - `no_contact`: `CheckLadder`'s own sweep ends on a ladder side nowhere from the foot up to a
          step above it. A step, because a box lower than the brush's bottom edge meets that edge's
          bevel plane first (`noshader`, br_nonamecity #2964), and a body pressing forward steps up."""
        flat, normal = face["flat"], face["normal"]
        length = math.hypot(normal[0], normal[1])
        bottom, top = face["z"]
        middle = (face["along"][0] + face["along"][1]) * 0.5 + along
        offset = plane_offset(normal, STAND_MINS, STAND_MAXS)
        lean = (-flat[0] * normal[2] / length, -flat[1] * normal[2] / length)

        def line(height: float) -> tuple[float, float]:
            out = (face["dist"] + offset + LADDER_COLUMN_GAP - normal[2] * height) / length
            return face["tangent"][0] * middle + flat[0] * out, face["tangent"][1] * middle + flat[1] * out

        low = bottom - LADDER_FOOT_BELOW - STAND_MINS[2]
        high = top - STAND_MINS[2]
        x, y = line(bottom - STAND_MINS[2])
        foot = None
        # Twice: the line depends on the height of the foot, and the foot on where the line is.
        for _pass in range(2):
            brushes = self.area_brushes([(x, y), line(high + LADDER_AIR_REACH), line(low)], low, high + LADDER_AIR_REACH)
            spans = solid_spans(self.bsp, x, y, brushes, STAND_MINS, STAND_MAXS)
            # A span's top sits SURFACE_CLIP_EPSILON under where the box rests, hence the slack on `low`.
            tops = [span[1] for span in spans if low - 1.0 <= span[1] <= high]
            foot = None
            for proposed in tops:
                foot = self._confirm((-1, -1), x, y, proposed, HULL_STANDING, STAND_MAXS, brushes)
                if foot is not None:
                    break
            if foot is None:
                buried = not tops and any(span[0] <= high and span[1] >= low for span in spans)
                return {"reason": "column_blocked" if buried else "no_foot"}
            x, y = line(foot.z)
        if foot.feet_z >= top or foot.z + STAND_MAXS[2] <= bottom:
            return {"reason": "foot_out_of_reach"}
        for lift in (0.0, 1.0, MOVEMENT["step_height"] * 0.5, MOVEMENT["step_height"]):
            start = (foot.x + lean[0] * lift, foot.y + lean[1] * lift, foot.z + lift)
            ahead = (start[0] - flat[0] * LADDER_CONTACT_REACH, start[1] - flat[1] * LADDER_CONTACT_REACH, start[2])
            contact = self.bsp.trace_box(start, ahead, STAND_MINS, STAND_MAXS, brushes=brushes)
            if not contact.start_solid and contact.fraction < 1.0 and contact.shader.lower() in LADDER_SHADERS:
                break
        else:
            return {"reason": "no_contact"}
        climb = high + LADDER_AIR_REACH - foot.z
        rise = self.bsp.trace_box((foot.x, foot.y, foot.z),
                                  (foot.x + lean[0] * climb, foot.y + lean[1] * climb, high + LADDER_AIR_REACH),
                                  STAND_MINS, STAND_MAXS, brushes=brushes)
        if rise.start_solid or rise.end[2] <= foot.z + MOVEMENT["step_height"]:
            return {"reason": "column_blocked"}
        return {"foot": foot, "reach": rise.end[2], "lean": lean, "flat": flat}

    def ladder_gap(self, column: dict, point: Waypoint) -> float:
        """How far along the flat from the column the box first has floor under it, at `point`'s level or
        a step below it, from where he walks up."""
        foot, lean = column["foot"], column["lean"]
        climbed = point.z - foot.z
        x, y = foot.x + lean[0] * climbed, foot.y + lean[1] * climbed
        length = math.hypot(point.x - x, point.y - y)
        distance = 0.0
        while distance < length:
            at = (x + (point.x - x) * distance / length, y + (point.y - y) * distance / length)
            under = self.bsp.trace_box((at[0], at[1], point.z + 1.0), (at[0], at[1], point.z - MOVEMENT["step_height"]), STAND_MINS, STAND_MAXS)
            self.stats.link_traces += 1
            if not under.start_solid and under.fraction < 1.0:
                return distance
            distance += LADDER_GAP_STEP
        return length

    def ladder_exit(self, column: dict, point: Waypoint, up: bool = True) -> float | None:
        """How far over `point`'s origin a climber lets go for it, `LADDER_TOO_FAR` when the gap to its
        floor (`ladder_gap`) is not crossed from there, or None when the flat sweep at that height or the
        floor under it says no.

        Up, for a floor ahead of him, he goes as high as the column clears and `LADDER_EXIT_LIFT_MOST`
        allows, and is carried from there. For one on his side of the ladder only `LADDER_BACK_MOST` of the gap
        may lie behind him. Down he lets go `LADDER_EXIT_LIFT` over the level, and that has to carry the
        gap: past it, with no floor under him, he drops on to whatever is below (br_cobber: 14 units fell)."""
        foot, lean, flat = column["foot"], column["lean"], column["flat"]
        gap = self.ladder_gap(column, point)
        if up:
            highest = column["reach"] - point.z
            if highest < LADDER_EXIT_LIFT:
                return None
            length = max(math.hypot(point.x - foot.x, point.y - foot.y), 1.0)
            ahead = -((point.x - foot.x) * flat[0] + (point.y - foot.y) * flat[1]) / length
            if ahead > 0.0:
                lift = min(LADDER_EXIT_LIFT_MOST, highest)
                if _ladder_carry(lift) < gap:
                    return LADDER_TOO_FAR
            else:
                if gap * -ahead > LADDER_BACK_MOST:
                    return LADDER_TOO_FAR
                lift = LADDER_EXIT_LIFT
        else:
            if _ladder_carry(LADDER_EXIT_LIFT) < gap:
                return LADDER_TOO_FAR
            lift = LADDER_EXIT_LIFT
        height = point.z + lift
        over = (point.x, point.y, height)
        climbed = height - foot.z
        start = (foot.x + lean[0] * climbed, foot.y + lean[1] * climbed, height)
        sweep = self.bsp.trace_box(start, over, STAND_MINS, STAND_MAXS)
        self.stats.link_traces += 1
        if sweep.start_solid or sweep.fraction < 1.0:
            return None
        landing = self.bsp.trace_box(over, (point.x, point.y, point.z - 2.0), STAND_MINS, STAND_MAXS)
        self.stats.link_traces += 1
        if landing.start_solid or landing.fraction >= 1.0 or abs(landing.end[2] - point.z) > 2.0:
            return None
        return lift


# ---------------------------------------------------------------- the build


def build(bsp_path: Path, map_id: str, spacing: float = 1.0, max_drop: float = 4.0,
          allow_crouch: bool = False, progress: bool = False,
          reproducible: bool = False, bag_seats: str = "auto", ladders: str = "auto") -> NavGraph:
    """The graph of one map. `bag_seats` (`BAG_SEAT_MODES`) says whether the Bank Robbery bags get
    stand seats (`_seat_bags`); a map with no bag, or one the mode leaves out, builds exactly as
    it did before seats existed. `ladders` (`LADDER_MODES`) says whether its ladder faces get records
    (`_ladder_links`); a map with no ladder surface builds exactly as it did before they existed."""
    if ladders not in LADDER_MODES:
        raise NavGraphError(f"ladder mode {ladders!r} is not one of {LADDER_MODES}")
    bsp = BspCollision.load(bsp_path)
    if not bsp.models:
        raise NavGraphError("bsp has no models")
    model = bsp.models[0]
    mins, maxs = model["mins"], model["maxs"]
    builder = Builder(bsp, spacing, max_drop, allow_crouch)
    step = builder.step
    origin_x = mins[0] + step * 0.5
    origin_y = mins[1] + step * 0.5
    columns = max(1, int(math.floor((maxs[0] - mins[0]) / step)))
    rows = max(1, int(math.floor((maxs[1] - mins[1]) / step)))

    started = time.perf_counter()
    by_cell: dict[tuple[int, int], list[Waypoint]] = {}
    waypoints: list[Waypoint] = []
    for ix in range(columns):
        if progress and ix % 10 == 0:
            print(f"  column {ix}/{columns} waypoints={len(waypoints)}", file=sys.stderr)
        x = origin_x + ix * step
        for iy in range(rows):
            y = origin_y + iy * step
            found = builder.scan_column((ix, iy), x, y, mins[2], maxs[2])
            if not found:
                continue
            by_cell[(ix, iy)] = found
            waypoints.extend(found)
    builder.stats.seconds_floor = time.perf_counter() - started

    ## Identity is the scan order, and the scan order is a property of the grid rather
    ## than of the machine: the same BSP and spacing give the same ids every time (G5).
    index_of: dict[int, int] = {}
    for index, waypoint in enumerate(waypoints):
        index_of[id(waypoint)] = index

    started = time.perf_counter()
    links: list[Link] = []
    for (ix, iy), sources in by_cell.items():
        for dx, dy in NEIGHBOURS:
            targets = by_cell.get((ix + dx, iy + dy))
            if not targets:
                continue
            brushes = sorted(set(builder._column_brushes[(ix, iy)])  # noqa: SLF001
                             | set(builder._column_brushes[(ix + dx, iy + dy)]))
            for source in sources:
                for target in targets:
                    forward = builder.link(source, target, brushes)
                    backward = builder.link(target, source, brushes)
                    a, b = index_of[id(source)], index_of[id(target)]
                    if forward is not None and forward == backward:
                        links.append(Link(a, b, forward | BIDIRECTIONAL,
                                          _cost(source, target, forward, spacing)))
                        continue
                    if forward is not None:
                        links.append(Link(a, b, forward, _cost(source, target, forward, spacing)))
                    if backward is not None:
                        links.append(Link(b, a, backward, _cost(target, source, backward, spacing)))
    builder.stats.seconds_links = time.perf_counter() - started

    ## Bag stand seats go after the whole grid, waypoints and links both, so every grid id and
    ## every grid link record is what it is without them.
    seat_report = None
    if bag_seats_wanted(bag_seats, map_id):
        bags = bag_origins(bsp)
        if bags:
            seat_report = _seat_bags(builder, bags, origin_x, origin_y, by_cell, waypoints, links,
                                     index_of, mins[2], maxs[2], spacing)

    island = components(len(waypoints), [(l.source, l.target, l.travel) for l in links])
    roots = {root: index for index, root in enumerate(sorted(set(island)))}
    graph = NavGraph(
        components=[roots[root] for root in island],
        map_id=map_id,
        spacing=spacing,
        origin=(-origin_x / UNITS_PER_METRE, origin_y / UNITS_PER_METRE),
        waypoints=waypoints,
        links=links,
        stats=builder.stats,
    )
    graph.header = {
        "schema_version": SCHEMA_VERSION,
        "builder_version": BUILDER_VERSION,
        "map_id": map_id,
        "bsp_sha256": hashlib.sha256(Path(bsp_path).read_bytes()).hexdigest(),
        "bsp_name": Path(bsp_path).name,
        "spacing": spacing,
        "max_drop": max_drop,
        "allow_crouch": allow_crouch,
        "movement": dict(MOVEMENT),
        "units_per_metre": UNITS_PER_METRE,
        # Godot coordinates, `map_entity_body.gd:to_godot`: (-x, z, y) / 32.
        "grid_origin_godot": [graph.origin[0], graph.origin[1]],
        "waypoint_count": len(waypoints),
        "component_count": len(roots),
        "largest_component": max((graph.components.count(index) for index in roots.values()), default=0),
        "link_count": len(links),
        "directed_link_count": sum(2 if link.travel & BIDIRECTIONAL else 1 for link in links),
        "columns": columns,
        "rows": rows,
        "bounds_godot": _bounds_godot(waypoints),
        "stats": {
            "columns_scanned": builder.stats.columns,
            "floor_traces": builder.stats.floor_traces,
            "link_traces": builder.stats.link_traces,
            "proposals": builder.stats.proposals,
            "rejected_slope": builder.stats.rejected_slope,
            "rejected_hazard": builder.stats.rejected_hazard,
            "rejected_liquid": builder.stats.rejected_liquid,
            "rejected_outside": builder.stats.rejected_outside,
            "confirm_start_solid": builder.stats.confirm_start_solid,
            "confirm_flush_recovered": builder.stats.confirm_flush_recovered,
            "seconds_floor": round(builder.stats.seconds_floor, 3),
            "seconds_links": round(builder.stats.seconds_links, 3),
        },
    }
    if seat_report is not None:
        graph.header["bag_seats"] = seat_report
    ## After the seats, the islands and the header's counts, and read only: no id, no link record, no
    ## island and no number in the header moves. (Its traces do count on `graph.stats`, read before this.)
    faces = ladder_faces(bsp) if ladders == "auto" else []
    if faces:
        graph.ladders, graph.header["ladders"] = _ladder_links(builder, faces, waypoints)
        graph.ladders = ladders_with_a_way_back(len(waypoints), [(link.source, link.target, link.travel) for link in graph.links],
                                                graph.ladders, graph.header["ladders"])
        graph.header["ladders"]["link_count"] = len(graph.ladders)
    if reproducible:
        ## The two wall-clock values are the only part of the header two honest builds of one
        ## input disagree on (the loader reads neither: `navgraph_navigation.gd` takes
        ## builder_version, movement, map_id, spacing and grid_origin_godot).
        del graph.header["stats"]["seconds_floor"]
        del graph.header["stats"]["seconds_links"]
    return graph


def _seat_bags(builder: Builder, bags: Sequence[dict], origin_x: float, origin_y: float,
               by_cell: dict[tuple[int, int], list[Waypoint]], waypoints: list[Waypoint],
               links: list[Link], index_of: dict[int, int], low: float, high: float,
               spacing: float) -> dict:
    """Seat every bag (`Builder.bag_seats`), append the seats and their links, and report them.

    The seats are appended to `waypoints` after the grid's and their links to `links` after the
    grid's. Each seat is linked to every grid waypoint and every other seat within one diagonal
    grid step (horizontally), by `Builder.link` asked both ways exactly as the grid loop asks it,
    one bidirectional record where both ways agree. The header block this returns names each
    bag's seats by position (Godot feet), since the prune renumbers waypoints."""
    reach = builder.step * math.sqrt(2.0) + 1e-6
    report_bags = []
    seats: list[Waypoint] = []
    for bag in bags:
        found = builder.bag_seats(bag["origin"], origin_x, origin_y, by_cell, seats, low, high)
        rows = []
        for seat, face in found["seats"]:
            seats.append(seat)
            rows.append({"face": face,
                         "feet_godot": [round(value, 4) for value in to_godot(seat.x, seat.y, seat.feet_z)]})
        report_bags.append({
            "entity_index": bag["entity_index"],
            "bag_godot": [round(value, 4) for value in to_godot(*bag["origin"])],
            "seats": rows,
            "skipped_served": found["redundant"],
            "skipped_world_hidden": found["world_hidden"],
        })
    first_link = len(links)
    for seat in seats:
        index_of[id(seat)] = len(waypoints)
        waypoints.append(seat)
    for number, seat in enumerate(seats):
        cell = seat.cell
        others: list[Waypoint] = []
        for dx in (-2, -1, 0, 1, 2):
            for dy in (-2, -1, 0, 1, 2):
                others.extend(by_cell.get((cell[0] + dx, cell[1] + dy), ()))
        others.extend(seats[number + 1:])
        for other in others:
            if math.dist((seat.x, seat.y), (other.x, other.y)) > reach:
                continue
            brushes = builder.area_brushes([seat, other], low, high)
            forward = builder.link(seat, other, brushes)
            backward = builder.link(other, seat, brushes)
            a, b = index_of[id(seat)], index_of[id(other)]
            if forward is not None and forward == backward:
                links.append(Link(a, b, forward | BIDIRECTIONAL, _cost(seat, other, forward, spacing)))
                continue
            if forward is not None:
                links.append(Link(a, b, forward, _cost(seat, other, forward, spacing)))
            if backward is not None:
                links.append(Link(b, a, backward, _cost(other, seat, backward, spacing)))
    return {
        "bags": report_bags,
        "seat_count": len(seats),
        "seat_link_count": len(links) - first_link,
    }


def _ladder_links(builder: Builder, faces: Sequence[dict], waypoints: Sequence[Waypoint]) -> tuple[list[tuple], dict]:
    """The `SGNL` records of these faces (`ladder_section_bytes`), and the header's `ladders` block.

    A column at the face's middle, then at `LADDER_COLUMN_STEP` steps towards each end, until one
    gives records (`_ladder_face_records`). A face with none counts the reason its middle gave, or
    `duplicate` when a wider face already holds every pair it found: one directed pair has one
    record, from the widest face that offers it, or the runtime could not say which column it means.
    `rejected` counts faces under those reasons, and under `exit_too_far` single directed pairs."""
    cells: dict[tuple[int, int], list[int]] = {}
    for index, waypoint in enumerate(waypoints):
        if waypoint.hull == HULL_STANDING:
            cells.setdefault(_ladder_cell(waypoint.x, waypoint.y), []).append(index)
    found: list[list[tuple]] = []
    reasons: list[str] = []
    too_far = 0
    for number, face in enumerate(faces):
        half = (face["along"][1] - face["along"][0]) * 0.5
        offsets = [0.0]
        step = LADDER_COLUMN_STEP
        while step <= half:
            offsets += [step, -step]
            step += LADDER_COLUMN_STEP
        reason = ""
        records: list[tuple] = []
        column: dict = {}
        for offset in offsets:
            column = builder.ladder_column(face, offset)
            if "reason" in column:
                reason = reason or column["reason"]
                continue
            records, failure = _ladder_face_records(builder, face, number, column, waypoints, cells)
            if records:
                break
            reason = reason or failure
        too_far += column.get("too_far", 0)
        found.append(records)
        reasons.append(reason)
    widest: dict[tuple[int, int], int] = {}
    for number, records in enumerate(found):
        width = faces[number]["along"][1] - faces[number]["along"][0]
        for record in records:
            holder = widest.get((record[0], record[1]))
            if holder is None or width > faces[holder]["along"][1] - faces[holder]["along"][0]:
                widest[(record[0], record[1])] = number
    kept: list[tuple] = []
    rejected: dict[str, int] = {}
    rows: list[dict] = []
    for number, face in enumerate(faces):
        records = [record for record in found[number] if widest[(record[0], record[1])] == number]
        kept.extend(records)
        reason = None
        if not records:
            reason = "duplicate" if found[number] else reasons[number]
            rejected[reason] = rejected.get(reason, 0) + 1
        middle = (face["along"][0] + face["along"][1]) * 0.5
        out = (face["dist"] - face["normal"][2] * face["z"][0]) / math.hypot(face["normal"][0], face["normal"][1])
        centre = to_godot(face["tangent"][0] * middle + face["flat"][0] * out,
                          face["tangent"][1] * middle + face["flat"][1] * out, face["z"][0])
        rows.append({"brushes": list(face["brushes"]), "first_side": face["first_side"],
                     "bottom_godot": [round(value, 4) for value in centre],
                     "top_y": round(face["z"][1] / UNITS_PER_METRE, 4),
                     "normal_godot": [round(-face["flat"][0], 4), round(face["flat"][1], 4)],
                     "width": round((face["along"][1] - face["along"][0]) / UNITS_PER_METRE, 4),
                     "links": len(records), "reason": reason})
    if too_far:
        rejected["exit_too_far"] = too_far
    return kept, {"faces": rows, "link_count": len(kept), "rejected": dict(sorted(rejected.items()))}


def _ladder_carry(lift: float) -> float:
    """The flat gap a body letting go `lift` over a level crosses before it is down on it (`LADDER_LEAVE_SPEED`)."""
    air = math.sqrt(2.0 * lift / MOVEMENT["gravity"])
    return LADDER_LEAVE_SPEED * air + 0.5 * LADDER_AIR_ACCELERATE * air * air


def _ladder_cell(x: float, y: float) -> tuple[int, int]:
    return int(math.floor(x / LADDER_EXIT_RADIUS)), int(math.floor(y / LADDER_EXIT_RADIUS))


def _ladder_face_records(builder: Builder, face: dict, number: int, column: dict, waypoints: Sequence[Waypoint],
                         cells: dict[tuple[int, int], list[int]]) -> tuple[list[tuple], str]:
    """The records of one column, or `([], reason)`: `no_foot_waypoint`, or `no_exit`.

    The foot waypoint is the nearest on the foot's floor that `link` joins to the foot both ways. Exits are the waypoints above a step over the foot that the climber can leave for within
    the column's reach (`ladder_exit_clear`), in levels of `LADDER_LEVEL_BAND`, the
    `LADDER_KEEP` nearest of each. The foot waypoint joins every exit of the lowest level, and that
    level's nearest every exit of the next: an up record and a down record for each. A pair whose
    feet are a step or less apart gets none: the runtime reads it as a walk (`travel_between` wants
    |dy| > step), and a level's nearest need not be its lowest. A column left with no pair at all is
    `no_exit`."""
    foot = column["foot"]
    step = MOVEMENT["step_height"]
    cell = _ladder_cell(foot.x, foot.y)
    near: list[tuple[float, int]] = []
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for index in cells.get((cell[0] + dx, cell[1] + dy), ()):
                flat = math.dist((foot.x, foot.y), (waypoints[index].x, waypoints[index].y))
                if flat <= LADDER_EXIT_RADIUS:
                    near.append((flat, index))
    near.sort()
    lower = None
    for flat, index in near:
        point = waypoints[index]
        if flat > LADDER_FOOT_RADIUS or abs(point.z - foot.z) > step:
            continue
        brushes = builder.area_brushes([foot, point], min(foot.z, point.z) - step - CONFIRM_ABOVE,
                                       max(foot.z, point.z) + step)
        if builder.link(foot, point, brushes) is None or builder.link(point, foot, brushes) is None:
            continue
        lower = index
        break
    if lower is None:
        return [], "no_foot_waypoint"
    exits: list[tuple[float, int]] = []
    up_lift: dict[int, float] = {}
    too_far = 0
    for flat, index in near:
        if waypoints[index].feet_z > foot.feet_z + step:
            lift = builder.ladder_exit(column, waypoints[index])
            if lift == LADDER_TOO_FAR:
                too_far += 1
            elif lift is not None:
                up_lift[index] = lift
                exits.append((flat, index))
    column["too_far"] = too_far
    if not exits:
        return [], "no_exit"
    levels: list[list[tuple[float, int]]] = []
    for flat, index in sorted(exits, key=lambda row: (waypoints[row[1]].z, row[1])):
        if levels and waypoints[index].z - waypoints[levels[-1][0][1]].z <= LADDER_LEVEL_BAND:
            levels[-1].append((flat, index))
        else:
            levels.append([(flat, index)])
    godot_x, _y, godot_z = to_godot(foot.x, foot.y, 0.0)
    into = (face["flat"][0], -face["flat"][1])  # -flat, in Godot's (x, z): source x changes sign.

    def record(source: int, target: int, lift: float) -> tuple:
        exit_y = (waypoints[target].feet_z + lift) / UNITS_PER_METRE
        return (source, target, number, godot_x, godot_z, into[0], into[1], exit_y)

    records: list[tuple] = []
    first = lower
    for level in levels:
        level.sort()
        kept = [index for _flat, index in level[:LADDER_KEEP]]
        for index in kept:
            if abs(waypoints[index].feet_z - waypoints[lower].feet_z) <= step:
                continue
            records.append(record(lower, index, up_lift[index]))
            # The foot waypoint is on the foot's floor: the ladder itself takes him down onto it.
            lift = LADDER_EXIT_LIFT if lower == first else builder.ladder_exit(column, waypoints[lower], up=False)
            if lift == LADDER_TOO_FAR:
                column["too_far"] += 1
            elif lift is not None:
                records.append(record(index, lower, lift))
        lower = kept[0]
    return records, "" if records else "no_exit"


def _cost(source: Waypoint, target: Waypoint, travel: int, spacing: float) -> float:
    flat = math.dist((source.x, source.y), (target.x, target.y)) / UNITS_PER_METRE
    drop = (source.z - target.z) / UNITS_PER_METRE
    if travel == TRAVEL["walk_off_ledge"]:
        # A drop is quick but uncontrolled; half a metre of cost per metre fallen keeps
        # a bot on the stairs when the stairs are there.
        return flat + max(0.0, drop) * 0.5 + spacing
    return math.dist((source.x, source.y, source.z), (target.x, target.y, target.z)) / UNITS_PER_METRE


def to_godot(x: float, y: float, z: float) -> tuple[float, float, float]:
    """`map_entity_body.gd:to_godot`. The one conversion the whole file is written in."""
    return (-x / UNITS_PER_METRE, z / UNITS_PER_METRE, y / UNITS_PER_METRE)


def _bounds_godot(waypoints: Sequence[Waypoint]) -> list[list[float]]:
    if not waypoints:
        return [[0.0, 0.0, 0.0], [0.0, 0.0, 0.0]]
    points = [to_godot(w.x, w.y, w.feet_z) for w in waypoints]
    return [
        [min(p[axis] for p in points) for axis in range(3)],
        [max(p[axis] for p in points) for axis in range(3)],
    ]


# ---------------------------------------------------------------- the file


def write(graph: NavGraph, path: Path) -> Path:
    """Write the graph as blocks Godot can read with one `to_float32_array` each.

    Record-at-a-time reading in GDScript costs a call per field; four contiguous blocks
    cost four buffer reads and four native conversions, which is what keeps the load
    inside S6's 100 ms.
    """
    positions: list[tuple[float, float, float]] = []
    attributes: list[tuple[int, int, int, int]] = []
    for index, waypoint in enumerate(graph.waypoints):
        positions.append(to_godot(waypoint.x, waypoint.y, waypoint.feet_z))
        attributes.append((waypoint.hull, waypoint.content, waypoint.cluster,
                           graph.components[index] if index < len(graph.components) else 0))
    edges = [(link.source, link.target, link.travel) for link in graph.links]
    costs = [link.cost for link in graph.links]
    return write_raw(graph.header, positions, attributes, edges, costs, path, ladders=graph.ladders)


def ladder_section_bytes(ladders: Sequence[Sequence]) -> bytes:
    """The `SGNL` section; empty bytes with no records. Little-endian:

        "SGNL", u32 version (1), u32 N,
        N x (i32 source, i32 target, i32 ladder, f32 column_x, f32 column_z, f32 into_x, f32 into_z, f32 exit_y)

    One record per direction, Godot coordinates, final waypoint ids. `target.y > source.y` is an up
    link. `ladder` indexes the header's `ladders.faces`; the column is where the body climbs, `into` the
    flat unit vector into the face, `exit_y` the feet height at which it leaves the column."""
    if not ladders:
        return b""
    body = [LADDER_MAGIC, struct.pack("<II", LADDER_SECTION_VERSION, len(ladders))]
    body.extend(struct.pack(LADDER_RECORD, *record) for record in ladders)
    return b"".join(body)


def write_raw(header: dict, positions: Sequence[Sequence[float]],
              attributes: Sequence[Sequence[int]], edges: Sequence[Sequence[int]],
              costs: Sequence[float], path: Path, conditional: dict | None = None,
              ladders: Sequence[Sequence] | None = None) -> Path:
    """The file format itself, so the builder and the prune pass cannot drift apart.

    `conditional` is the optional trailing section (AI-BEHAV-001 S0b), written after the
    cost block: waypoints and links that exist only once every entity in their condition
    is broken. It is additive and trailing, so it needs no BUILDER_VERSION bump and a loader that
    stops reading after the cost block never sees it. The dict holds `entities` (a list of
    {id, classname, aabb_godot}), `conditions` (sorted entity-index lists), `waypoints`
    ((waypoint id, condition index) pairs) and `links` ((source, target, travel,
    condition index, cost) records). None writes no section at all.

    `ladders` is the `SGNL` section (`ladder_section_bytes`), written after that; None or an empty
    list writes nothing. A prune with door swings does not pass it here but appends it after the `SGND`
    section, which is what keeps the order SGNC, SGND, SGNL.
    """
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    encoded = json.dumps(header, sort_keys=True).encode("utf-8")
    with path.open("wb") as handle:
        handle.write(MAGIC)
        handle.write(struct.pack("<II", SCHEMA_VERSION, len(encoded)))
        handle.write(encoded)
        handle.write(struct.pack("<I", len(positions)))
        for point in positions:
            handle.write(struct.pack("<fff", point[0], point[1], point[2]))
        for row in attributes:
            handle.write(struct.pack("<iiii", row[0], row[1], row[2], row[3]))
        handle.write(struct.pack("<I", len(edges)))
        for edge in edges:
            handle.write(struct.pack("<iii", edge[0], edge[1], edge[2]))
        for cost in costs:
            handle.write(struct.pack("<f", cost))
        if conditional is not None:
            encoded = json.dumps({"entities": conditional["entities"],
                                  "conditions": conditional["conditions"]},
                                 sort_keys=True).encode("utf-8")
            handle.write(CONDITIONAL_MAGIC)
            handle.write(struct.pack("<II", CONDITIONAL_SECTION_VERSION, len(encoded)))
            handle.write(encoded)
            handle.write(struct.pack("<I", len(conditional["waypoints"])))
            for waypoint, condition in conditional["waypoints"]:
                handle.write(struct.pack("<ii", waypoint, condition))
            handle.write(struct.pack("<I", len(conditional["links"])))
            for source, target, travel, condition, _cost in conditional["links"]:
                handle.write(struct.pack("<iiii", source, target, travel, condition))
            for link in conditional["links"]:
                handle.write(struct.pack("<f", link[4]))
        handle.write(ladder_section_bytes(ladders or ()))
    return path


def read(path: Path) -> tuple[dict, list, list, list, list]:
    """Read a graph back. The gates and the builder's own tests are the only callers."""
    data = Path(path).read_bytes()
    if data[:4] != MAGIC:
        raise NavGraphError("not a navgraph file")
    schema, header_length = struct.unpack_from("<II", data, 4)
    if schema != SCHEMA_VERSION:
        raise NavGraphError(f"schema {schema} is not {SCHEMA_VERSION}")
    offset = 12
    header = json.loads(data[offset:offset + header_length].decode("utf-8"))
    offset += header_length
    (count,) = struct.unpack_from("<I", data, offset)
    offset += 4
    positions = [struct.unpack_from("<fff", data, offset + index * 12) for index in range(count)]
    offset += count * 12
    attributes = [struct.unpack_from("<iiii", data, offset + index * 16) for index in range(count)]
    offset += count * 16
    (edge_count,) = struct.unpack_from("<I", data, offset)
    offset += 4
    edges = [struct.unpack_from("<iii", data, offset + index * 12) for index in range(edge_count)]
    offset += edge_count * 12
    costs = [struct.unpack_from("<f", data, offset + index * 4)[0] for index in range(edge_count)]
    return header, positions, edges, costs, attributes


def trailing_sections(data: bytes) -> dict[bytes, int]:
    """Where each trailing section of a graph file starts, by magic. Every one is optional, and the
    order is SGNC, SGND, SGNL; anything else after the cost block is refused."""
    _schema, header_length = struct.unpack_from("<II", data, 4)
    offset = 12 + header_length
    (count,) = struct.unpack_from("<I", data, offset)
    offset += 4 + count * 12 + count * 16
    (edge_count,) = struct.unpack_from("<I", data, offset)
    offset += 4 + edge_count * 16
    found: dict[bytes, int] = {}
    if data[offset:offset + 4] == CONDITIONAL_MAGIC:
        found[CONDITIONAL_MAGIC] = offset
        (json_length,) = struct.unpack_from("<I", data, offset + 8)
        offset += 12 + json_length
        (waypoint_count,) = struct.unpack_from("<I", data, offset)
        offset += 4 + waypoint_count * 8
        (link_count,) = struct.unpack_from("<I", data, offset)
        offset += 4 + link_count * 20
    if data[offset:offset + 4] == DOOR_SWING_SECTION_MAGIC:
        found[DOOR_SWING_SECTION_MAGIC] = offset
        (json_length,) = struct.unpack_from("<I", data, offset + 8)
        offset += 12 + json_length
        (record_count,) = struct.unpack_from("<I", data, offset)
        offset += 4 + record_count * 16
    if data[offset:offset + 4] == LADDER_MAGIC:
        found[LADDER_MAGIC] = offset
        (record_count,) = struct.unpack_from("<I", data, offset + 8)
        offset += 12 + record_count * LADDER_RECORD_SIZE
    if offset != len(data):
        raise NavGraphError("unknown trailing section")
    return found


def read_ladders(path: Path) -> list[tuple]:
    """The `SGNL` records of a graph file (`ladder_section_bytes`); an empty list when it has none."""
    data = Path(path).read_bytes()
    offset = trailing_sections(data).get(LADDER_MAGIC)
    if offset is None:
        return []
    version, count = struct.unpack_from("<II", data, offset + 4)
    if version != LADDER_SECTION_VERSION:
        raise NavGraphError(f"ladder section {version} is not {LADDER_SECTION_VERSION}")
    return [struct.unpack_from(LADDER_RECORD, data, offset + 12 + index * LADDER_RECORD_SIZE)
            for index in range(count)]


def read_conditional(path: Path) -> dict | None:
    """The trailing conditional section `write_raw` can append, or None when the file has none.
    Same dict shape `write_raw` takes.

    A door-swing section (`SGND`, written by `prune_navgraph.py`) and a ladder section (`SGNL`) may
    follow. They are skipped, not read: `prune_navgraph.read_door_swings` and `read_ladders` are their
    readers. Any other trailing section is refused (`trailing_sections`)."""
    data = Path(path).read_bytes()
    offset = trailing_sections(data).get(CONDITIONAL_MAGIC)
    if offset is None:
        return None
    version, json_length = struct.unpack_from("<II", data, offset + 4)
    if version != CONDITIONAL_SECTION_VERSION:
        raise NavGraphError(f"conditional section {version} is not {CONDITIONAL_SECTION_VERSION}")
    offset += 12
    body = json.loads(data[offset:offset + json_length].decode("utf-8"))
    offset += json_length
    (waypoint_count,) = struct.unpack_from("<I", data, offset)
    offset += 4
    waypoints = [struct.unpack_from("<ii", data, offset + index * 8) for index in range(waypoint_count)]
    offset += waypoint_count * 8
    (link_count,) = struct.unpack_from("<I", data, offset)
    offset += 4
    records = [struct.unpack_from("<iiii", data, offset + index * 16) for index in range(link_count)]
    offset += link_count * 16
    costs = [struct.unpack_from("<f", data, offset + index * 4)[0] for index in range(link_count)]
    return {
        "entities": body["entities"],
        "conditions": body["conditions"],
        "waypoints": waypoints,
        "links": [(*record, cost) for record, cost in zip(records, costs)],
    }


def _strong_components(adjacency: Sequence[Sequence[int]]) -> list[int]:
    """Tarjan's strongly connected components, without recursion: a label per node. Two nodes share
    one exactly when each can reach the other."""
    count = len(adjacency)
    order = [-1] * count
    low = [0] * count
    on_stack = [False] * count
    label = [-1] * count
    stack: list[int] = []
    clock = 0
    labels = 0
    for root in range(count):
        if order[root] >= 0:
            continue
        work = [(root, 0)]
        while work:
            node, at = work.pop()
            if at == 0:
                order[node] = low[node] = clock
                clock += 1
                stack.append(node)
                on_stack[node] = True
            descended = False
            while at < len(adjacency[node]):
                next_node = adjacency[node][at]
                at += 1
                if order[next_node] < 0:
                    work.append((node, at))
                    work.append((next_node, 0))
                    descended = True
                    break
                if on_stack[next_node]:
                    low[node] = min(low[node], order[next_node])
            if descended:
                continue
            if low[node] == order[node]:
                while True:
                    member = stack.pop()
                    on_stack[member] = False
                    label[member] = labels
                    if member == node:
                        break
                labels += 1
            if work:
                parent = work[-1][0]
                low[parent] = min(low[parent], low[node])
    return label


def ladders_with_a_way_back(count: int, edges: Sequence[tuple[int, int, int]], ladders: Sequence[tuple],
                            block: dict | None = None) -> list[tuple]:
    """The records whose target can get back to their source, over `edges` and the other kept records.

    `edges` are the permanent links only: a conditional link is off at round start. A record joins its
    two ends with itself, so its target gets back exactly when both are in one strongly connected
    component of the whole. One pass is the fixed point: a record between two components lies on no
    cycle, so taking it out changes no component, and the next record of a chain is dropped by the same
    pass. A walk-off drop is a way back like any other, which is what keeps a cellar's ladder: its drops in
    and the ladder out are a loop.

    `block`, the header's `ladders`, has each dropped record counted in `rejected["ladder_no_way_back"]`
    and taken off its face's row; a row left with none gets that for its `reason`. Its `link_count` is
    the caller's."""
    base: list[list[int]] = [[] for _ in range(count)]
    for source, target, travel in edges:
        base[source].append(target)
        if travel & BIDIRECTIONAL:
            base[target].append(source)
    for record in ladders:
        base[record[0]].append(record[1])
    label = _strong_components(base)
    kept = [record for record in ladders if label[record[0]] == label[record[1]]]
    if block is not None and len(kept) < len(ladders):
        remaining = set(kept)
        rows = block.get("faces", [])
        for record in ladders:
            if record in remaining:
                continue
            block["rejected"]["ladder_no_way_back"] = block["rejected"].get("ladder_no_way_back", 0) + 1
            row = rows[record[2]] if record[2] < len(rows) else {}
            if "links" in row:
                row["links"] -= 1
                if row["links"] <= 0 and row.get("reason") is None:
                    row["reason"] = "ladder_no_way_back"
        block["rejected"] = dict(sorted(block["rejected"].items()))
    return kept


def _reached(adjacency: Sequence[Sequence[int]], starts: Sequence[int]) -> list[bool]:
    seen = [False] * len(adjacency)
    stack = list(starts)
    for node in stack:
        seen[node] = True
    while stack:
        for next_node in adjacency[stack.pop()]:
            if not seen[next_node]:
                seen[next_node] = True
                stack.append(next_node)
    return seen


def _largest_component(adjacency: Sequence[Sequence[int]]) -> list[int]:
    label = _strong_components(adjacency)
    sizes: dict[int, int] = {}
    for value in label:
        sizes[value] = sizes.get(value, 0) + 1
    largest = max(sizes, key=lambda value: sizes[value])
    return [node for node, value in enumerate(label) if value == largest]


def links_into_ladder_traps(count: int, edges: Sequence[tuple[int, int, int]], ladders: Sequence[tuple]) -> list[int]:
    """The indices in `edges` of the links that lead from what the ladder records opened into a trap.

    `edges` are the permanent links only, and `ladders` the records that stay. The old world is what the
    largest strongly connected component reaches with no record at all. A trap point cannot get back to
    the largest component there is with the records. A link is listed when main reaches its source with
    the records, its source gets back, and its target is a trap point outside the old world. A trap
    in the old world is there with no ladder and keeps its links. With no record the list is empty.

    Such a link is always one-way, since a target that could step back to a source that gets back would
    get back. One pass is the fixed point. A listed link is on no path to the largest component, its target
    being unable to get there, so taking it out changes neither who gets back nor that component; its
    source is outside the old world, which it therefore also leaves alone; and all that shrinks is what main
    reaches, so no new link can qualify. `cut_ladder_traps` asks this of the file's own links, in the
    prune. Asked of the raw links it would be a different answer: the engine check takes links away, and a
    way out of a pocket or the way into one may be among them."""
    if not ladders:
        return []
    forward: list[list[int]] = [[] for _ in range(count)]
    backward: list[list[int]] = [[] for _ in range(count)]
    for source, target, travel in edges:
        forward[source].append(target)
        backward[target].append(source)
        if travel & BIDIRECTIONAL:
            forward[target].append(source)
            backward[source].append(target)
    old_world = _reached(forward, _largest_component(forward))
    for record in ladders:
        forward[record[0]].append(record[1])
        backward[record[1]].append(record[0])
    main = _largest_component(forward)
    gets_back = _reached(backward, main)
    reached = _reached(forward, main)
    return [index for index, (source, target, _travel) in enumerate(edges)
            if reached[source] and gets_back[source] and not gets_back[target] and not old_world[target]]


def cut_ladder_traps(count: int, edges: Sequence[tuple[int, int, int]], ladders: Sequence[tuple],
                     block: dict | None = None) -> tuple[list[tuple], list[int], list[int]]:
    """`(records, into, beside)`: the records that keep a way back (`ladders_with_a_way_back`), and the
    indices in `edges` of the links that go: `into`, the links into a trap (`links_into_ladder_traps`),
    and `beside`, the other one-way links of their sources. Two-way links stay.

    A bot aims at a drop's far end and lands where its run carries it, so a drop from a point that also
    drops into a trap is a blind fall next to that trap: off br_durango's ladder-13 roof, bots ran the
    one drop left and overshot into the pocket whose links were already gone. Taking a way down off a
    level can leave its ladder with no way back, and `ladders_with_a_way_back` then drops the record;
    a level main still reaches some other way can then be a new trap. So this is not one pass: it goes
    round until a round takes nothing. Every other round takes at least one link and nothing comes back,
    so it ends. No link leaves the old world: a source of a link into a trap is outside it, and taking
    links off such a point leaves the old world as it was.

    `block`, the header's `ladders`, gets what `ladders_with_a_way_back` counts, plus
    `rejected["walkoff_into_trap"]` and `rejected["walkoff_beside_trap"]` when they are not zero."""
    gone: set[int] = set()
    into: list[int] = []
    beside: list[int] = []
    while True:
        live = [index for index in range(len(edges)) if index not in gone]
        links = [edges[index] for index in live]
        ladders = ladders_with_a_way_back(count, links, ladders, block)
        entering = links_into_ladder_traps(count, links, ladders)
        if not entering:
            break
        sources = {links[index][0] for index in entering}
        taken = set(entering)
        into += [live[index] for index in entering]
        beside += [live[index] for index, (source, _target, travel) in enumerate(links)
                   if source in sources and not travel & BIDIRECTIONAL and index not in taken]
        gone.update(into, beside)
    if block is not None and gone:
        counts = {"walkoff_into_trap": len(into), "walkoff_beside_trap": len(beside)}
        block["rejected"] = dict(sorted({**block["rejected"], **{key: value for key, value in counts.items() if value}}.items()))
    return list(ladders), sorted(into), sorted(beside)


def components(count: int, edges: Sequence[tuple[int, int, int]]) -> list[int]:
    """Which connected island each waypoint is in, links treated as undirected.

    The runtime's roaming already refuses to send a bot to another island; this is the
    same answer computed off-line so a coverage report can say how many there are.
    """
    parent = list(range(count))

    def find(node: int) -> int:
        while parent[node] != node:
            parent[node] = parent[parent[node]]
            node = parent[node]
        return node

    for source, target, _travel in edges:
        a, b = find(source), find(target)
        if a != b:
            parent[a] = b
    return [find(index) for index in range(count)]


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bsp", required=True, type=Path)
    parser.add_argument("--map-id", required=True)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--spacing", type=float, default=1.0, help="grid spacing in metres")
    parser.add_argument("--max-drop", type=float, default=4.0, help="metres a walk-off link may fall")
    parser.add_argument("--allow-crouch", action="store_true")
    parser.add_argument("--report", type=Path, help="write the header as JSON here too")
    parser.add_argument("--progress", action="store_true")
    parser.add_argument("--reproducible", action="store_true",
                        help="write no wall-clock value (header, report or summary): the same input "
                             "gives the same bytes")
    parser.add_argument("--bag-seats", choices=BAG_SEAT_MODES, default="auto",
                        help="seat Bank Robbery bag stands (MAP-BR-ROB-001 D8): auto (a br_ map id), "
                             "on or off")
    parser.add_argument("--ladders", choices=LADDER_MODES, default="auto",
                        help="write ladder records (the SGNL section) for a map with a ladder surface, "
                             "or off")
    args = parser.parse_args(argv)

    started = time.perf_counter()
    graph = build(args.bsp, args.map_id, args.spacing, args.max_drop, args.allow_crouch, args.progress,
                  args.reproducible, args.bag_seats, args.ladders)
    elapsed = time.perf_counter() - started
    write(graph, args.out)
    if not args.reproducible:
        graph.header["build_seconds"] = round(elapsed, 3)
    largest = int(graph.header["largest_component"])
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(graph.header, indent=1, sort_keys=True), encoding="utf-8")
    summary = {
        "map_id": args.map_id,
        "waypoints": len(graph.waypoints),
        "links": len(graph.links),
        "components": graph.header["component_count"],
        "largest_component": largest,
        "build_seconds": round(elapsed, 3),
        "seconds_floor": round(graph.stats.seconds_floor, 3),
        "seconds_links": round(graph.stats.seconds_links, 3),
        "bytes": args.out.stat().st_size,
    }
    if args.reproducible:
        for clock in ("build_seconds", "seconds_floor", "seconds_links"):
            del summary[clock]
    print(json.dumps(summary, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
