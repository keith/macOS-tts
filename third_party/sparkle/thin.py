#!/usr/bin/env python3
"""Keep one architecture of every universal Mach-O file under a directory.

Usage: thin.py <directory> [arch]        (arch: arm64, the default, or x86_64)

SpeakText is Apple Silicon only, and Sparkle ships universal binaries. Each
architecture of a universal file carries its own code signature, so the slice
that is kept stays validly signed. Needs nothing but Python: it runs when
Bazel fetches Sparkle, on a Mac or on Linux.
"""

import os
import struct
import sys

FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
CPU_TYPES = {"arm64": 0x0100000C, "x86_64": 0x01000007}


def thin(path, cpu_type):
    """Rewrites `path` to its `cpu_type` slice. Returns True if it changed."""
    with open(path, "rb") as f:
        data = f.read()
    if len(data) < 8:
        return False
    magic, count = struct.unpack(">II", data[:8])
    # A Java class file shares the magic; no real binary has this many slices.
    if magic not in (FAT_MAGIC, FAT_MAGIC_64) or not 0 < count < 32:
        return False
    entry = ">iiQQII" if magic == FAT_MAGIC_64 else ">iiIII"
    size = struct.calcsize(entry)
    for i in range(count):
        fields = struct.unpack(entry, data[8 + i * size:8 + (i + 1) * size])
        if fields[0] & 0xFFFFFFFF == cpu_type:
            offset, length = fields[2], fields[3]
            mode = os.stat(path).st_mode
            with open(path, "wb") as f:
                f.write(data[offset:offset + length])
            os.chmod(path, mode)
            return True
    raise SystemExit("%s has no slice for this architecture" % path)


def main():
    if len(sys.argv) not in (2, 3):
        raise SystemExit(__doc__)
    cpu_type = CPU_TYPES[sys.argv[2] if len(sys.argv) == 3 else "arm64"]
    changed = 0
    for root, _, files in os.walk(sys.argv[1]):
        for name in files:
            path = os.path.join(root, name)
            if not os.path.islink(path) and thin(path, cpu_type):
                changed += 1
    print("thinned %d file(s)" % changed)


if __name__ == "__main__":
    main()
