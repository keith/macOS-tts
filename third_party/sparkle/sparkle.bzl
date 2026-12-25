"""Fetches a Sparkle release and keeps only the arm64 code of its framework."""

def _sparkle_framework_impl(rctx):
    rctx.download_and_extract(
        url = rctx.attr.urls,
        sha256 = rctx.attr.sha256,
    )
    python = rctx.which("python3")
    if not python:
        fail("python3 is needed to prepare Sparkle.framework")
    result = rctx.execute([python, rctx.path(rctx.attr._thin), "Sparkle.framework", "arm64"])
    if result.return_code != 0:
        fail("Could not thin Sparkle.framework: " + result.stderr)

    # Only the framework is used; the rest (a test app, tools) is macOS-only
    # and would make Bazel track thousands of extra files.
    for entry in rctx.path(".").readdir():
        if entry.basename != "Sparkle.framework":
            rctx.delete(entry)
    rctx.file("BUILD.bazel", rctx.read(rctx.attr._build_file))

sparkle_framework = repository_rule(
    implementation = _sparkle_framework_impl,
    attrs = {
        "sha256": attr.string(mandatory = True),
        "urls": attr.string_list(mandatory = True),
        "_build_file": attr.label(default = "//third_party/sparkle:sparkle.BUILD"),
        "_thin": attr.label(default = "//third_party/sparkle:thin.py"),
    },
)
