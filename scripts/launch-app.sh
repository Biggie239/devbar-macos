#!/bin/bash
# Starts an installed DevBar.app right after an update.
#
#   launch-app.sh <DevBar.app>
#
# Observed: right after the bundle was replaced, `open` sometimes fails with error -600
# (procNotFound), and a later attempt works. A likely explanation is a Launch Services registration
# that still points at the old bundle. The bundle is therefore registered again first, and `open`
# is retried a few times with a short pause. Exit status 0 started, 1 not started
# (the message names the app to start by hand).
#
# DEVBAR_LAUNCH_OPEN / DEVBAR_LAUNCH_LSREGISTER / DEVBAR_LAUNCH_PAUSE replace open, lsregister and
# the pause in scripts/test-install.sh only.
set -euo pipefail
APP="${1:?App fehlt}"
OPEN="${DEVBAR_LAUNCH_OPEN:-open}"
LSREGISTER="${DEVBAR_LAUNCH_LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"
PAUSE="${DEVBAR_LAUNCH_PAUSE:-1}"
ATTEMPTS=5

[ -x "$APP/Contents/MacOS/DevBar" ] || { echo "Kein gültiges DevBar-Bundle: $APP" >&2; exit 1; }

# A failed registration is not fatal: `open` registers on its own, just later.
[ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$APP" >/dev/null 2>&1 || true

error=""
for attempt in $(seq "$ATTEMPTS"); do
    if error="$("$OPEN" "$APP" 2>&1)"; then exit 0; fi
    [ "$attempt" -lt "$ATTEMPTS" ] && sleep "$PAUSE"
done
echo "DevBar ist installiert, ließ sich aber nicht starten (${error:-unbekannter Fehler}). Bitte $APP von Hand öffnen." >&2
exit 1
