#!/usr/bin/env python3
"""
Headless Dplug plugin screenshot capture tool for `kdr`.

Runs `dub test -c unittest` with selected `KDR_*_DUMP_PREVIEW` env vars,
then converts all dumped P6 PPM framebuffers into lossless PNGs using only
the Python standard library (`zlib` + `struct`).
"""

import argparse
import os
import platform
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

PLUGIN_ENV_VARS = {
    "eq":         "KDR_EQ_DUMP_PREVIEW",
    "synth2":     "KDR_SYNTH2_DUMP_PREVIEW",
    "bassin":     "KDR_BASSIN_DUMP_PREVIEW",
    "stereo":     "KDR_STEREO_DUMP_PREVIEW",
    "fet1176":    "KDR_FET_DUMP_PREVIEW",
    "harmonizer": "KDR_HARMONIZER_DUMP_PREVIEW",
    "envtool":    "KDR_ENVTOOL_DUMP_PREVIEW",
    "maximizer":  "KDR_MAX_DUMP_PREVIEW",
    "scope":      "KDR_SCOPE_DUMP_PREVIEW",
}


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    return (
        struct.pack(">I", len(data))
        + tag
        + data
        + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    )


def ppm_to_png(ppm_path: Path, png_path: Path) -> tuple[int, int]:
    raw = ppm_path.read_bytes()
    header_end = 0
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
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument(
        "--plugins",
        nargs="+",
        choices=sorted(PLUGIN_ENV_VARS.keys()),
        help="Plugin name(s) to capture.",
    )
    group.add_argument(
        "--all",
        action="store_true",
        help="Capture screenshots for all supported plugins.",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=Path("previews"),
        help="Output directory for PNG screenshots (default: ./previews).",
    )
    parser.add_argument(
        "--compiler",
        default="ldc2",
        help="D compiler to pass to dub (default: ldc2).",
    )
    args = parser.parse_args()

    selected = sorted(PLUGIN_ENV_VARS.keys()) if args.all else args.plugins
    out_dir: Path = args.out.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="kdr_ppm_") as tmp_str:
        tmp_dir = Path(tmp_str)
        env = os.environ.copy()
        if platform.system() == "Darwin" and "MACOSX_DEPLOYMENT_TARGET" not in env:
            env["MACOSX_DEPLOYMENT_TARGET"] = "15.0"

        for name in selected:
            env[PLUGIN_ENV_VARS[name]] = str(tmp_dir)

        cmd = ["dub", "test", "-c", "unittest", f"--compiler={args.compiler}"]
        print(f"Running: {' '.join(cmd)} (plugins: {', '.join(selected)})")
        res = subprocess.run(cmd, env=env)
        if res.returncode != 0:
            return res.returncode

        ppms = sorted(tmp_dir.glob("*.ppm"))
        if not ppms:
            print("Warning: no .ppm files were generated.", file=sys.stderr)
            return 1

        for ppm in ppms:
            png = out_dir / (ppm.stem + ".png")
            w, h = ppm_to_png(ppm, png)
            print(f"  {png} ({w}x{h})")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
