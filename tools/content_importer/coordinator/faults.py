"""Fault injection for the crash tests of the store (V1 contract section 8).

`fault(point)` does nothing unless `enable()` was called in this process and the
environment variable `SG_CONTENT_FAULT` names that point as `<point>:kill` (the
process ends at once with exit status 99, no cleanup), `<point>:raise` (an
`OSError(ENOSPC)`, the simulated full disk) or `<point>:sleep=<seconds>`. The
command line calls `enable()` only when the fixture module set is present, so a
production run cannot be steered by the environment.
"""
from __future__ import annotations

import errno
import os
import time

ENV_NAME = "SG_CONTENT_FAULT"
KILL_EXIT_CODE = 99
FAULT_POINTS: tuple[str, ...] = (
    "after_lock",
    "after_object_publish",
    "after_artifact_publish",
    "before_generation_publish",
    "after_generation_publish",
    "after_previous_write",
    "after_active_write",
)
# The points of `prune.py`, one per class of removal. They are separate from `FAULT_POINTS` on purpose: the import's kill tests walk
# `FAULT_POINTS` through an import child that never prunes. `fault()` and `parse()` accept both.
PRUNE_FAULT_POINTS: tuple[str, ...] = (
    "prune_after_generation_rename",  # the generation is in the trash directory, nothing else done
    "prune_after_generation_delete",  # the trash is deleted, its lease and its stamp are still there
    "prune_after_lease",
    "prune_after_stamp",
    "prune_after_record",
    "prune_after_object",
    "prune_after_staging",
    "prune_after_temporary",
    "prune_after_report",
)
ALL_POINTS: tuple[str, ...] = FAULT_POINTS + PRUNE_FAULT_POINTS

_enabled = False


def enable() -> None:
    """Allow `fault()` to act on the environment, in this process only."""
    global _enabled
    _enabled = True


def enabled() -> bool:
    return _enabled


def parse(spec: str) -> tuple[str, str, float | None] | None:
    """`(point, action, seconds)` of a well-formed spec, else None. `action` is kill, raise or sleep."""
    point, separator, action = spec.partition(":")
    if not separator or point not in ALL_POINTS:
        return None
    if action in ("kill", "raise"):
        return point, action, None
    if action.startswith("sleep="):
        try:
            seconds = float(action[len("sleep="):])
        except ValueError:
            return None
        if seconds < 0:
            return None
        return point, "sleep", seconds
    return None


def fault(point: str) -> None:
    if point not in ALL_POINTS:
        raise ValueError(f"unknown fault point {point!r}")
    if not _enabled:
        return
    spec = os.environ.get(ENV_NAME)
    if not spec:
        return
    parsed = parse(spec)
    if parsed is None or parsed[0] != point:
        return
    action, seconds = parsed[1], parsed[2]
    if action == "kill":
        os._exit(KILL_EXIT_CODE)
    if action == "raise":
        raise OSError(errno.ENOSPC, f"simulated disk full at {point}")
    time.sleep(seconds or 0.0)
