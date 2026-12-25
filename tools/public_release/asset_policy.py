"""Content excluded from source releases, independent of the selected manifest."""
from pathlib import PurePosixPath


MEDIA_SUFFIXES = {
    ".pk3", ".bsp", ".aas", ".md3", ".glb", ".gltf", ".fbx", ".blend", ".usdz",
    ".png", ".jpg", ".jpeg", ".tga", ".webp", ".dds", ".exr", ".ktx2",
    ".wav", ".ogg", ".mapbundle", ".navgraph", ".mapvis",
}


ART_ROOT = "release_art"


def art_path(path: str) -> bool:
    return PurePosixPath(path.casefold()).parts[:1] == (ART_ROOT,)


def asset_path(path: str) -> bool:
    """Check a relative source, archive or pack path, including private subtrees."""
    parts = PurePosixPath(path.casefold()).parts
    return parts[:1] in {("assets",), (ART_ROOT,)} or any(
        part in {"licensed", "private_reference"} or part.startswith("_restricted")
        for part in parts
    )


def lfs_pointer(data: bytes) -> bool:
    # Pointers are plain text even when the file they represent is a model.
    return data.startswith(b"version https://git-lfs.github.com/spec/v1")
