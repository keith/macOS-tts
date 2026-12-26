"""Package SpeakText.app for download. Run by the Bazel build (SpeakText/packaging.bzl).

    package.py zip --app APP.zip --read-me FILE --out OUT.zip
    package.py dmg --app APP.zip --read-me FILE --volume-name NAME --out OUT.dmg [--dmg-tool DMG]

APP.zip is Bazel's archive of the signed SpeakText.app. Both downloads hold
SpeakText.app and Read Me.txt; the disk image also has a link to /Applications.

The disk image is written by --dmg-tool (rules_applecross's `dmg`, used on
Linux) or, without it, by macOS's hdiutil. The zip and the `dmg` tool's image
are the same bytes for the same inputs; hdiutil's is not.
"""
import argparse
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile

# Every date in the downloads: 1980-01-01, as in Bazel's own archive of the app.
ZIP_DATE = (1980, 1, 1, 0, 0, 0)
EPOCH = 315532800
READ_ME = "Read Me.txt"


def write_zip(app, read_me, out):
    with zipfile.ZipFile(app) as src, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
        for info in src.infolist():
            dst.writestr(info, src.read(info), compress_type=info.compress_type)
        info = zipfile.ZipInfo(READ_ME, ZIP_DATE)
        info.create_system = 3  # Unix, so the mode below is used
        info.external_attr = (stat.S_IFREG | 0o644) << 16
        with open(read_me, "rb") as f:
            dst.writestr(info, f.read(), compress_type=zipfile.ZIP_DEFLATED)


def unpack(archive, dest):
    """Unpack keeping symlinks and permissions (zipfile.extractall keeps neither)."""
    with zipfile.ZipFile(archive) as z:
        for info in z.infolist():
            path = os.path.join(dest, info.filename)
            mode = info.external_attr >> 16
            if info.is_dir():
                os.makedirs(path, exist_ok=True)
                continue
            os.makedirs(os.path.dirname(path), exist_ok=True)
            if stat.S_ISLNK(mode):
                os.symlink(z.read(info).decode(), path)
            else:
                with open(path, "wb") as f:
                    f.write(z.read(info))
                os.chmod(path, (mode & 0o777) or 0o644)


def set_dates(top):
    for root, dirs, files in os.walk(top):
        for name in dirs + files:
            os.utime(os.path.join(root, name), (EPOCH, EPOCH), follow_symlinks=False)
    os.utime(top, (EPOCH, EPOCH))


def write_dmg(app, read_me, volume_name, out, dmg_tool):
    stage = tempfile.mkdtemp(prefix="speaktext-dmg-")
    try:
        unpack(app, stage)
        shutil.copyfile(read_me, os.path.join(stage, READ_ME))
        os.chmod(os.path.join(stage, READ_ME), 0o644)
        if dmg_tool:
            set_dates(stage)
            command = [
                dmg_tool, "create",
                "--volname", volume_name,
                "--srcfolder", stage,
                "--symlink", "Applications:/Applications",
                "--format", "UDZO",
                "--time", str(EPOCH),
                out,
            ]
        elif sys.platform == "darwin":
            os.symlink("/Applications", os.path.join(stage, "Applications"))
            set_dates(stage)
            command = [
                "/usr/bin/hdiutil", "create",
                "-volname", volume_name,
                "-srcfolder", stage,
                "-fs", "HFS+",
                "-format", "UDZO",
                "-ov", out,
            ]
        else:
            sys.exit("A disk image needs macOS's hdiutil, or --dmg-tool on other systems.")
        result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if result.returncode != 0 or not os.path.isfile(out):
            sys.exit("Could not write %s:\n%s" % (out, result.stdout))
    finally:
        shutil.rmtree(stage, ignore_errors=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("kind", choices=["zip", "dmg"])
    parser.add_argument("--app", required=True)
    parser.add_argument("--read-me", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--volume-name", default="SpeakText")
    parser.add_argument("--dmg-tool", default="")
    args = parser.parse_args()
    if args.kind == "zip":
        write_zip(args.app, args.read_me, args.out)
    else:
        write_dmg(args.app, args.read_me, args.volume_name, args.out,
                  os.path.abspath(args.dmg_tool) if args.dmg_tool else "")


if __name__ == "__main__":
    main()
