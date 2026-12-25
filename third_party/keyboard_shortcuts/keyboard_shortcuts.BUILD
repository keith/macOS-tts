load("@build_bazel_rules_apple//apple:resources.bzl", "apple_bundle_import")
load("@rules_swift//swift:swift.bzl", "swift_library")

# The bundle SwiftPM would generate for the package's localized strings, under
# the same name, so the accessor in bundle_module.swift finds it in the app's
# Contents/Resources. Imported as it is rather than compiled: the Arabic file
# has unescaped quotes that a strict .strings compiler rejects (Foundation reads
# text .strings files at run time, as it does in SwiftPM's own bundle).
apple_bundle_import(
    name = "KeyboardShortcuts_KeyboardShortcuts",
    bundle_imports = glob(["KeyboardShortcuts_KeyboardShortcuts.bundle/**"]),
)

swift_library(
    name = "KeyboardShortcuts",
    srcs = glob(["Sources/KeyboardShortcuts/*.swift"]) + [
        "@speaktext//third_party/keyboard_shortcuts:bundle_module.swift",
    ],
    copts = ["-swift-version", "5"],
    data = [":KeyboardShortcuts_KeyboardShortcuts"],
    module_name = "KeyboardShortcuts",
    visibility = ["//visibility:public"],
)
