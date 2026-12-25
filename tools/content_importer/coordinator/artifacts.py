"""The build cache over a store: `ArtifactCache` implements `cache_api.BuildCache` (V1 contract section 7).

`lookup` is a hit only when the record parses, validates, declares the requested key
and every output object exists with the recorded size and hashes to its name. It
re-hashes every output, writes nothing and takes no lock. A damaged record is refused by
name (`cache_record_corrupt`, exit 5) and never quarantined or repaired. An object that is
absent, or present with the wrong size or bytes, is a miss (`cache_output_missing`): the node
is built again and `publish` puts a verified file under the object's name (`ObjectStore.store_file`
replaces the damaged file, it never writes to it). That is what keeps the hard link between an
installed file and its object (V1 contract section 8) from becoming a trap: a flipped byte in an
installed file is a flipped byte in its object, and without the rebuild every later import of any
source that reuses the record would be refused for good. An object that cannot be read at all is
still `cache_object_corrupt`.

`publish` writes the output objects first and the record last, so a record never
names an object that was not already published.

The per-output work of `lookup` (re-hashing every object) and of `publish` (copying every
staged file into the object store) runs on `workers` threads through
`parallel.run_ordered`. Both give exactly the result and the error of the plain loop; what
is published is unchanged (V1 contract section 8, "Parallel file work").
"""
from __future__ import annotations

import json
import os
import threading
from pathlib import Path
from typing import Any

from content_importer.contracts.canonical import canonical_bytes
from content_importer.contracts.records import RecordError, validate
from content_importer.coordinator import faults, winfs
from content_importer.coordinator.cache_api import CachedArtifact, CacheMiss
from content_importer.coordinator.events import ExitCode
from content_importer.coordinator.objects import ObjectStore, hash_file
from content_importer.coordinator.parallel import Cancellable, run_ordered
from content_importer.coordinator.store import MAX_RECORD_BYTES, Store, StoreError, check_hex64, io_guard, write_file_replacing


def _without_metrics(record: dict[str, Any]) -> dict[str, Any]:
    """The record minus `metrics`: durations and the like are measurements of one run, not part of what was built."""
    return {key: value for key, value in record.items() if key != "metrics"}


class ArtifactCache:
    def __init__(self, store: Store, *, workers: int | None = None, cancel: Cancellable | None = None) -> None:
        """`workers` threads for the per-output loops (None: `parallel.DEFAULT_WORKERS`); `cancel` is polled between outputs and raises `Cancelled`."""
        self.store = store
        self.objects = ObjectStore(store)
        self.workers = workers
        self.cancel = cancel
        self._replaced = 0
        self._replaced_lock = threading.Lock()

    @property
    def objects_replaced(self) -> int:
        """How many damaged objects `publish` has replaced through this instance (the report's `result.objects_replaced`)."""
        return self._replaced

    def record_path(self, build_key: str) -> Path:
        return self.store.artifacts_dir / f"{check_hex64(build_key, 'build_key')}.json"

    def _read_record(self, build_key: str) -> dict[str, Any] | None:
        """The validated record for `build_key`, None if there is none, `cache_record_corrupt` if it is damaged."""
        path = self.record_path(build_key)
        try:
            size = os.stat(path).st_size
        except FileNotFoundError:
            return None
        except OSError as error:
            raise StoreError(ExitCode.INTEGRITY, "cache_record_corrupt", f"artifact record {path} cannot be inspected: {error}", path=str(path)) from error
        if size > MAX_RECORD_BYTES:
            raise StoreError(ExitCode.INTEGRITY, "cache_record_corrupt", f"artifact record {path} has {size} bytes, over the {MAX_RECORD_BYTES} limit; it was not read", path=str(path), size=size)
        try:
            data = winfs.read_bytes_retrying(path)
        except FileNotFoundError:
            return None
        except OSError as error:
            raise StoreError(ExitCode.INTEGRITY, "cache_record_corrupt", f"artifact record {path} cannot be read: {error}", path=str(path)) from error
        try:
            document = json.loads(data.decode("utf-8"))
        except (ValueError, RecursionError) as error:
            raise StoreError(ExitCode.INTEGRITY, "cache_record_corrupt", f"artifact record {path} is not valid JSON: {error}", path=str(path)) from error
        try:
            validate("artifact", document)
        except RecordError as error:
            raise StoreError(
                ExitCode.INTEGRITY, "cache_record_corrupt", f"artifact record {path} fails validation: {error.reason} at {error.path or '(root)'}", path=str(path), record_reason=error.reason, record_path=error.path
            ) from error
        if document["build_key"] != build_key:
            raise StoreError(
                ExitCode.INTEGRITY, "cache_record_corrupt", f"artifact record {path} declares build key {document['build_key']}, not {build_key}", path=str(path), declared=document["build_key"]
            )
        return document

    def _check_outputs(self, record: dict[str, Any]) -> list[str]:
        """Re-hash every output object. Returns the output paths whose object is absent or damaged (the wrong size or bytes); one that cannot be read raises `cache_object_corrupt`.

        Each distinct `(sha256, size)` is checked once, by its first output; the outputs after it that name the
        same intact object are skipped, and those that name an unusable one are listed again, as before.
        The checks run on `workers` threads; the error raised is that of the first output in record order.
        """
        outputs = record["outputs"]
        firsts: dict[tuple[str, int], dict[str, Any]] = {}
        for output in outputs:
            firsts.setdefault((output["sha256"], output["size"]), output)
        found = dict(zip(firsts, run_ordered(list(firsts.values()), self._check_object, workers=self.workers, cancel=self.cancel)))
        return [output["path"] for output in outputs if not found[(output["sha256"], output["size"])]]

    def _check_object(self, output: dict[str, Any]) -> bool:
        """True if the object of `output` exists, has the recorded size and hashes to its name; False if it is absent or has other bytes; `cache_object_corrupt` if it cannot be read."""
        sha256, size = output["sha256"], output["size"]
        path = self.objects.path_of(sha256)
        try:
            found_size = os.stat(path).st_size
        except (FileNotFoundError, NotADirectoryError):
            return False
        except OSError as error:
            raise StoreError(ExitCode.INTEGRITY, "cache_object_corrupt", f"object {path} cannot be inspected: {error}", path=str(path)) from error
        if found_size != size:
            return False  # damaged: `publish` replaces it
        try:
            _, found = hash_file(path)
        except FileNotFoundError:
            return False  # withdrawn while we looked: unavailable, never a success
        except OSError as error:
            raise StoreError(ExitCode.INTEGRITY, "cache_object_corrupt", f"object {path} cannot be read: {error}", path=str(path)) from error
        return found == sha256

    def lookup(self, build_key: str) -> CachedArtifact | CacheMiss:
        """A hit, `CacheMiss("no_artifact")`, `CacheMiss("cache_output_missing")` (an object is absent or damaged), or a `StoreError` for a damaged record or an unreadable object. Writes nothing."""
        if not self.store.exists():
            return CacheMiss("no_artifact")  # a first import plans against a store that is not there yet; nothing is created
        record = self._read_record(build_key)
        if record is None:
            return CacheMiss("no_artifact")
        if self._check_outputs(record):
            return CacheMiss("cache_output_missing")
        return CachedArtifact(record)

    def open_outputs(self, artifact: CachedArtifact) -> dict[str, Path]:
        """Output path -> its object file. An object that has gone since `lookup` is `cache_output_missing` (exit 5)."""
        self.store.require_exists()
        found: dict[str, Path] = {}
        for output in artifact.record["outputs"]:
            path = self.objects.path_of(output["sha256"])
            try:
                size = os.stat(path).st_size
            except OSError as error:
                raise StoreError(ExitCode.INTEGRITY, "cache_output_missing", f"object {path} for output {output['path']} is not in the store", path=str(path), output=output["path"]) from error
            if size != output["size"]:
                raise StoreError(ExitCode.INTEGRITY, "cache_object_corrupt", f"object {path} has {size} bytes, the record says {output['size']}", path=str(path), output=output["path"])
            found[output["path"]] = path
        return found

    def publish(self, record: dict[str, Any], staged: dict[str, Path]) -> CachedArtifact:
        """Store the staged output files, then the record. Requires the store lock.

        If an intact record for this key exists: the same record, compared without its
        `metrics` (measurements, not content), makes this a no-op reuse and the existing
        record stays as it is, metrics included; a different one (outputs or anything
        else) raises `nondeterminism_conflict` (exit 5) before anything is written. A record whose objects are missing is replaced. A damaged
        record is refused by name; an object that is damaged is replaced (`objects_replaced`), one that cannot be read is refused by name.
        """
        self.store.require_lock()
        try:
            validate("artifact", record)
        except RecordError as error:
            raise StoreError(ExitCode.INTERNAL, "artifact_record_invalid", f"artifact record refused: {error.reason} at {error.path or '(root)'}", record_reason=error.reason, record_path=error.path) from error
        build_key = record["build_key"]
        declared = {output["path"]: output for output in record["outputs"]}
        if set(staged) != set(declared):
            raise StoreError(
                ExitCode.INTERNAL,
                "staged_outputs_mismatch",
                "the staged files are not the record's outputs",
                unlisted=sorted(set(staged) - set(declared)),
                absent=sorted(set(declared) - set(staged)),
            )
        existing = self._read_record(build_key)
        if existing is not None and not self._check_outputs(existing):
            if _without_metrics(existing) != _without_metrics(record):  # everything but the measurements: two builds of one key must agree on all of it, not only on the output bytes
                raise StoreError(
                    ExitCode.INTEGRITY,
                    "nondeterminism_conflict",
                    f"build key {build_key} already has an intact artifact with a different record; the record was not changed",
                    build_key=build_key,
                    path=str(self.record_path(build_key)),
                )
            run_ordered(list(declared.items()), lambda item: self._check_staged(item[0], staged[item[0]], item[1]), workers=self.workers, cancel=self.cancel)
            return CachedArtifact(existing)  # the same outputs again: reuse
        with io_guard("artifact_publish_failed", f"publishing artifact {build_key}"):
            def store_output(item: tuple[str, dict[str, Any]]) -> bool:
                path, output = item
                stored = self.objects.store_file(staged[path])  # on a worker thread: durable, verified and published when it returns, and no fault point
                if (stored.size, stored.sha256) != (output["size"], output["sha256"]):
                    raise StoreError(
                        ExitCode.INTERNAL,
                        "staged_output_mismatch",
                        f"staged output {path} has {stored.size} bytes and sha256 {stored.sha256}, the record says {output['size']} and {output['sha256']}",
                        output=path,
                    )
                if stored.replaced:
                    with self._replaced_lock:
                        self._replaced += 1
                return stored.published

            def object_published(_index: int, published: bool) -> None:  # on the calling thread, in output order, once that object and the ones before it are published
                if published:
                    faults.fault("after_object_publish")

            run_ordered(list(declared.items()), store_output, workers=self.workers, cancel=self.cancel, on_result=object_published)
            write_file_replacing(self.record_path(build_key), canonical_bytes(record) + b"\n")  # the record names only objects that are published: every worker has stopped
            faults.fault("after_artifact_publish")
        return CachedArtifact(record)

    @staticmethod
    def _check_staged(path: str, staged: Path, output: dict[str, Any]) -> None:
        size, sha256 = hash_file(staged)
        if (size, sha256) != (output["size"], output["sha256"]):
            raise StoreError(
                ExitCode.INTERNAL,
                "staged_output_mismatch",
                f"staged output {path} has {size} bytes and sha256 {sha256}, the record says {output['size']} and {output['sha256']}",
                output=path,
            )
