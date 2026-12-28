#!/usr/bin/env bash
set -euo pipefail

repository_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_root="$(mktemp -d)"
conductor_pid=""
watch_pid=""
cleanup() {
  [ -z "$conductor_pid" ] || kill "$conductor_pid" 2>/dev/null || true
  [ -z "$watch_pid" ] || kill "$watch_pid" 2>/dev/null || true
  rm -rf -- "$test_root"
}
trap cleanup EXIT
export BATON_CONF="$test_root/baton.conf"
export BATON_RULES="$test_root/rules.md"
export BATON_WORKTREE_DIR="$test_root/worktrees"
export BATON_BUDGET_POLL_SECONDS=1 BATON_BOARD_WAIT_SECONDS=0
export HOME="$test_root/home"
export HERDR_ENV=1
export NOTIFY_LOG="$test_root/notifications"
unset HERDR_PANE_ID BATON_MARKER_DIR
stub_dir="$test_root/stubs"
mkdir -p "$stub_dir" "$HOME" "$test_root/running"
printf '#!/usr/bin/env bash\nexit 0\n' >"$stub_dir/claude"
printf '#!/usr/bin/env bash\n[ "$1" = health ] && printf '"'"'{"ok":true}\\n'"'"'\nexit 0\n' >"$stub_dir/kata"
for notifier in terminal-notifier osascript notify-send; do
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"$NOTIFY_LOG"\n' >"$stub_dir/$notifier"
done
printf '#!/usr/bin/env bash\nexec -a claude sleep 30\n' >"$test_root/running/claude"
chmod +x "$stub_dir"/* "$test_root/running/claude"
export PATH="$stub_dir:$PATH"
: >"$NOTIFY_LOG"
baton="$repository_dir/bin/baton"
output="$test_root/output"

refuses() {
  if "$@" >"$output" 2>&1; then
    echo "expected failure: $*"
    cat "$output"
    exit 1
  fi
}
minutes_ago() { echo $(($(date +%s) - $1 * 60)); }
set_file_age() { python3 -c 'import os, sys, time; t = time.time() - int(sys.argv[2]) * 60; os.utime(sys.argv[1], (t, t))' "$1" "$2"; }

repo="$test_root/repo"
git init -q -b main "$repo"
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
printf 'x\n' >"$repo/f"
git -C "$repo" add f
git -C "$repo" commit -q -m init

# A budget that isn't a number of minutes stops the launch.
mkdir -p "$repo/.baton"
printf 'budget.item=soon\n' >"$repo/.baton/config"
refuses "$baton" start --base main "$repo"
grep -q "budget.item must be a whole number of minutes" "$output"
printf 'budget.on-overrun=stop\n' >"$repo/.baton/config"
refuses "$baton" start --base main "$repo"
grep -q "budget.on-overrun must be notify or pause" "$output"
rm "$repo/.baton/config"
for stale in "$repo"/.baton/s/*; do
  [ -d "$stale" ] || continue
  "$baton" remove "$(basename "$stale")" "$repo" >/dev/null 2>&1
done

"$baton" start --base main "$repo" >"$output" 2>&1
! grep -q "ignoring unknown settings" "$output" || exit 1
marker="$(ls -d "$repo"/.baton/s/*/)"
marker="${marker%/}"
session_id="$(basename "$marker")"
worktree="$(cat "$marker/worktree")"
[ "$(cat "$marker/budget/limits")" = "proposal=30
item=60
final-review=90
on-overrun=notify" ]
[ -f "$marker/budget/watch_pid" ]
"$baton" config "$repo" >"$output" 2>&1
grep -q "time budgets     proposal 30m, item 60m, final review 90m (0 is off); on overrun: notify" "$output"

board() { "$baton" board "$repo" >"$output"; }
item() { BATON_MARKER_DIR="$marker" bash "$repository_dir/bin/baton-item" "$@"; }

# No goal, no clock.
board
! grep -q "^Time:" "$output" || exit 1
"$baton" extend "$repo" >"$output"
grep -q "no stage of '$session_id' is on the clock" "$output"

# The proposal phase is timed from the moment the conductor opened it.
printf 'my-goal\n' >"$marker/slug"
printf 'goal1\ngoal1\n' >"$marker/conductor-run"
touch "$marker/proposal"
set_file_age "$marker/proposal" 12
board
grep -q "^Time: 12m of 30m$" "$output"
set_file_age "$marker/proposal" 45
board
grep -q "^Time: 45m of 30m - over budget$" "$output"
"$baton" extend 20 "$repo" >"$output"
grep -q "the proposal phase now has 50m (45m used)" "$output"
board
grep -q "^Time: 45m of 50m$" "$output"
"$baton" extend "$repo" >"$output"
grep -q "the proposal phase now has 80m" "$output"

# Building: the clock runs for the item that is started and not yet passed.
rm "$marker/proposal"
board
! grep -q "^Time:" "$output" || exit 1
item start b1 >/dev/null
item scope b1 --for "the goal" --change f >/dev/null
board
grep -q "^Time: 0m of 60m$" "$output"
minutes_ago 61 >"$marker/items/b1/started"
board
grep -q "^Time: 61m of 60m - over budget$" "$output"

# The watcher notifies once per overrun, then again a budget later.
"$test_root/running/claude" &
conductor_pid=$!
printf '%s\n' "$conductor_pid" >"$marker/pid"
printf 'Now: building the distance function\nWaiting on you:\n- nothing\n' >"$marker/board.md"
bash -c 'echo "$$" >"$1/budget/watch_pid"; exec "$2" watch-budget "$3" "$4"' baton-watch "$marker" "$baton" "$session_id" "$repo" &
watch_pid=$!
sleep 3.5
[ "$(wc -l <"$NOTIFY_LOG")" -eq 1 ]
grep -q "my-goal: the item b1 has run 61m, budget 60m. Now: building the distance function" "$NOTIFY_LOG"
grep -q "has run 61m" "$marker/budget/log"
[ "$(cat "$marker/budget/item-b1.alert")" = 121 ]
minutes_ago 125 >"$marker/items/b1/started"
sleep 2.5
[ "$(wc -l <"$NOTIFY_LOG")" -eq 2 ]
"$baton" extend 200 "$repo" >/dev/null
sleep 2.5
[ "$(wc -l <"$NOTIFY_LOG")" -eq 2 ]
kill "$conductor_pid"
wait "$conductor_pid" 2>/dev/null || true
conductor_pid=""
attempt=0
while kill -0 "$watch_pid" 2>/dev/null; do
  attempt=$((attempt + 1))
  [ "$attempt" -lt 60 ] || { echo "the budget watcher outlived its session" >&2; exit 1; }
  sleep 0.1
done
watch_pid=""

# By default an overrun only notifies: the work carries on.
rm "$marker/budget/item-b1.extra"
printf 'more\n' >>"$worktree/f"
git -C "$worktree" commit -q -am "change f"
item complete b1 "tests pass" >/dev/null

# With on-overrun=pause the team's commands refuse until the owner extends.
printf 'budget.on-overrun=pause\nbudget.item=10\n' >"$repo/.baton/config"
"$baton" resume "$repo" >/dev/null 2>&1
grep -qx "on-overrun=pause" "$marker/budget/limits"
grep -qx "item=10" "$marker/budget/limits"
board
grep -q "^Time: 125m of 10m - over budget, paused until you run 'baton extend'$" "$output"
refuses item complete b1 "tests pass"
grep -q "has run 125m against a time budget of 10m, and this session pauses on an overrun" "$output"
grep -q "only the owner gives it more time" "$output"
(cd "$worktree" && BATON_MARKER_DIR="$marker" refuses bash "$repository_dir/bin/baton-item" check "true")
grep -q "pauses on an overrun" "$output"
mkdir -p "$marker/reports"
printf '# review\n\n## Unrequested\nNothing.\n' >"$marker/reports/review.md"
tip="$(git -C "$worktree" rev-parse HEAD)"
refuses item review b1 PASS --commit "$tip" --report "$marker/reports/review.md"
grep -q "pauses on an overrun" "$output"
"$baton" extend 120 "$repo" >"$output"
grep -q "the item b1 now has 130m (125m used)" "$output"
item complete b1 "tests pass" >/dev/null
item review b1 PASS --commit "$tip" --report "$marker/reports/review.md" >/dev/null

# Passed items are off the clock; the final review has its own, until it passes.
board
! grep -q "^Time:" "$output" || exit 1
item final-start >/dev/null
board
grep -q "^Time: 0m of 90m$" "$output"
minutes_ago 95 >"$marker/final/started"
refuses item final-review CHANGES --commit "$tip" --report "$marker/reports/review.md"
grep -q "the final review has run 95m" "$output"
printf 'budget.final-review=0\n' >"$repo/.baton/config"
"$baton" resume "$repo" >/dev/null 2>&1
board
! grep -q "^Time:" "$output" || exit 1
item final-review CHANGES --commit "$tip" --report "$marker/reports/review.md" >/dev/null
printf 'PASS\n' >"$marker/final/verdict"
rm "$repo/.baton/config"
"$baton" resume "$repo" >/dev/null 2>&1
board
! grep -q "^Time:" "$output" || exit 1

printf 'budget checks passed\n'
