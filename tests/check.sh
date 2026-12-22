#!/usr/bin/env bash
set -euo pipefail

repository_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_root="$(mktemp -d)"
sleeper_pid=""
cleanup() {
  [ -z "$sleeper_pid" ] || kill "$sleeper_pid" 2>/dev/null || true
  rm -rf -- "$test_root"
}
trap cleanup EXIT
export HOME="$test_root/home" BATON_CONF="$test_root/baton.conf"

worktree="$test_root/worktree"
export BATON_MARKER_DIR="$test_root/project/.baton/s/0a1b2c3d"
mkdir -p "$BATON_MARKER_DIR"
printf '%s\n' "$worktree" >"$BATON_MARKER_DIR/worktree"
git init -q -b main "$worktree"
git -C "$worktree" config user.email test@example.com
git -C "$worktree" config user.name test
mkdir "$worktree/sub"
printf 'base\n' >"$worktree/file.txt"
printf 'ignored.log\n' >"$worktree/.gitignore"
printf 'sub\n' >"$worktree/sub/keep"
git -C "$worktree" add -A
git -C "$worktree" commit -q -m base
cd "$worktree"

item="$repository_dir/bin/baton-item"
output="$test_root/output"
export RUNS="$test_root/runs"
: >"$RUNS"

check() {
  check_status=0
  bash "$item" check "$@" >"$output" 2>&1 || check_status=$?
}

expect() {
  local expected_status="$1" expected_runs="$2" actual_runs
  actual_runs="$(wc -l <"$RUNS" | tr -d ' ')"
  [ "$check_status" = "$expected_status" ] && [ "$actual_runs" = "$expected_runs" ] || {
    echo "line ${BASH_LINENO[0]}: status $check_status (want $expected_status), runs $actual_runs (want $expected_runs)"
    cat "$output"
    exit 1
  }
}

pass='echo run >>"$RUNS"; echo all-good'

printf 'edit\n' >>file.txt
printf 'staged\n' >staged.txt
git add staged.txt
printf 'new\n' >untracked.txt
status_before="$(git status --porcelain)"
cached_before="$(git diff --cached)"
check "$pass"
expect 0 1
grep -q all-good "$output"
[ "$(git status --porcelain)" = "$status_before" ]
[ "$(git diff --cached)" = "$cached_before" ]

git add -A
git commit -q -m edit
check "$pass"
expect 0 1
grep -q "already passed" "$output"
grep -q all-good "$output"

printf 'ignored\n' >ignored.log
check "$pass"
expect 0 1

printf 'more\n' >>file.txt
check "$pass"
expect 0 2
printf 'another\n' >another.txt
check "$pass"
expect 0 3
check --again "$pass"
expect 0 4

cd sub
check "$pass"
expect 0 5
cd "$worktree"

failing='echo run >>"$RUNS"; echo broken; exit 7'
check "$failing"
expect 7 6
grep -q broken "$output"
check "$failing"
expect 7 7

: >"$RUNS"
export GATE="$test_root/gate"
slow='echo run >>"$RUNS"; echo started; while [ ! -e "$GATE" ] && [ -d "${GATE%/*}" ]; do sleep 0.1; done; echo finished'
BATON_CHECK_WAIT_SECONDS=1 check "$slow"
expect 75 1
grep -q "run the same command again" "$output"
BATON_CHECK_WAIT_SECONDS=1 check --again "$slow"
expect 75 1
(sleep 0.5; touch "$GATE") &
check "$slow"
wait
expect 0 1
grep -q finished "$output"

: >"$RUNS"
together='echo run >>"$RUNS"; sleep 1'
bash "$item" check "$together" >"$test_root/first" 2>&1 &
first_caller=$!
bash "$item" check "$together" >"$test_root/second" 2>&1 &
second_caller=$!
wait "$first_caller"
wait "$second_caller"
check_status=0
expect 0 1

: >"$RUNS"
rm "$GATE"
BATON_CHECK_WAIT_SECONDS=1 check "$slow # killed"
expect 75 1
killed_pid="$(cat "$(grep -l '# killed' "$BATON_MARKER_DIR"/checks/*/command | sed 's/command$/pid/')")"
kill -KILL -- "-$killed_pid"
while kill -0 "$killed_pid" 2>/dev/null; do sleep 0.1; done
touch "$GATE"
check "$slow # killed"
expect 0 2
grep -q "was killed" "$output"

# The run outlives a caller whose whole process group is killed.
: >"$RUNS"
rm "$GATE"
set -m
bash "$item" check "$slow # orphan" >/dev/null 2>&1 &
caller_group=$!
set +m
while [ ! -s "$RUNS" ]; do sleep 0.1; done
kill -KILL -- "-$caller_group"
wait "$caller_group" 2>/dev/null || true
touch "$GATE"
check "$slow # orphan"
expect 0 1
! grep -q "was killed" "$output" || exit 1

# A recorded pid that now belongs to an unrelated process is a dead run, not a live one.
sleep 30 &
sleeper_pid=$!
: >"$RUNS"
reused="$pass # reused pid"
check "$reused"
expect 0 1
reused_dir="$(dirname "$(grep -l '# reused pid' "$BATON_MARKER_DIR"/checks/*/command)")"
rm "$reused_dir/exit"
printf '%s\n' "$sleeper_pid" >"$reused_dir/pid"
BATON_CHECK_WAIT_SECONDS=2 check "$reused"
expect 0 2
grep -q "was killed" "$output"

rm "$reused_dir/exit"
ln -s "$sleeper_pid" "$reused_dir/lock"
bash "$item" check "$reused" >"$output" 2>&1 &
caller=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  kill -0 "$caller" 2>/dev/null || break
  sleep 0.1
done
kill "$caller" 2>/dev/null || true
check_status=0
wait "$caller" || check_status=$?
expect 0 3

: >"$RUNS"
formatter='echo run >>"$RUNS"; echo formatted >>file.txt; exit 0'
check "$formatter"
expect 0 1
grep -q "code changed during the run" "$output"
git checkout -q -- file.txt
printf 'more\n' >>file.txt
check "$formatter"
expect 0 2

cd "$test_root"
check true
[ "$check_status" = 1 ]
grep -q "inside the session checkout" "$output"

# baton remove stops a running check, and nothing that merely has a recorded pid.
cd "$worktree"
rm "$GATE"
BATON_CHECK_WAIT_SECONDS=1 check "$slow # removed"
[ "$check_status" = 75 ]
running_pid="$(cat "$(dirname "$(grep -l '# removed' "$BATON_MARKER_DIR"/checks/*/command)")/pid")"
printf '%s\n' "$sleeper_pid" >"$reused_dir/pid"
rm "$BATON_MARKER_DIR/worktree"
"$repository_dir/bin/baton" remove 0a1b2c3d "$test_root/project" >"$output" 2>&1
[ ! -e "$BATON_MARKER_DIR" ]
kill -0 "$sleeper_pid"
if kill -0 -- "-$running_pid" 2>/dev/null; then
  kill -KILL -- "-$running_pid"
  echo "remove left a check running"
  exit 1
fi

printf 'check tests passed\n'
