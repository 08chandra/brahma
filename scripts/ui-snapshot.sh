#!/bin/bash
# Usage: scripts/ui-snapshot.sh <name> [select]. Assumes .build/Brahma.app exists.
# Always uses a fresh seeded temp home, because it runs the engine with the FAKE claude. Set
# BRAHMA_SNAPSHOT_REUSE_HOME=1 to use the caller's BRAHMA_HOME (and BRAHMA_WORKSPACES) instead; the default
# data home is always refused. A reused home uses whatever BRAHMA_OWNER_KEY_STORE the caller exports (unset = Keychain).
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="${1:?usage: ui-snapshot.sh <name> [select]}"
# BRAHMA_SNAPSHOT_HOLD=<s>: how long the window settles before it is read (a busy Mac needs longer for a whole text dump).
HOLD="${BRAHMA_SNAPSHOT_HOLD:-4}"
[[ "$HOLD" =~ ^[0-9]+$ ]] || { echo "BRAHMA_SNAPSHOT_HOLD takes whole seconds" >&2; exit 1; }
SELECT="${2:-}"
OUT=".superpowers/ui/$NAME.png"
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"

TMP="$(mktemp -d)"
# Item 20: the app runs as a throwaway harness copy, so nothing here writes the owner's dev.brahma.app defaults.
. scripts/harness-app.sh
trap 'harness_app_cleanup; rm -rf "$TMP"' EXIT
harness_app_prepare "$TMP"
DEFAULT_HOME="$HOME/Library/Application Support/Brahma"
if [ "${BRAHMA_SNAPSHOT_REUSE_HOME:-}" = "1" ] && [ -n "${BRAHMA_HOME:-}" ]; then
  RESOLVED="$BRAHMA_HOME"
  if [ -d "$BRAHMA_HOME" ]; then RESOLVED="$(cd "$BRAHMA_HOME" && pwd -P)"; fi
  REAL_DEFAULT="$DEFAULT_HOME"
  if [ -d "$DEFAULT_HOME" ]; then REAL_DEFAULT="$(cd "$DEFAULT_HOME" && pwd -P)"; fi
  lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
  # The disk is case-insensitive: ~/brahma and ~/Brahma are one folder, so paths are compared lowercased too.
  if [ "${BRAHMA_HOME%/}" = "$DEFAULT_HOME" ] || [ "$RESOLVED" = "$REAL_DEFAULT" ] || [ "$(lower "$RESOLVED")" = "$(lower "$REAL_DEFAULT")" ]; then
    echo "ui-snapshot.sh: refusing to run the fake engine against the real data home: $DEFAULT_HOME" >&2
    exit 1
  fi
  # Final review half B: a reused home needs its own workspaces root too. Unset, the engine would use the default ~/Brahma,
  # the owner's real workspaces (and, on a case-insensitive disk, ~/brahma).
  DEFAULT_WORKSPACES="$HOME/Brahma"
  if [ -z "${BRAHMA_WORKSPACES:-}" ]; then
    echo "ui-snapshot.sh: BRAHMA_SNAPSHOT_REUSE_HOME=1 needs BRAHMA_WORKSPACES set too (unset, the fake engine would use $DEFAULT_WORKSPACES)" >&2
    exit 1
  fi
  # Review minor 4: an absolute path only (a relative one, a literal "~" or a ".." component could land anywhere); resolved
  # through its deepest existing folder; refused when it is the real root, inside it or above it (case-insensitive).
  case "$BRAHMA_WORKSPACES" in
    /*) ;;
    *) echo "ui-snapshot.sh: BRAHMA_WORKSPACES must be an absolute path: $BRAHMA_WORKSPACES" >&2; exit 1 ;;
  esac
  case "/$BRAHMA_WORKSPACES/" in
    *"~"*|*/../*) echo "ui-snapshot.sh: BRAHMA_WORKSPACES may not hold \"~\" or \"..\": $BRAHMA_WORKSPACES" >&2; exit 1 ;;
  esac
  # The path with its deepest existing folder resolved (symlinks, /tmp -> /private/tmp); the rest kept as written.
  resolve() {
    local p="${1%/}" rest=""
    [ -n "$p" ] || p="/"
    while [ ! -d "$p" ]; do rest="/${p##*/}$rest"; p="${p%/*}"; [ -n "$p" ] || p="/"; done
    p="$(cd "$p" && pwd -P)"
    printf '%s' "${p%/}$rest"
  }
  WS_RESOLVED="$(lower "$(resolve "$BRAHMA_WORKSPACES")")"
  REAL_DEFAULT_WS="$(lower "$(resolve "$DEFAULT_WORKSPACES")")"
  for ws in "$(lower "${BRAHMA_WORKSPACES%/}")" "$WS_RESOLVED"; do
    for real in "$(lower "$DEFAULT_WORKSPACES")" "$REAL_DEFAULT_WS"; do
      if [ -z "$ws" ] || [ "$ws" = "$real" ] || [ "${ws#"$real"/}" != "$ws" ] || [ "${real#"$ws"/}" != "$real" ]; then
        echo "ui-snapshot.sh: refusing to run the fake engine with workspaces at, inside or above the real ones: $DEFAULT_WORKSPACES" >&2
        exit 1
      fi
    done
  done
  # Tests: stop once the checks pass (nothing is launched).
  if [ "${BRAHMA_SNAPSHOT_CHECK_ONLY:-}" = "1" ]; then echo "ui-snapshot.sh: checks passed"; exit 0; fi
else
  # Fresh seeded temp home only: its owner-key hash lives in the home, not the login Keychain (which prompts for the
  # password after every rebuild). The CLI and app refuse this for the default data home. A REUSED home may be
  # Keychain-keyed, so the file store is never forced onto it (export BRAHMA_OWNER_KEY_STORE=file yourself if it
  # was seeded that way).
  export BRAHMA_OWNER_KEY_STORE=file
  export BRAHMA_SECRET_STORE=file
  export BRAHMA_HOME="$TMP/home"
  export BRAHMA_WORKSPACES="$TMP/workspaces"
  mkdir -p "$BRAHMA_HOME" "$BRAHMA_WORKSPACES"
  scripts/seed-demo.sh >/dev/null
fi
export BRAHMA_CLAUDE="$PWD/scripts/fake-claude.sh"

ARGS=(--ui-snapshot "$OUT")
if [ -n "$SELECT" ]; then ARGS+=(--select "$SELECT"); fi
# The work screens, the Handbook, memory and search are seeded in Initech; everything else keeps the first company.
# BRAHMA_SNAPSHOT_COMPANY overrides.
COMPANY="${BRAHMA_SNAPSHOT_COMPANY:-}"
case "$SELECT" in backlog|board|inbox|grants|digest|settings|settings:*|resources|handbook|memory|budget|merge|merge-settings|item:*|kb:*|search:*|replay:*|preview:*|artifact:*) [ -n "$COMPANY" ] || COMPANY=Initech ;; esac
if [ -n "$COMPANY" ]; then ARGS+=(--company "$COMPANY"); fi
# Plan G13: BRAHMA_SNAPSHOT_TEXT_DUMP=<file> also writes the window's accessibility text, the notices and the copy-all
# pasteboard there (`--ui-text-dump`).
if [ -n "${BRAHMA_SNAPSHOT_TEXT_DUMP:-}" ]; then ARGS+=(--ui-text-dump "$BRAHMA_SNAPSHOT_TEXT_DUMP"); fi
# Order matters: AppKit mis-parses a bare "--flag=value" before a "--flag value" pair as a file to open.
# BRAHMA_SNAPSHOT_HEIGHT=<points> makes the window taller than the default 800.
"$HARNESS_APP" "${ARGS[@]}" --smoke-hold="$HOLD" "--ui-snapshot-height=${BRAHMA_SNAPSHOT_HEIGHT:-800}"
if [ ! -s "$OUT" ]; then
  echo "snapshot missing or empty: $OUT" >&2
  exit 1
fi
echo "$OUT"
