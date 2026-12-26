#!/usr/bin/env python3
"""Build release notes from CHANGELOG.md and docs/INSTALL.md.

    release_notes.py check VERSION              exit 1 if CHANGELOG.md has no section for VERSION
    release_notes.py markdown VERSION [--fallback-latest]   notes for the GitHub release page
    release_notes.py text VERSION [--fallback-latest]       plain-text "Read Me.txt" for the download
    release_notes.py notes VERSION                          just the changelog section (for automatic updates)

--fallback-latest uses the newest changelog section when VERSION has none
(for CI and dry-run builds, whose versions are not real releases).

The Bazel build passes --changelog=FILE, --install=FILE and --out=FILE; without
them the two documents are read from this repository and the result is printed.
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


def to_text(md):
    """Light Markdown to plain text that reads well in TextEdit."""
    out, in_code = [], False
    for line in md.splitlines():
        if line.strip().startswith("```"):
            in_code = not in_code
            continue
        if in_code:
            out.append("    " + line.rstrip())  # keep the list indent, set the code apart
            continue
        heading = re.match(r"^(#{1,3}) +(.*)", line)
        if heading:
            title = heading.group(2)
            underline = "=" if len(heading.group(1)) == 1 else "-"
            out += ["", title, underline * len(title)]
            continue
        line = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r"\1 (\2)", line)  # links
        line = re.sub(r"\*\*(.+?)\*\*", r"\1", line)  # bold
        line = re.sub(r"(?<![\w*])\*(.+?)\*(?![\w*])", r"\1", line)  # italics
        line = line.replace("`", "")
        out.append(line)
    text = "\n".join(out).strip()
    while "\n\n\n" in text:
        text = text.replace("\n\n\n", "\n\n")
    return text + "\n"


def text(version, fallback):
    v, body = notes_for(version, fallback)
    md = (
        f"# SpeakText {v}\n\n"
        "Thanks for downloading SpeakText. Start with the install steps below.\n\n"
        f"## How to install\n\n{install_body()}\n\n"
        f"## What's new in {v}\n\n{body}\n"
    )
    return to_text(md)


def main():
    global CHANGELOG, INSTALL
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    fallback = "--fallback-latest" in sys.argv
    out = None
    for option in sys.argv[1:]:
        if option.startswith("--changelog="):
            CHANGELOG = pathlib.Path(option.split("=", 1)[1])
        elif option.startswith("--install="):
            INSTALL = pathlib.Path(option.split("=", 1)[1])
        elif option.startswith("--out="):
            out = pathlib.Path(option.split("=", 1)[1])
        elif option.startswith("--") and option != "--fallback-latest":
            sys.exit(f"Unknown option: {option}\n\n{__doc__}")
    if len(args) != 2 or args[0] not in ("check", "markdown", "text", "notes"):
        sys.exit(__doc__)
    command, version = args[0], args[1].removeprefix("v")
    if command == "check":
        v, _ = notes_for(version, False)
        print(f"CHANGELOG.md has notes for {v}")
        return
    if command == "notes":
        result = notes_for(version, fallback)[1] + "\n"
    elif command == "markdown":
        result = markdown(version, fallback)
    else:
        result = text(version, fallback)
    if out:
        out.write_text(result)
    else:
        sys.stdout.write(result)


if __name__ == "__main__":
    main()
