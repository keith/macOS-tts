"""The app's fingerprint, to compare two builds."""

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
