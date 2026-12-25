"""Setup's pictures, all taken from the finished menu artwork. FFmpeg converts them."""
import io
import os
import subprocess
import tempfile
import zipfile
from pathlib import Path

from .build import resource

PLATE = "2.avif"  # the first menu page at rest, 7680 x 4320


def ffmpeg(*args):
    subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-n", *map(str, args)], check=True)


def from_plate(menu, *output):
    """Convert the table picture inside the bytes of menu.zip."""
    with tempfile.TemporaryDirectory() as folder:
        plate = Path(folder) / PLATE
        with zipfile.ZipFile(io.BytesIO(menu)) as archive:
            plate.write_bytes(archive.read(PLATE))
        ffmpeg("-i", plate, *output)


def sidebar(menu: bytes, out: Path) -> None:
    """The strip beside Linux Setup, 112 x 460, as raw BGRX pixels."""
    from_plate(menu, "-vf", "crop=1052:4320:1760:0,scale=112:460:flags=lanczos", "-frames:v", "1",
               "-pix_fmt", "bgr0", "-f", "rawvideo", out)


def build(art: dict[str, bytes], out: Path, rc: Path, name: str, version: str) -> None:
    script = resource(name, version, name + ".exe")
    for folder in (out, rc):
        os.makedirs(folder, exist_ok=True)
    from_plate(art["home/menu.zip"], "-vf", "scale=1920:1080:flags=lanczos", "-frames:v", "1",
               "-c:v", "libwebp", "-quality", "95", out / "table.webp")
    for arrow in ("previous.png", "next.png"):
        (rc / arrow).write_bytes(art["arrows/" + arrow])
        ffmpeg("-i", rc / arrow, "-vf", "scale=256:-1:flags=lanczos", "-frames:v", "1", out / arrow)
        (rc / arrow).unlink()
    (rc / "app.ico").write_bytes(art["setup/icon.ico"])
    (rc / "app.png").write_bytes(art["setup/icon.png"])
    (rc / "app.rc").write_bytes(script)
