#!/bin/sh
# Copies MeowBar's usage cache next to this page so Apache can serve it.
# Runs as the user via a LaunchAgent every 30s. The export is optional and
# contains quota percentages only — no provider credentials.
SRC="${MEOWBAR_USAGE_CACHE:-$HOME/Library/Application Support/MeowBar/usage-cache.json}"
DST="${MEOWBAR_MOBILE_USAGE_OUT:-$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/usage.json}"
if [ -f "$SRC" ]; then
  cp "$SRC" "$DST.tmp" && mv "$DST.tmp" "$DST" && chmod 644 "$DST"
fi
