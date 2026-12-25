#!/usr/bin/env python3
"""A Quake 3 box trace against a BSP's collision brushes, in pure Python.

This is the geometry half of stochastic view sampling: before a random point can be
offered as a camera pose, something has to answer "is there floor under it, is the
player box clear there, and is it inside the map at all". The original client answers
those with `CM_BoxTrace`; this module answers them the same way, off-line, so a
scenario can be generated without starting the game.

It is a *collision* reader, not a BSP converter. It parses only the bounded planes,
nodes, leafs, leafbrushes, models, brushes, brushsides and shader lumps of IBSP v46,
and reproduces two vanilla routines:

- `CM_TraceThroughBrush` (`qcommon/cm_trace.c`), including the symmetric box offset
  (the plane is pushed out by the box extent along its own normal, which is what makes
  a box trace a point trace against expanded brushes) and the 0.125 surface epsilon.
- `R_PointInLeaf` (`renderer/tr_world.c`), the plane-side descent through the tree. The
  collision tree's `CM_PointLeafnum_r` (`qcommon/cm_test.c`) is the same descent with the
  opposite tie-break exactly on a plane; `point_leaf` documents why this one is wanted.

Two deliberate simplifications, neither of which changes an answer:

- Brushes are gathered by querying the tree for every leaf the trace's bounding box
  touches, rather than by Q3's recursive `CM_TraceThroughTree` split. That tests a few
  more brushes than the engine would; each brush test is the exact vanilla one, so the
  resulting fraction is identical.
- Capsule tracing is not implemented. The player is a box in Q3 (`CM_BoxTrace` is what
  `PM_GroundTrace` uses for the world), and capsules only appear for player-versus-player
  collision, which no reference view involves.

Validation is not by inspection: `validate_tracer.py` replays it against every settled
view of the real sweeps, where the client itself measured where a player came to rest.
"""

from __future__ import annotations

import math
import struct
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable, Sequence

## A copy in one flat folder has no `parents[2]` near a drive root: the folder stands in, the
## repository-relative line names an absent folder (ignored), and the file's own folder goes first.
OWN_FOLDER = Path(__file__).resolve().parent
REPOSITORY = OWN_FOLDER.parents[1] if len(OWN_FOLDER.parents) > 1 else OWN_FOLDER
sys.path.insert(0, str(REPOSITORY / "tools" / "maps"))
sys.path.insert(0, str(OWN_FOLDER))
from audit_map_inventory import AuditError, _bounded_lumps, parse_entities  # noqa: E402

LUMP_ENTITIES = 0
LUMP_SHADERS = 1
LUMP_PLANES = 2
LUMP_NODES = 3
LUMP_LEAFS = 4
LUMP_LEAFBRUSHES = 6
LUMP_MODELS = 7
LUMP_BRUSHES = 8
LUMP_BRUSHSIDES = 9
LUMP_VERTEXES = 10
LUMP_FACES = 13

SHADER_SIZE = 72
VERTEX_SIZE = 44
FACE_SIZE = 104
PLANE_SIZE = 16
NODE_SIZE = 36
LEAF_SIZE = 48
LEAFBRUSH_SIZE = 4
MODEL_SIZE = 40
BRUSH_SIZE = 12
BRUSHSIDE_SIZE = 8

## Content bits, from the original's `qfiles.h` / `surfaceflags.h`.
CONTENTS_SOLID = 0x1
CONTENTS_LAVA = 0x8
CONTENTS_SLIME = 0x10
CONTENTS_WATER = 0x20
CONTENTS_FOG = 0x40
CONTENTS_PLAYERCLIP = 0x10000
CONTENTS_BODY = 0x2000000
CONTENTS_TRIGGER = 0x40000000

## `MASK_PLAYERSOLID` (`bg_public.h`): what a walking player is stopped by.
MASK_PLAYERSOLID = CONTENTS_SOLID | CONTENTS_PLAYERCLIP | CONTENTS_BODY
## What a player can drown, burn or dissolve in.
MASK_LIQUID = CONTENTS_LAVA | CONTENTS_SLIME | CONTENTS_WATER

## `SURF_NODRAW` in `surfaceflags.h`: the surface collides but is never rendered.
SURF_NODRAW = 0x80
## Shader names that exist to shape the compile rather than to be seen. A brush faced
## with these is part of the hull that seals a map, not part of what it draws.
TOOL_SHADER_PREFIX = "textures/common/"
TOOL_SHADER_NAMES = frozenset({"noshader"})

## `SURFACE_CLIP_EPSILON` in `cm_trace.c`: brushes are shrunk by this before clipping,
## so a trace that ends exactly on a surface stops just short of it rather than inside.
SURFACE_CLIP_EPSILON = 0.125

## `MIN_WALK_NORMAL` in `bg_pmove.c`: the z of a floor plane a player can stand on
## rather than slide down. 0.7 is a 45.6-degree slope.
MIN_WALK_NORMAL = 0.7

## The player's bounding box, from `playerMins`/`playerMaxs` in `bg_pmove.c`, and the
## standing eye offset above the origin, `DEFAULT_VIEWHEIGHT` in `bg_public.h`.
PLAYER_MINS = (-15.0, -15.0, -24.0)
PLAYER_MAXS = (15.0, 15.0, 32.0)
DEFAULT_VIEWHEIGHT = 26.0

## Smokin' Guns raises the eye a further 3 units on top of `viewheight`, in
## `BG_ModifyEyeAngles` (`game/bg_misc.c:3231`, "pivot the eye based on a neck length,
## new system by spoon"), called from `CG_OffsetFirstPersonView` for any client on a
## team. A 6.5-unit box trace clamps the lift under a low ceiling, so a measured eye is
## between `origin + 26` and `origin + 29`; the sweeps measure the full 29 almost
## everywhere. A spectator never gets it: the call is skipped above `TEAM_SPECTATOR`.
NECK_LIFT = 3.0
## `TeleportPlayer` (`game/g_misc.c:81`) raises the destination by one unit before it
## puts the player there, so a camera that never falls sits one unit above its target.
TELEPORT_LIFT = 1.0
## The 400 u/s shove `TeleportPlayer` adds along the destination yaw, and the 160 ms of
## `PMF_TIME_KNOCKBACK` during which the player cannot steer out of it. This is what
## makes a `setviewpos` view land downrange of where it was sent.
TELEPORT_SPEED = 400.0


class BspTraceError(ValueError):
    """A BSP lump is malformed or a trace was asked for something unsupported."""


@dataclass(frozen=True)
class Plane:
    normal: tuple[float, float, float]
    dist: float


@dataclass(frozen=True)
class BrushSide:
    plane: int
    shader: int


@dataclass(frozen=True)
class Brush:
    index: int
    first_side: int
    side_count: int
    shader: int
    contents: int
    mins: tuple[float, float, float]
    maxs: tuple[float, float, float]


@dataclass
class Trace:
    """The result of one box trace, in the shape `trace_t` reports it."""

    fraction: float = 1.0
    end: tuple[float, float, float] = (0.0, 0.0, 0.0)
    all_solid: bool = False
    start_solid: bool = False
    plane_normal: tuple[float, float, float] | None = None
    plane_dist: float = 0.0
    shader: str = ""
    brush: int = -1
    contents: int = 0

    @property
    def hit(self) -> bool:
        """True when the trace was stopped by something, rather than running out."""
        return self.fraction < 1.0 or self.start_solid


def _dot(a: Sequence[float], b: Sequence[float]) -> float:
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


class BspCollision:
    """The collision model of one map: brushes, the tree that indexes them, entities."""

    def __init__(self, data: bytes) -> None:
        lumps = _bounded_lumps(data)

        def lump(index: int) -> bytes:
            offset, length = lumps[index]
            return data[offset : offset + length]

        shader_lump = lump(LUMP_SHADERS)
        plane_lump = lump(LUMP_PLANES)
        node_lump = lump(LUMP_NODES)
        leaf_lump = lump(LUMP_LEAFS)
        leafbrush_lump = lump(LUMP_LEAFBRUSHES)
        model_lump = lump(LUMP_MODELS)
        brush_lump = lump(LUMP_BRUSHES)
        brushside_lump = lump(LUMP_BRUSHSIDES)
        for name, raw, size in (
            ("shaders", shader_lump, SHADER_SIZE), ("planes", plane_lump, PLANE_SIZE),
            ("nodes", node_lump, NODE_SIZE), ("leafs", leaf_lump, LEAF_SIZE),
            ("leafbrushes", leafbrush_lump, LEAFBRUSH_SIZE), ("models", model_lump, MODEL_SIZE),
            ("brushes", brush_lump, BRUSH_SIZE), ("brushsides", brushside_lump, BRUSHSIDE_SIZE),
        ):
            if len(raw) % size:
                raise BspTraceError(f"{name} lump is not a whole number of records")

        self.shader_names: list[str] = []
        self.shader_contents: list[int] = []
        self.shader_flags: list[int] = []
        for offset in range(0, len(shader_lump), SHADER_SIZE):
            name, flags, contents = struct.unpack_from("<64sii", shader_lump, offset)
            self.shader_names.append(name.split(b"\0", 1)[0].decode("latin-1"))
            self.shader_flags.append(flags)
            self.shader_contents.append(contents)

        self.planes: list[Plane] = [
            Plane(struct.unpack_from("<3f", plane_lump, offset), struct.unpack_from("<f", plane_lump, offset + 12)[0])
            for offset in range(0, len(plane_lump), PLANE_SIZE)
        ]
        self.brushsides: list[BrushSide] = [
            BrushSide(*struct.unpack_from("<ii", brushside_lump, offset))
            for offset in range(0, len(brushside_lump), BRUSHSIDE_SIZE)
        ]
        self.leafbrushes: list[int] = [
            struct.unpack_from("<i", leafbrush_lump, offset)[0]
            for offset in range(0, len(leafbrush_lump), LEAFBRUSH_SIZE)
        ]
        # node: plane, children[2], mins[3], maxs[3]. A negative child is a leaf, as
        # -(leaf + 1), which is why leaf 0 cannot be reached as a child of anything.
        self.nodes: list[tuple[int, int, int]] = [
            struct.unpack_from("<iii", node_lump, offset) for offset in range(0, len(node_lump), NODE_SIZE)
        ]
        self.leaf_clusters: list[int] = []
        self.leaf_bounds: list[tuple[tuple[int, int, int], tuple[int, int, int]]] = []
        self.leaf_brush_span: list[tuple[int, int]] = []
        for offset in range(0, len(leaf_lump), LEAF_SIZE):
            cluster, _area, x0, y0, z0, x1, y1, z1, _lf, _nlf, lb, nlb = struct.unpack_from("<12i", leaf_lump, offset)
            self.leaf_clusters.append(cluster)
            self.leaf_bounds.append(((x0, y0, z0), (x1, y1, z1)))
            self.leaf_brush_span.append((lb, nlb))

        self.models: list[dict[str, Any]] = []
        for offset in range(0, len(model_lump), MODEL_SIZE):
            values = struct.unpack_from("<6f4i", model_lump, offset)
            self.models.append({
                "mins": values[0:3], "maxs": values[3:6],
                "first_brush": values[8], "brush_count": values[9],
            })
        if not self.models:
            raise BspTraceError("the BSP has no models lump entry for the world")

        self.brushes: list[Brush] = []
        for index, offset in enumerate(range(0, len(brush_lump), BRUSH_SIZE)):
            first_side, side_count, shader = struct.unpack_from("<iii", brush_lump, offset)
            contents = self.shader_contents[shader] if 0 <= shader < len(self.shader_contents) else 0
            mins, maxs = self._brush_bounds(first_side, side_count)
            self.brushes.append(Brush(index, first_side, side_count, shader, contents, mins, maxs))

        self.entities = parse_entities(lump(LUMP_ENTITIES))
        self.world_mins = tuple(float(value) for value in self.models[0]["mins"])
        self.world_maxs = tuple(float(value) for value in self.models[0]["maxs"])
        self._face_lump = lump(LUMP_FACES)
        self._vertex_lump = lump(LUMP_VERTEXES)
        if len(self._face_lump) % FACE_SIZE or len(self._vertex_lump) % VERTEX_SIZE:
            raise BspTraceError("faces or vertexes lump is not a whole number of records")
        self._drawn_grid: dict[tuple[int, int, int], list[tuple[float, float, float]]] | None = None
        self._drawn_cell = 0.0

    @classmethod
    def load(cls, path: Path) -> "BspCollision":
        return cls(Path(path).read_bytes())

    def _brush_bounds(self, first_side: int, side_count: int) -> tuple[tuple[float, ...], tuple[float, ...]]:
        """The brush's axis-aligned bounds, read off its own axial sides.

        q3map2 writes the six axial bounding planes as a brush's first sides, so this is
        exact for a real map. A brush that somehow lacks one gets an unbounded side
        there, which only costs the culling test its effect - never an answer.
        """
        mins = [-float("inf")] * 3
        maxs = [float("inf")] * 3
        for offset in range(first_side, first_side + side_count):
            if not 0 <= offset < len(self.brushsides):
                continue
            plane = self.planes[self.brushsides[offset].plane]
            for axis in range(3):
                if plane.normal[axis] >= 0.9999:
                    maxs[axis] = min(maxs[axis], plane.dist)
                elif plane.normal[axis] <= -0.9999:
                    mins[axis] = max(mins[axis], -plane.dist)
        return tuple(mins), tuple(maxs)

    # ---------------------------------------------------------------- tree queries

    def point_leaf(self, point: Sequence[float]) -> int:
        """`R_PointInLeaf`: which leaf of the world tree holds this point.

        The original walks this tree with two different tie-breaks and they disagree
        only when the point is *exactly* on a node's plane (MAP-CULL-001, 2026-09-23):

        - renderer/tr_world.c `R_PointInLeaf` takes `children[0]` when the distance is
          strictly greater than zero, so a point on the plane goes behind it. This is
          the lookup `R_MarkLeaves` uses, so it is the walk that decides which cluster
          a *camera* is in and therefore what the frame may draw.
        - qcommon/cm_test.c `CM_PointLeafnum_r` takes `children[1]` only when the
          distance is strictly less than zero, so a point on the plane goes in front of
          it. server/sv_snapshot.c `SV_AddEntitiesVisibleFromPoint` resolves a viewer
          with that one, so it decides which entities reach the client.

        The renderer's is the one this module wants. `point_leaf` exists to serve
        `point_cluster`, whose only caller asks "is this camera pose inside the sealed
        hull", and `reference_ceiling.py` answers the same camera question with the same
        walk. Picking the collision tie-break here would make the two tools disagree
        about a pose sitting on a plane, which is precisely the case the port had wrong.
        """
        if not self.nodes:
            return 0
        index = 0
        while index >= 0:
            plane_index, child0, child1 = self.nodes[index]
            plane = self.planes[plane_index]
            index = child0 if _dot(plane.normal, point) - plane.dist > 0 else child1
        return -(index + 1)

    def point_cluster(self, point: Sequence[float]) -> int:
        """The PVS cluster of the leaf holding `point`, or -1 in solid or outside.

        q3map2 gives every leaf that is inside the sealed hull and not inside a solid a
        cluster number. Everything else - the void beyond the outer shell, and the
        interior of any solid brush the tree split - gets -1. That makes this the
        cheapest honest "is this point inside the map at all" test available, and it
        catches the void without needing the map to be convex.
        """
        return self.leaf_clusters[self.point_leaf(point)]

    def _leaf_brushes_in_box(self, mins: Sequence[float], maxs: Sequence[float]) -> set[int]:
        """Every world brush in a leaf the box touches."""
        found: set[int] = set()
        if not self.nodes:
            for offset in range(len(self.leafbrushes)):
                found.add(self.leafbrushes[offset])
            return found
        stack = [0]
        while stack:
            index = stack.pop()
            if index < 0:
                leaf = -(index + 1)
                start, count = self.leaf_brush_span[leaf]
                for offset in range(start, start + count):
                    if 0 <= offset < len(self.leafbrushes):
                        found.add(self.leafbrushes[offset])
                continue
            plane_index, child0, child1 = self.nodes[index]
            plane = self.planes[plane_index]
            # The box straddles the plane unless it is wholly on one side of it. Using
            # the box corner nearest each side keeps this exact for non-axial planes.
            near = _dot(plane.normal, [maxs[a] if plane.normal[a] > 0 else mins[a] for a in range(3)])
            far = _dot(plane.normal, [mins[a] if plane.normal[a] > 0 else maxs[a] for a in range(3)])
            if near > plane.dist:
                stack.append(child0)
            if far <= plane.dist:
                stack.append(child1)
        return found

    def model_brushes(self, model: int) -> range:
        entry = self.models[model]
        return range(entry["first_brush"], entry["first_brush"] + entry["brush_count"])

    # ---------------------------------------------------------------- brush tests

    def _trace_brush(self, brush: Brush, start: Sequence[float], end: Sequence[float],
                     mins: Sequence[float], maxs: Sequence[float], trace: Trace) -> None:
        """`CM_TraceThroughBrush`, unchanged apart from Python's names."""
        if brush.side_count <= 0:
            return
        enter_fraction = -1.0
        leave_fraction = 1.0
        clip_plane: Plane | None = None
        lead_side: BrushSide | None = None
        get_out = False
        start_out = False
        for offset in range(brush.first_side, brush.first_side + brush.side_count):
            side = self.brushsides[offset]
            plane = self.planes[side.plane]
            # Push the plane out by the box extent along its own normal. This is the
            # whole of "box trace": afterwards the moving thing is a point.
            ofs = [maxs[axis] if plane.normal[axis] < 0 else mins[axis] for axis in range(3)]
            dist = plane.dist - _dot(ofs, plane.normal)
            d1 = _dot(start, plane.normal) - dist
            d2 = _dot(end, plane.normal) - dist
            if d2 > 0:
                get_out = True
            if d1 > 0:
                start_out = True
            if d1 > 0 and (d2 >= SURFACE_CLIP_EPSILON or d2 >= d1):
                return
            if d1 <= 0 and d2 <= 0:
                continue
            if d1 > d2:
                fraction = (d1 - SURFACE_CLIP_EPSILON) / (d1 - d2)
                if fraction < 0:
                    fraction = 0.0
                if fraction > enter_fraction:
                    enter_fraction = fraction
                    clip_plane = plane
                    lead_side = side
            else:
                fraction = (d1 + SURFACE_CLIP_EPSILON) / (d1 - d2)
                if fraction > 1:
                    fraction = 1.0
                if fraction < leave_fraction:
                    leave_fraction = fraction
        if not start_out:
            trace.start_solid = True
            trace.contents |= brush.contents
            if not get_out:
                trace.all_solid = True
                trace.fraction = 0.0
            return
        if enter_fraction < leave_fraction and enter_fraction > -1 and enter_fraction < trace.fraction:
            trace.fraction = max(enter_fraction, 0.0)
            if clip_plane is not None:
                trace.plane_normal = clip_plane.normal
                trace.plane_dist = clip_plane.dist
            trace.brush = brush.index
            trace.shader = self.shader_names[lead_side.shader] if lead_side is not None else ""

    def trace_box(self, start: Sequence[float], end: Sequence[float],
                  mins: Sequence[float] = PLAYER_MINS, maxs: Sequence[float] = PLAYER_MAXS,
                  mask: int = MASK_PLAYERSOLID, brushes: Iterable[int] | None = None) -> Trace:
        """`CM_BoxTrace` against the brushes matching `mask`.

        `brushes` restricts the test to a given brush set - a brush model's own, for
        example. When it is None the world tree is queried for the leaves the swept box
        touches, which is what a player trace does.
        """
        trace = Trace()
        sweep_mins = [min(start[a], end[a]) + mins[a] - 1.0 for a in range(3)]
        sweep_maxs = [max(start[a], end[a]) + maxs[a] + 1.0 for a in range(3)]
        candidates = self._leaf_brushes_in_box(sweep_mins, sweep_maxs) if brushes is None else brushes
        for index in candidates:
            if not 0 <= index < len(self.brushes):
                continue
            brush = self.brushes[index]
            if not brush.contents & mask:
                continue
            if any(brush.mins[a] > sweep_maxs[a] or brush.maxs[a] < sweep_mins[a] for a in range(3)):
                continue
            self._trace_brush(brush, start, end, mins, maxs, trace)
            if trace.all_solid:
                break
        trace.fraction = max(0.0, min(1.0, trace.fraction))
        trace.end = tuple(start[a] + trace.fraction * (end[a] - start[a]) for a in range(3))
        return trace

    def box_contents(self, point: Sequence[float], mins: Sequence[float] = PLAYER_MINS,
                     maxs: Sequence[float] = PLAYER_MAXS, mask: int = 0xFFFFFFFF,
                     brushes: Iterable[int] | None = None) -> int:
        """The union of the contents of every brush the stationary box overlaps.

        A zero-length trace: `CM_TraceThroughBrush` reports `startsolid` exactly when
        the box is inside the brush, so a degenerate trace is the vanilla point/box
        content test and needs no second code path.
        """
        trace = self.trace_box(point, point, mins, maxs, mask, brushes)
        return trace.contents

    def point_contents(self, point: Sequence[float], mask: int = 0xFFFFFFFF) -> int:
        return self.box_contents(point, (0.0, 0.0, 0.0), (0.0, 0.0, 0.0), mask)

    # ---------------------------------------------------------------- drawn surfaces

    def shader_is_drawn(self, index: int) -> bool:
        """Whether a shader is one the renderer actually puts on screen."""
        if not 0 <= index < len(self.shader_names):
            return False
        if self.shader_flags[index] & SURF_NODRAW:
            return False
        name = self.shader_names[index]
        return not (name.startswith(TOOL_SHADER_PREFIX) or name in TOOL_SHADER_NAMES)

    def _build_drawn_grid(self, cell: float) -> None:
        """Bucket every vertex of every drawn face into a uniform grid.

        Vertices rather than surfaces: q3map2 tessellates faces for lightmapping, so
        they are dense enough that the nearest vertex stands in for the nearest surface
        at the scale this is used at (hundreds of units), and it needs no polygon test.
        """
        grid: dict[tuple[int, int, int], list[tuple[float, float, float]]] = {}
        for offset in range(0, len(self._face_lump), FACE_SIZE):
            shader, _effect, _kind, first_vertex, vertex_count = struct.unpack_from(
                "<5i", self._face_lump, offset)
            if not self.shader_is_drawn(shader) or vertex_count <= 0:
                continue
            for index in range(first_vertex, first_vertex + vertex_count):
                position = struct.unpack_from("<3f", self._vertex_lump, index * VERTEX_SIZE)
                key = (int(position[0] // cell), int(position[1] // cell), int(position[2] // cell))
                grid.setdefault(key, []).append(position)
        self._drawn_grid = grid
        self._drawn_cell = cell

    def distance_to_drawn_surface(self, point: Sequence[float], limit: float) -> float:
        """How far `point` is from the nearest vertex of a rendered face, up to `limit`.

        Returns `limit` when nothing is found inside it, so a caller can treat the
        answer as "at least this far" without a sentinel. Used to tell a place the map
        draws from the caulked shell that only exists to seal it: on dm_train the 32
        authored starts all sit within 117 units of drawn geometry, while a random point
        on the outer terrain hull is thousands of units from any.
        """
        cell = max(float(limit), 1.0)
        if self._drawn_grid is None or self._drawn_cell != cell:
            self._build_drawn_grid(cell)
        assert self._drawn_grid is not None
        base = (int(point[0] // cell), int(point[1] // cell), int(point[2] // cell))
        best = float(limit)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for dz in (-1, 0, 1):
                    for vertex in self._drawn_grid.get((base[0] + dx, base[1] + dy, base[2] + dz), ()):
                        distance = math.dist(point, vertex)
                        if distance < best:
                            best = distance
        return best

    # ---------------------------------------------------------------- entity brushes

    def brush_model_entities(self, classnames: Iterable[str]) -> list[dict[str, Any]]:
        """Brush entities of the given classnames, with their model's brush range.

        A brush entity carries `"model" "*N"`, which indexes the models lump. The
        entity's own `origin` moves that bmodel; almost all of them leave it at zero,
        and one that does not is offset here rather than silently mislocated.
        """
        wanted = {name.strip().lower() for name in classnames}
        found: list[dict[str, Any]] = []
        for entity in self.entities:
            if str(entity["classname"]).strip().lower() not in wanted:
                continue
            model = str(entity["fields"].get("model", ""))
            if not model.startswith("*"):
                continue
            try:
                model_index = int(model[1:])
            except ValueError:
                continue
            if not 0 <= model_index < len(self.models):
                continue
            origin = str(entity["fields"].get("origin", "")).replace("\t", " ").split()
            offset = tuple(float(value) for value in origin) if len(origin) == 3 else (0.0, 0.0, 0.0)
            found.append({
                "entity_index": int(entity["index"]),
                "classname": str(entity["classname"]).strip().lower(),
                "model": model_index,
                "origin": offset,
                "mins": tuple(self.models[model_index]["mins"][a] + offset[a] for a in range(3)),
                "maxs": tuple(self.models[model_index]["maxs"][a] + offset[a] for a in range(3)),
                "fields": dict(entity["fields"]),
            })
        return found

    def box_touches_entity(self, entity: dict[str, Any], point: Sequence[float],
                           mins: Sequence[float] = PLAYER_MINS,
                           maxs: Sequence[float] = PLAYER_MAXS) -> bool:
        """Whether the player box at `point` overlaps that brush entity's brushes.

        The entity is tested by moving the box into the bmodel's own frame, which is
        what `CM_TransformedBoxTrace` does for an unrotated mover.
        """
        local = [point[a] - entity["origin"][a] for a in range(3)]
        if any(local[a] + maxs[a] < self.models[entity["model"]]["mins"][a] for a in range(3)):
            return False
        if any(local[a] + mins[a] > self.models[entity["model"]]["maxs"][a] for a in range(3)):
            return False
        trace = self.trace_box(local, local, mins, maxs, 0xFFFFFFFF, self.model_brushes(entity["model"]))
        return trace.start_solid


@dataclass
class DropResult:
    """Where a player box dropped from `start` comes to rest, and why it did not."""

    landed: bool
    origin: tuple[float, float, float] | None = None
    fall_distance: float = 0.0
    floor_normal_z: float = 0.0
    shader: str = ""
    reason: str = ""
    start_solid: bool = False
    contents_at_rest: int = 0
    extra: dict[str, Any] = field(default_factory=dict)


def drop_to_floor(bsp: BspCollision, start: Sequence[float], max_fall: float) -> DropResult:
    """Trace the player box straight down from `start` and report where it stops.

    This is `PM_GroundTrace`'s question asked once from a standstill: the box is placed
    at `start`, dropped `max_fall` units, and whatever `MASK_PLAYERSOLID` brush stops it
    is the floor. A start already inside solid, or one with nothing under it inside the
    fall, is reported rather than guessed at.
    """
    if bsp.trace_box(start, start).start_solid:
        return DropResult(False, reason="start_in_solid", start_solid=True)
    below = (start[0], start[1], start[2] - float(max_fall))
    trace = bsp.trace_box(start, below)
    if trace.fraction >= 1.0:
        return DropResult(False, reason="no_floor_within_fall")
    normal_z = trace.plane_normal[2] if trace.plane_normal else 0.0
    return DropResult(
        True,
        origin=trace.end,
        fall_distance=start[2] - trace.end[2],
        floor_normal_z=normal_z,
        shader=trace.shader,
        contents_at_rest=bsp.box_contents(trace.end),
    )
