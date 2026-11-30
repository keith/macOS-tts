#!/usr/bin/env python3
"""Extract the Python inference script embedded in PythonEnvironment.swift and
check that it compiles.

The script lives in a Swift multi-line string literal, so it must not contain
backslashes (Swift would interpret them as escapes) and every line must keep
the literal's 4-space indentation. Optionally writes the extracted script to
the path given as the first argument.
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SWIFT = ROOT / "Sources/SpeakText/Services/PythonEnvironment.swift"
START = 'static let embeddedScript = """\n'
END = '\n    """\n'


def main() -> int:
    src = SWIFT.read_text()
    begin = src.index(START) + len(START)
    body = src[begin:src.index(END, begin)]

    errors = []
    lines = []
    for n, line in enumerate(body.split("\n"), 1):
        if "\\" in line:
            errors.append(f"line {n}: backslash in Swift string literal: {line.strip()}")
        if line.strip() and not line.startswith("    "):
            errors.append(f"line {n}: not indented by 4 spaces: {line!r}")
        lines.append(line[4:])
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1

    script = "\n".join(lines) + "\n"
    compile(script, "tts_generate.py", "exec")
    if len(sys.argv) > 1:
        pathlib.Path(sys.argv[1]).write_text(script)
    print(f"Embedded Python script OK ({len(lines)} lines)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
