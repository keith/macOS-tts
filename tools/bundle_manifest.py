"""Fingerprint a built SpeakText.app, to compare builds from two machines.

    bundle_manifest.py list APP [--out FILE]     write the manifest of APP
    bundle_manifest.py compare A B               say where A and B differ

APP, A and B are each Bazel's SpeakText.zip, an unpacked folder, or a manifest
written by `list` (so a Mac can be compared with a Linux build without having
its files). `compare` exits 1 if anything differs.

The manifest has one line per file: its SHA-256, mode and path. A program
(Mach-O) is followed by its parts, so that when two builds differ the
manifest says where: `__TEXT,__text` is what the compiler produced,
`code signature` what codesign wrote, and so on.
"""

import argparse
import hashlib
import os
import stat
import struct
import sys
import zipfile

MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGICS = (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf")
LC_REQ_DYLD = 0x80000000
LC_SEGMENT_64 = 0x19
LC_SYMTAB = 0x2
LC_DYSYMTAB = 0xB
LC_UUID = 0x1B
LC_BUILD_VERSION = 0x32
# Commands that name a range of __LINKEDIT: (offset, size) at byte 8.
LINKEDIT_DATA = {
    0x1D: "code signature",
    0x1E: "segment split info",
    0x26: "function starts",
    0x29: "data in code",
    0x2B: "dylib code sign DRs",
    0x2E: "linker optimization hint",
    0x33 | LC_REQ_DYLD: "exports trie",
    0x34 | LC_REQ_DYLD: "chained fixups",
}
PLATFORMS = {1: "macos", 2: "ios", 6: "maccatalyst", 7: "iossimulator"}
TOOLS = {1: "clang", 2: "swift", 3: "ld", 4: "lld"}
# Section types with no bytes in the file.
ZEROFILL = (0x1, 0xC, 0x12)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def version(n):
    return "%d.%d.%d" % (n >> 16, (n >> 8) & 0xFF, n & 0xFF)


def macho_parts(data):
    """The parts of a 64-bit Mach-O file, as (kind, value, name) lines."""
    if data[:4] in FAT_MAGICS:
        return [("info", "universal", "architectures")]
    if len(data) < 32 or struct.unpack_from("<I", data)[0] != MH_MAGIC_64:
        return []
    ncmds, sizeofcmds = struct.unpack_from("<II", data, 16)
    parts = [("part", sha256(data[: 32 + sizeofcmds]), "header and load commands")]
    offset = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, offset)
        if cmd == LC_SEGMENT_64:
            segment = data[offset + 8 : offset + 24].rstrip(b"\0").decode()
            fileoff, filesize = struct.unpack_from("<QQ", data, offset + 40)
            nsects = struct.unpack_from("<I", data, offset + 64)[0]
            if nsects == 0 and filesize and segment != "__LINKEDIT":
                parts.append(("part", sha256(data[fileoff : fileoff + filesize]), segment))
            for i in range(nsects):
                at = offset + 72 + 80 * i
                section = data[at : at + 16].rstrip(b"\0").decode()
                sect_size = struct.unpack_from("<Q", data, at + 40)[0]
                sect_off = struct.unpack_from("<I", data, at + 48)[0]
                flags = struct.unpack_from("<I", data, at + 64)[0]
                if flags & 0xFF in ZEROFILL:
                    continue
                parts.append(("part", sha256(data[sect_off : sect_off + sect_size]), "%s,%s" % (segment, section)))
        elif cmd == LC_UUID:
            parts.append(("info", data[offset + 8 : offset + 24].hex(), "uuid"))
        elif cmd == LC_BUILD_VERSION:
            platform, minos, sdk, ntools = struct.unpack_from("<IIII", data, offset + 8)
            text = "%s-%s-sdk-%s" % (PLATFORMS.get(platform, str(platform)), version(minos), version(sdk))
            for i in range(ntools):
                tool, tool_version = struct.unpack_from("<II", data, offset + 24 + 8 * i)
                text += "-%s-%s" % (TOOLS.get(tool, str(tool)), version(tool_version))
            parts.append(("info", text, "built for"))
        elif cmd == LC_SYMTAB:
            symoff, nsyms, stroff, strsize = struct.unpack_from("<IIII", data, offset + 8)
            parts.append(("part", sha256(data[symoff : symoff + 16 * nsyms]), "symbol table"))
            parts.append(("part", sha256(data[stroff : stroff + strsize]), "string table"))
        elif cmd == LC_DYSYMTAB:
            indirect_off, indirect_n = struct.unpack_from("<II", data, offset + 56)
            if indirect_n:
                parts.append(("part", sha256(data[indirect_off : indirect_off + 4 * indirect_n]), "indirect symbols"))
        elif cmd in LINKEDIT_DATA:
            data_off, data_size = struct.unpack_from("<II", data, offset + 8)
            parts.append(("part", sha256(data[data_off : data_off + data_size]), LINKEDIT_DATA[cmd]))
        offset += size
    return parts


def entries_of_zip(path):
    with zipfile.ZipFile(path) as archive:
        for info in archive.infolist():
            if info.is_dir():
                continue
            mode = info.external_attr >> 16
            data = archive.read(info)
            if stat.S_ISLNK(mode):
                yield info.filename, None, data.decode()
            else:
                yield info.filename, mode & 0o777, data


def entries_of_folder(path):
    for root, dirs, files in os.walk(path):
        for name in dirs + files:
            full = os.path.join(root, name)
            relative = os.path.relpath(full, path).replace(os.sep, "/")
            if os.path.islink(full):
                yield relative, None, os.readlink(full)
            elif os.path.isfile(full):
                with open(full, "rb") as f:
                    yield relative, os.stat(full).st_mode & 0o777, f.read()


def manifest_lines(path):
    """The manifest of a zip or folder, as lines of text."""
    entries = entries_of_folder(path) if os.path.isdir(path) else entries_of_zip(path)
    lines = []
    for name, mode, data in sorted(entries, key=lambda entry: entry[0]):
        if mode is None:
            lines.append("link %s %s" % (data, name))
            continue
        # Only whether it may be run: the rest of the mode is the unpacker's.
        lines.append("file %s %s %s" % (sha256(data), "x" if mode & 0o100 else "-", name))
        for kind, value, part in macho_parts(data):
            lines.append("  %s %s %s" % (kind, value, part))
    return lines


def is_manifest(path):
    if os.path.isdir(path) or zipfile.is_zipfile(path):
        return False
    with open(path, "rb") as f:
        return f.read(5) in (b"file ", b"link ")


def load(path):
    """A manifest as {path: (line, [part lines])}, from a manifest file, a zip
    or a folder."""
    if is_manifest(path):
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    else:
        lines = manifest_lines(path)
    result = {}
    current = None
    for line in lines:
        if line.startswith("  "):
            result[current][1].append(line.strip())
        elif line:
            current = line.split(" ", 3)[3] if line.startswith("file ") else line.split(" ", 2)[2]
            result[current] = (line, [])
    return result


def compare(a_path, b_path):
    a, b = load(a_path), load(b_path)
    different = 0
    for name in sorted(set(a) | set(b)):
        if name not in a or name not in b:
            print("only in %s: %s" % (a_path if name in a else b_path, name))
            different += 1
            continue
        if a[name] == b[name]:
            continue
        different += 1
        print("differs: %s" % name)
        a_parts = {part.split(" ", 2)[2]: part for part in a[name][1]}
        b_parts = {part.split(" ", 2)[2]: part for part in b[name][1]}
        for part in sorted(set(a_parts) | set(b_parts)):
            if a_parts.get(part) == b_parts.get(part):
                continue
            if part in a_parts and part in b_parts and a_parts[part].startswith("info "):
                print("    %s: %s / %s" % (part, a_parts[part].split(" ")[1], b_parts[part].split(" ")[1]))
            elif part in a_parts and part in b_parts:
                print("    %s" % part)
            else:
                print("    %s (only in %s)" % (part, a_path if part in a_parts else b_path))
    same = len(set(a) & set(b)) - sum(1 for name in set(a) & set(b) if a[name] != b[name])
    print("%d of %d files identical" % (same, len(set(a) | set(b))))
    return different


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    list_command = commands.add_parser("list")
    list_command.add_argument("app")
    list_command.add_argument("--out")
    compare_command = commands.add_parser("compare")
    compare_command.add_argument("a")
    compare_command.add_argument("b")
    args = parser.parse_args()
    if args.command == "list":
        text = "\n".join(manifest_lines(args.app)) + "\n"
        if args.out:
            with open(args.out, "w", encoding="utf-8") as f:
                f.write(text)
        else:
            sys.stdout.write(text)
        return 0
    return 1 if compare(args.a, args.b) else 0


if __name__ == "__main__":
    sys.exit(main())
