"""Child-process runner: no shell, argument arrays only, output to files, a timeout, a cancel token, a job of its own per child."""
from __future__ import annotations

import os
import subprocess
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol, Sequence

from content_importer.coordinator import winfs

CREATE_NO_WINDOW = 0x08000000


@dataclass
class ChildResult:
    returncode: int | None
    seconds: float
    timed_out: bool
    stdout_path: Path | None
    stderr_path: Path | None
    cancelled: bool = False
    stopped: str = ""  # the `stop_on` text whose appearance in a watched file ended the child ("" when it did not)


class Cancellation(Protocol):
    """What `run_child` reads of a token: the `is_cancelled` of `module_api.CancelToken` (which this module must not import)."""

    def is_cancelled(self) -> bool: ...


def enter_kill_on_close_job() -> winfs.JobObject:
    """Put this process in a new kill-on-close job, so every process it starts dies with it.

    The caller keeps the returned job for the life of the process and never closes it: the kernel closes it when the
    process ends, however it ends. Only the process entry calls this, never a library function or a test runner.
    Raises OSError if Windows refuses the assignment.
    """
    job = winfs.JobObject()
    try:
        job.assign_current_process()
    except OSError:
        job.close()
        raise
    return job


def child_environment(extra: dict[str, str] | None = None) -> dict[str, str]:
    """The environment a helper runs in: the caller's, minus every PYTHON* variable."""
    env = {key: value for key, value in os.environ.items() if not key.upper().startswith("PYTHON")}
    if extra:
        env.update(extra)
    return env


def _wait_for_working_directory(cwd: str | os.PathLike[str], limit: float = 2.0) -> None:
    """After a kill, wait (briefly) until the child's working directory can be deleted, so that the caller's cleanup of it does not race the kernel."""
    deadline = time.monotonic() + limit
    while not winfs.directory_released(cwd) and time.monotonic() < deadline:
        time.sleep(0.002)


class _TextWatcher:
    """Reads what is appended to some files since the last look and says whether `needle` has appeared in any of them (also when it straddles two reads)."""

    def __init__(self, paths: Sequence[str | os.PathLike[str]], needle: str) -> None:
        self._needle = needle.encode("utf-8")
        self._state: dict[str, tuple[int, bytes]] = {os.fspath(path): (0, b"") for path in paths}

    def seen(self) -> bool:
        for path, (offset, carry) in list(self._state.items()):
            try:
                with open(path, "rb") as stream:
                    stream.seek(offset)
                    fresh = stream.read()
            except OSError:
                continue
            window = carry + fresh
            if self._needle in window:
                return True
            self._state[path] = (offset + len(fresh), window[-(len(self._needle) - 1):] if len(self._needle) > 1 else b"")
        return False


def run_child(
    argv: Sequence[str | os.PathLike[str]],
    *,
    cwd: str | os.PathLike[str],
    timeout: float,
    job: winfs.JobObject | None = None,
    env: dict[str, str] | None = None,
    stdout_path: str | os.PathLike[str] | None = None,
    stderr_path: str | os.PathLike[str] | None = None,
    cancel: Cancellation | None = None,
    poll_interval: float = 0.05,
    stop_on: str | None = None,
    watch_paths: Sequence[str | os.PathLike[str]] = (),
    watch_interval: float = 0.25,
) -> ChildResult:
    """Run one child to completion. A child that outlives `timeout`, or is still running when `cancel` is set, is killed with its whole job.

    Every child gets a job of its own, nested inside the coordinator's job and inside `job` when one is given;
    the optional `job` is assigned first so that the child's own job can nest under it. Cancellation and timeout
    terminate that child's own job only, never `job` and never the coordinator's. The wait is done in slices of
    `poll_interval` seconds, so a cancellation is seen within one slice.

    `stop_on` and `watch_paths` (both optional) end a child early: when the text `stop_on` appears in any of the files `watch_paths` (looked at every
    `watch_interval` seconds, reading only what was appended), the child is killed with its job like a timeout, `ChildResult.stopped` holds the text
    and `timed_out` stays false. A release export template that hits a script error prints it and then never exits; this is how a caller does not wait
    for its timeout. Without `stop_on` nothing is watched and nothing changes.

    The child gets no console window and no stdin. Output goes to files because
    a GUI-subsystem Windows image does not reliably reach a redirected pipe.
    """
    started = time.monotonic()
    if cancel is not None and cancel.is_cancelled():  # nothing is started for a run that is already cancelled
        return ChildResult(None, 0.0, False, Path(stdout_path) if stdout_path else None, Path(stderr_path) if stderr_path else None, cancelled=True)
    own_job = winfs.JobObject()
    stdout_file = stderr_file = subprocess.DEVNULL
    timed_out = False
    cancelled = False
    stopped = ""
    watcher = _TextWatcher(watch_paths, stop_on) if stop_on and watch_paths else None
    next_look = started + watch_interval
    try:
        stdout_file = open(stdout_path, "wb") if stdout_path is not None else subprocess.DEVNULL
        stderr_file = open(stderr_path, "wb") if stderr_path is not None else subprocess.DEVNULL
        process = subprocess.Popen(
            [os.fspath(item) for item in argv],
            cwd=os.fspath(cwd),
            env=env if env is not None else child_environment(),
            stdin=subprocess.DEVNULL,
            stdout=stdout_file,
            stderr=stderr_file,
            creationflags=CREATE_NO_WINDOW,
        )
        for wrapper in [own_job] if job is None else [job, own_job]:
            try:
                wrapper.assign(int(process._handle))  # type: ignore[attr-defined]
            except OSError:
                # The process may already be gone, or already inside a job that forbids nesting.
                if process.poll() is None:
                    process.kill()
                    process.wait()
                    raise
        deadline = started + timeout
        while True:
            try:
                process.wait(timeout=max(0.0, min(poll_interval, deadline - time.monotonic())))
                break
            except subprocess.TimeoutExpired:
                pass
            if cancel is not None and cancel.is_cancelled():
                cancelled = True
            elif time.monotonic() >= deadline:
                timed_out = True
            elif watcher is not None and time.monotonic() >= next_look:
                next_look = time.monotonic() + watch_interval
                if not watcher.seen():
                    continue
                stopped = stop_on or ""
            else:
                continue
            own_job.terminate(1)
            process.kill()
            process.wait()
            _wait_for_working_directory(cwd)
            break
        return ChildResult(process.returncode, time.monotonic() - started, timed_out, Path(stdout_path) if stdout_path else None, Path(stderr_path) if stderr_path else None, cancelled=cancelled, stopped=stopped)
    finally:
        own_job.close()
        for handle in (stdout_file, stderr_file):
            if hasattr(handle, "close"):
                handle.close()


def tail_text(path: Path | None, limit: int = 2000) -> str:
    if path is None or not path.is_file():
        return ""
    data = path.read_bytes()[-limit:]
    return data.decode("utf-8", "replace")
