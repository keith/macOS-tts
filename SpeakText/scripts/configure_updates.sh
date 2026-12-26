#!/bin/bash
set -euo pipefail

# Point a built app at another update feed and key. The build sets both itself
# (Info.plist, stamp.bzl); this is for the update test, which makes copies of
# one build that trust a throwaway key and read a feed on this machine.
#
# Usage: configure_updates.sh <Info.plist> <ed25519-public-key> <feed-url>
#
# An http:// feed gets the App Transport Security exceptions it needs.
# Re-sign the app afterwards.

PLIST="$1"
PUBLIC_KEY="$2"
FEED_URL="$3"
PB=/usr/libexec/PlistBuddy

"$PB" -c "Set :SUFeedURL $FEED_URL" "$PLIST"
if [[ "$FEED_URL" == http://* ]]; then
    HOST="${FEED_URL#http://}"
    HOST="${HOST%%/*}"
    HOST="${HOST%%:*}"
    # Loopback and .local addresses, and the feed's host by name.
    "$PB" -c "Add :NSAppTransportSecurity dict" "$PLIST" 2>/dev/null || true
    "$PB" -c "Delete :NSAppTransportSecurity:NSAllowsLocalNetworking" "$PLIST" 2>/dev/null || true
    "$PB" -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$PLIST"
    "$PB" -c "Add :NSAppTransportSecurity:NSExceptionDomains dict" "$PLIST" 2>/dev/null || true
    "$PB" -c "Delete :NSAppTransportSecurity:NSExceptionDomains:$HOST" "$PLIST" 2>/dev/null || true
    "$PB" -c "Add :NSAppTransportSecurity:NSExceptionDomains:$HOST dict" "$PLIST"
    "$PB" -c "Add :NSAppTransportSecurity:NSExceptionDomains:$HOST:NSExceptionAllowsInsecureHTTPLoads bool true" "$PLIST"
fi

"$PB" -c "Delete :SUPublicEDKey" "$PLIST" >/dev/null 2>&1 || true
"$PB" -c "Add :SUPublicEDKey string $PUBLIC_KEY" "$PLIST"
echo "  automatic updates: $FEED_URL"
