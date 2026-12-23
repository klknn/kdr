#!/usr/bin/env python3
"""
Headless Dplug plugin screenshot capture tool for `kdr`.

Runs `dub test -c screenshot` (which enables `version (KdrDumpPreview)` and
dumps P6 PPM framebuffers into `screenshots/`), then converts the selected
PPMs into lossless PNGs using only the Python standard library (`zlib` + `struct`).
"""

import argparse
import os
import platform
import struct
import subprocess
import sys
import zlib
from pathlib import Path

PLUGIN_PREFIXES = {
    "eq":         "eq_",
    "synth2":     "synth2_",
    "bassin":     "bassin_",
    "stereo":     "stereo_",
    "fet1176":    "fet_",
    "harmonizer": "harmonizer_",
    "envtool":    "envtool_",
    "maximizer":  "max_",
    "scope":      "scope_",
}

DEFAULT_SCREENSHOT_DIR = Path("screenshots")


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    return (
        struct.pack(">I", len(data))
        + tag
        + data
        + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    )


def ppm_to_png(ppm_path: Path, png_path: Path) -> tuple[int, int]:
    raw = ppm_path.read_bytes()
    tokens = []
    # Parse P6 header tokens (magic, width, height, maxval), skipping comments
    i = 0
    n = len(raw)
    while len(tokens) < 4 and i < n:
        while i < n and raw[i] in b" \t\r\n":
            i += 1
        if i < n and raw[i:i+1] == b"#":
            while i < n and raw[i:i+1] != b"\n":
                i += 1
            continue
        start = i
        while i < n and raw[i] not in b" \t\r\n":
            i += 1
        tokens.append(raw[start:i])
    header_end = i + 1  # single whitespace byte after maxval

    if len(tokens) < 4 or tokens[0] != b"P6":
        raise ValueError(f"Unsupported PPM format in {ppm_path}")

    w, h = int(tokens[1]), int(tokens[2])
    pix = raw[header_end : header_end + w * h * 3]
    rows = b"".join(b"\x00" + pix[y * w * 3 : (y + 1) * w * 3] for y in range(h))
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + _png_chunk(b"IHDR", ihdr)
        + _png_chunk(b"IDAT", zlib.compress(rows, 6))
        + _png_chunk(b"IEND", b"")
    )
    png_path.write_bytes(png)
    return w, h


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Capture headless PNG screenshots of kdr Dplug plugins."
    )
    group = parser.add_mutually_exclusive_group()
    group.add_argument(
        "--plugins",
        nargs="+",
        choices=sorted(PLUGIN_PREFIXES.keys()),
        help="Plugin name(s) to convert to PNG (default: all).",
    )
    group.add_argument(
        "--all",
        action="store_true",
        help="Capture screenshots for all supported plugins (default).",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=DEFAULT_SCREENSHOT_DIR,
        help="Output directory for PNG screenshots (default: ./screenshots).",
    )
    parser.add_argument(
        "--compiler",
        default="ldc2",
        help="D compiler to pass to dub (default: ldc2).",
    )
    parser.add_argument(
        "--keep-ppm",
        action="store_true",
        help="Keep intermediate .ppm files in ./screenshots.",
    )
    args = parser.parse_args()

    selected = args.plugins if args.plugins else sorted(PLUGIN_PREFIXES.keys())
    prefixes = tuple(PLUGIN_PREFIXES[name] for name in selected)

    ppm_dir = DEFAULT_SCREENSHOT_DIR.resolve()
    ppm_dir.mkdir(parents=True, exist_ok=True)
    out_dir = args.out.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    # Clear stale PPMs before running
    for stale in ppm_dir.glob("*.ppm"):
        stale.unlink()

    env = os.environ.copy()
    if platform.system() == "Darwin" and "MACOSX_DEPLOYMENT_TARGET" not in env:
        env["MACOSX_DEPLOYMENT_TARGET"] = "15.0"

    cmd = ["dub", "test", "-c", "screenshot", f"--compiler={args.compiler}"]
    print(f"Running: {' '.join(cmd)} (plugins: {', '.join(selected)})")
    res = subprocess.run(cmd, env=env)
    if res.returncode != 0:
        return res.returncode

    all_ppms = sorted(ppm_dir.glob("*.ppm"))
    matched = [p for p in all_ppms if p.name.startswith(prefixes)]
    if not matched:
        print("Warning: no matching .ppm files were generated.", file=sys.stderr)
        return 1

    for ppm in matched:
        png = out_dir / (ppm.stem + ".png")
        w, h = ppm_to_png(ppm, png)
        print(f"  {png} ({w}x{h})")

    if not args.keep_ppm:
        for ppm in all_ppms:
            ppm.unlink(missing_ok=True)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
