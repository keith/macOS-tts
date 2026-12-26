"""Read Me.txt, which goes into the download beside SpeakText.app, and the
app's fingerprint."""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")

def _read_me_impl(ctx):
    out = ctx.actions.declare_file(ctx.attr.out)
    args = ctx.actions.args()
    args.add("text")
    args.add(ctx.attr._version[BuildSettingInfo].value)

    # Builds that are not releases have no notes of their own: use the newest.
    args.add("--fallback-latest")
    args.add(ctx.file._changelog, format = "--changelog=%s")
    args.add(ctx.file._install, format = "--install=%s")
    args.add(out, format = "--out=%s")
    ctx.actions.run(
        executable = ctx.executable._release_notes,
        arguments = [args],
        inputs = [ctx.file._changelog, ctx.file._install],
        outputs = [out],
        mnemonic = "SpeakTextReadMe",
        progress_message = "Writing %{output}",
    )
    return [DefaultInfo(files = depset([out]))]

read_me = rule(
    implementation = _read_me_impl,
    attrs = {
        "out": attr.string(mandatory = True),
        "_changelog": attr.label(default = "//:CHANGELOG.md", allow_single_file = True),
        "_install": attr.label(default = "//:docs/INSTALL.md", allow_single_file = True),
        "_release_notes": attr.label(default = "//:release_notes", cfg = "exec", executable = True),
        "_version": attr.label(default = "//SpeakText:version"),
    },
    doc = "Read Me.txt for the version being built (//SpeakText:version).",
)

def _bundle_manifest_impl(ctx):
    out = ctx.actions.declare_file(ctx.attr.out)
    args = ctx.actions.args()
    args.add("list")
    args.add(ctx.file.app)
    args.add("--out", out)
    ctx.actions.run(
        executable = ctx.executable._bundle_manifest,
        arguments = [args],
        inputs = [ctx.file.app],
        outputs = [out],
        mnemonic = "SpeakTextManifest",
        progress_message = "Writing %{output}",
    )
    return [DefaultInfo(files = depset([out]))]

bundle_manifest = rule(
    implementation = _bundle_manifest_impl,
    attrs = {
        "app": attr.label(mandatory = True, allow_single_file = [".zip"], doc = "The macos_application."),
        "out": attr.string(mandatory = True),
        "_bundle_manifest": attr.label(default = "//tools:bundle_manifest", cfg = "exec", executable = True),
    },
    doc = "The SHA-256 of every file in the app, and of each part of its programs: to compare two builds.",
)
