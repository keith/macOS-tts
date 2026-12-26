"""The downloads: SpeakText.zip and SpeakText.dmg, each holding SpeakText.app
and Read Me.txt (install steps and this version's notes)."""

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

def _package_args(ctx, kind, out):
    args = ctx.actions.args()
    args.add(kind)
    args.add("--app", ctx.file.app)
    args.add("--read-me", ctx.file.read_me)
    args.add("--out", out)
    return args

def _download_zip_impl(ctx):
    out = ctx.actions.declare_file(ctx.attr.out)
    ctx.actions.run(
        executable = ctx.executable._package,
        arguments = [_package_args(ctx, "zip", out)],
        inputs = [ctx.file.app, ctx.file.read_me],
        outputs = [out],
        mnemonic = "SpeakTextZip",
        progress_message = "Writing %{output}",
    )
    return [DefaultInfo(files = depset([out]))]

_COMMON_ATTRS = {
    "app": attr.label(mandatory = True, allow_single_file = [".zip"], doc = "The macos_application."),
    "out": attr.string(mandatory = True),
    "read_me": attr.label(mandatory = True, allow_single_file = True),
    "_package": attr.label(default = "//tools:package", cfg = "exec", executable = True),
}

download_zip = rule(
    implementation = _download_zip_impl,
    attrs = _COMMON_ATTRS,
    doc = "A zip of the app and Read Me.txt.",
)

def _disk_image_impl(ctx):
    out = ctx.actions.declare_file(ctx.attr.out)
    args = _package_args(ctx, "dmg", out)
    args.add("--volume-name", ctx.attr.volume_name)
    tools = ctx.files.dmg_tool
    if len(tools) > 1:
        fail("dmg_tool must be one file, or none")
    if tools:
        args.add("--dmg-tool", tools[0])
    ctx.actions.run(
        executable = ctx.executable._package,
        arguments = [args],
        inputs = [ctx.file.app, ctx.file.read_me],
        tools = tools,
        outputs = [out],
        # On a Mac this runs hdiutil, which needs to run outside the sandbox
        # (.bazelrc: --strategy=SpeakTextDiskImage=local).
        mnemonic = "SpeakTextDiskImage",
        progress_message = "Writing %{output}",
    )
    return [DefaultInfo(files = depset([out]))]

disk_image = rule(
    implementation = _disk_image_impl,
    attrs = _COMMON_ATTRS | {
        "dmg_tool": attr.label(
            cfg = "exec",
            allow_files = True,
            doc = "The program that writes the image, where there is no hdiutil. None: hdiutil.",
        ),
        "volume_name": attr.string(mandatory = True),
    },
    doc = "A drag-to-install disk image: the app, Read Me.txt and a link to /Applications.",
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
