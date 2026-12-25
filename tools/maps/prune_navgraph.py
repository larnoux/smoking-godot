#!/usr/bin/env python3
"""Remove from a navigation graph everything the running engine refuses.

MAPS-S3. `tools/maps/navgraph_engine_check.gd` loads the map in Godot and reports the
waypoints and links the port's own body box cannot occupy or cross. This drops them,
recomputes the connected components, and rewrites the file — so what ships was proved
twice: by the original's collision code off-line, and by the engine the bots run in.

It is a post-pass rather than a build flag because the build is the expensive half
(about 32 s on dm_hangemhigh) and the reconciliation is a second of arithmetic.

    python tools/maps/prune_navgraph.py --graph <in.navgraph> \
        --rejects <in.engine.json> --out <out.navgraph> [--no-conditional]

What only an intact `func_breakable` was refusing is kept as conditional (AI-BEHAV-001
S0b): the waypoints stay, the links go to a trailing conditional block with the entity
set that must be broken, and the islands are computed over the permanent links alone.
`--no-conditional`, or an engine.json without the conditional keys, prunes as before.

The engine check's door-swing pass (`door_swing_links`, `door_swing_entities`) lists the permanent
links an OPEN door leaf lies across and the swing each is blocked under. They stay ordinary links
of the graph; they are written after everything else as a trailing `SGND` section that tells the
runtime when a door makes one unusable (`DOOR_SWING_MAGIC`, `door_swing_section_bytes`). An
engine.json without the keys, or `--no-door-swings`, writes no such section and the file is what it
always was.

The engine check's pass 1 re-seats a waypoint the tracer stood under a patch lower than a step onto
the patch (`reseated_waypoints`, MAP-BR-ROB-001 change 2); the prune writes those positions into the
graph it keeps. An engine.json without the key prunes as before.

The builder's ladder records (`SGNL`, `build_navgraph.ladder_section_bytes`) go through on the pruned
ids, after everything else; a record loses out when either end was dropped or is now conditional,
since a ladder is not switched by a breakable. A graph without the section keeps none.
"""

from __future__ import annotations

import argparse
import json
import struct
import sys
from pathlib import Path
from typing import Sequence

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_navgraph import (BIDIRECTIONAL, NavGraphError, components, cut_ladder_traps, ladder_section_bytes,  # noqa: E402
                            read, read_ladders, trailing_sections, write_raw)

## The optional trailing section after the conditional one (or straight after the cost block when
## there is none), framed like `SGNC`: magic, u32 version, u32 JSON length, the JSON, then counted
## records.
##
##   "SGND", u32 version (1), u32 json_length, UTF-8 JSON {"doors": ["<map_id>:<entity index>", ...]}
##   u32 N, N x (i32 source, i32 target, i32 door, i32 swing)
##
## `source` and `target` are final waypoint ids, `door` indexes `doors`, and `swing` is -1 or +1
## (the sign of the non-zero component of the door's `open_angles_source` in the swing that blocks
## the link) or 0 for a door with a single pose.
DOOR_SWING_MAGIC = b"SGND"
DOOR_SWING_SECTION_VERSION = 1


def prune(header: dict, positions: list, attributes: list, edges: list, costs: list,
          rejects: dict) -> tuple[dict, list, list, list, list]:
    """Drop the refused waypoints and links and renumber what survives.

    This five-tuple form ignores conditional data; `prune_conditional` is the full one.
    """
    return prune_conditional(header, positions, attributes, edges, costs, rejects, False)[:5]


def prune_conditional(header: dict, positions: list, attributes: list, edges: list, costs: list,
                      rejects: dict, use_conditional: bool = True,
                      door_swings: dict | None = None, ladders: list | None = None) -> tuple:
    """`prune`, plus the conditional block as a sixth element (None without conditional data).

    `door_swings`, when given, is an output: it is filled with `{"doors": [...], "links": [...]}`,
    the engine check's `door_swing_links` renumbered to the pruned graph (see
    `door_swing_section_bytes`). A record survives only if both its waypoints do and its link is a
    PERMANENT link of the pruned graph, so anything this prune drops or makes conditional is gone
    from it too; a door left with no record is left out of `doors`. It stays empty when the
    engine.json has no `door_swing_links`.

    `ladders`, when given, holds the graph's `SGNL` records and is rewritten in place to the ones that
    survive (`_renumbered_ladders`) and still have a way back over this graph's permanent links
    (`ladders_with_a_way_back`, so this is the step that holds for the file written); a header with a
    `ladders` block has its `link_count` brought up to date, `engine_pruned.ladder_links_removed` says
    how many the engine's verdicts took, and `rejected["ladder_no_way_back"]` how many lost their way back.
    The links that lead from what those records opened into a trap go, and so do the other one-way links of
    their sources, with their costs and any door-swing record on them, before the islands are counted
    (`cut_ladder_traps`, which runs the way-back check again after each round): `rejected["walkoff_into_trap"]`
    and `rejected["walkoff_beside_trap"]` say how many. No waypoint goes and no id moves, and with no record
    left nothing changes at all.

    `reseated_waypoints` (`[id, [x, y, z]]`, pass 1's re-seats onto a low patch) replace those
    waypoints' positions before anything else; see `_reseated`.

    `navgraph_engine_check.gd` pass 2 lists the waypoints and links only an intact
    `func_breakable` was refusing, each with the entity indices that must all be broken.
    Those are kept: the waypoints stay in the waypoint block, the links go to the
    conditional link block, and everything else the engine refused is dropped as before.
    """
    if int(rejects.get("waypoint_count", -1)) != len(positions):
        raise NavGraphError("the reject list was produced against a different graph")
    if str(rejects.get("bsp_sha256", "")) != str(header.get("bsp_sha256", "")):
        raise NavGraphError("the reject list was produced against a different bsp")
    rejected = {int(index) for index in rejects.get("rejected_waypoints", [])}
    dropped_links = {(int(pair[0]), int(pair[1])) for pair in rejects.get("rejected_links", [])}
    unseated = positions
    positions = _reseated(positions, rejects, rejected)

    has_conditional = use_conditional and "conditional_entities" in rejects
    source_entities: list = list(rejects.get("conditional_entities", [])) if has_conditional else []
    conditional_waypoints: dict[int, tuple] = {}
    conditional_links: dict[tuple, tuple] = {}
    if has_conditional:
        for waypoint, indices in rejects.get("conditional_waypoints", []):
            if int(waypoint) in rejected:
                conditional_waypoints[int(waypoint)] = tuple(sorted(int(i) for i in indices))
        for source, target, indices in rejects.get("conditional_links", []):
            conditional_links[(int(source), int(target))] = tuple(sorted(int(i) for i in indices))
    dropped = rejected - set(conditional_waypoints)

    renumber: dict[int, int] = {}
    kept_positions: list = []
    kept_attributes: list = []
    for index, point in enumerate(positions):
        if index in dropped:
            continue
        renumber[index] = len(kept_positions)
        kept_positions.append(point)
        kept_attributes.append(list(attributes[index]))

    def classify(source: int, target: int):
        """None: gone. (): permanent. Otherwise the entities that must all be broken."""
        if source in dropped or target in dropped:
            return None
        if (source, target) in conditional_links:
            # A conditional waypoint's own condition always applies to its links.
            merged = set(conditional_links[(source, target)])
            merged.update(conditional_waypoints.get(source, ()))
            merged.update(conditional_waypoints.get(target, ()))
            return tuple(sorted(merged))
        if (source, target) in dropped_links:
            return None
        if source in conditional_waypoints or target in conditional_waypoints:
            return None
        return ()

    kept_edges: list = []
    kept_costs: list = []
    conditional_parts: list = []  # (a, b, travel, entity tuple, cost), renumbered ids
    surviving = 0
    for index, (source, target, travel) in enumerate(edges):
        forward = classify(source, target)
        backward = classify(target, source) if travel & BIDIRECTIONAL else None
        a, b = renumber.get(source), renumber.get(target)
        kept = False
        if forward == () and backward == ():
            kept_edges.append((a, b, travel))
            kept_costs.append(costs[index])
            kept = True
        else:
            if forward == ():
                kept_edges.append((a, b, travel & ~BIDIRECTIONAL))
                kept_costs.append(costs[index])
                kept = True
            if backward == ():
                kept_edges.append((b, a, travel & ~BIDIRECTIONAL))
                kept_costs.append(costs[index])
                kept = True
            if forward and backward and forward == backward:
                conditional_parts.append((a, b, travel, forward, costs[index]))
                kept = True
            else:
                if forward:
                    conditional_parts.append((a, b, travel & ~BIDIRECTIONAL, forward, costs[index]))
                    kept = True
                if backward:
                    conditional_parts.append((b, a, travel & ~BIDIRECTIONAL, backward, costs[index]))
                    kept = True
        surviving += 1 if kept else 0

    # Never a permanent and a conditional record for one directed pair: permanent wins.
    permanent_pairs = set()
    for a, b, travel in kept_edges:
        permanent_pairs.add((a, b))
        if travel & BIDIRECTIONAL:
            permanent_pairs.add((b, a))
    conditional_parts = [
        part for part in conditional_parts
        if (part[0], part[1]) not in permanent_pairs
        and not (part[2] & BIDIRECTIONAL and (part[1], part[0]) in permanent_pairs)]

    ladders_removed = 0
    block = None
    cut: list = []
    if ladders is not None:
        before = len(ladders)
        ladders[:] = _renumbered_ladders(ladders, renumber, rejected, unseated, positions)
        ladders_removed = before - len(ladders)
        if "ladders" in header:
            block = dict(header["ladders"], rejected=dict(header["ladders"].get("rejected", {})),
                         faces=[dict(row) for row in header["ladders"].get("faces", [])])
        # Here and not only in the build: this is the file's own permanent links, and what the engine took
        # away may have been a record's way back.
        ladders[:], into, beside = cut_ladder_traps(len(kept_positions), kept_edges, ladders, block)
        cut = into + beside
    removed_pairs = {kept_edges[index][:2] for index in cut}
    if cut:
        going = set(cut)
        kept_edges = [edge for index, edge in enumerate(kept_edges) if index not in going]
        kept_costs = [cost for index, cost in enumerate(kept_costs) if index not in going]

    def permanent_verdict(source: int, target: int):
        """`classify`, for the links that are still there."""
        return None if (renumber.get(source), renumber.get(target)) in removed_pairs else classify(source, target)

    if door_swings is not None:
        door_swings.update(_renumbered_door_swings(rejects, renumber, permanent_verdict))

    island = components(len(kept_positions), kept_edges)
    roots = {root: order for order, root in enumerate(sorted(set(island)))}
    for index, root in enumerate(island):
        kept_attributes[index][3] = roots[root]

    header = dict(header)
    header["waypoint_count"] = len(kept_positions)
    header["link_count"] = len(kept_edges)
    header["directed_link_count"] = sum(2 if travel & BIDIRECTIONAL else 1 for _a, _b, travel in kept_edges)
    header["component_count"] = len(roots)
    header["largest_component"] = max((island.count(root) for root in set(island)), default=0)
    header["bounds_godot"] = _bounds(kept_positions)
    header["engine_pruned"] = {
        "waypoints_removed": len(positions) - len(kept_positions),
        "links_removed": len(edges) - surviving,
        "source_waypoints": len(positions),
        "source_links": len(edges),
    }
    if block is not None:
        block["link_count"] = len(ladders)
        header["ladders"] = block
        header["engine_pruned"]["ladder_links_removed"] = ladders_removed
    if not has_conditional:
        return header, kept_positions, kept_attributes, kept_edges, kept_costs, None

    # Renumber the entities to the ones a kept waypoint or link needs, then give each
    # distinct (sorted) set of them one row in the conditions table.
    used = sorted({index for indices in conditional_waypoints.values() for index in indices}
                  | {index for part in conditional_parts for index in part[3]})
    entity_number = {old: new for new, old in enumerate(used)}
    conditions: list = []
    condition_number: dict[tuple, int] = {}

    def condition_of(indices: tuple) -> int:
        key = tuple(entity_number[index] for index in indices)
        if key not in condition_number:
            condition_number[key] = len(conditions)
            conditions.append(list(key))
        return condition_number[key]

    waypoint_rows = [(renumber[waypoint], condition_of(indices))
                     for waypoint, indices in sorted(conditional_waypoints.items())]
    link_rows = [(a, b, travel, condition_of(indices), cost)
                 for a, b, travel, indices, cost in conditional_parts]
    conditional = {
        "entities": [source_entities[old] for old in used],
        "conditions": conditions,
        "waypoints": waypoint_rows,
        "links": link_rows,
    }
    header["engine_pruned"]["conditional_waypoints_kept"] = len(waypoint_rows)
    header["engine_pruned"]["conditional_links_kept"] = len(link_rows)
    header["conditional"] = {
        "entities": len(conditional["entities"]),
        "conditions": len(conditions),
        "waypoints": len(waypoint_rows),
        "links": len(link_rows),
    }
    return header, kept_positions, kept_attributes, kept_edges, kept_costs, conditional


def _reseated(positions: list, rejects: dict, rejected: set) -> list:
    """`positions` with the engine check's `reseated_waypoints` written in.

    Pass 1 moves a waypoint the tracer stood under a patch lower than a step up onto the patch
    instead of rejecting it, and lists it as `[id, [x, y, z]]`: the new feet, in Godot metres, the
    frame the graph file's positions are in (`build_navgraph.write`, `to_godot`). Only the position
    changes; links, costs and attributes are the graph's. An id outside the graph, or one the same
    check also rejected, means the engine.json is not this graph's, and is refused. Without the key
    the positions are returned as they came.
    """
    records = rejects.get("reseated_waypoints")
    if not records:
        return positions
    moved = list(positions)
    for record in records:
        index, feet = int(record[0]), record[1]
        if not 0 <= index < len(positions):
            raise NavGraphError(f"reseated waypoint {index} is not in the graph ({len(positions)} waypoints)")
        if index in rejected:
            raise NavGraphError(f"reseated waypoint {index} is also listed in rejected_waypoints")
        if len(feet) != 3:
            raise NavGraphError(f"reseated waypoint {index} has no [x, y, z] position: {feet}")
        moved[index] = (float(feet[0]), float(feet[1]), float(feet[2]))
    return moved


def _renumbered_door_swings(rejects: dict, renumber: dict, classify) -> dict:
    """The engine check's door-swing records that survive the prune, on the pruned ids.

    `classify(source, target)` is the prune's own verdict on a directed link of the ORIGINAL graph:
    `()` means it is a permanent link of the result. A record for anything else is dropped, and so
    is every door that loses its last record. Doors keep the engine check's order, and the records
    come out sorted by (door, swing, source, target).
    """
    doors = [str(door) for door in rejects.get("door_swing_entities", [])]
    survivors = []
    for source, target, door, swing in rejects.get("door_swing_links", []):
        source, target, door, swing = int(source), int(target), int(door), int(swing)
        if swing not in (-1, 0, 1) or not 0 <= door < len(doors):
            raise NavGraphError(f"door swing record {[source, target, door, swing]} is not valid")
        if source not in renumber or target not in renumber or classify(source, target) != ():
            continue
        survivors.append((renumber[source], renumber[target], door, swing))
    used = sorted({record[2] for record in survivors})
    door_number = {old: new for new, old in enumerate(used)}
    links = sorted(((source, target, door_number[door], swing) for source, target, door, swing in survivors),
                   key=lambda record: (record[2], record[3], record[0], record[1]))
    return {"doors": [doors[old] for old in used], "links": links}


def _renumbered_ladders(ladders: Sequence, renumber: dict, rejected: set, unseated: Sequence, seated: Sequence) -> list:
    """The ladder records whose two ends the prune kept as ordinary waypoints, on the pruned ids.

    `rejected` holds what the engine refused, kept-as-conditional included: a ladder record is never
    conditional. A record's `exit_y` is its target's feet plus a constant, so it moves with a
    re-seated target (`_reseated`); nothing else in it depends on a waypoint's position."""
    survivors = []
    for source, target, ladder, column_x, column_z, into_x, into_z, exit_y in ladders:
        if source in rejected or target in rejected:
            continue
        exit_y += seated[target][1] - unseated[target][1]
        survivors.append((renumber[source], renumber[target], ladder, column_x, column_z, into_x, into_z, exit_y))
    return survivors


def door_swing_section_bytes(door_swings: dict) -> bytes:
    """The `SGND` section for `door_swings` (`{"doors", "links"}`); empty bytes with no records."""
    links = door_swings.get("links", [])
    if not links:
        return b""
    encoded = json.dumps({"doors": list(door_swings["doors"])}, sort_keys=True).encode("utf-8")
    body = [DOOR_SWING_MAGIC, struct.pack("<II", DOOR_SWING_SECTION_VERSION, len(encoded)), encoded,
            struct.pack("<I", len(links))]
    body.extend(struct.pack("<iiii", source, target, door, swing) for source, target, door, swing in links)
    return b"".join(body)


def append_door_swing_section(path: Path, door_swings: dict) -> Path:
    """Append the `SGND` section to a file `write_raw` has just written. No records: no change."""
    section = door_swing_section_bytes(door_swings)
    if section:
        with Path(path).open("ab") as handle:
            handle.write(section)
    return Path(path)


def read_door_swings(path: Path) -> dict | None:
    """The `SGND` section of a `.navgraph` as `{"doors", "links"}` (the shape
    `door_swing_section_bytes` takes), or None when the file has none.

    `build_navgraph.trailing_sections` finds it, and refuses a tail it does not know.
    """
    data = Path(path).read_bytes()
    offset = trailing_sections(data).get(DOOR_SWING_MAGIC)
    if offset is None:
        return None
    version, json_length = struct.unpack_from("<II", data, offset + 4)
    if version != DOOR_SWING_SECTION_VERSION:
        raise NavGraphError(f"door swing section {version} is not {DOOR_SWING_SECTION_VERSION}")
    offset += 12
    doors = json.loads(data[offset:offset + json_length].decode("utf-8"))["doors"]
    offset += json_length
    (record_count,) = struct.unpack_from("<I", data, offset)
    offset += 4
    links = [struct.unpack_from("<iiii", data, offset + index * 16) for index in range(record_count)]
    return {"doors": doors, "links": links}


def _bounds(positions: Sequence[Sequence[float]]) -> list:
    if not positions:
        return [[0.0, 0.0, 0.0], [0.0, 0.0, 0.0]]
    return [
        [min(point[axis] for point in positions) for axis in range(3)],
        [max(point[axis] for point in positions) for axis in range(3)],
    ]


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--graph", required=True, type=Path)
    parser.add_argument("--rejects", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--no-conditional", action="store_true",
                        help="ignore the conditional (breakable) lists and prune as before")
    parser.add_argument("--no-door-swings", action="store_true",
                        help="ignore the door-swing records and write no SGND section")
    args = parser.parse_args(argv)

    header, positions, edges, costs, attributes = read(args.graph)
    rejects = json.loads(args.rejects.read_text(encoding="utf-8"))
    door_swings: dict | None = None if args.no_door_swings else {}
    ladders = read_ladders(args.graph)
    header, positions, attributes, edges, costs, conditional = prune_conditional(
        header, positions, attributes, edges, costs, rejects, not args.no_conditional, door_swings, ladders)
    write_raw(header, positions, attributes, edges, costs, args.out, conditional)
    if door_swings:
        append_door_swing_section(args.out, door_swings)
    # Last: SGNL follows SGND in the file, so it cannot go through `write_raw` here.
    if ladders:
        with args.out.open("ab") as handle:
            handle.write(ladder_section_bytes(ladders))
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(header, indent=1, sort_keys=True), encoding="utf-8")
    print(json.dumps({
        "map_id": header.get("map_id"),
        "waypoints": header["waypoint_count"],
        "links": header["link_count"],
        "components": header["component_count"],
        "largest_component": header["largest_component"],
        "removed": header["engine_pruned"],
        "conditional": header.get("conditional"),
        "door_swing": ({"doors": len(door_swings["doors"]), "links": len(door_swings["links"])}
                       if door_swings and door_swings.get("links") else None),
        "ladder_links": len(ladders),
        "bytes": args.out.stat().st_size,
    }, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
