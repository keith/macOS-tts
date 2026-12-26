#!/usr/bin/env python3
"""Build release notes from CHANGELOG.md and docs/INSTALL.md.

    release_notes.py check VERSION                          exit 1 if CHANGELOG.md has no section for VERSION
    release_notes.py markdown VERSION [--fallback-latest]   notes and install steps for the GitHub release page
    release_notes.py notes VERSION [--fallback-latest]      just the changelog section (for the update feed)

--fallback-latest uses the newest changelog section when VERSION has none
(for dry runs, whose versions are not real releases).
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
CHANGELOG = ROOT / "CHANGELOG.md"
INSTALL = ROOT / "docs" / "INSTALL.md"


def sections():
    """Changelog sections as [(version, body)], newest first."""
    found, current, lines = [], None, []
    for line in CHANGELOG.read_text().splitlines():
        heading = re.match(r"^## +(\S+)", line)
        if heading:
            if current:
                found.append((current, "\n".join(lines).strip()))
            current, lines = heading.group(1), []
        elif current:
            lines.append(line)
    if current:
        found.append((current, "\n".join(lines).strip()))
    return found


def notes_for(version, fallback_latest):
    all_sections = sections()
    for v, body in all_sections:
        if v == version:
            return v, body
    if fallback_latest and all_sections:
        return all_sections[0]
    sys.exit(f"CHANGELOG.md has no '## {version}' section. Add release notes for {version} first.")


def install_body():
    # Drop the guide's own "# Installing SpeakText" title.
    return re.sub(r"^# .*\n+", "", INSTALL.read_text(), count=1).strip()


def markdown(version, fallback):
    v, body = notes_for(version, fallback)
    return f"## What's new in {v}\n\n{body}\n\n## How to install\n\n{install_body()}\n"


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    fallback = "--fallback-latest" in sys.argv
    if len(args) != 2 or args[0] not in ("check", "markdown", "notes") \
            or any(a.startswith("--") and a != "--fallback-latest" for a in sys.argv[1:]):
        sys.exit(__doc__)
    command, version = args[0], args[1].removeprefix("v")
    if command == "check":
        v, _ = notes_for(version, False)
        print(f"CHANGELOG.md has notes for {v}")
    elif command == "notes":
        sys.stdout.write(notes_for(version, fallback)[1] + "\n")
    else:
        sys.stdout.write(markdown(version, fallback))


if __name__ == "__main__":
    main()
