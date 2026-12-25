"""How many Godot children of the map set may run side by side: every core, as long as the memory they need is there.

A child is a whole engine process (several hundred MB at its peak), so on a machine with many cores the memory runs out
before the cores do. `child_workers` takes the smaller of the two: the logical cores, and the physical memory free now
(less a reserve for the rest of the machine) divided by what one child is measured to need at its peak. It is read once,
when a step starts; memory freed later is not used by that step.
"""

from __future__ import annotations

import ctypes
import os
import sys

__all__ = ["RESERVE_BYTES", "available_memory_bytes", "child_workers"]

RESERVE_BYTES = 2 * 1024**3  # left free for the owner's desktop and the importer itself


class _MemoryStatus(ctypes.Structure):
    _fields_ = [("dwLength", ctypes.c_ulong), ("dwMemoryLoad", ctypes.c_ulong), ("ullTotalPhys", ctypes.c_ulonglong),
                ("ullAvailPhys", ctypes.c_ulonglong), ("ullTotalPageFile", ctypes.c_ulonglong), ("ullAvailPageFile", ctypes.c_ulonglong),
                ("ullTotalVirtual", ctypes.c_ulonglong), ("ullAvailVirtual", ctypes.c_ulonglong), ("ullAvailExtendedVirtual", ctypes.c_ulonglong)]


def available_memory_bytes() -> int | None:
    """The physical memory free now (Windows `GlobalMemoryStatusEx`, elsewhere `sysconf`), or None when it cannot be read."""
    try:
        if sys.platform == "win32":
            status = _MemoryStatus()
            status.dwLength = ctypes.sizeof(_MemoryStatus)
            if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status)):
                return None
            return int(status.ullAvailPhys)
        return int(os.sysconf("SC_AVPHYS_PAGES")) * int(os.sysconf("SC_PAGE_SIZE"))
    except (AttributeError, OSError, ValueError):
        return None


def child_workers(peak_child_bytes: int, *, cores: int | None = None, available: int | None = None, reserve: int = RESERVE_BYTES) -> int:
    """At most one child per logical core, and no more than the free memory (less `reserve`) holds at `peak_child_bytes` each; never below 1.

    `cores` and `available` default to the machine's (`os.cpu_count()`, `available_memory_bytes()`); memory that cannot be read limits nothing."""
    if peak_child_bytes <= 0:
        raise ValueError("peak_child_bytes must be positive")
    count = cores if cores is not None else (os.cpu_count() or 1)
    free = available if available is not None else available_memory_bytes()
    if free is not None:
        count = min(count, (free - reserve) // peak_child_bytes)
    return max(1, int(count))
