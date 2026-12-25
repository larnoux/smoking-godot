"""Choose one map's navgraph grid spacing from the map itself.

MAPS-S3 slice 2. Slice 1 built `dm_hangemhigh` at 0.5 m in 43 s and then measured that
it is one of the *smallest* maps in the collection: the median bounding footprint is
2.9x it and `dm_steamboat` is 12.7x, so a single global 0.5 m puts the median map past
S6's 120 s per-map build budget. Spacing therefore has to be per map.

It is **derived, not tabulated.** Two things are measured on the map itself and nothing
is hand-tuned per name:

1. `area` — model 0's bounding footprint in square metres, read from the BSP header.
   The column count at spacing `s` is `area / s**2`, exactly what the builder scans.
2. `t_col` — the *measured* cost of one of this map's own columns, obtained by running
   the real `Builder.scan_column` over a seeded random sample of the map's footprint.
   This is what stops the rule being a proxy for area alone: brush density varies by
   more than 12x across the collection (`dm_hangemhigh` 0.57 brushes/m2,
   `dm_steamboat` 0.047), and a sparse column is far cheaper than a dense one.

The probe also returns `w`, waypoints found per scanned column, because the link pass
and the Godot engine check scale with waypoints rather than with columns.

The cost model, fitted to slice 1's only end-to-end measurement (`dm_hangemhigh` at
0.5 m: 27,360 columns, t_col 0.37 ms, w 0.95, floor 10.1 s, links 22.2 s, engine
check 10.1 s, 43 s end to end):

    seconds(s) = (area / s**2) * t_col * (1 + LINK_FACTOR * w)

with `LINK_FACTOR` chosen so the formula reproduces that 43 s. One fitted constant on
one map is a weak fit and is treated as one: the rule picks the spacing, the *actual*
per-map build time is then measured and published, and the constant is re-fitted from
the batch rather than trusted.

The chosen spacing is the finest step of `LADDER` whose predicted time fits `--budget`
(110 s by default, leaving headroom inside S6's 120 s). Finer is always better for
coverage and for roaming — slice 1 measured 81.6 % against 67.4 % coverage and 73
against 2,783 failed roams between 0.5 m and 1.0 m — so the rule never coarsens a map
it does not have to.
"""

from __future__ import annotations

import argparse
import json
import math
import random
import sys
import time
from pathlib import Path

## A copy in one flat folder has no `parents[2]` near a drive root: the folder stands in, the
## repository-relative lines name absent folders (ignored), and the file's own folder goes first.
OWN_FOLDER = Path(__file__).resolve().parent
REPOSITORY = OWN_FOLDER.parents[1] if len(OWN_FOLDER.parents) > 1 else OWN_FOLDER
sys.path.insert(0, str(REPOSITORY / "tools" / "maps"))
sys.path.insert(0, str(REPOSITORY / "tools" / "reference_validation"))
sys.path.insert(0, str(OWN_FOLDER))

import build_navgraph  # noqa: E402
from bsp_trace import BspCollision  # noqa: E402

## The spacings the builder is allowed to choose, finest first. 0.5 m is slice 1's
## measured floor: below it the graph stops fitting S6's load budget long before the
## build budget binds. 1.5 m is the coarsest at which a 0.875 m body still finds most
## doorways at all.
LADDER = (0.5, 0.75, 1.0, 1.25, 1.5)

## Fitted to dm_hangemhigh at 0.5 m; see the module docstring. Every second of the
## build that is not the floor scan, expressed per waypoint per column.
LINK_FACTOR = 3.37

DEFAULT_BUDGET_SECONDS = 110.0
DEFAULT_PROBE_COLUMNS = 240
PROBE_SPACING = 0.5


def probe(bsp_path: Path, columns: int = DEFAULT_PROBE_COLUMNS,
          seed: int = 20260925) -> dict:
    """Measure this map's own per-column scan cost and waypoint yield."""
    bsp = BspCollision.load(bsp_path)
    if not bsp.models:
        raise build_navgraph.NavGraphError("bsp has no models")
    model = bsp.models[0]
    mins, maxs = model["mins"], model["maxs"]
    area = ((maxs[0] - mins[0]) / build_navgraph.UNITS_PER_METRE
            * (maxs[1] - mins[1]) / build_navgraph.UNITS_PER_METRE)

    builder = build_navgraph.Builder(bsp, PROBE_SPACING, 4.0, False)
    step = builder.step
    wide = max(1, int(math.floor((maxs[0] - mins[0]) / step)))
    deep = max(1, int(math.floor((maxs[1] - mins[1]) / step)))
    rng = random.Random(seed)
    cells = set()
    while len(cells) < min(columns, wide * deep):
        cells.add((rng.randrange(wide), rng.randrange(deep)))

    found = 0
    started = time.perf_counter()
    for ix, iy in sorted(cells):
        x = mins[0] + step * (0.5 + ix)
        y = mins[1] + step * (0.5 + iy)
        found += len(builder.scan_column((ix, iy), x, y, mins[2], maxs[2]))
    elapsed = time.perf_counter() - started

    scanned = len(cells)
    return {
        "map": bsp_path.stem,
        "area_m2": round(area, 1),
        "brushes": len(bsp.brushes),
        "probe_columns": scanned,
        "seconds_per_column": elapsed / max(1, scanned),
        "waypoints_per_column": found / max(1, scanned),
    }


def predict_seconds(area_m2: float, spacing: float, seconds_per_column: float,
                    waypoints_per_column: float) -> float:
    columns = area_m2 / (spacing * spacing)
    ## Waypoints per column barely move with spacing — a column holds the floors it
    ## holds whatever its width. Measured on dm_hangemhigh: 0.95 at 0.5 m and 0.89 at
    ## 1.0 m. So the probe's yield is used unscaled and the column count carries the
    ## whole of the spacing dependence.
    return columns * seconds_per_column * (1.0 + LINK_FACTOR * waypoints_per_column)


def choose(measured: dict, budget: float = DEFAULT_BUDGET_SECONDS) -> dict:
    predictions = {}
    chosen = None
    for spacing in LADDER:
        seconds = predict_seconds(measured["area_m2"], spacing,
                                  measured["seconds_per_column"],
                                  measured["waypoints_per_column"])
        predictions[spacing] = round(seconds, 1)
        if chosen is None and seconds <= budget:
            chosen = spacing
    ## Nothing fits: take the coarsest and say so rather than silently overrunning.
    if chosen is None:
        chosen = LADDER[-1]
    result = dict(measured)
    result["spacing"] = chosen
    result["predicted_seconds"] = predictions[chosen]
    result["predictions"] = predictions
    result["fits_budget"] = predictions[chosen] <= budget
    return result


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--bsp", type=Path, action="append", required=True,
                        help="a BSP to measure; repeatable")
    parser.add_argument("--budget", type=float, default=DEFAULT_BUDGET_SECONDS)
    parser.add_argument("--probe-columns", type=int, default=DEFAULT_PROBE_COLUMNS)
    parser.add_argument("--json", type=Path, help="write the table here")
    args = parser.parse_args(argv)

    rows = []
    for bsp in args.bsp:
        row = choose(probe(bsp, args.probe_columns), args.budget)
        rows.append(row)
        print(f"{row['map']:24} area={row['area_m2']:>9.0f} "
              f"t_col={row['seconds_per_column'] * 1000:6.3f}ms "
              f"w={row['waypoints_per_column']:5.2f} "
              f"spacing={row['spacing']:.2f} predicted={row['predicted_seconds']:7.1f}s"
              + ("" if row["fits_budget"] else "  OVER BUDGET"))
    if args.json:
        args.json.parent.mkdir(parents=True, exist_ok=True)
        args.json.write_text(json.dumps(rows, indent=2), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
