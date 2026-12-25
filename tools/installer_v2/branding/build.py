"""Write the Windows version resource."""
from __future__ import annotations

import re


def version_parts(value: str) -> tuple[int, int, int, int]:
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){3}", value):
        raise ValueError("version must have four numeric components, e.g. 0.1.0.9")
    parts = tuple(map(int, value.split(".")))
    if any(part > 65535 for part in parts):
        raise ValueError("version components must be at most 65535")
    return parts


def rc_string(value: str) -> str:
    if not value or any(ord(ch) < 32 or ord(ch) == 127 for ch in value):
        raise ValueError("resource strings must be nonempty and contain no control characters")
    return value.replace("\\", "\\\\").replace('"', '""')


def resource(name: str, version: str, filename: str) -> bytes:
    parts = version_parts(version)
    if filename in (".", "..") or any(c in filename for c in '/\\:') or not filename.lower().endswith('.exe'):
        raise ValueError("filename must be an executable basename ending in .exe")
    product, original = rc_string(name), rc_string(filename)
    numeric = ",".join(map(str, parts))
    resource = f'''1 ICON "app.ico"
1 VERSIONINFO
 FILEVERSION {numeric}
 PRODUCTVERSION {numeric}
 FILEFLAGSMASK 0x3fL
 FILEFLAGS 0x0L
 FILEOS 0x40004L
 FILETYPE 0x1L
 FILESUBTYPE 0x0L
BEGIN
 BLOCK "StringFileInfo"
 BEGIN
  BLOCK "040904B0"
  BEGIN
   VALUE "FileDescription", "{product}"
   VALUE "FileVersion", "{version}"
   VALUE "InternalName", "{product}"
   VALUE "OriginalFilename", "{original}"
   VALUE "ProductName", "{product}"
   VALUE "ProductVersion", "{version}"
  END
 END
 BLOCK "VarFileInfo"
 BEGIN
  VALUE "Translation", 0x0409, 1200
 END
END
'''
    return b"\xff\xfe" + resource.encode("utf-16le")
