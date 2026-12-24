#!/usr/bin/env bash
set -euo pipefail

repository_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_root="$(mktemp -d)"
conductor_pid=""
board_pid=""
cleanup() {
  [ -z "$conductor_pid" ] || kill "$conductor_pid" 2>/dev/null || true
  [ -z "$board_pid" ] || kill "$board_pid" 2>/dev/null || true
  rm -rf -- "$test_root"
}
trap cleanup EXIT
stub_dir="$test_root/stubs"
mkdir -p "$stub_dir" "$test_root/running" "$test_root/home"

cat >"$stub_dir/claude" <<'EOF2'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$CLAUDE_ARGS"
EOF2
cat >"$stub_dir/kata" <<'EOF2'
#!/usr/bin/env bash
[ -z "${KATA_DOWN:-}" ] || exit 1
case "$1" in
health) printf '{"ok":true}\n' ;;
list) printf '{"issues":[{"short_id":"k12k","status":"closed","title":"ttl-config: Read the TTL from config"}]}\n' ;;
esac
EOF2
cat >"$stub_dir/herdr" <<'EOF2'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$HERDR_LOG"
case "${1:-} ${2:-}" in
"status --json") printf '{"server":{"status":"running"}}\n' ;;
"workspace create") printf '{"result":{"workspace":{"workspace_id":"w1"},"tab":{"tab_id":"w1:t1"},"root_pane":{"pane_id":"w1:p1"}}}\n' ;;
"tab get") [ -n "${HERDR_TAB_OPEN:-}" ] || exit 1 ;;
"pane get")
  [ -z "${HERDR_CONDUCTOR_CLOSED:-}" ] || exit 1
  printf '{"result":{"pane":{"terminal_id":"%s"}}}\n' "${HERDR_TERMINAL:-term_board}"
  ;;
"pane split")
  [ -z "${HERDR_SPLIT_FAIL:-}" ] || { echo "split refused" >&2; exit 1; }
  printf '{"result":{"pane":{"pane_id":"w1:p2","terminal_id":"term_board"}}}\n'
  ;;
esac
exit 0
EOF2
printf '#!/usr/bin/env bash\nexec -a claude sleep 30\n' >"$test_root/running/claude"
chmod +x "$stub_dir/claude" "$stub_dir/kata" "$stub_dir/herdr" "$test_root/running/claude"

export PATH="$stub_dir:$PATH"
export HERDR_LOG="$test_root/herdr.log"
export CLAUDE_ARGS="$test_root/claude-args"
export BATON_WORKTREE_DIR="$test_root/worktrees"
export BATON_CONF="$test_root/baton.conf"
export BATON_RULES="$test_root/rules.md"
export HOME="$test_root/home"
unset HERDR_ENV HERDR_PANE_ID CLAUDE_CONFIG_DIR BATON_AGENTS_DIR NO_COLOR
baton="$repository_dir/bin/baton"

project="$test_root/project"
marker="$project/.baton/s/abcdef12"
mkdir -p "$marker"

board() {
  "$baton" board "$project" >"$test_root/board-output"
}

expect() {
  grep -qF -- "$1" "$test_root/board-output" || {
    echo "board: missing '$1' in:" >&2
    cat "$test_root/board-output" >&2
    exit 1
  }
}

board
expect "(no goal yet)"
expect "stopped"
expect "Stage: waiting for a goal"
expect "The conductor hasn't written an update yet."
! grep -q "Pull request" "$test_root/board-output" || exit 1

printf 'my-goal\n' >"$marker/slug"
touch "$marker/proposal"
board
expect "my-goal"
expect "Stage: proposal phase"
rm "$marker/proposal"
board
expect "Stage: building"
expect "[x] k12k  ttl-config: Read the TTL from config"
mkdir -p "$marker/final"
printf 'review\n' >"$marker/final/phase"
board
expect "Stage: final review"
printf 'PASS\n' >"$marker/final/verdict"
board
expect "Stage: final review passed, waiting for your ok"
printf 'abc123\n' >"$marker/final/approved_commit"
printf 'https://github.com/owner/repo/pull/142\n' >"$marker/pr_url"
board
expect "Stage: approved, publishing"
expect "Pull request: https://github.com/owner/repo/pull/142"
printf 'ready\n' >"$marker/final/phase"
board
expect "Stage: ready to merge"

printf 'Now: \033[31mbuilding\033[0m ttl\007\r\n\033]0;title\007Waiting on you:\tnothing\n\nLatest: done\n' >"$marker/board.md"
touch -t 202601010000 "$marker/board.md"
board
expect "Now: building ttl"
expect "Waiting on you:"$'\t'"nothing"
expect "Latest: done"
grep -Eq '^Updated [0-9]+d ago$' "$test_root/board-output"
! LC_ALL=C grep -q "$(printf '[\001-\010\013-\037]')" "$test_root/board-output" || exit 1
! grep -qF "title" "$test_root/board-output" || exit 1

KATA_DOWN=1 board
expect "Latest: done"

in_terminal() {
  python3 - "$@" <<'EOF2'
import fcntl, os, pty, struct, sys, termios

rows, columns, command = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3:]
child, terminal = pty.fork()
if child == 0:
    fcntl.ioctl(1, termios.TIOCSWINSZ, struct.pack("HHHH", rows, columns, 0, 0))
    os.execv(command[0], command)
output = b""
while True:
    try:
        chunk = os.read(terminal, 4096)
    except OSError:
        break
    if not chunk:
        break
    output += chunk
os.waitpid(child, 0)
sys.stdout.buffer.write(output.replace(b"\r\n", b"\n"))
EOF2
}

visible_lines() {
  python3 -c 'import re, sys; sys.stdout.write(re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", sys.stdin.read()))' <"$test_root/board-output"
}

printf 'Now: one two three four five six seven eight nine ten eleven twelve\n' >"$marker/board.md"
in_terminal 40 24 "$baton" board "$project" >"$test_root/board-output"
[ "$(visible_lines | awk 'length > 24' | wc -l)" -eq 0 ]
visible_lines | grep -q "twelve"
! visible_lines | grep -q "Now: one two three four five" || exit 1

BATON_BOARD_WAIT_SECONDS=0 in_terminal 4 40 "$baton" board --watch "$project" >"$test_root/board-output"
[ "$(visible_lines | awk 'END { print NR }')" -le 4 ]
visible_lines | head -n 1 | grep -q "my-goal"
expect $'\033[H'
expect $'\033[K'
expect $'\033[?25l'
expect $'\033[?25h'
! grep -qF $'\033[2J' "$test_root/board-output" || exit 1

wait_for_board_exit() {
  local attempt=0
  while kill -0 "$board_pid" 2>/dev/null; do
    attempt=$((attempt + 1))
    [ "$attempt" -lt 50 ] || { echo "board --watch did not exit" >&2; exit 1; }
    sleep 0.1
  done
  wait "$board_pid"
  board_pid=""
}

export BATON_BOARD_REFRESH_SECONDS=0.2
BATON_BOARD_WAIT_SECONDS=1 "$baton" board --watch "$project" >"$test_root/board-output" &
board_pid=$!
wait_for_board_exit

BATON_BOARD_WAIT_SECONDS=2 "$baton" board --watch abcdef12 "$project" >"$test_root/board-output" &
board_pid=$!
sleep 0.5
"$test_root/running/claude" &
conductor_pid=$!
printf '%s\n' "$conductor_pid" >"$marker/pid"
sleep 2.5
kill -0 "$board_pid"
expect "running"
kill "$conductor_pid"
wait "$conductor_pid" 2>/dev/null || true
conductor_pid=""
wait_for_board_exit

repo="$test_root/my project's repo"
git init -q -b main "$repo"
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
printf 'x\n' >"$repo/f"
git -C "$repo" add f
git -C "$repo" commit -q -m init

newest_instance() {
  basename "$(ls -dt "$repo"/.baton/s/*/ | head -n 1)"
}

expect_board_pane() {
  local conductor_pane="$1" run_command arguments
  grep -qxF "pane split $conductor_pane --direction right --ratio 0.68 --cwd $repo --no-focus" "$HERDR_LOG"
  run_command="$(sed -n 's/^pane run w1:p2 //p' "$HERDR_LOG")"
  case "$run_command" in
  "exec "*) ;;
  *) echo "the board pane command should exec: $run_command" >&2; exit 1 ;;
  esac
  arguments="$(eval "printf '%s\n' ${run_command#exec }")"
  [ "$arguments" = "$(printf '%s\n' "$baton" board --watch "$(newest_instance)" "$repo")" ] || {
    echo "the board pane command is wrong: $run_command" >&2
    exit 1
  }
}

: >"$HERDR_LOG"
"$baton" start --base main "$repo" >/dev/null 2>&1
grep -q "^agent start" "$HERDR_LOG"
expect_board_pane w1:p1
[ "$(grep -n '^agent start' "$HERDR_LOG" | cut -d: -f1)" -lt "$(grep -n '^pane split' "$HERDR_LOG" | cut -d: -f1)" ]

# The board pane keeps the tab open, so a closed conductor pane has to count as stopped.
HERDR_TAB_OPEN=1 "$baton" board "$(newest_instance)" "$repo" | head -n 1 | grep -q "running"
HERDR_TAB_OPEN=1 HERDR_CONDUCTOR_CLOSED=1 "$baton" board "$(newest_instance)" "$repo" | head -n 1 | grep -q "stopped"
grep -qx "pane get w1:p1" "$HERDR_LOG"

: >"$HERDR_LOG"
HERDR_ENV=1 HERDR_PANE_ID=w9:p9 "$baton" start --base main "$repo" >/dev/null 2>&1
expect_board_pane w9:p9
[ -s "$CLAUDE_ARGS" ]

: >"$HERDR_LOG"
HERDR_ENV=1 "$baton" start --base main "$repo" >/dev/null 2>&1
! grep -q "^pane split" "$HERDR_LOG" || exit 1

: >"$HERDR_LOG"
rm "$CLAUDE_ARGS"
HERDR_SPLIT_FAIL=1 HERDR_ENV=1 HERDR_PANE_ID=w9:p9 "$baton" start --base main "$repo" >/dev/null 2>"$test_root/split-errors"
[ -s "$CLAUDE_ARGS" ]
[ "$(grep -c board "$test_root/split-errors")" = 1 ]
! grep -q "split refused" "$test_root/split-errors" || exit 1

: >"$HERDR_LOG"
HERDR_SPLIT_FAIL=1 "$baton" start --base main "$repo" >/dev/null 2>&1
grep -q "^agent start" "$HERDR_LOG"
! grep -q "^pane run" "$HERDR_LOG" || exit 1

start_with_board() {
  HERDR_ENV=1 HERDR_PANE_ID=w9:p9 "$baton" start --base main "$repo" >/dev/null 2>&1
  board_instance="$(sed -n "s/^pane run w1:p2 .* board --watch \([0-9a-f]*\) .*/\1/p" "$HERDR_LOG")"
  [ -n "$board_instance" ]
}

expect_board_closed() {
  [ "$(grep -cx "pane close w1:p2" "$HERDR_LOG")" = "$1" ] || {
    echo "$2: expected $1 board pane closes in:" >&2
    cat "$HERDR_LOG" >&2
    exit 1
  }
}

: >"$HERDR_LOG"
start_with_board
expect_board_closed 0 "start"
"$test_root/running/claude" &
conductor_pid=$!
printf '%s\n' "$conductor_pid" >"$repo/.baton/s/$board_instance/pid"
"$baton" stop "$board_instance" "$repo" | grep -q "stopped '$board_instance'"
wait "$conductor_pid" 2>/dev/null || true
conductor_pid=""
expect_board_closed 1 "stop"
"$baton" stop "$board_instance" "$repo" | grep -q "isn't running"
expect_board_closed 1 "second stop"

: >"$HERDR_LOG"
start_with_board
"$baton" stop "$board_instance" "$repo" >/dev/null
expect_board_closed 1 "stop after the conductor quit"

: >"$HERDR_LOG"
start_with_board
HERDR_ENV=1 HERDR_PANE_ID=w9:p9 "$baton" resume "$board_instance" "$repo" >/dev/null 2>&1
expect_board_closed 1 "resume"
[ "$(grep -n '^pane close' "$HERDR_LOG" | cut -d: -f1)" -lt "$(grep -n '^pane split' "$HERDR_LOG" | tail -n 1 | cut -d: -f1)" ]
"$baton" remove "$board_instance" "$repo" >/dev/null 2>&1
expect_board_closed 2 "remove"

: >"$HERDR_LOG"
start_with_board
HERDR_TERMINAL=term_someone_else "$baton" stop "$board_instance" "$repo" >/dev/null
expect_board_closed 0 "stop when the pane id now belongs to another terminal"

"$test_root/running/claude" &
conductor_pid=$!
printf '%s\n' "$conductor_pid" >"$marker/pid"
BATON_BOARD_REFRESH_SECONDS=30 "$baton" board --watch abcdef12 "$project" >"$test_root/board-output" &
board_pid=$!
sleep 1.5
kill -0 "$board_pid"
kill "$conductor_pid"
wait "$conductor_pid" 2>/dev/null || true
conductor_pid=""
wait_for_board_exit

printf 'board tests passed\n'
