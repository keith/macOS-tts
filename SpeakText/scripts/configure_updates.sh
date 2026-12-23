#!/bin/bash
set -euo pipefail

# Stamp the automatic-update settings into an app's Info.plist.
#
# Usage: configure_updates.sh <Info.plist> <feed-url> <ed25519-public-key>
#
# An empty feed URL or key removes them, which turns the updater off. For an
# http:// feed (a private server without TLS, or CI's local test server), App
# Transport Security would block the connection, so an exception is added for
# that host only. Re-sign the app afterwards.

PLIST="$1"
FEED_URL="${2:-}"
PUBLIC_KEY="${3:-}"
PB=/usr/libexec/PlistBuddy

for KEY in SUFeedURL SUPublicEDKey NSAppTransportSecurity; do
    "$PB" -c "Delete :$KEY" "$PLIST" >/dev/null 2>&1 || true
done

if [[ -z "$FEED_URL" || -z "$PUBLIC_KEY" ]]; then
    echo "  automatic updates: off (no feed URL or public key)"
    exit 0
fi

"$PB" -c "Add :SUFeedURL string $FEED_URL" "$PLIST"
"$PB" -c "Add :SUPublicEDKey string $PUBLIC_KEY" "$PLIST"

if [[ "$FEED_URL" == http://* ]]; then
    HOST="${FEED_URL#http://}"
    HOST="${HOST%%/*}"
    HOST="${HOST%%:*}"
    "$PB" -c "Add :NSAppTransportSecurity dict" "$PLIST"
    # Covers IP addresses, .local and unqualified names.
    "$PB" -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$PLIST"
    "$PB" -c "Add :NSAppTransportSecurity:NSExceptionDomains dict" "$PLIST"
    "$PB" -c "Add :NSAppTransportSecurity:NSExceptionDomains:$HOST dict" "$PLIST"
    "$PB" -c "Add :NSAppTransportSecurity:NSExceptionDomains:$HOST:NSExceptionAllowsInsecureHTTPLoads bool true" "$PLIST"
    echo "  automatic updates: $FEED_URL (plain HTTP allowed for $HOST)"
else
    echo "  automatic updates: $FEED_URL"
fi
