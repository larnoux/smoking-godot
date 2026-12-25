"""The one bounded thread pool of the importer: `run_ordered` (V1 contract section 8, "Parallel file work").

An import touches thousands of files, and what each costs is latency rather than bytes: the first read of a
freshly written file (an on-access scanner), an `fsync`, a rename. The per-file loops of the store therefore
run their items on a few threads. Every loop that does so goes through `run_ordered`; nothing else in the
importer creates a pool.

What `run_ordered(items, function, workers=N)` promises, for every N:

- The result is the list of `function(item)` in the order of `items`, whatever order the items finished in.
- If any item fails, the error raised is the one a plain loop would have raised first: the failure of the
  lowest index, with its own type, reason and details. Items after it may have started (they run on other
  threads), so `function` must publish nothing a later step can see before the whole call succeeds; the
  callers keep that rule (an object is published before any record names it, a staged file lives in a
  directory nobody can see).
- Every thread has stopped when the call returns or raises, so a caller can clean up right after it.
- `cancel` (anything with `raise_if_cancelled()`) is checked before each item starts: after a request no new
  item runs, the running ones finish, and `Cancelled` is raised by the lowest index that was not started.
- `on_result(index, result)`, when given, runs on the calling thread, in index order, as soon as the item and
  all before it have finished. It is where a caller puts what must stay on the calling thread (a fault
  point). If it raises, the call raises that after the threads have stopped.
- With one worker (or fewer than two items) no thread is created and the call is the plain loop: check the
  token, call `function`, call `on_result`, next item.

The worker count is a parameter all the way down from the entry points (`importer.Env.workers`); `None` means
`DEFAULT_WORKERS`, read when the call is made. Nothing here reads the environment.
"""
from __future__ import annotations

import os
import threading
from concurrent.futures import ThreadPoolExecutor, wait
from typing import Any, Callable, Iterable, Protocol, TypeVar

DEFAULT_WORKERS = min(8, os.cpu_count() or 1)
POLL_SECONDS = 0.25  # how long the calling thread waits on one result before it looks up again (a signal handler can then run)

T = TypeVar("T")
R = TypeVar("R")


class Cancellable(Protocol):
    def raise_if_cancelled(self) -> None: ...


class _Skipped:
    """What a task returns when an earlier item has already failed: never consumed, since the failure is raised first."""


_SKIPPED = _Skipped()


def resolve_workers(workers: int | None) -> int:
    """`workers`, or `DEFAULT_WORKERS` for None. A count below 1, or not an int, is a `ValueError`."""
    count = DEFAULT_WORKERS if workers is None else workers
    if type(count) is not int or count < 1:
        raise ValueError(f"the worker count must be an integer of at least 1, not {count!r}")
    return count


def run_ordered(
    items: Iterable[T],
    function: Callable[[T], R],
    *,
    workers: int | None = None,
    cancel: Cancellable | None = None,
    on_result: Callable[[int, R], Any] | None = None,
) -> list[R]:
    """`[function(item) for item in items]` on up to `workers` threads, with the guarantees in the module text."""
    sequence = list(items)
    count = min(resolve_workers(workers), len(sequence))
    if count <= 1:
        results: list[R] = []
        for index, item in enumerate(sequence):
            if cancel is not None:
                cancel.raise_if_cancelled()
            value = function(item)
            results.append(value)
            if on_result is not None:
                on_result(index, value)
        return results

    stop = threading.Event()

    def task(item: T) -> Any:
        if stop.is_set():
            return _SKIPPED
        if cancel is not None:
            cancel.raise_if_cancelled()
        return function(item)

    collected: list[R] = []
    pool = ThreadPoolExecutor(max_workers=count, thread_name_prefix="content-io")
    try:
        futures = [pool.submit(task, item) for item in sequence]
        for index, future in enumerate(futures):
            while not wait((future,), timeout=POLL_SECONDS).done:
                pass
            value = future.result()  # the item's own exception, if it failed; every lower index has already succeeded
            collected.append(value)
            if on_result is not None:
                on_result(index, value)
    except BaseException:
        stop.set()  # items not yet started do nothing; the running ones finish below
        raise
    finally:
        pool.shutdown(wait=True, cancel_futures=True)  # every thread has stopped before the caller sees a result or an error
    return collected
