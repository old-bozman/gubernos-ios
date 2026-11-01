#!/bin/bash
# Bundles the web app from the gubernos repo into web/ (offline mode: local.html). Run after changing gubernos.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
GUBERNOS_APP="${GUBERNOS_APP:-$HERE/../gubernos}"
[[ -f "$GUBERNOS_APP/scripts/build-local.mjs" ]] || { echo "gubernos not found at $GUBERNOS_APP (set GUBERNOS_APP=…)"; exit 1; }
node "$GUBERNOS_APP/scripts/build-local.mjs" "$HERE/web"
echo "gubernos $(git -C "$GUBERNOS_APP" rev-parse --short HEAD)" > "$HERE/web/VERSION"
