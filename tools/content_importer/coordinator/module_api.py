"""The module interface (V1 contract section 5): value types, the base class, contexts, cancellation and errors.

A module implements the five operations of plan section 4. Everything a module
returns is a plain value; everything it receives is a context object. A module never
sees the cache, the store or the executor.
"""
from __future__ import annotations

import threading
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Iterable, Mapping, Sequence

from content_importer.coordinator.events import CommandError, ExitCode

CAPABILITIES = ("client", "server")
SOURCE_REQUEST_PROFILE_ARCHIVES = "profile_archives"


# -- errors ---------------------------------------------------------------------------------------


class ModuleApiError(CommandError):
    """Base of every coordinator failure; `EXIT_CODE` is the class default, `reason` is the stable code."""

    EXIT_CODE = ExitCode.INTERNAL

    def __init__(self, reason: str, message: str = "", **details: Any) -> None:
        super().__init__(self.EXIT_CODE, reason, message, **details)


class PackagingError(ModuleApiError):
    """A bug in how modules are declared or packaged, not a user error (exit 8).

    Reasons: `duplicate_module`, `duplicate_node`, `unknown_dependency`, `dependency_cycle`,
    `dependency_on_undeclared_module`, `implementation_file_missing`, `unknown_recipe`,
    `recipe_index_invalid`, `unsupported_source_request`, `invalid_node_options`,
    `staging_collision`, `undeclared_dependency`, `unknown_module`, `engine_identity_missing`.
    """

    EXIT_CODE = ExitCode.INTERNAL


class InvalidRequest(ModuleApiError):
    """A request the planner cannot honour (exit 2): `unknown_profile`."""

    EXIT_CODE = ExitCode.INVALID_REQUEST


class InputError(ModuleApiError):
    """The source lacks something a module requires (exit 3): `required_members_missing`."""

    EXIT_CODE = ExitCode.INPUT


class BuildError(ModuleApiError):
    """A module that failed or misbehaved (exit 4).

    Reasons: `undeclared_output`, `missing_output`, `output_path_rejected`, `validation_failed`,
    `validate_modified_output`, `artifact_record_invalid`, `module_failed`.
    """

    EXIT_CODE = ExitCode.CONVERSION


class Cancelled(ModuleApiError):
    """The run was cancelled (exit 7); nothing is published for the interrupted node."""

    EXIT_CODE = ExitCode.CANCELLED

    def __init__(self, message: str = "", **details: Any) -> None:
        super().__init__("cancelled", message, **details)


# -- values ---------------------------------------------------------------------------------------


@dataclass(frozen=True)
class ModuleDescription:
    module_id: str
    module_version: int
    output_schema: str
    implementation_files: tuple[str, ...]  # paths relative to the package's app/ directory
    recipe_ids: tuple[str, ...]
    uses_godot_worker: bool
    depends_on: tuple[str, ...]  # module ids


@dataclass(frozen=True)
class NodeSpec:
    node_id: str
    options: dict
    depends_on: tuple[str, ...]  # "<module_id>/<node_id>"
    capabilities: tuple[str, ...]

    @staticmethod
    def make_ref(module_id: str, node_id: str) -> str:
        return f"{module_id}/{node_id}"


@dataclass(frozen=True)
class OutputFile:
    path: str
    kind: str


@dataclass(frozen=True)
class AssetEntry:
    asset_id: str
    kind: str
    capabilities: tuple[str, ...]
    outputs: tuple[str, ...]
    depends_on: tuple[str, ...]


@dataclass
class BuildResult:
    outputs: list[OutputFile]
    assets: list[AssetEntry]
    metrics: dict[str, int] = field(default_factory=dict)


@dataclass
class ValidationResult:
    passed: bool
    findings: list[dict] = field(default_factory=list)


@dataclass(frozen=True)
class Discovery:
    """What a module needs from the source. V1 knows one request: every archive of the profile."""

    source_request: str = SOURCE_REQUEST_PROFILE_ARCHIVES


class Module:
    """The five operations of plan section 4. A subclass implements `describe`, `plan`, `build` and `validate`."""

    def describe(self) -> ModuleDescription:
        raise NotImplementedError

    def discover(self, ctx: "PlanContext") -> Discovery:
        return Discovery()

    def plan(self, ctx: "PlanContext") -> list[NodeSpec]:
        raise NotImplementedError

    def build(self, ctx: "BuildContext") -> BuildResult:
        raise NotImplementedError

    def validate(self, ctx: "ValidateContext") -> ValidationResult:
        raise NotImplementedError

    def planned_units(self, node: NodeSpec) -> "list[dict] | None":
        """The units of work of `node`, listed before it starts: `[{"unit", "kind", "map", "weight"}]` (`weight`: the expected seconds), in run order.

        None (the default): the node is one unit, of kind module id, which the executor counts itself (`running`, then `done`, `reused` or `failed`). A
        module that lists units reports their states itself through `BuildContext.units`; the executor still marks every unit of a reused node `reused`.
        Pure: no file is read or written."""
        return None

    def execution_model(self, node: NodeSpec, units: "Sequence[Mapping[str, Any]]") -> Any:
        """How `units` (this node's rows of `planned_units`, with the unit ids the plan gave them) run: an `estimate.ExecutionModel` for the time left.
        None (the default): one after another."""
        return None


# -- cancellation ---------------------------------------------------------------------------------


class CancelToken:
    """Set from any thread; a module polls it (`raise_if_cancelled`) between units of work."""

    def __init__(self) -> None:
        self._event = threading.Event()

    def cancel(self) -> None:
        self._event.set()

    def is_cancelled(self) -> bool:
        return self._event.is_set()

    def raise_if_cancelled(self) -> None:
        if self._event.is_set():
            raise Cancelled("the run was cancelled")


# -- the source as a module sees it ---------------------------------------------------------------


class RecordingSource:
    """A view of a snapshot that remembers the `asset_id` of every occurrence touched.

    `occurrence`, `read` and `extract` record the occurrence they name; `resolve` records the
    chosen occurrence and every candidate, because a candidate that lost the resolution is a
    witness the result depends on. `members` records nothing: listing names no bytes.
    """

    def __init__(self, snapshot: Any) -> None:
        self._snapshot = snapshot
        self._reads: set[str] = set()

    @property
    def reads(self) -> frozenset[str]:
        return frozenset(self._reads)

    def occurrence(self, archive: str, member: str) -> Any:
        found = self._snapshot.occurrence(archive, member)
        self._reads.add(found.asset_id)
        return found

    def resolve(self, member: str) -> Any:
        resolution = self._snapshot.resolve(member)
        chosen = getattr(resolution, "chosen", None)
        if chosen is not None:
            self._reads.add(chosen.asset_id)
        for candidate in getattr(resolution, "candidates", ()):
            self._reads.add(candidate.asset_id)
        return resolution

    def members(self, archive: str | None = None) -> Iterable[Any]:
        return self._snapshot.members(archive)

    def read(self, occurrence: Any, *, max_bytes: int | None = None) -> bytes:
        data = self._snapshot.read(occurrence, max_bytes=max_bytes)
        self._reads.add(occurrence.asset_id)
        return data

    def extract(self, occurrence: Any, destination: Any) -> tuple[int, str]:
        result = self._snapshot.extract(occurrence, destination)
        self._reads.add(occurrence.asset_id)
        return result


# -- contexts -------------------------------------------------------------------------------------


@dataclass
class PlanContext:
    """What `discover` and `plan` see: the source record and a read-only view. No staging, no cache."""

    source_record: Mapping[str, Any]
    source: RecordingSource


class BuildContext:
    """What `build` sees.

    `staging_dir` is empty and unique to the node; every file left there is an output and must be declared.
    `scratch_dir` is empty and unique too, for intermediate trees and helper logs: the executor never inspects
    or publishes it and removes it when the node ends, whether it succeeded or failed. Write nowhere else.

    `store_root` is the content store the node is built in (None outside one: a test's own folders). A module may keep durable state of its own under it
    (the maps module's unit cache, `<store>/cache/units/`), never anywhere else in it. `units(event)` reports the state of one unit the module listed in
    `Module.planned_units` (`{"phase": "unit", "unit", "state", "seconds"?, ...}`); the executor counts it across the whole plan, adds the time left and
    writes it to the event stream. Without a sink it does nothing.
    """

    def __init__(
        self,
        *,
        module_id: str,
        node: NodeSpec,
        staging_dir: Path,
        scratch_dir: Path,
        source: RecordingSource,
        cancel: CancelToken,
        dependency: Callable[[str], dict[str, Path]],
        progress: Callable[[int, int, str], None] | None = None,
        engine: Mapping[str, Any] | None = None,
        store_root: Path | None = None,
        units: Callable[[dict], None] | None = None,
    ) -> None:
        self.module_id = module_id
        self.node = node
        self.staging_dir = staging_dir
        self.scratch_dir = scratch_dir
        self.source = source
        self.cancel = cancel
        self.engine = engine
        self.store_root = Path(store_root) if store_root is not None else None
        self._dependency = dependency
        self._progress = progress
        self._units = units

    def dependency(self, ref: str) -> dict[str, Path]:
        """Output path -> read-only file of a declared dependency; any other ref is `undeclared_dependency`."""
        if ref not in self.node.depends_on:
            raise PackagingError(
                "undeclared_dependency",
                f"{self.module_id}/{self.node.node_id} read {ref!r}, which it did not declare",
                module_id=self.module_id,
                node_id=self.node.node_id,
                dependency=ref,
            )
        return self._dependency(ref)

    def progress(self, done: int, total: int, reason: str = "") -> None:
        if self._progress is not None:
            self._progress(done, total, reason)

    def units(self, event: dict) -> None:
        if self._units is not None:
            self._units(event)

    def run_child(self, argv: Sequence[Any], *, timeout: float = 600.0, env: dict[str, str] | None = None,
                  stdout_path: Any = None, stderr_path: Any = None) -> Any:
        """Run one helper process (no shell, no window) with the node's scratch directory as its working directory.

        The run's cancel token is polled while the child runs; a cancelled run kills the child with its own job and raises `Cancelled`.
        """
        from content_importer.coordinator import process

        self.cancel.raise_if_cancelled()
        result = process.run_child(argv, cwd=self.scratch_dir, timeout=timeout, env=env, stdout_path=stdout_path, stderr_path=stderr_path, cancel=self.cancel)
        if result.cancelled:
            raise Cancelled("the run was cancelled while a helper process was running")
        self.cancel.raise_if_cancelled()
        return result


class ValidateContext(BuildContext):
    """The `build` context plus `outputs`: every staged output path -> its file."""

    def __init__(self, *, outputs: dict[str, Path], **kwargs: Any) -> None:
        super().__init__(**kwargs)
        self.outputs = outputs
