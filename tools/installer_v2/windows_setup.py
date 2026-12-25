"""Build a pinned Windows Compression API payload. No external runtime or shell at install."""
import ctypes as ct
import json
from pathlib import Path
import subprocess

import build_launcher

HERE = Path(__file__).resolve().parent


def resources(compiler, rc, data, version):
    subprocess.run(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                    HERE / "badge.ps1", rc / "app.png", data / "Setup/manage.ico"], check=True)
    (rc / "setup.manifest").write_text(f"""<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <assemblyIdentity type="win32" name="SmokinGuns.Setup" version="{version}" processorArchitecture="amd64"/>
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3"><security><requestedPrivileges>
    <requestedExecutionLevel level="asInvoker" uiAccess="false"/>
  </requestedPrivileges></security></trustInfo>
  <application xmlns="urn:schemas-microsoft-com:asm.v3"><windowsSettings>
    <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true</dpiAware>
  </windowsSettings></application>
  <dependency><dependentAssembly>
    <assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0" processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
  </dependentAssembly></dependency>
</assembly>
""", encoding="utf8")
    subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-i", data / "Setup/table.webp",
                    "-vf", "crop=289:1080:220:0:exact=1", "-frames:v", "1", "-pix_fmt", "bgr24",
                    rc / "edge.bmp"], check=True)
    text = (rc / "app.rc").read_text(encoding="utf16")
    dialog = (HERE / "setup.rc").read_text(encoding="utf8")
    (rc / "game.rc").write_text(text + dialog, encoding="utf16")
    text = text.replace("Smokin' Guns.exe", "Smokin' Guns Setup.exe")
    text = text.replace('"FileDescription", "Smokin\' Guns"', '"FileDescription", "Smokin\' Guns Setup"')
    (rc / "setup.rc").write_text(text + dialog, encoding="utf16")
    include = compiler.parents[3] / "Include" / compiler.parents[1].name
    for source, target in (("game.rc", "app.res"), ("setup.rc", "setup.res")):
        subprocess.run([compiler, "/nologo", "/i", include / "um", "/i", include / "shared",
                        "/i", include / "ucrt", "/fo", target, source], cwd=rc, check=True)


def compress(raw):
    dll = ct.WinDLL("cabinet", use_last_error=True)
    handle = ct.c_void_p()
    if not dll.CreateCompressor(5, None, ct.byref(handle)):  # LZMS
        raise ct.WinError(ct.get_last_error())
    try:
        size = ct.c_size_t()
        dll.Compress(handle, raw, ct.c_size_t(len(raw)), None, ct.c_size_t(0), ct.byref(size))
        if not size.value:
            raise ct.WinError(ct.get_last_error())
        out = ct.create_string_buffer(size.value)
        if not dll.Compress(handle, raw, ct.c_size_t(len(raw)), out, ct.c_size_t(len(out)), ct.byref(size)):
            raise ct.WinError(ct.get_last_error())
        return out.raw[:size.value]
    finally:
        dll.CloseCompressor(handle)


def bundle(sdk, rc, manifest, output, **release):
    app = manifest.parent.parent
    files = sorted(p for p in app.rglob("*") if p.is_file())
    index = [(p.relative_to(app).as_posix(), p.stat().st_size) for p in files]
    header = json.dumps(index, separators=(",", ":")).encode()
    raw = len(header).to_bytes(4, "little") + header + b"".join(p.read_bytes() for p in files)
    if len(raw) > 512_000_000:
        raise ValueError("Payload exceeds the launcher's decompression limit")
    payload = len(raw).to_bytes(8, "little") + compress(raw)
    if len(payload) > 512_000_000:
        raise ValueError("Compressed payload exceeds the launcher limit")
    build_launcher.build(sdk, manifest, rc / "setup.res", output, payload, **release)
