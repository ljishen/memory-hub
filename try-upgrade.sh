#!/usr/bin/env bash
# Test the hub against the newest claude-mem release, and leave the result for the next session
# (notice.py shows it). Changes no version in use. Run weekly by
# memory-hub-upgrade.timer; run it by hand after an upgrade, to clear the notice.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE=${XDG_STATE_HOME:-$HOME/.local/state}/memory-hub
NOTICE=$STATE/upgrade-notice
UPSTREAM=thedotmack/claude-mem
mkdir -p "$STATE"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
stopped() { echo "The memory-hub upgrade test did not run: $1. The version in use is not affected." | tee "$NOTICE"; exit 1; }
trap 'stopped "an error or a timeout, see journalctl --user -u memory-hub-upgrade"' ERR TERM

cp -R "$DIR" "$T/hub"
pinned=$("$T/hub/hub.sh" commit)
using=$(curl -fsSL -m 60 "https://raw.githubusercontent.com/$UPSTREAM/$pinned/package.json" |
  python3 -I -c 'import json, sys; print(json.load(sys.stdin)["version"])') || stopped "cannot read the number of the version in use"
# An annotated tag has a second line, ending in ^{}, with the commit it points to.
git ls-remote --tags "https://github.com/$UPSTREAM" 'v*' > "$T/tags" || stopped "cannot read the list of claude-mem's versions"
newest=$(sed -nE 's#.*refs/tags/v([0-9]+\.[0-9]+\.[0-9]+)(\^\{\})?$#\1#p' "$T/tags" | sort -uV | tail -1)
if [ "$(printf '%s\n' "$newest" "$using" | sort -V | tail -1)" = "$using" ]; then
  rm -f "$NOTICE"; echo "nothing newer than $using"; exit 0
fi
commit=$(awk -v tag="refs/tags/v$newest" '$2 == tag || $2 == tag "^{}" { c = $1 } END { print c }' "$T/tags")

echo "$commit" > "$T/hub/upstream-commit"
if MEMORY_HUB_TEST_FROM=$pinned "$T/hub/test/run.sh" > "$STATE/upgrade-test.log" 2>&1; then
  echo "claude-mem $newest passes memory-hub's tests ($using is in use); its commit is $commit. The steps are in $DIR/docs/operations.md, Upgrading. Ask the user before upgrading." | tee "$NOTICE"
else
  why=$(grep -m1 -oE '^(error: )?FAIL.*' "$STATE/upgrade-test.log" || tail -1 "$STATE/upgrade-test.log")
  echo "claude-mem $newest does not pass memory-hub's tests; stay on $using for now. Reason: $why (log: $STATE/upgrade-test.log)" | tee "$NOTICE"
fi
