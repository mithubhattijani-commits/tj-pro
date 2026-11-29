#!/usr/bin/env bash
# Jaani Studio — patch all 3 Shorebird releases (Option A) with one command.
#
# Each ABI is its own Shorebird release (Shorebird does not support
# --split-per-abi), so one Dart fix needs 3 patches:
#   1.32.0+1051 (armeabi-v7a) · 1.32.0+2051 (arm64-v8a) · 1.32.0+4051 (x86_64)
# The version numbers come from pubspec.yaml, so this script works for any
# release (base version + build code -> 1000/2000/4000 + code).
#
# Usage (from the repo root, or anywhere — the script finds the root):
#   SHOREBIRD_TOKEN=<key> \
#   SUPABASE_ANON_KEY=<key> GOOGLE_SERVER_CLIENT_ID=<id> \
#   bash scripts/shorebird_patch_all.sh [base-version] [track] [--dry-run]
#
#   base-version  default: from pubspec.yaml (e.g. 1.32.0)
#   track         default: stable (staging | beta | stable)
#   --dry-run     validate only, upload nothing
#
# Requirements:
#   - shorebird CLI on PATH (https://docs.shorebird.dev)
#   - SHOREBIRD_TOKEN set (a Shorebird API key; service account recommended)
#   - SUPABASE_ANON_KEY and GOOGLE_SERVER_CLIENT_ID set — a patch MUST be
#     built with the same --dart-define values as its release, or Shorebird
#     refuses it. These are never printed or stored by this script.
#   - The fix must already be in the working tree (patches are the diff
#     between the current code and the release).
#
# Parallelism: the 3 patches run in parallel in separate git worktrees
# (one checkout each) so their flutter builds never share a build/ dir.
# Without a git checkout it falls back to sequential runs.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BASE="${1:-}"
TRACK="${2:-stable}"
DRY_RUN=""
for arg in "$@"; do
  if [ "$arg" = "--dry-run" ]; then DRY_RUN="--dry-run"; fi
done
if [ -z "$BASE" ]; then
  BASE="$(grep '^version:' pubspec.yaml | sed 's/^version: *//; s/+.*//')"
fi
CODE="$(grep '^version:' pubspec.yaml | sed 's/^version: *//; s/.*+//')"
if ! [[ "$CODE" =~ ^[0-9]+$ ]]; then
  echo "ERROR: could not read build code from pubspec.yaml (expected N in 'x.y.z+N')" >&2
  exit 1
fi

: "${SHOREBIRD_TOKEN:?ERROR: SHOREBIRD_TOKEN is not set}"
: "${SUPABASE_ANON_KEY:?ERROR: SUPABASE_ANON_KEY is not set (must match the release defines)}"
: "${GOOGLE_SERVER_CLIENT_ID:?ERROR: GOOGLE_SERVER_CLIENT_ID is not set (must match the release defines)}"
command -v shorebird >/dev/null || { echo "ERROR: shorebird CLI not on PATH" >&2; exit 1; }

DEFINES=(--dart-define="SUPABASE_ANON_KEY=$SUPABASE_ANON_KEY" --dart-define="GOOGLE_SERVER_CLIENT_ID=$GOOGLE_SERVER_CLIENT_ID")
VERSIONS=("$BASE+$((1000 + CODE))" "$BASE+$((2000 + CODE))" "$BASE+$((4000 + CODE))")

patch_one() {
  local ver="$1" dir="$2"
  echo "--- patch $ver (track: $TRACK) in $dir ---"
  (cd "$dir" && shorebird patch android --release-version "$ver" --track "$TRACK" "${DEFINES[@]}" $DRY_RUN)
}

echo "Patching ${#VERSIONS[@]} releases for base $BASE (build code $CODE) on track '$TRACK'"

if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  # Parallel: one git worktree per ABI so builds never share build/.
  WORKTREES=()
  PARENTS=()
  PIDS=()
  cleanup() {
    for wt in "${WORKTREES[@]:-}"; do git worktree remove --force "$wt" 2>/dev/null || true; done
    for p in "${PARENTS[@]:-}"; do rm -rf "$p" 2>/dev/null || true; done
  }
  trap cleanup EXIT
  for ver in "${VERSIONS[@]}"; do
    parent="$(mktemp -d)"
    wt="$parent/shorebird-patch-$ver"
    git worktree add --detach "$wt" HEAD >/dev/null 2>&1
    # Copy the fix into the worktree: tracked modifications + deletions +
    # new untracked files (gitignored build outputs are excluded).
    { git diff HEAD --name-only -z; git ls-files --others --exclude-standard -z; } |
      while IFS= read -r -d '' f; do
        if [ -f "$ROOT/$f" ]; then
          mkdir -p "$wt/$(dirname "$f")"
          cp "$ROOT/$f" "$wt/$f"
        else
          rm -f "$wt/$f"
        fi
      done
    WORKTREES+=("$wt")
    PARENTS+=("$parent")
  done
  i=0
  for ver in "${VERSIONS[@]}"; do
    patch_one "$ver" "${WORKTREES[$i]}" &
    PIDS+=($!)
    i=$((i + 1))
  done
  FAIL=0
  for pid in "${PIDS[@]}"; do wait "$pid" || FAIL=1; done
  if [ "$FAIL" -ne 0 ]; then echo "ERROR: at least one patch failed" >&2; exit 1; fi
else
  # No git checkout (snapshot tree): sequential in this directory.
  echo "NOTE: not a git checkout — running patches sequentially in $ROOT"
  for ver in "${VERSIONS[@]}"; do
    patch_one "$ver" "$ROOT" || { echo "ERROR: patch $ver failed" >&2; exit 1; }
  done
fi

echo "OK: all ${#VERSIONS[@]} patches published to track '$TRACK' (${VERSIONS[*]})."
echo "Users get the fix on their next app restart. No manifest or website change needed."
