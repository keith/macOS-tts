"""Finish the Apple SDK tree that apple_sdk.bzl assembles.

    fixup.py TREE PLATFORM_INFO_PLIST MACOS_SDK_VERSION
"""
import os
import re
import sys

tree, platform_plist, sdk_version = sys.argv[1:]

# Bazel refuses a directory tree with a symlink that leads back into its own
# ancestors (the SDK's Ruby headers have one: ruby/ruby -> .).
removed = 0
for root, dirs, files in os.walk(tree):
    for name in dirs + files:
        path = os.path.join(root, name)
        if os.path.islink(path):
            target = os.path.realpath(path)
            if (os.path.realpath(root) + os.sep).startswith(target + os.sep):
                os.remove(path)
                removed += 1
print("removed %d looping symlink(s)" % removed)

# The platform describes the SDK that is really inside it.
with open(platform_plist) as f:
    text = f.read()
text = re.sub(
    r"(<key>(?:DTPlatformVersion|CFBundleShortVersionString|CFBundleVersion|Version)</key>\s*<string>)[^<]*",
    lambda m: m.group(1) + sdk_version,
    text,
)
with open(platform_plist, "w") as f:
    f.write(text)
