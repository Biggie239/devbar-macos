#!/bin/bash
# Builds the release configuration and runs three concurrent refresh rounds (`DevBar --smoke-test`).
# Fails if any section did not load (offline, gh signed out, rate limit), since then the guarded
# code may not have run.
# Catches failures that only appear with optimizations; `swift test` covers debug builds only.
# Needs the same tools as the app (gh signed in); uses a few GitHub API requests.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/DevBar"

"$BIN" --smoke-test &
pid=$!
for _ in $(seq 120); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.5
done
if kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null || true
    sleep 2
    kill -KILL "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    echo "Smoke-Test: keine Antwort nach 60 s." >&2
    exit 1
fi
status=0
wait "$pid" || status=$?
[ "$status" = 0 ] || { echo "Smoke-Test fehlgeschlagen (Exit $status)." >&2; exit 1; }
echo "Smoke-Test (Release) bestanden."
