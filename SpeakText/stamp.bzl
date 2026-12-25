"""The Info.plist values that differ from build to build.

rules_apple merges this plist into SpeakText/Info.plist:

    bazel build //SpeakText:SpeakText \
        --//SpeakText:version=1.4.1 \
        --//SpeakText:build_number=90.12 \
        --//SpeakText:sparkle_public_key=<base64 Ed25519 public key>

Without the public key the app has no SUPublicEDKey, and its updater stays off.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")

def _escape(value):
    return value.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

def _stamp_plist_impl(ctx):
    entries = {
        "CFBundleShortVersionString": ctx.attr._version[BuildSettingInfo].value,
        "CFBundleVersion": ctx.attr._build_number[BuildSettingInfo].value,
    }
    public_key = ctx.attr._sparkle_public_key[BuildSettingInfo].value
    if public_key:
        entries["SUPublicEDKey"] = public_key

    lines = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
        '<plist version="1.0">',
        "<dict>",
    ]
    for key, value in entries.items():
        if not value:
            fail("%s must not be empty" % key)
        lines.append("    <key>%s</key>" % key)
        lines.append("    <string>%s</string>" % _escape(value))
    lines += ["</dict>", "</plist>", ""]

    out = ctx.actions.declare_file(ctx.label.name + ".plist")
    ctx.actions.write(out, "\n".join(lines))
    return [DefaultInfo(files = depset([out]))]

stamp_plist = rule(
    implementation = _stamp_plist_impl,
    attrs = {
        "_build_number": attr.label(default = "//SpeakText:build_number"),
        "_sparkle_public_key": attr.label(default = "//SpeakText:sparkle_public_key"),
        "_version": attr.label(default = "//SpeakText:version"),
    },
)
