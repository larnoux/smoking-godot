"""The seam between the executor and the store's build cache (V1 contract, section 7).

The planner and the executor depend on this protocol only. `artifacts.ArtifactCache`
implements it over a store; tests may pass any object with the same three methods.
"""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol


@dataclass(frozen=True)
class CachedArtifact:
    """A verified artifact record: every output it lists exists and hashes correctly."""

    record: dict[str, Any]


@dataclass(frozen=True)
class CacheMiss:
    """No usable artifact for a build key. `reason` is `no_artifact` or `cache_output_missing`."""

    reason: str


class BuildCache(Protocol):
    def lookup(self, build_key: str) -> CachedArtifact | CacheMiss:
        """A hit only when the record validates, declares this key, and every output re-hashes correctly. Writes nothing."""
        ...

    def open_outputs(self, artifact: CachedArtifact) -> dict[str, Path]:
        """Output path -> the read-only file holding its bytes."""
        ...

    def publish(self, record: dict[str, Any], staged: dict[str, Path]) -> CachedArtifact:
        """Store the staged output files and then the record. `staged` maps each output path to its file."""
        ...
