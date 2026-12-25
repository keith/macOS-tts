#!/bin/bash
set -euo pipefail

# Stamp the automatic-update public key into a built app's Info.plist. The
# build does this itself (stamp.bzl); this is for the update test, which makes
# copies of one build with different keys and feeds.
#
# Usage: configure_updates.sh <Info.plist> <ed25519-public-key> [feed-url]
#
# The update feed is built in (SUFeedURL in Info.plist: the update server on
# taco.local). An empty key turns the updater off. A feed URL replaces the
# built-in one, for CI's local test server; an http:// one gets an App
# Transport Security exception for its host. Re-sign the app afterwards.

PLIST="$1"
PUBLIC_KEY="${2:-}"
FEED_URL="${3:-}"
PB=/usr/libexec/PlistBuddy

"$PB" -c "Delete :SUPublicEDKey" "$PLIST" >/dev/null 2>&1 || true

if [[ -n "$FEED_URL" ]]; then
    "$PB" -c "Set :SUFeedURL $FEED_URL" "$PLIST"
    if [[ "$FEED_URL" == http://* ]]; then
        HOST="${FEED_URL#http://}"
        HOST="${HOST%%/*}"
        HOST="${HOST%%:*}"
        "$PB" -c "Add :NSAppTransportSecurity:NSExceptionDomains:$HOST dict" "$PLIST" 2>/dev/null || true
        "$PB" -c "Delete :NSAppTransportSecurity:NSExceptionDomains:$HOST:NSExceptionAllowsInsecureHTTPLoads" "$PLIST" 2>/dev/null || true
        "$PB" -c "Add :NSAppTransportSecurity:NSExceptionDomains:$HOST:NSExceptionAllowsInsecureHTTPLoads bool true" "$PLIST"
    fi
fi

FEED="$("$PB" -c "Print :SUFeedURL" "$PLIST")"
if [[ -z "$PUBLIC_KEY" ]]; then
    echo "  automatic updates: off (no public key; feed would be $FEED)"
    exit 0
fi
"$PB" -c "Add :SUPublicEDKey string $PUBLIC_KEY" "$PLIST"
echo "  automatic updates: $FEED"
