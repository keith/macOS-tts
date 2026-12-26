#!/bin/bash
set -euo pipefail

# Turn on BuildBuddy (build cache, download cache and build pages) for the
# Bazel commands that follow in this CI job, when the BUILDBUDDY_API_KEY secret
# is set. Without it nothing changes: Bazel builds everything itself.
#
# Writes .bazelrc.user (untracked; .bazelrc imports it). Run from the
# repository root.

if [[ -z "${BUILDBUDDY_API_KEY:-}" ]]; then
    echo "BuildBuddy: off (no BUILDBUDDY_API_KEY secret). Building without a shared cache."
    exit 0
fi

printf '%s\n' \
    'build --config=buildbuddy-ci' \
    "build --remote_header=x-buildbuddy-api-key=$BUILDBUDDY_API_KEY" \
    "build --bes_header=x-buildbuddy-api-key=$BUILDBUDDY_API_KEY" >> .bazelrc.user
echo "BuildBuddy: on"
