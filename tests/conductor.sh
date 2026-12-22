#!/usr/bin/env bash
set -euo pipefail

repository_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_root="$(mktemp -d)"
trap 'rm -rf -- "$test_root"' EXIT
stub_dir="$test_root/stubs"
mkdir -p "$stub_dir"

cat >"$stub_dir/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$CLAUDE_ARGS"
EOF
cat >"$stub_dir/kata" <<'EOF'
#!/usr/bin/env bash
[ "$1" = health ] && printf '{"ok":true}\n'
exit 0
EOF
chmod +x "$stub_dir/claude" "$stub_dir/kata"

export PATH="$stub_dir:$PATH"
export HERDR_ENV=1
unset HERDR_PANE_ID
export CLAUDE_ARGS="$test_root/claude-args"
export BATON_WORKTREE_DIR="$test_root/worktrees"
export BATON_CONF="$test_root/baton.conf"
export BATON_RULES="$test_root/rules.md"
export HOME="$test_root/home"
mkdir -p "$HOME/.claude"
baton="$repository_dir/bin/baton"

repo="$test_root/repo"
git init -q -b main "$repo"
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
printf 'x\n' >"$repo/f"
git -C "$repo" add f
git -C "$repo" commit -q -m init

# The Stop hook older releases registered is removed; other hooks stay.
cat >"$HOME/.claude/settings.json" <<'EOF'
{"hooks": {"Stop": [
  {"matcher": "", "hooks": [{"type": "command", "command": "/x/.baton/hooks/baton-dispatch.sh"}]},
  {"matcher": "", "hooks": [{"type": "command", "command": "/mine/stop.sh"}]}
]}}
EOF

# Settings: a project override beats baton.conf, which beats the default.
printf 'conductor.model=sonnet\nworker.max-model=sonnet\npermission-mode=acceptEdits\n' >"$BATON_CONF"
mkdir -p "$repo/.baton"
printf 'conductor.effort=high\n' >"$repo/.baton/config"
"$baton" config "$repo" >"$test_root/config-output"
grep -q "model=sonnet effort=high" "$test_root/config-output"
grep -q "worker models    haiku sonnet" "$test_root/config-output"
grep -q "permission-mode  acceptEdits" "$test_root/config-output"

# Keys baton no longer reads, such as the old per-role settings, are named.
printf 'researcher.model=opus\nlayout=tiled\n' >>"$BATON_CONF"
"$baton" config "$repo" 2>"$test_root/config-warnings" >/dev/null
grep -qF "baton: ignoring unknown settings in $BATON_CONF: researcher.model layout" "$test_root/config-warnings"
! grep -q "$repo/.baton/config" "$test_root/config-warnings" || exit 1

"$baton" start --base main --goal "Fix the login timeout" "$repo" >/dev/null 2>&1
marker="$(ls -d "$repo"/.baton/s/*/)"
marker="${marker%/}"
prompt="$(cat "$marker/conductor.prompt.md")"
case "$prompt" in
*"# Conductor"*"Models you may give teammates, cheapest first: \`haiku sonnet\`"*) ;;
*) echo "the conductor prompt doesn't carry the model cap"; exit 1 ;;
esac
grep -qx -- "--model" "$CLAUDE_ARGS"
grep -qx "sonnet" "$CLAUDE_ARGS"
grep -qx -- "--permission-mode" "$CLAUDE_ARGS"
[ "$(tail -n 1 "$CLAUDE_ARGS")" = "Fix the login timeout" ]
python3 - "$HOME/.claude/settings.json" <<'EOF'
import json, sys
commands = [h["command"] for g in json.load(open(sys.argv[1]))["hooks"]["Stop"] for h in g["hooks"]]
assert commands == ["/mine/stop.sh"], commands
EOF

printf 'worker.max-model=gpt\n' >"$BATON_CONF"
if "$baton" start --base main "$repo" >"$test_root/bad-cap-output" 2>&1; then
  echo "an unknown worker.max-model should be rejected"
  exit 1
fi
grep -q "worker.max-model must be one of haiku sonnet opus" "$test_root/bad-cap-output"

# baton cost sums every transcript in the worktree's project dir, counting
# each API message once even when it spans several transcript lines.
worktree="$(cat "$marker/worktree")"
project_dir="$HOME/.claude/projects/$(printf '%s' "$worktree" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$project_dir/s1/subagents"
cat >"$project_dir/s1.jsonl" <<'EOF'
{"type":"user","message":{"role":"user","content":"hi"}}
{"type":"assistant","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":10,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":50}}}
{"type":"assistant","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":10,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":50}}}
not json
EOF
cat >"$project_dir/s1/subagents/agent-a.jsonl" <<'EOF'
{"type":"assistant","message":{"id":"m2","model":"claude-haiku-5-5","usage":{"input_tokens":5,"output_tokens":7}}}
{"type":"assistant","message":{"id":"m3","model":"claude-haiku-5-5","usage":{"input_tokens":5,"output_tokens":3}}}
EOF
"$baton" cost "$repo" >"$test_root/cost-output"
grep -Eq '^claude-opus-5-5 +1 +10 +100 +1000 +50 +-$' "$test_root/cost-output"
grep -Eq '^claude-haiku-5-5 +2 +10 +0 +0 +10 +-$' "$test_root/cost-output"

# Outside a herdr pane, with herdr running, the conductor gets its own herdr
# workspace in the worktree, and stop closes that workspace.
cat >"$stub_dir/herdr" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$HERDR_LOG"
case "${1:-} ${2:-}" in
"status --json") printf '{"server":{"status":"running"}}\n' ;;
"workspace create") printf '{"result":{"workspace":{"workspace_id":"w1"},"tab":{"tab_id":"w1:t1"},"root_pane":{"pane_id":"w1:p1"}}}\n' ;;
"tab get") [ ! -e "$HERDR_LOG.closed" ] || { printf '{"error":{"code":"tab_not_found"}}\n' >&2; exit 1; } ;;
"workspace close") touch "$HERDR_LOG.closed" ;;
"agent start") [ -z "${HERDR_START_TIMEOUT:-}" ] || { printf '{"error":{"code":"timeout","message":"timed out waiting for agent startup"}}\n'; exit 1; } ;;
"pane process-info") printf '{"result":{"process_info":{"foreground_process_group_id":42,"foreground_processes":[{"argv0":"%s","pid":42}]}}}\n' "${HERDR_FOREGROUND:-claude}" ;;
esac
exit 0
EOF
chmod +x "$stub_dir/herdr"
export HERDR_LOG="$test_root/herdr.log"
printf 'worker.max-model=sonnet\n' >"$BATON_CONF"
: >"$CLAUDE_ARGS"
env -u HERDR_ENV "$baton" start --base main "$repo" >/dev/null 2>&1
herdr_marker="$(ls -dt "$repo"/.baton/s/*/ | head -n 1)"
herdr_marker="${herdr_marker%/}"
herdr_worktree="$(cat "$herdr_marker/worktree")"
create_line="$(grep "^workspace create" "$HERDR_LOG")"
case "$create_line" in
*"--cwd $herdr_worktree"*"--env CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1"*"--env BATON_MARKER_DIR=$herdr_marker"*) ;;
*) echo "the herdr workspace is wrong: $create_line"; exit 1 ;;
esac
start_line="$(grep "^agent start" "$HERDR_LOG")"
case "$start_line" in
*"conductor-$(basename "$herdr_marker") --kind claude --pane w1:p1"*"--teammate-mode in-process"*"--append-system-prompt-file $herdr_marker/conductor.prompt.md"*) ;;
*) echo "the conductor wasn't started in the herdr pane: $start_line"; exit 1 ;;
esac
grep -qx "pane rename w1:p1 conductor" "$HERDR_LOG"
[ ! -s "$CLAUDE_ARGS" ]
[ ! -e "$herdr_marker/pid" ]
[ "$(cat "$herdr_marker/tab_id")" = w1:t1 ]
"$baton" status "$repo" >"$test_root/status-output"
grep -q "^$(basename "$herdr_marker")  running" "$test_root/status-output"
"$baton" stop "$(basename "$herdr_marker")" "$repo" >"$test_root/stop-output"
grep -q stopped "$test_root/stop-output"
grep -qx "workspace close w1" "$HERDR_LOG"
"$baton" status "$repo" >"$test_root/status-output"
grep -q "^$(basename "$herdr_marker")  stopped" "$test_root/status-output"

# herdr can time out detecting a conductor that did start. Then the session
# keeps its workspace; only a conductor that isn't running closes it.
rm -f "$HERDR_LOG.closed"; : >"$HERDR_LOG"
HERDR_START_TIMEOUT=1 env -u HERDR_ENV "$baton" start --base main "$repo" >/dev/null 2>&1
slow_marker="$(ls -dt "$repo"/.baton/s/*/ | head -n 1)"
slow_marker="${slow_marker%/}"
! grep -q "^workspace close" "$HERDR_LOG" || exit 1
[ "$(cat "$slow_marker/tab_id")" = w1:t1 ]
"$baton" status "$repo" >"$test_root/status-output"
grep -q "^$(basename "$slow_marker")  running" "$test_root/status-output"
"$baton" stop "$(basename "$slow_marker")" "$repo" >/dev/null

rm -f "$HERDR_LOG.closed"; : >"$HERDR_LOG"
if HERDR_START_TIMEOUT=1 HERDR_FOREGROUND=zsh env -u HERDR_ENV "$baton" start --base main "$repo" >/dev/null 2>&1; then
  echo "start succeeded although the conductor never ran"
  exit 1
fi
failed_marker="$(ls -dt "$repo"/.baton/s/*/ | head -n 1)"
grep -qx "workspace close w1" "$HERDR_LOG"
[ ! -e "${failed_marker%/}/tab_id" ]

# The repository's own rule files are listed to the conductor: the committed
# ones by their worktree path, the ones only in the user's checkout by theirs.
rules_repo="$test_root/rules-repo"
git init -q -b main "$rules_repo"
git -C "$rules_repo" config user.email test@example.com
git -C "$rules_repo" config user.name test
mkdir -p "$rules_repo/src" "$rules_repo/.claude/rules" "$rules_repo/node_modules/pkg"
printf 'fn main() {}\n' >"$rules_repo/src/main.rs"
printf '# readme\n' >"$rules_repo/README.md"
printf 'nested rules\n' >"$rules_repo/src/CLAUDE.md"
printf 'agents\n' >"$rules_repo/AGENTS.md"
printf -- '---\npaths: ["**/*.rs"]\n---\nno narrating comments\n' >"$rules_repo/.claude/rules/01-comments.md"
printf 'ignored\n' >"$rules_repo/node_modules/pkg/CLAUDE.md"
printf 'CLAUDE.local.md\nnode_modules/\n' >"$rules_repo/.gitignore"
git -C "$rules_repo" add .
git -C "$rules_repo" commit -q -m init
printf 'personal\n' >"$rules_repo/CLAUDE.local.md"
"$baton" start --base main "$rules_repo" >/dev/null 2>&1
rules_marker="$(ls -dt "$rules_repo"/.baton/s/*/ | head -n 1)"
rules_marker="${rules_marker%/}"
rules_worktree="$(cat "$rules_marker/worktree")"
rules_block="$(sed -n '/^- Repository rule files/,/^- Models you may/p' "$rules_marker/conductor.prompt.md")"
printf '%s\n' "$rules_block" >"$test_root/rules-block"
grep -qF "  - \`$rules_worktree/AGENTS.md\`" "$test_root/rules-block"
grep -qF "  - \`$rules_worktree/src/CLAUDE.md\`" "$test_root/rules-block"
grep -qF "  - \`$rules_worktree/.claude/rules/01-comments.md\`" "$test_root/rules-block"
grep -qF "  - \`$rules_repo/CLAUDE.local.md\`" "$test_root/rules-block"
! grep -qF "README.md" "$test_root/rules-block" || exit 1
! grep -qF "main.rs" "$test_root/rules-block" || exit 1
! grep -qF "node_modules" "$test_root/rules-block" || exit 1
[ "$(grep -c '^  - ' "$test_root/rules-block")" = 4 ]

! grep -q "Session rules from the owner" "$rules_marker/conductor.prompt.md" || exit 1

session_rules_repo="$test_root/session-rules-repo"
git init -q -b main "$session_rules_repo"
git -C "$session_rules_repo" config user.email test@example.com
git -C "$session_rules_repo" config user.name test
printf 'x\n' >"$session_rules_repo/f"
git -C "$session_rules_repo" add f
git -C "$session_rules_repo" commit -q -m init
mkdir -p "$session_rules_repo/.baton"
printf 'every review must run the persona-review skill\n' >"$session_rules_repo/.baton/rules.md"
"$baton" start --base main "$session_rules_repo" >/dev/null 2>&1
session_rules_marker="$(ls -dt "$session_rules_repo"/.baton/s/*/ | head -n 1)"
grep -qx "## Session rules from the owner" "${session_rules_marker%/}/conductor.prompt.md"
grep -qx "every review must run the persona-review skill" "${session_rules_marker%/}/conductor.prompt.md"
grep -qx "### For this project" "${session_rules_marker%/}/conductor.prompt.md"
[ "$(grep -c '^### For every project' "${session_rules_marker%/}/conductor.prompt.md")" = 0 ]

printf 'keep commits small\n' >"$BATON_RULES"
"$baton" start --base main "$session_rules_repo" >/dev/null 2>&1
both_rules_prompt="$(ls -dt "$session_rules_repo"/.baton/s/*/ | head -n 1)conductor.prompt.md"
grep -qx "### For every project" "$both_rules_prompt"
grep -qF "From \`$BATON_RULES\`." "$both_rules_prompt"
grep -qx "keep commits small" "$both_rules_prompt"
grep -qx "every review must run the persona-review skill" "$both_rules_prompt"
[ "$(grep -n '^### For every project' "$both_rules_prompt" | cut -d: -f1)" -lt "$(grep -n '^### For this project' "$both_rules_prompt" | cut -d: -f1)" ]
rm "$BATON_RULES"

bare_repo="$test_root/bare-repo"
git init -q -b main "$bare_repo"
git -C "$bare_repo" config user.email test@example.com
git -C "$bare_repo" config user.name test
printf 'x\n' >"$bare_repo/f"
git -C "$bare_repo" add f
git -C "$bare_repo" commit -q -m init
"$baton" start --base main "$bare_repo" >/dev/null 2>&1
bare_marker="$(ls -dt "$bare_repo"/.baton/s/*/ | head -n 1)"
grep -qx "  none found" "$bare_marker/conductor.prompt.md"
! grep -q "Session rules from the owner" "$bare_marker/conductor.prompt.md" || exit 1

printf 'keep commits small\n' >"$BATON_RULES"
"$baton" start --base main "$bare_repo" >/dev/null 2>&1
global_rules_prompt="$(ls -dt "$bare_repo"/.baton/s/*/ | head -n 1)conductor.prompt.md"
grep -qx "## Session rules from the owner" "$global_rules_prompt"
grep -qx "keep commits small" "$global_rules_prompt"
[ "$(grep -c '^### For this project' "$global_rules_prompt")" = 0 ]
rm "$BATON_RULES"

lessons_repo="$session_rules_repo"
latest_prompt() { echo "$(ls -dt "$lessons_repo"/.baton/s/*/ | head -n 1)conductor.prompt.md"; }
grep -qxF -- "- Lessons file: \`$lessons_repo/.baton/lessons.md\`" "$(latest_prompt)"
! grep -q "Lessons from earlier sessions" "$(latest_prompt)" || exit 1
: >"$lessons_repo/.baton/lessons.md"
"$baton" start --base main "$lessons_repo" >/dev/null 2>&1
grep -qxF -- "- Lessons file: \`$lessons_repo/.baton/lessons.md\`" "$(latest_prompt)"
! grep -q "Lessons from earlier sessions" "$(latest_prompt)" || exit 1
printf -- '- run the built binary, not the sources\n' >"$lessons_repo/.baton/lessons.md"
"$baton" start --base main "$lessons_repo" >/dev/null 2>&1
lessons_prompt="$(latest_prompt)"
grep -qx "## Lessons from earlier sessions" "$lessons_prompt"
grep -qF "From \`$lessons_repo/.baton/lessons.md\`" "$lessons_prompt"
grep -qx -- "- run the built binary, not the sources" "$lessons_prompt"
[ "$(grep -n '^## Session rules from the owner' "$lessons_prompt" | cut -d: -f1)" -lt "$(grep -n '^## Lessons from earlier sessions' "$lessons_prompt" | cut -d: -f1)" ]

printf 'conductor checks passed\n'

