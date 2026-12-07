#!/bin/sh
# Fails a CI job when an install step rewrites a lockfile.
#   lockfile-guard.sh snapshot FILE...   run BEFORE the install step
#   lockfile-guard.sh check FILE...      run AFTER the install step
# Works without git (the RSpec job runs in a container whose checkout has no
# .git): it compares sha256 sums and keeps a copy of each file to diff against.
set -eu

mode=${1:-}
[ $# -gt 0 ] && shift
dir="${RUNNER_TEMP:-/tmp}/lockfile-guard"
sums="$dir/before.sha256"

case "$mode" in
  snapshot)
    [ $# -gt 0 ] || { echo "usage: $0 snapshot FILE..."; exit 2; }
    mkdir -p "$dir"
    for f in "$@"; do
      cp "$f" "$dir/$(printf '%s' "$f" | tr '/' '_').orig"
    done
    sha256sum "$@" > "$sums"
    ;;
  check)
    [ $# -gt 0 ] || { echo "usage: $0 check FILE..."; exit 2; }
    if [ ! -s "$sums" ]; then
      echo "could not check: no lockfile snapshot found at $sums (the snapshot step did not run)"
      exit 1
    fi
    for f in "$@"; do
      if ! grep -q "  $f\$" "$sums"; then
        echo "could not check: $f was not snapshotted before the install"
        exit 1
      fi
    done
    if sha256sum -c "$sums" > "$dir/result" 2>&1; then
      exit 0
    fi
    changed=$(grep ': FAILED' "$dir/result" | sed 's/: FAILED.*//' || true)
    if [ -z "$changed" ]; then
      echo "could not check: sha256sum failed without naming a file"
      cat "$dir/result"
      exit 1
    fi
    for f in $changed; do
      echo "$f is not what the install wrote: the install changed it. Commit the updated file."
      if command -v git > /dev/null 2>&1 && [ -d .git ]; then
        git --no-pager diff -- "$f" || true
      else
        diff -u "$dir/$(printf '%s' "$f" | tr '/' '_').orig" "$f" | head -200 || true
      fi
    done
    exit 1
    ;;
  *)
    echo "usage: $0 snapshot|check FILE..."
    exit 2
    ;;
esac
