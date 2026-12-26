"""The Apple SDK tree the build compiles against, downloaded by Bazel.

rules_applecross wants an Xcode.app-shaped folder. This rule makes one from
two public downloads:

  - macOS SDK: Apple's own, from the Command Line Tools package on Apple's
    software update server. Same file, URL and checksum as hermetic-llvm (the
    `llvm` module) uses for its macOS sysroot. The app is compiled and linked
    against this.
  - Everything around it (the folder layout, compiler runtime libraries, and
    placeholder SDKs for iOS, tvOS, watchOS and visionOS, which
    rules_applecross expects to exist): apple-sdk-gen's documentation-
    generated tree. Nothing is built against the placeholders.

The tree is in sdk/, and sdk/.complete is the file MODULE.bazel points
rules_applecross at. Linux and Macs assemble the same tree: a Mac does not
compile against its Xcode's SDK, so that both build the same app.
Downloads about 110 MB and keeps about 900 MB. Needs python3 on the machine.
"""

_PLATFORM = "sdk/Xcode.app/Contents/Developer/Platforms/MacOSX.platform"

def _run(rctx, what, args):
    result = rctx.execute(args, timeout = 1800)
    if result.return_code != 0:
        fail("{} failed:\n{}\n{}".format(what, result.stdout, result.stderr))
    return result.stdout

def _apple_sdk_impl(rctx):
    os = "linux" if rctx.os.name.startswith("linux") else "macos" if rctx.os.name.startswith("mac") else rctx.os.name
    host = "{}-{}".format(os, {"amd64": "x86_64", "x86_64": "x86_64", "aarch64": "aarch64", "arm64": "aarch64"}.get(rctx.os.arch, rctx.os.arch))
    if host not in rctx.attr.pkgutil_urls:
        fail("No pkgutil download for this machine ({})".format(host))
    python3 = rctx.which("python3")
    if not python3:
        fail("python3 is needed to assemble the Apple SDK tree")
    fixup = rctx.path(rctx.attr._fixup)

    # The frame: apple-sdk-gen's tree, without its generated macOS SDK (Apple's
    # replaces it) and without the unused contents of the placeholder SDKs.
    rctx.report_progress("Downloading the SDK frame (apple-sdk-gen)")
    rctx.download_and_extract(
        url = rctx.attr.frame_urls,
        sha256 = rctx.attr.frame_sha256,
        output = "sdk",
    )
    if not rctx.path(_PLATFORM + "/Developer/SDKs").exists:
        fail("Unexpected layout in apple-sdk-gen's archive")
    _run(rctx, "Trimming the SDK frame", ["bash", "-c", """
set -euo pipefail
rm -rf sdk/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/*
for sdk in sdk/Xcode.app/Contents/Developer/Platforms/*.platform/Developer/SDKs/*.sdk; do
    [[ -L "$sdk" ]] || rm -rf "$sdk/System" "$sdk/usr"
done
"""])

    # hermetic-llvm's prebuilt pkgutil, which unpacks Apple's .pkg the same
    # way on Linux and on a Mac.
    rctx.report_progress("Downloading pkgutil (hermetic-llvm)")
    rctx.download_and_extract(
        url = rctx.attr.pkgutil_urls[host],
        sha256 = rctx.attr.pkgutil_sha256[host],
        output = "_pkgutil",
    )
    pkgutil = _run(rctx, "Finding pkgutil", ["bash", "-c", "find _pkgutil -type f -name pkgutil | head -1"]).strip()
    if not pkgutil:
        fail("pkgutil not found in hermetic-llvm's prebuilts")

    rctx.report_progress("Downloading Apple's macOS SDK (Command Line Tools)")
    rctx.download(
        url = rctx.attr.macos_sdk_pkg_urls,
        sha256 = rctx.attr.macos_sdk_pkg_sha256,
        output = "_clt.pkg",
    )
    rctx.report_progress("Unpacking the macOS SDK")
    prefix = "Payload/Library/Developer/CommandLineTools/SDKs/MacOSX{}.sdk".format(rctx.attr.macos_sdk_version)
    sdk = _PLATFORM + "/Developer/SDKs/MacOSX.sdk"
    _run(rctx, "Unpacking the macOS SDK", [
        pkgutil,
        "--include",
        prefix + "/**",
        "--strip-components",
        str(len(prefix.split("/"))),
        "--expand-full",
        "_clt.pkg",
        sdk,
    ])
    if not rctx.path(sdk + "/SDKSettings.json").exists:
        fail("The macOS SDK did not unpack")
    _run(rctx, "Linking the SDK's versioned name", ["bash", "-c", "cd '{dir}' && ln -sfn MacOSX.sdk 'MacOSX{v}.sdk'".format(
        dir = _PLATFORM + "/Developer/SDKs",
        v = rctx.attr.macos_sdk_version,
    )])
    _run(rctx, "Finishing the SDK tree", [python3, "-I", fixup, "sdk", _PLATFORM + "/Info.plist", rctx.attr.macos_sdk_version])

    rctx.delete("_clt.pkg")
    rctx.delete("_pkgutil")
    rctx.file("sdk/.complete", "macos-{} {} {}\n".format(
        rctx.attr.macos_sdk_version,
        rctx.attr.macos_sdk_pkg_sha256,
        rctx.attr.frame_sha256,
    ))
    rctx.file("BUILD.bazel", 'exports_files(["sdk/.complete"])\n')

apple_sdk = repository_rule(
    implementation = _apple_sdk_impl,
    attrs = {
        "frame_sha256": attr.string(mandatory = True),
        "frame_urls": attr.string_list(mandatory = True),
        "macos_sdk_pkg_sha256": attr.string(mandatory = True),
        "macos_sdk_pkg_urls": attr.string_list(mandatory = True),
        "macos_sdk_version": attr.string(mandatory = True),
        "pkgutil_sha256": attr.string_dict(mandatory = True),
        "pkgutil_urls": attr.string_dict(mandatory = True),
        "_fixup": attr.label(default = "//third_party/apple_sdk:fixup.py"),
    },
    doc = "An Xcode.app-shaped Apple SDK tree for rules_applecross, in sdk/.",
)
