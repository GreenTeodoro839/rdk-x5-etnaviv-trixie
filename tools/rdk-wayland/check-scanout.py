#!/usr/bin/env python3
"""Verify the four WebGL color bands on the X5's linear primary plane."""
import fcntl
import mmap
import re
import struct
import sys
from pathlib import Path

def sample(card, expected_w=None, expected_h=None):
    state = Path(f"/sys/kernel/debug/dri/{card}/state").read_text()
    primary = re.search(r"plane\[\d+\]: Primary\s+crtc=crtc-dc8000\s+fb=(\d+)", state)
    if not primary:
        sys.exit("No active primary framebuffer")
    fb = int(primary[1])
    with open(f"/dev/dri/card{card}", "r+b", buffering=0) as drm:
        info = bytearray(104)
        struct.pack_into("=I", info, 0, fb)
        fcntl.ioctl(drm, 0xC06864CE, info)  # DRM_IOCTL_MODE_GETFB2
        _, w, h, fmt, _, handle = struct.unpack_from("=III4sII", info)
        stride, offset, modifier = struct.unpack_from("=I12xI16xQ", info, 36)
        bpp = 2 if fmt == b"RG16" else 4
        if not handle or fmt not in (b"XR24", b"AR24", b"RG16") or modifier or offset or stride < w * bpp:
            sys.exit(f"Unsupported scanout {fmt} {handle=} {modifier=} {stride=} {offset=}")
        if (expected_w is not None and w != expected_w) or (expected_h is not None and h != expected_h):
            sys.exit(f"Scanout size mismatch: got {w}x{h}, expected {expected_w}x{expected_h}")
        if fmt == b"RG16":
            colors = tuple(struct.pack("<H", c) for c in (0xf800, 0x07e0, 0x001f, 0xffff))
        else:
            colors = (b'\x00\x00\xff', b'\x00\xff\x00', b'\xff\x00\x00', b'\xff\xff\xff')
        req = bytearray(struct.pack("=IIQ", handle, 0, 0))
        fcntl.ioctl(drm, 0xC01064B3, req)  # DRM_IOCTL_MODE_MAP_DUMB
        addr, = struct.unpack_from("=Q", req, 8)
        bad = total = 0
        with mmap.mmap(drm.fileno(), stride*h, flags=mmap.MAP_SHARED,
                       prot=mmap.PROT_READ, offset=addr) as pixels:
            for y in range(12, h-12, 8):
                for x in range(12, w-12, 8):
                    if min(x*4 % w, w - x*4 % w) < 16:
                        continue
                    i = y*stride + x*bpp
                    expected = colors[x*4//w]
                    total += 1
                    bad += pixels[i:i+len(expected)] != expected
    if total == 0:
        sys.exit(f"No pixels sampled for {w}x{h} fb={fb}")
    print(f"{w}x{h} fb={fb} mismatches={bad}/{total}")
    return bad

if __name__ == "__main__":
    if len(sys.argv) not in (2, 4):
        sys.exit("Usage: check-scanout.py <card> [expected_w expected_h]")
    ew = int(sys.argv[2]) if len(sys.argv) == 4 else None
    eh = int(sys.argv[3]) if len(sys.argv) == 4 else None
    sys.exit(int(bool(sample(int(sys.argv[1]), ew, eh))))
