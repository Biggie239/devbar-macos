#!/bin/bash
# Checks install-app.sh in a temporary folder with a stand-in app (a copy of /bin/sleep).
# Never touches ~/Applications or a real DevBar.
set -euo pipefail

cd "$(dirname "$0")"
INSTALL="$PWD/install-app.sh"
TMP="$(mktemp -d)"
# Children this script started, as "pid=identity"; cleanup signals a pid only while it still
# has that identity (start time and executable), so a reused pid is never touched.
owned=()
child_identity() { ps -ww -o lstart=,comm= -p "$1" 2>/dev/null || true; }
own() { owned+=("$1=$(child_identity "$1")"); }
stop_if_same() { # <pid=identity> [signal]
    local pid="${1%%=*}" now; now="$(child_identity "$pid")"
    if [ -n "$now" ] && [ "$now" = "${1#*=}" ]; then kill "-${2:-TERM}" "$pid" 2>/dev/null || true; fi
}
no_leftovers() { [ -z "$(ls -A "$DEST" | grep -v -e "^DevBar.app$" -e "^.DevBar-previous.app$")" ]; }
cleanup() {
    for entry in "${owned[@]:-}"; do [ -n "$entry" ] && stop_if_same "$entry"; done
    # Fixtures started by stubs register themselves in this file at launch.
    if [ -f "$TMP/stub-fixtures" ]; then
        while IFS= read -r entry; do [ -n "$entry" ] && stop_if_same "$entry"; done < "$TMP/stub-fixtures"
    fi
    chmod -R u+rwX "$TMP" 2>/dev/null || true
    rm -rf "$TMP"
}
trap cleanup EXIT

failures=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi; }

make_app() { # <path> <marker>
    mkdir -p "$1/Contents/MacOS" "$1/Contents/Resources"
    cp /bin/sleep "$1/Contents/MacOS/DevBar"
    cat > "$1/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>DevBar</string>
<key>CFBundleIdentifier</key><string>test.DevBarInstall</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
    echo "$2" > "$1/Contents/Resources/marker"
    codesign --force --sign - "$1" 2>/dev/null
}
marker() { cat "$DEST/DevBar.app/Contents/Resources/marker"; }

# Canonical path, as the installer prints it (/var/folders is a symlink to /private/var/folders).
mkdir -p "$TMP/Applications"
DEST="$(cd "$TMP/Applications" && pwd -P)"
make_app "$TMP/v1/DevBar.app" v1
make_app "$TMP/v2/DevBar.app" v2

"$INSTALL" "$TMP/v1/DevBar.app" "$DEST" >/dev/null
check "fresh install" '[ "$(marker)" = v1 ] && [ ! -e "$DEST/.DevBar-previous.app" ]'

# A successful update keeps exactly the previous version, complete and signed.
"$INSTALL" "$TMP/v2/DevBar.app" "$DEST" >/dev/null
check "update keeps the previous version" '[ "$(marker)" = v2 ] && [ "$(cat "$DEST/.DevBar-previous.app/Contents/Resources/marker")" = v1 ] && codesign --verify "$DEST/.DevBar-previous.app" 2>/dev/null'
"$INSTALL" "$TMP/v1/DevBar.app" "$DEST" >/dev/null
check "next update replaces the previous version" '[ "$(marker)" = v1 ] && [ "$(cat "$DEST/.DevBar-previous.app/Contents/Resources/marker")" = v2 ] && [ -z "$(ls -A "$DEST" | grep -v -e "^DevBar.app$" -e "^.DevBar-previous.app$")" ]'

# Only promoting the staged copy fails: the installer must put the old app back by itself.
cat > "$TMP/promote-fails-mv" <<'MVSTUB'
#!/bin/bash
case "$1" in */.devbar-install.*/DevBar.app) exit 1 ;; esac
exec /bin/mv "$@"
MVSTUB
chmod +x "$TMP/promote-fails-mv"
check "failed promotion is reported" '! DEVBAR_INSTALL_MV="$TMP/promote-fails-mv" "$INSTALL" "$TMP/v2/DevBar.app" "$DEST" 2>/dev/null'
check "old app restored automatically" '[ "$(marker)" = v1 ] && codesign --verify "$DEST/DevBar.app" 2>/dev/null && [ ! -L "$DEST/.devbar-install.lock" ]'

# The target folder given through a symlink is the same folder: its running copy is found.
ln -s "$DEST" "$TMP/dest-link"

# Damaged bundle (changed after signing): refused before anything is touched.
make_app "$TMP/broken/DevBar.app" broken
echo tampered > "$TMP/broken/DevBar.app/Contents/Resources/marker"
check "damaged bundle is refused" '! "$INSTALL" "$TMP/broken/DevBar.app" "$DEST" 2>/dev/null'
check "refusal keeps old app" '[ "$(marker)" = v1 ]'

# Staging fails: the target folder is not writable. The old app must stay.
chmod 555 "$DEST"
check "staging failure is reported" '! "$INSTALL" "$TMP/v2/DevBar.app" "$DEST" 2>/dev/null'
chmod 755 "$DEST"
check "staging failure keeps old app" '[ "$(marker)" = v1 ]'

# Swap and restore both fail: the old app must survive in the printed backup folder.
cat > "$TMP/failing-mv" <<'MVSTUB'
#!/bin/bash
# Moving anything onto the installed app path fails; every other move works.
case "$2" in */Applications/DevBar.app) exit 1 ;; esac
exec /bin/mv "$@"
MVSTUB
chmod +x "$TMP/failing-mv"
message="$(DEVBAR_INSTALL_MV="$TMP/failing-mv" "$INSTALL" "$TMP/v2/DevBar.app" "$DEST" 2>&1 || true)"
backup="${message##*: }"
check "double failure names the backup" '[ -d "$backup" ] && [ "$(cat "$backup/Contents/Resources/marker")" = v1 ]'
check "backup is still signed" 'codesign --verify "$backup" 2>/dev/null'
/bin/mv "$backup" "$DEST/DevBar.app" && rmdir "$(dirname "$backup")"
check "manual restore works" '[ "$(marker)" = v1 ]'

# Something nests the new bundle into an existing target folder: no false success, backup kept.
cat > "$TMP/nesting-mv" <<'MVSTUB'
#!/bin/bash
# Before moving onto the installed app path, another actor creates that folder first.
case "$2" in */Applications/DevBar.app) /bin/mkdir -p "$2"; exec /bin/mv "$1" "$2/" ;; esac
exec /bin/mv "$@"
MVSTUB
chmod +x "$TMP/nesting-mv"
message="$(DEVBAR_INSTALL_MV="$TMP/nesting-mv" "$INSTALL" "$TMP/v2/DevBar.app" "$DEST" 2>&1 || echo "exit=$?")"
check "nested move is not reported as success" '[[ "$message" == *"exit=1"* ]]'
backup="$(echo "$message" | sed -n "s/.*liegt unverändert in: //p")"
check "nested move keeps the backup" '[ -n "$backup" ] && [ "$(cat "$backup/Contents/Resources/marker")" = v1 ]'
rm -rf "$DEST/DevBar.app" && /bin/mv "$backup" "$DEST/DevBar.app" && rmdir "$(dirname "$backup")"
check "restored after nesting test" '[ "$(marker)" = v1 ]'

# A second installation while one holds the lock is refused; a leftover lock is reported, not taken over.
ln -s "$$ $(ps -o lstart= -p $$)" "$DEST/.devbar-install.lock"
check "parallel installation is refused" '! "$INSTALL" "$TMP/v2/DevBar.app" "$DEST" 2>/dev/null'
check "refused installation leaves app and lock" '[ "$(marker)" = v1 ] && [ -L "$DEST/.devbar-install.lock" ]'
rm "$DEST/.devbar-install.lock"
ln -s "1 Mon Jan  1 00:00:00 2001" "$DEST/.devbar-install.lock"
message="$("$INSTALL" "$TMP/v2/DevBar.app" "$DEST" 2>&1 || true)"
check "leftover lock is named, not taken over" '[[ "$message" == *"Verwaiste Installationssperre"* ]] && [ "$(marker)" = v1 ] && [ -L "$DEST/.devbar-install.lock" ]'
rm "$DEST/.devbar-install.lock"
"$INSTALL" "$TMP/v1/DevBar.app" "$DEST" >/dev/null
check "lock is released after success" '[ ! -e "$DEST/.devbar-install.lock" ] && [ ! -L "$DEST/.devbar-install.lock" ]'

# Two installers at the same moment: exactly one may change the target.
results="$TMP/race"; mkdir -p "$results"
for n in 1 2 3 4; do ( "$INSTALL" "$TMP/v2/DevBar.app" "$DEST" >/dev/null 2>&1 && touch "$results/ok-$n" ) & done
wait
check "concurrent installers leave one valid app and no leftovers" '[ "$(ls "$results" | wc -l | tr -d " ")" -ge 1 ] && [ "$(marker)" = v2 ] && codesign --verify "$DEST/DevBar.app" 2>/dev/null && [ -z "$(ls -A "$DEST" | grep -v -e "^DevBar.app$" -e "^.DevBar-previous.app$")" ]'
"$INSTALL" "$TMP/v1/DevBar.app" "$DEST" >/dev/null

# A lock folder from an older version is respected and left unchanged.
mkdir "$DEST/.devbar-install.lock"; echo "owner" > "$DEST/.devbar-install.lock/owner"
before="$(ls -A "$DEST/.devbar-install.lock")"
check "old-format lock folder refuses" '! "$INSTALL" "$TMP/v2/DevBar.app" "$DEST" 2>/dev/null && [ "$(marker)" = v1 ]'
check "old-format lock folder stays unchanged" '[ "$(ls -A "$DEST/.devbar-install.lock")" = "$before" ]'
rm -rf "$DEST/.devbar-install.lock"

# While one installer holds the lock (paused in its process check), a second one is refused.
cat > "$TMP/slow-ps" <<'PSSTUB'
#!/bin/bash
# Identity queries take long, so the first installer holds the lock for a while.
[[ "$*" == *"lstart=,comm="* ]] && sleep 1.5
exec /bin/ps "$@"
PSSTUB
chmod +x "$TMP/slow-ps"
"$DEST/DevBar.app/Contents/MacOS/DevBar" 30 & holder_app=$!; sleep 0.1; own "$holder_app"
sleep 0.2
( DEVBAR_INSTALL_PS="$TMP/slow-ps" "$INSTALL" "$TMP/v1/DevBar.app" "$DEST" --yes >/dev/null 2>&1; echo $? > "$TMP/first-exit" ) &
first=$!
sleep 0.5
second_message="$("$INSTALL" "$TMP/v2/DevBar.app" "$DEST" --yes 2>&1 || true)"
check "second installer is refused while the first holds the lock" '[[ "$second_message" == *"läuft gerade"* ]] && [ -L "$DEST/.devbar-install.lock" ]'
wait "$first"
check "first installer then completes" '[ "$(cat "$TMP/first-exit")" = 0 ] && [ "$(marker)" = v1 ] && [ ! -L "$DEST/.devbar-install.lock" ]'

# An old installation that itself contains a DevBar.app folder is still replaced.
mkdir -p "$DEST/DevBar.app/DevBar.app"
"$INSTALL" "$TMP/v2/DevBar.app" "$DEST" >/dev/null 2>&1
check "odd old installation is replaced" '[ "$(marker)" = v2 ] && [ ! -e "$DEST/DevBar.app/DevBar.app" ]'
"$INSTALL" "$TMP/v1/DevBar.app" "$DEST" >/dev/null

# A damaged old installation is repaired by a valid new one.
echo tampered > "$DEST/DevBar.app/Contents/Resources/marker"
"$INSTALL" "$TMP/v2/DevBar.app" "$DEST" >/dev/null 2>&1
check "damaged old installation is replaced" '[ "$(marker)" = v2 ] && codesign --verify "$DEST/DevBar.app" 2>/dev/null'
"$INSTALL" "$TMP/v1/DevBar.app" "$DEST" >/dev/null

# A process named DevBar from another path must survive.
mkdir -p "$TMP/elsewhere"
cp "$TMP/v1/DevBar.app/Contents/MacOS/DevBar" "$TMP/elsewhere/DevBar"
"$TMP/elsewhere/DevBar" 30 & other=$!; sleep 0.1; own "$other"
# The installed copy is running and must be replaced only with confirmation.
"$DEST/DevBar.app/Contents/MacOS/DevBar" 30 & installed=$!; sleep 0.1; own "$installed"
sleep 0.3

# The pid gets reused between the question and the signal: same start time, other path.
# Only identity queries (lstart and path) for the installed copy's pid are counted; the first one
# answers truthfully (the copy is selected), every later one reports another executable.
cat > "$TMP/reusing-ps" <<PSSTUB
#!/bin/bash
count_file="$TMP/ps-count"
line="\$(/bin/ps "\$@")"
if [[ "\$*" == *"lstart=,comm="* && "\$*" == *"-p $installed"* ]]; then
    count=\$(( \$(cat "\$count_file" 2>/dev/null || echo 0) + 1 )); echo "\$count" > "\$count_file"
    if [ "\$count" -gt 1 ] && [ -n "\$line" ]; then line="\${line:0:24}     /opt/other/DevBar"; fi
fi
echo "\$line"
PSSTUB
chmod +x "$TMP/reusing-ps"
DEVBAR_INSTALL_PS="$TMP/reusing-ps" "$INSTALL" "$TMP/v1/DevBar.app" "$DEST" --yes >/dev/null 2>&1 || true
check "installed copy was selected, then re-checked before the signal" '[ "$(cat "$TMP/ps-count")" -ge 2 ]'
check "reused pid gets no signal" 'kill -0 "$installed"'

# Same folder through a symlink: the running copy is recognized, so without --yes it is refused.
check "running copy found through a symlinked folder" '! "$INSTALL" "$TMP/v2/DevBar.app" "$TMP/dest-link" </dev/null 2>/dev/null && kill -0 "$installed" && no_leftovers'

# Cleanup never signals a pid whose identity changed.
sleep 30 & stranger=$!; sleep 0.1; own "$stranger"
stop_if_same "$stranger=Mon Jan  1 00:00:00 2001     /bin/sleep"
check "cleanup skips a pid with another identity" 'kill -0 "$stranger"'
stop_if_same "${owned[${#owned[@]}-1]}"

check "running copy without --yes and without terminal is refused" '! "$INSTALL" "$TMP/v2/DevBar.app" "$DEST" </dev/null 2>/dev/null'
check "refusal keeps old app and process" '[ "$(marker)" = v1 ] && kill -0 "$installed" && no_leftovers'

"$INSTALL" "$TMP/v2/DevBar.app" "$DEST" --yes >/dev/null
check "replaced with --yes" '[ "$(marker)" = v2 ]'
check "installed copy was stopped" '! kill -0 "$installed" 2>/dev/null'
check "same-named process elsewhere survived" 'kill -0 "$other"'

# A copy that starts while the question is open was never confirmed: nothing changes.
cat > "$TMP/late-start-ps" <<PSSTUB
#!/bin/bash
# After the first round of identity queries, start a second installed copy once.
if [[ "\$*" == *"lstart=,comm="* ]] && [ ! -e "$TMP/late-started" ]; then
    touch "$TMP/late-started"
    "$DEST/DevBar.app/Contents/MacOS/DevBar" 30 >/dev/null 2>&1 &
    late=\$!
    sleep 0.1
    echo "\$late=\$(/bin/ps -ww -o lstart=,comm= -p \$late)" > "$TMP/late-entry"
    cat "$TMP/late-entry" >> "$TMP/stub-fixtures"
    sleep 0.1
fi
exec /bin/ps "\$@"
PSSTUB
chmod +x "$TMP/late-start-ps"
late_message="$(DEVBAR_INSTALL_PS="$TMP/late-start-ps" "$INSTALL" "$TMP/v2/DevBar.app" "$DEST" --yes 2>&1 || true)"
check "copy started during confirmation stops the install" '[[ "$late_message" == *"neu gestartet"* ]] && [ "$(marker)" = v2 ] && no_leftovers'
stop_if_same "$(cat "$TMP/late-entry")"


# Process inspection fails: pgrep errors, or a DevBar exists but ps cannot read it. Nothing changes.
cat > "$TMP/pgrep-fails" <<'STUB'
#!/bin/bash
exit 3
STUB
mkdir -p "$TMP/bin-pgrep"; cp "$TMP/pgrep-fails" "$TMP/bin-pgrep/pgrep"; chmod +x "$TMP/bin-pgrep/pgrep"
msg="$(PATH="$TMP/bin-pgrep:$PATH" "$INSTALL" "$TMP/v1/DevBar.app" "$DEST" --yes 2>&1 || echo "exit=$?")"
check "pgrep error stops the install (first pass)" '[[ "$msg" == *"ließen sich nicht prüfen"* && "$msg" == *"exit=1"* ]] && [ "$(marker)" = v2 ] && no_leftovers'

# pgrep works on the first pass and fails on the second: still nothing changes.
mkdir -p "$TMP/bin-pgrep2"
cat > "$TMP/bin-pgrep2/pgrep" <<STUB
#!/bin/bash
n=\$(( \$(cat "$TMP/pgrep-count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$TMP/pgrep-count"
[ "\$n" -ge 2 ] && exit 3
exec /usr/bin/pgrep "\$@"
STUB
chmod +x "$TMP/bin-pgrep2/pgrep"
msg="$(PATH="$TMP/bin-pgrep2:$PATH" "$INSTALL" "$TMP/v1/DevBar.app" "$DEST" --yes 2>&1 || echo "exit=$?")"
check "pgrep error stops the install (second pass)" '[ "$(cat "$TMP/pgrep-count")" -ge 2 ] && [[ "$msg" == *"ließen sich nicht prüfen"* && "$msg" == *"exit=1"* ]] && [ "$(marker)" = v2 ] && no_leftovers'
cat > "$TMP/blind-ps" <<'STUB'
#!/bin/bash
# Identity queries fail for every process (as for one that cannot be inspected).
[[ "$*" == *"lstart=,comm="* ]] && exit 1
exec /bin/ps "$@"
STUB
chmod +x "$TMP/blind-ps"
"$DEST/DevBar.app/Contents/MacOS/DevBar" 30 & blind=$!; sleep 0.1; own "$blind"
msg="$(DEVBAR_INSTALL_PS="$TMP/blind-ps" "$INSTALL" "$TMP/v1/DevBar.app" "$DEST" --yes 2>&1 || echo "exit=$?")"
check "uninspectable running copy stops the install (first pass)" '[[ "$msg" == *"ließen sich nicht prüfen"* ]] && [ "$(marker)" = v2 ] && kill -0 "$blind" && no_leftovers'

# The confirmed copy becomes uninspectable before the signal: no signal, nothing changes.
cat > "$TMP/blind-later-ps" <<STUB
#!/bin/bash
if [[ "\$*" == *"lstart=,comm="* && "\$*" == *"-p $blind"* ]]; then
    n=\$(( \$(cat "$TMP/blind-count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$TMP/blind-count"
    [ "\$n" -ge 2 ] && exit 1
fi
exec /bin/ps "\$@"
STUB
chmod +x "$TMP/blind-later-ps"
msg="$(DEVBAR_INSTALL_PS="$TMP/blind-later-ps" "$INSTALL" "$TMP/v1/DevBar.app" "$DEST" --yes 2>&1 || echo "exit=$?")"
check "uninspectable before the signal stops the install" '[[ "$msg" == *"erneut prüfen"* ]] && kill -0 "$blind" && [ "$(marker)" = v2 ] && no_leftovers'
stop_if_same "${owned[${#owned[@]}-1]}"

# Waiting: the copy ignores SIGTERM and turns uninspectable; it never counts as gone.
( trap '' TERM; exec "$DEST/DevBar.app/Contents/MacOS/DevBar" 30 ) & stubborn=$!; sleep 0.2; own "$stubborn"
cat > "$TMP/blind-wait-ps" <<STUB
#!/bin/bash
if [[ "\$*" == *"lstart=,comm="* && "\$*" == *"-p $stubborn"* ]]; then
    n=\$(( \$(cat "$TMP/wait-count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$TMP/wait-count"
    [ "\$n" -ge 4 ] && exit 1
fi
exec /bin/ps "\$@"
STUB
chmod +x "$TMP/blind-wait-ps"
msg="$(DEVBAR_INSTALL_PS="$TMP/blind-wait-ps" "$INSTALL" "$TMP/v1/DevBar.app" "$DEST" --yes 2>&1 || echo "exit=$?")"
check "uninspectable copy in the wait loop is not taken as gone" '[[ "$msg" == *"nicht beendet"* ]] && kill -0 "$stubborn" && [ "$(marker)" = v2 ] && no_leftovers'
stop_if_same "${owned[${#owned[@]}-1]}" KILL

# Backup rotation fails: installed (exit 3), nothing lost, locations printed.
prev_marker() { cat "$DEST/.DevBar-previous.app/Contents/Resources/marker"; }
cat > "$TMP/aside-fails-mv" <<'MVSTUB'
#!/bin/bash
case "$2" in */older.app) exit 1 ;; esac
exec /bin/mv "$@"
MVSTUB
chmod +x "$TMP/aside-fails-mv"
before_prev="$(prev_marker)"
status=0; out="$(DEVBAR_INSTALL_MV="$TMP/aside-fails-mv" "$INSTALL" "$TMP/v1/DevBar.app" "$DEST" 2>&1)" || status=$?
kept="$(echo "$out" | sed -n "s/.*Vorherige Version liegt in: \([^ ]*\).*/\1/p")"
check "failed set-aside of the older backup is reported (exit 3)" '[ "$status" = 3 ] && [ "$(marker)" = v1 ] && [ "$(prev_marker)" = "$before_prev" ] && [ "$(cat "$kept/Contents/Resources/marker")" = v2 ]'
[[ "$kept" == "$DEST"/.devbar-install.*/previous.app ]] && rm -rf "$(dirname "$kept")"
cat > "$TMP/promote-backup-fails-mv" <<'MVSTUB'
#!/bin/bash
case "$1:$2" in */previous.app:*/.DevBar-previous.app) exit 1 ;; esac
exec /bin/mv "$@"
MVSTUB
chmod +x "$TMP/promote-backup-fails-mv"
before_prev="$(prev_marker)"
status=0; out="$(DEVBAR_INSTALL_MV="$TMP/promote-backup-fails-mv" "$INSTALL" "$TMP/v2/DevBar.app" "$DEST" 2>&1)" || status=$?
kept="$(echo "$out" | sed -n "s/.*Vorherige Version liegt in: \([^ ,]*\).*/\1/p")"
check "failed backup promotion restores the older backup (exit 3)" '[ "$status" = 3 ] && [ "$(marker)" = v2 ] && [ "$(prev_marker)" = "$before_prev" ] && [ "$(cat "$kept/Contents/Resources/marker")" = v1 ]'
[[ "$kept" == "$DEST"/.devbar-install.*/previous.app ]] && rm -rf "$(dirname "$kept")"

# Promotion of the backup and putting the older one back both fail: exit 3, both copies named.
cat > "$TMP/rotation-both-fail-mv" <<'MVSTUB'
#!/bin/bash
case "$1:$2" in */previous.app:*/.DevBar-previous.app|*/older.app:*/.DevBar-previous.app) exit 1 ;; esac
exec /bin/mv "$@"
MVSTUB
chmod +x "$TMP/rotation-both-fail-mv"
before_prev="$(prev_marker)"
status=0; out="$(DEVBAR_INSTALL_MV="$TMP/rotation-both-fail-mv" "$INSTALL" "$TMP/v1/DevBar.app" "$DEST" 2>&1)" || status=$?
kept="$(echo "$out" | sed -n "s/.*Vorherige Version liegt in: \([^ ,]*\),.*/\1/p")"
older="$(echo "$out" | sed -n "s/.*ältere in: \([^ ]*\)$/\1/p")"
check "double rotation failure names both copies (exit 3)" '[ "$status" = 3 ] && [ "$(marker)" = v1 ] && [ "$(cat "$kept/Contents/Resources/marker")" = v2 ] && [ "$(cat "$older/Contents/Resources/marker")" = "$before_prev" ]'
# Put the older copy back by hand, then remove the staging folder (checked path only).
[[ "$older" == "$DEST"/.devbar-install.*/older.app ]] && /bin/mv "$older" "$DEST/.DevBar-previous.app"
[[ "$kept" == "$DEST"/.devbar-install.*/previous.app ]] && rm -rf "$(dirname "$kept")"
check "after manual cleanup nothing is left" 'no_leftovers'

# Starting after an update: Launch Services may still refuse with -600 for a moment.
LAUNCH="$PWD/launch-app.sh"
cat > "$TMP/flaky-open" <<STUB
#!/bin/bash
n=\$(( \$(cat "$TMP/open-count" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "$TMP/open-count"
echo "open \$1" >> "$TMP/launch-events"
[ "\$n" -ge 3 ] && exit 0
echo "_LSOpenURLsWithCompletionHandler() failed with error -600." >&2; exit 1
STUB
cat > "$TMP/record-lsregister" <<STUB
#!/bin/bash
echo "lsregister \$*" >> "$TMP/launch-events"
STUB
chmod +x "$TMP/flaky-open" "$TMP/record-lsregister"
launch() { DEVBAR_LAUNCH_OPEN="$TMP/flaky-open" DEVBAR_LAUNCH_LSREGISTER="$TMP/record-lsregister" DEVBAR_LAUNCH_PAUSE=0 "$LAUNCH" "$@"; }
status=0; launch "$DEST/DevBar.app" >/dev/null 2>&1 || status=$?
expected_events="lsregister -f $DEST/DevBar.app"$'\n'"open $DEST/DevBar.app"$'\n'"open $DEST/DevBar.app"$'\n'"open $DEST/DevBar.app"
check "launch registers the bundle once, before the first of three attempts" '[ "$status" = 0 ] && [ "$(cat "$TMP/launch-events")" = "$expected_events" ]'

echo -100 > "$TMP/open-count"
status=0; msg="$(launch "$DEST/DevBar.app" 2>&1)" || status=$?
check "launch gives up after five attempts and names the app" '[ "$status" = 1 ] && [ "$(cat "$TMP/open-count")" = -95 ] && [[ "$msg" == *"error -600"* ]] && [[ "$msg" == *"$DEST/DevBar.app von Hand"* ]]'

rm -f "$TMP/open-count"
status=0; DEVBAR_LAUNCH_OPEN="$TMP/flaky-open" DEVBAR_LAUNCH_LSREGISTER="$TMP/missing-lsregister" DEVBAR_LAUNCH_PAUSE=0 "$LAUNCH" "$DEST/DevBar.app" >/dev/null 2>&1 || status=$?
check "missing lsregister does not block the launch" '[ "$status" = 0 ]'

rm -f "$TMP/open-count"
status=0; launch "$TMP/nowhere/DevBar.app" >/dev/null 2>&1 || status=$?
check "launch refuses a missing bundle without calling open" '[ "$status" = 1 ] && [ ! -e "$TMP/open-count" ]'

[ "$failures" = 0 ] && echo "Alle Installationsprüfungen bestanden." || { echo "$failures Prüfung(en) fehlgeschlagen."; exit 1; }
