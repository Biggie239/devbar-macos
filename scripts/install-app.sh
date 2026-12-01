#!/bin/bash
# Installs a built DevBar.app into a folder without losing the old copy on failure.
#
#   install-app.sh <source DevBar.app> <target folder> [--yes]
#
# Only a DevBar running from <target folder>/DevBar.app is stopped, after confirmation
# (or --yes), and only if its pid still has the start time and path seen at the question.
# The old app is kept until the new one is in place; if even restoring it fails, it stays
# in a backup folder whose path is printed. After a successful update the previous version
# stays in <target folder>/.DevBar-previous.app (one copy, replaced by the next update).
# Exit status: 0 installed, 3 installed but the backup could not be rotated (paths printed),
# anything else not installed.
#
# DEVBAR_INSTALL_MV / DEVBAR_INSTALL_PS replace mv / ps in scripts/test-install.sh only.
set -euo pipefail
MV="${DEVBAR_INSTALL_MV:-mv}"
PS="${DEVBAR_INSTALL_PS:-ps}"

SRC="${1:?Quelle fehlt}"
DEST_DIR="${2:?Zielordner fehlt}"
ASSUME_YES="${3:-}"

fail() { echo "$1" >&2; exit 1; }

[ -x "$SRC/Contents/MacOS/DevBar" ] || fail "Kein gültiges DevBar-Bundle: $SRC"
codesign --verify "$SRC" 2>/dev/null || fail "Signatur von $SRC ist ungültig."

mkdir -p "$DEST_DIR"
# Canonical folder (no symlinks, no relative parts), so process paths compare reliably.
DEST_DIR="$(cd "$DEST_DIR" && pwd -P)" || fail "Zielordner nicht erreichbar: $2"
TARGET="$DEST_DIR/DevBar.app"
EXEC="$TARGET/Contents/MacOS/DevBar"
# The previous version is kept after a successful update (one copy, replaced by the next update).
PREVIOUS="$DEST_DIR/.DevBar-previous.app"

# One installation per target folder at a time, from the process check to the swap.
# The lock is a symlink whose text names its owner (pid and start time): creating it is a single
# atomic step, so the owner is complete the moment the lock exists. A leftover lock is never
# taken over automatically; the message names it so it can be removed by hand.
LOCK="$DEST_DIR/.devbar-install.lock"
TOKEN="$$ $("$PS" -o lstart= -p $$)"
# Any existing entry at the lock path (also a lock folder from an older version) refuses.
# `ln -s` would create the link *inside* an existing folder, so success is only trusted when the
# exact lock path now is our symlink; a stray link inside a folder is removed again.
if [ -e "$LOCK" ] || [ -L "$LOCK" ] || ! ln -s "$TOKEN" "$LOCK" 2>/dev/null || [ "$(readlink "$LOCK" 2>/dev/null)" != "$TOKEN" ]; then
    if [ -d "$LOCK" ] && [ ! -L "$LOCK" ]; then
        [ "$(readlink "$LOCK/$TOKEN" 2>/dev/null)" = "$TOKEN" ] && rm -f "$LOCK/$TOKEN"
        fail "Installationssperre im alten Format: $LOCK. Läuft keine Installation mehr, diesen Ordner löschen und erneut starten."
    fi
    owner="$(readlink "$LOCK" 2>/dev/null || true)"
    owner_pid="${owner%% *}"
    if [ -n "$owner_pid" ] && [ "$owner_pid $("$PS" -o lstart= -p "$owner_pid" 2>/dev/null || true)" = "$owner" ]; then
        fail "Eine andere Installation nach $DEST_DIR läuft gerade; nichts geändert."
    fi
    fail "Verwaiste Installationssperre: $LOCK. Läuft keine Installation mehr, diese Datei löschen und erneut starten."
fi
release_lock() { [ "$(readlink "$LOCK" 2>/dev/null)" = "$TOKEN" ] && rm -f "$LOCK"; }

STAGE="$(mktemp -d "$DEST_DIR/.devbar-install.XXXXXX")" || { release_lock; fail "Vorbereiten fehlgeschlagen; nichts geändert."; }
# Cleanup removes only the staged copy and our own lock; a backup of the old app is never removed automatically.
trap 'rm -rf "$STAGE/DevBar.app"; rmdir "$STAGE" 2>/dev/null || true; release_lock || true' EXIT

# 1. Prepare the new copy next to the target; nothing existing is touched yet.
cp -R "$SRC" "$STAGE/DevBar.app" 2>/dev/null || fail "Kopieren fehlgeschlagen; die installierte App bleibt unverändert."
codesign --verify "$STAGE/DevBar.app" 2>/dev/null || fail "Kopie ist unvollständig; die installierte App bleibt unverändert."

# 2. Find copies of exactly this installed app. Start time and path come from one ps call,
#    and the same pair is checked again right before the signal.
identity() { "$PS" -ww -o lstart=,comm= -p "$1" 2>/dev/null || true; }
canonical() { # canonical form of an executable path; empty if its folder no longer exists
    local dir; dir="$(cd "$(dirname "$1")" 2>/dev/null && pwd -P)" || return 0
    echo "$dir/$(basename "$1")"
}
is_target() { # lstart is 24 characters wide, the executable path follows after spaces
    local path="${1:24}"
    path="${path#"${path%%[![:space:]]*}"}"
    [ -n "$path" ] && [ "$(canonical "$path")" = "$EXEC" ]
}
# True while a process exists, also when it cannot be inspected (for example another user's).
# Relies on the unlocalized strerror text of macOS /bin/bash ("No such process" = ESRCH); any
# other text counts as "exists", so an unexpected message fails closed.
exists() { local out; out="$(kill -0 "$1" 2>&1)" && return 0; [[ "$out" != *"No such process"* ]]; }

# Sets found=("pid=identity" ...) for running copies of the target. Returns 2 when the state is
# unknown: pgrep failed (exit > 1), or a listed process exists but cannot be inspected.
# Runs in the main shell and keeps nothing on disk; callers check its status.
discover() {
    local pids status=0 pid id
    found=()
    pids="$(pgrep -x DevBar)" || status=$?
    [ "$status" -le 1 ] || return 2
    for pid in $pids; do
        id="$(identity "$pid")"
        if [ -z "$id" ]; then
            exists "$pid" && return 2
            continue
        fi
        if is_target "$id"; then found+=("$pid=$id"); fi
    done
    return 0
}
# State of a confirmed copy: same (still that process), gone, or unknown (exists, not inspectable).
state() {
    local pid="${1%%=*}" now
    now="$(identity "$pid")"
    if [ "$now" = "${1#*=}" ]; then echo same
    elif [ -z "$now" ] && exists "$pid"; then echo unknown
    else echo gone; fi
}

discover || fail "Laufende Programme ließen sich nicht prüfen; nichts geändert."
running=(${found[@]+"${found[@]}"})

if [ ${#running[@]} -gt 0 ]; then
    if [ "$ASSUME_YES" != "--yes" ]; then
        [ -t 0 ] || fail "DevBar läuft aus $TARGET. Zum Ersetzen mit --yes bestätigen."
        read -r -p "DevBar aus $TARGET läuft. Beenden und ersetzen? [j/N] " answer
        [[ "$answer" =~ ^[jJyY]$ ]] || fail "Abgebrochen; nichts geändert."
    fi
    # Check every copy first; only when none is in an unknown state, signal those still the same.
    for entry in "${running[@]}"; do
        [ "$(state "$entry")" != unknown ] || fail "DevBar (PID ${entry%%=*}) ließ sich nicht erneut prüfen; nichts geändert."
    done
    for entry in "${running[@]}"; do
        if [ "$(state "$entry")" = same ]; then kill "${entry%%=*}" 2>/dev/null || true; fi
    done
    for _ in $(seq 50); do
        alive=0
        for entry in "${running[@]}"; do [ "$(state "$entry")" = gone ] || alive=1; done
        [ "$alive" = 0 ] && break
        sleep 0.1
    done
    [ "$alive" = 0 ] || fail "DevBar hat sich nicht beendet; die installierte App bleibt unverändert."
fi

# A copy started while the question was open (or while waiting) was never confirmed: stop here.
discover || fail "Laufende Programme ließen sich nicht prüfen; nichts geändert."
[ ${#found[@]} -eq 0 ] || fail "DevBar wurde inzwischen neu gestartet; nichts geändert. Bitte erneut ausführen."

# 3. Swap: keep the old app aside until the new one is in place, restore it on failure.
# `mv dir existing-dir` would nest instead of replace, so every move goes to a path that must not
# exist, and the result is checked at the exact target path before the backup is removed.
# The new bundle must be valid at the target; the old one only has to have moved, because a damaged
# old installation must not block its own repair.
in_place() { # <bundle path>: a valid bundle right there, nothing nested inside
    [ -x "$1/Contents/MacOS/DevBar" ] && [ ! -e "$1/DevBar.app" ] && [ ! -e "$1/previous.app" ] \
        && codesign --verify "$1" 2>/dev/null
}
# The destination must not exist beforehand (so `mv` renames instead of nesting); afterwards only
# "source gone, destination there" is checked. The content of the old app is treated as opaque.
move_to_free_path() { [ ! -e "$2" ] && [ ! -L "$2" ] && "$MV" "$1" "$2" 2>/dev/null && [ ! -e "$1" ] && [ -e "$2" ]; }

BACKUP="$STAGE/previous.app"
if [ -e "$TARGET" ]; then
    move_to_free_path "$TARGET" "$BACKUP" \
        || fail "Alte App ließ sich nicht sicher beiseitelegen; bitte $TARGET und $STAGE prüfen."
fi
if move_to_free_path "$STAGE/DevBar.app" "$TARGET" && in_place "$TARGET"; then
    echo "Installiert: $TARGET"
    [ -e "$BACKUP" ] || exit 0
    # Keep exactly one previous version. Rotation is all or nothing: on any failure the earlier
    # previous version stays where it was, and the just displaced app stays in the backup folder;
    # both locations are printed and the exit status is 3 (installed, backup not rotated).
    if [ -e "$PREVIOUS" ] || [ -L "$PREVIOUS" ]; then
        if ! move_to_free_path "$PREVIOUS" "$STAGE/older.app"; then
            echo "Sicherung nicht gewechselt. Vorherige Version liegt in: $BACKUP (ältere bleibt in $PREVIOUS)" >&2
            exit 3
        fi
    fi
    if move_to_free_path "$BACKUP" "$PREVIOUS"; then
        echo "Vorherige Version: $PREVIOUS"
        rm -rf "$STAGE/older.app" || { echo "Ältere Sicherung ließ sich nicht löschen: $STAGE/older.app" >&2; exit 3; }
        exit 0
    fi
    if [ -e "$STAGE/older.app" ] && ! move_to_free_path "$STAGE/older.app" "$PREVIOUS"; then
        echo "Sicherung nicht gewechselt. Vorherige Version liegt in: $BACKUP, ältere in: $STAGE/older.app" >&2
        exit 3
    fi
    echo "Sicherung nicht gewechselt. Vorherige Version liegt in: $BACKUP" >&2
    exit 3
fi
if [ -e "$BACKUP" ]; then
    if [ -e "$TARGET" ]; then
        fail "Ersetzen fehlgeschlagen und $TARGET ist belegt. Die alte App liegt unverändert in: $BACKUP"
    fi
    if move_to_free_path "$BACKUP" "$TARGET"; then
        fail "Ersetzen fehlgeschlagen; die alte App wurde wiederhergestellt."
    fi
    fail "Ersetzen und Wiederherstellen fehlgeschlagen. Die alte App liegt unverändert in: $BACKUP"
fi
fail "Installieren fehlgeschlagen."
