"""Progress events and exit codes (plan section 5).

Progress is newline-delimited JSON on stdout. Every event carries `schema`,
`run_id`, `sequence` (0, 1, 2, ... without gaps) and `phase`. Exactly one
terminal event (`phase == "result"`) is the last line of an orderly run. A run
that is killed emits none, and the consumer must treat that as failure.
"""
from __future__ import annotations

import json
import os
import sys
import threading
from typing import Any

SCHEMA = "sg.content.event/1"
TERMINAL_PHASE = "result"


class ExitCode:
    OK = 0
    INVALID_REQUEST = 2
    INPUT = 3
    CONVERSION = 4
    INTEGRITY = 5
    BUSY = 6
    CANCELLED = 7
    INTERNAL = 8


STATUS_NAMES = {
    ExitCode.OK: "ok",
    ExitCode.INVALID_REQUEST: "invalid_request",
    ExitCode.INPUT: "input_error",
    ExitCode.CONVERSION: "conversion_failed",
    ExitCode.INTEGRITY: "integrity_failure",
    ExitCode.BUSY: "busy",
    ExitCode.CANCELLED: "cancelled",
    ExitCode.INTERNAL: "internal_failure",
}


class CommandError(Exception):
    """A failure with a plan-section-5 exit code and a stable reason code."""

    def __init__(self, exit_code: int, reason: str, message: str = "", **details: Any) -> None:
        super().__init__(message or reason)
        self.exit_code = exit_code
        self.reason = reason
        self.message = message or reason
        self.details = details


class EventWriter:
    """Writes one JSON object per line, flushed immediately, with a gap-free sequence."""

    def __init__(self, stream: Any = None, run_id: str | None = None) -> None:
        self._stream = stream if stream is not None else sys.stdout.buffer
        self.run_id = run_id or os.urandom(8).hex()
        self._sequence = 0
        self._lock = threading.Lock()
        self.terminal_written = False

    def _write(self, phase: str, fields: dict[str, Any]) -> None:
        event: dict[str, Any] = {"schema": SCHEMA, "run_id": self.run_id, "sequence": self._sequence, "phase": phase}
        for key, value in fields.items():
            if value is not None:
                event[key] = value
        self._sequence += 1
        line = json.dumps(event, separators=(",", ":"), sort_keys=False) + "\n"
        try:
            self._stream.write(line.encode("utf-8"))
            self._stream.flush()
        except (OSError, ValueError):
            # A closed pipe must not turn a finished run into a crash.
            pass

    def emit(self, phase: str, **fields: Any) -> None:
        if phase == TERMINAL_PHASE:
            raise ValueError("use result() for the terminal event")
        with self._lock:
            if self.terminal_written:
                raise RuntimeError("event after the terminal event")
            self._write(phase, fields)

    def result(self, exit_code: int, reason: str | None = None, **fields: Any) -> None:
        with self._lock:
            if self.terminal_written:
                return
            self.terminal_written = True
            payload = dict(fields)
            payload["exit_code"] = exit_code
            payload["status"] = STATUS_NAMES.get(exit_code, "unknown")
            if reason is not None:
                payload["reason"] = reason
            self._write(TERMINAL_PHASE, payload)


def diagnostic(message: str) -> None:
    """Human diagnostics go to stderr, never into the event stream."""
    try:
        sys.stderr.write(message.rstrip("\n") + "\n")
        sys.stderr.flush()
    except (OSError, ValueError):
        pass
