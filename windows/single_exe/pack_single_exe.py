import argparse
import ctypes
from ctypes import wintypes
import hashlib
import os
from pathlib import Path
import re
import struct
import subprocess
import sys

COMPRESS_ALGORITHM_XPRESS_HUFF = 4
FOOTER_FMT = "<8sQQQ16s"
FOOTER_MAGIC = b"AVP1SFX\x00"


def read_pubspec_version(project_root: Path) -> tuple[int, int, int, int, str]:
    pubspec = project_root / "pubspec.yaml"
    if pubspec.exists():
        text = pubspec.read_text(encoding="utf-8", errors="ignore")
        m = re.search(r"^version:\s*([0-9]+)\.([0-9]+)\.([0-9]+)(?:\+([0-9]+))?", text, re.M)
        if m:
            maj, min_, pat = int(m.group(1)), int(m.group(2)), int(m.group(3))
            bld = int(m.group(4)) if m.group(4) else 0
            return maj, min_, pat, bld, f"{maj}.{min_}.{pat}"
    return 1, 1, 1, 0, "1.1.1"


def find_vs_path() -> Path:
    vswhere = Path(r"C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe")
    if not vswhere.exists():
        raise RuntimeError(f"vswhere.exe not found at {vswhere}")
    res = subprocess.run(
        [
            str(vswhere),
            "-latest",
            "-products",
            "*",
            "-requires",
            "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
            "-property",
            "installationPath",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    vs_path = Path(res.stdout.strip())
    if not vs_path.exists():
        raise RuntimeError(f"Visual Studio installation path not found: {vs_path}")
    return vs_path


def compile_stub(project_root: Path, version_override: str | None) -> Path:
    script_dir = project_root / "windows" / "single_exe"
    obj_dir = project_root / "build" / "single_exe_obj"
    obj_dir.mkdir(parents=True, exist_ok=True)

    maj, min_, pat, bld, ver_str = read_pubspec_version(project_root)
    if version_override:
        clean = version_override.lstrip("vV")
        m = re.match(r"^([0-9]+)\.([0-9]+)\.([0-9]+)(?:\+([0-9]+))?$", clean)
        if m:
            maj, min_, pat = int(m.group(1)), int(m.group(2)), int(m.group(3))
            bld = int(m.group(4)) if m.group(4) else bld
            ver_str = f"{maj}.{min_}.{pat}"

    vs_path = find_vs_path()
    vcvars = vs_path / "VC" / "Auxiliary" / "Build" / "vcvars64.bat"
    if not vcvars.exists():
        raise RuntimeError(f"vcvars64.bat not found at {vcvars}")

    rc_src = script_dir / "sfx_stub.rc"
    cpp_src = script_dir / "sfx_stub.cpp"
    res_out = obj_dir / "sfx_stub.res"
    obj_out = obj_dir / "sfx_stub.obj"
    stub_exe = obj_dir / "sfx_stub.exe"

    rc_cmd = (
        f'rc /nologo '
        f'/d AVP_VER_MAJOR={maj} /d AVP_VER_MINOR={min_} '
        f'/d AVP_VER_PATCH={pat} /d AVP_VER_BUILD={bld} '
        f'/d "AVP_VER_STR=\\"{ver_str}\\"" '
        f'/fo "{res_out}" "{rc_src}"'
    )
    cl_cmd = (
        f'cl /nologo /std:c++17 /O2 /MT /EHsc /DUNICODE /D_UNICODE /utf-8 '
        f'/Fo"{obj_out}" /Fe"{stub_exe}" "{cpp_src}" "{res_out}" '
        f'/link /SUBSYSTEM:WINDOWS Cabinet.lib Shell32.lib User32.lib Advapi32.lib'
    )
    build_cmd_file = obj_dir / "build_stub.cmd"
    build_cmd_file.write_text(
        f'@echo off\r\ncall "{vcvars}"\r\nif errorlevel 1 exit /b %errorlevel%\r\n'
        f'{rc_cmd}\r\nif errorlevel 1 exit /b %errorlevel%\r\n'
        f'{cl_cmd}\r\nif errorlevel 1 exit /b %errorlevel%\r\n',
        encoding="utf-8",
    )
    print(f"Compiling SFX stub v{ver_str} (build {bld})...")
    proc = subprocess.run(
        ["cmd.exe", "/d", "/c", str(build_cmd_file)],
        cwd=str(script_dir),
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr, file=sys.stderr)
        raise RuntimeError(f"Stub build failed with exit code {proc.returncode}")
    if not stub_exe.exists():
        raise RuntimeError(f"Stub executable not produced: {stub_exe}")
    return stub_exe


def pack_directory(release_dir: Path) -> tuple[bytes, int]:
    if not release_dir.is_dir():
        raise RuntimeError(f"Release directory does not exist: {release_dir}")
    files = sorted(
        (p for p in release_dir.rglob("*") if p.is_file()),
        key=lambda p: p.relative_to(release_dir).as_posix().lower(),
    )
    if not files:
        raise RuntimeError(f"No files found in {release_dir}")

    buf = bytearray()
    buf += struct.pack("<I", len(files))
    for fp in files:
        rel = fp.relative_to(release_dir).as_posix().encode("utf-8")
        data = fp.read_bytes()
        buf += struct.pack("<I", len(rel))
        buf += rel
        buf += struct.pack("<Q", len(data))
        buf += data
    return bytes(buf), len(files)


def compress_xpress_huff(raw: bytes) -> bytes:
    cabinet = ctypes.WinDLL("cabinet.dll")
    h_comp = ctypes.c_void_p()

    create_comp = cabinet.CreateCompressor
    create_comp.argtypes = [wintypes.DWORD, ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)]
    create_comp.restype = wintypes.BOOL

    compress_fn = cabinet.Compress
    compress_fn.argtypes = [
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_size_t,
        ctypes.c_void_p,
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    compress_fn.restype = wintypes.BOOL

    close_comp = cabinet.CloseCompressor
    close_comp.argtypes = [ctypes.c_void_p]
    close_comp.restype = wintypes.BOOL

    if not create_comp(COMPRESS_ALGORITHM_XPRESS_HUFF, None, ctypes.byref(h_comp)):
        raise RuntimeError(f"CreateCompressor failed (error {ctypes.get_last_error()})")

    try:
        raw_buf = ctypes.create_string_buffer(raw, len(raw))
        needed = ctypes.c_size_t(0)
        # First call returns FALSE with ERROR_INSUFFICIENT_BUFFER and sets needed size.
        compress_fn(h_comp, raw_buf, len(raw), None, 0, ctypes.byref(needed))
        if needed.value == 0:
            raise RuntimeError("Compress size query returned 0")

        out_buf = ctypes.create_string_buffer(needed.value)
        written = ctypes.c_size_t(0)
        if not compress_fn(h_comp, raw_buf, len(raw), out_buf, needed.value, ctypes.byref(written)):
            raise RuntimeError(f"Compress failed (error {ctypes.get_last_error()})")
        if written.value == 0:
            raise RuntimeError("Compress produced 0 bytes")
        return out_buf.raw[: written.value]
    finally:
        close_comp(h_comp)


def main() -> int:
    parser = argparse.ArgumentParser(description="Pack Flutter Windows Release into a single AV_Pocket.exe")
    parser.add_argument("--release-dir", default=r"build\windows\x64\runner\Release")
    parser.add_argument("--out", default=r"dist\AV_Pocket.exe")
    parser.add_argument("--version", default=None)
    args = parser.parse_args()

    project_root = Path(__file__).resolve().parents[2]
    release_dir = Path(args.release_dir)
    if not release_dir.is_absolute():
        release_dir = project_root / release_dir
    out_path = Path(args.out)
    if not out_path.is_absolute():
        out_path = project_root / out_path

    stub_exe = compile_stub(project_root, args.version)
    stub_bytes = stub_exe.read_bytes()

    print(f"Packing files from {release_dir}...")
    raw_archive, file_count = pack_directory(release_dir)
    print(f"Compressing {file_count} files ({len(raw_archive) / (1024 * 1024):.2f} MB) with XPRESS_HUFF...")
    compressed = compress_xpress_huff(raw_archive)
    digest = hashlib.sha256(compressed).hexdigest()[:16]

    footer = struct.pack(
        FOOTER_FMT,
        FOOTER_MAGIC,
        len(stub_bytes),
        len(compressed),
        len(raw_archive),
        digest.encode("ascii"),
    )

    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_out = out_path.with_suffix(out_path.suffix + ".tmp")
    with tmp_out.open("wb") as f:
        f.write(stub_bytes)
        f.write(compressed)
        f.write(footer)
    os.replace(tmp_out, out_path)

    final_size = out_path.stat().st_size
    print(f"Done: {out_path}")
    print(f"  Files:      {file_count}")
    print(f"  Raw size:   {len(raw_archive) / (1024 * 1024):.2f} MB")
    print(f"  Compressed: {len(compressed) / (1024 * 1024):.2f} MB")
    print(f"  Final EXE:  {final_size / (1024 * 1024):.2f} MB")
    print(f"  Runtime ID: runtime_{digest}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
