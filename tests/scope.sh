#!/usr/bin/env bash
set -euo pipefail

repository_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_root="$(mktemp -d)"
trap 'rm -rf -- "$test_root"' EXIT
export BATON_CONF="$test_root/baton.conf"
export BATON_RULES="$test_root/rules.md"
export BATON_WORKTREE_DIR="$test_root/worktrees"
export BATON_BUDGET_POLL_SECONDS=1 BATON_BOARD_WAIT_SECONDS=0
export HOME="$test_root/home"
export HERDR_ENV=1
unset HERDR_PANE_ID BATON_MARKER_DIR
stub_dir="$test_root/stubs"
mkdir -p "$stub_dir" "$HOME"
printf '#!/usr/bin/env bash\nexit 0\n' >"$stub_dir/claude"
printf '#!/usr/bin/env bash\n[ "$1" = health ] && printf '"'"'{"ok":true}\\n'"'"'\nexit 0\n' >"$stub_dir/kata"
chmod +x "$stub_dir/claude" "$stub_dir/kata"
export PATH="$stub_dir:$PATH"
output="$test_root/output"

refuses() {
  if "$@" >"$output" 2>&1; then
    echo "expected failure: $*"
    cat "$output"
    exit 1
  fi
}

repo="$test_root/repo"
git init -q -b main "$repo"
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
mkdir -p "$repo/lib"
printf 'def square_root(x):\n    return x ** 0.5\n' >"$repo/maths.py"
printf 'one\ntwo\n' >"$repo/lib/notes.txt"
printf 'keep\n' >"$repo/other.py"
git -C "$repo" add -A
git -C "$repo" commit -q -m init
"$repository_dir/bin/baton" start --base main "$repo" >/dev/null 2>&1
marker="$(ls -d "$repo"/.baton/s/*/)"
marker="${marker%/}"
worktree="$(cat "$marker/worktree")"
printf 'goal1\ngoal1\n' >"$marker/conductor-run"
item() { BATON_MARKER_DIR="$marker" bash "$repository_dir/bin/baton-item" "$@"; }
commit_all() {
  git -C "$worktree" add -A
  git -C "$worktree" commit -q -m "$1"
}

# A scope needs a started item, a request for every path, and existing paths.
refuses item scope a1 --none
grep -q "never started" "$output"
item start a1 >/dev/null
item scope a1 >"$output"
grep -q "no scope recorded" "$output"
refuses item scope a1 --add maths.py
grep -q "say which request" "$output"
refuses item scope a1 --for "distance from a to b" --add missing.py
grep -q "not an existing file" "$output"
refuses item scope a1 --for "distance from a to b" --add ../outside
grep -q "inside the repository" "$output"
refuses item scope a1 --for "distance from a to b" --change nolib/
grep -q "not an existing directory" "$output"
refuses item scope a1 --none --for x --add maths.py
grep -q "cannot be combined" "$output"

# Without a recorded scope nothing completes.
printf 'def distance(a, b):\n    return abs(a - b)\n' >>"$worktree/maths.py"
commit_all "Add distance"
refuses item complete a1 "tests pass"
grep -q "no recorded scope" "$output"

# Once work has begun the scope only grows on the owner's words.
refuses item scope a1 --for "distance from a to b" --add maths.py
grep -q "only grow on the owner's say" "$output"
refuses item scope a1 --none
grep -q "only applies before the first change" "$output"
git -C "$worktree" reset -q --hard HEAD~1

# Recorded before the build: additions to maths.py pass, a new file needs no entry.
item scope a1 --for "distance from a to b" --add maths.py >/dev/null
item scope a1 --for "distance from a to b" --add maths.py >/dev/null
[ "$(wc -l <"$marker/items/a1/scope")" -eq 1 ]
printf 'def distance(a, b):\n    return abs(a - b)\n' >>"$worktree/maths.py"
printf 'new\n' >"$worktree/distance_test.py"
commit_all "Add distance"
item complete a1 "tests pass" >/dev/null

# Rewriting the existing function in an additions-only file is refused.
printf 'def square_root(x):\n    return x ** 0.25\ndef distance(a, b):\n    return abs(a - b)\n' >"$worktree/maths.py"
commit_all "Rewrite square root"
refuses item complete a1 "tests pass"
grep -q "maths.py - recorded as additions only, but existing lines were changed" "$output"
grep -q "Only the owner can allow it" "$output"
git -C "$worktree" reset -q --hard HEAD~1

# So is touching, removing or renaming a file the plan never named.
printf 'changed\n' >"$worktree/other.py"
git -C "$worktree" mv lib/notes.txt lib/renamed.txt
commit_all "Stray edits"
refuses item complete a1 "tests pass"
grep -q "other.py - not in the plan" "$output"
grep -q "lib/notes.txt - not in the plan" "$output"
! grep -q "renamed.txt" "$output" || exit 1
! grep -q "distance_test.py" "$output" || exit 1

# The owner's words widen it; a directory entry covers what is under it.
refuses item scope a1 --for "tidy up" --change other.py
grep -q "only grow on the owner's say" "$output"
item scope a1 --for "tidy up" --change other.py --change lib/ --owner "yes, change other.py and the notes" >"$output"
grep -q "scope widened" "$output"
grep -q "owner: yes, change other.py" "$marker/items/a1/scope"
grep -q "widened" "$marker/items/a1/log"
item complete a1 "tests pass" >/dev/null
tip="$(git -C "$worktree" rev-parse HEAD)"

# A PASS needs an Unrequested section in its report.
mkdir -p "$marker/reports" "$marker/docs/goal"
printf '# review\n' >"$marker/reports/bare.md"
printf '# review\n\n## Unrequested\nNothing.\n\n## Done\n- held\n' >"$marker/reports/review.md"
refuses item review a1 PASS --commit "$tip" --report "$marker/reports/bare.md"
grep -q "no '## Unrequested' section" "$output"
item review a1 CHANGES --commit "$tip" --report "$marker/reports/bare.md" >/dev/null
item review a1 PASS --commit "$tip" --report "$marker/reports/review.md" >/dev/null

# An item that adds only new files records --none; touching anything existing is then refused.
item start a2 >/dev/null
item scope a2 --none >"$output"
grep -q "changes no existing file" "$output"
printf 'more\n' >>"$worktree/other.py"
commit_all "Sneak an edit in"
refuses item complete a2 "tests pass"
grep -q "other.py - not in the plan" "$output"
git -C "$worktree" reset -q --hard HEAD~1
printf 'fresh\n' >"$worktree/fresh.py"
commit_all "Add a fresh file"
item complete a2 "tests pass" >/dev/null
tip="$(git -C "$worktree" rev-parse HEAD)"
item review a2 PASS --commit "$tip" --report "$marker/reports/review.md" >/dev/null

# The final review holds the whole branch to the recorded scopes.
item final-start >/dev/null
printf '## Asked and delivered\n\nall delivered\n' >"$marker/docs/goal/owner-guide.md"
printf 'def square_root(x):\n    return 0\n' >"$worktree/maths.py"
commit_all "Break square root in finalization"
tip="$(git -C "$worktree" rev-parse HEAD)"
refuses item final-review PASS --commit "$tip" --report "$marker/reports/review.md"
grep -q "changes existing code that no plan named" "$output"
grep -q "maths.py - recorded as additions only" "$output"
refuses item scope goal1 --for "fix" --change maths.py
grep -q "only grow on the owner's say" "$output"
item scope goal1 --for "square root should return 0" --change maths.py --owner "make square root return 0" >/dev/null
[ ! -d "$marker/items/goal1" ]
item final-review PASS --commit "$tip" --report "$marker/reports/review.md" >/dev/null

# Baton writes the list of changed existing code itself, from git.
changed="$marker/docs/goal/changed-existing.md"
grep -q "Nobody on the team wrote or edited it" "$changed"
grep -qF -- '- `maths.py` +1 -1 - for: square root should return 0 - added after the plan, on the owner'"'"'s words: "make square root return 0"' "$changed"
grep -qF -- '- in: `def square_root(x):`' "$changed"
grep -qF -- '- `lib/notes.txt` removed or renamed - for: tidy up' "$changed"
grep -qF -- '- `other.py` +1 -1 - for: tidy up' "$changed"
grep -q "Existing files with lines changed or removed: 3. Existing files only added to: 0. New files: 3. Not in any plan: 0." "$changed"
! grep -q "fresh.py" "$changed" || exit 1
item changed >"$output"
cmp -s "$output" "$changed"

# The proposal's Hand-test line decides whether a hand-test file is needed.
printf '# Solution proposal\n\n## What done means\n\nHand-test: full - it changes what runs\n' >"$marker/docs/goal/solution-proposal.md"
refuses item final-review PASS --commit "$tip" --report "$marker/reports/review.md"
grep -q "hand-test is missing" "$output"
printf '# Solution proposal\n\n## What done means\n\nHand-test: once - one page\n' >"$marker/docs/goal/solution-proposal.md"
refuses item final-review PASS --commit "$tip" --report "$marker/reports/review.md"
grep -q "hand-test is missing" "$output"
printf '# Solution proposal\n\n## What done means\n\nHand-test: nonesuch\n' >"$marker/docs/goal/solution-proposal.md"
refuses item final-review PASS --commit "$tip" --report "$marker/reports/review.md"
grep -q "hand-test is missing" "$output"
printf '# Solution proposal\n\n## What done means\n\nHand-test: none - nothing that runs changes\n' >"$marker/docs/goal/solution-proposal.md"
refuses item final-review PASS --commit "$tip" --report "$marker/reports/bare.md"
printf '# review\n\n## Unrequested\nNothing.\n' >"$marker/reports/no-done.md"
refuses item final-review PASS --commit "$tip" --report "$marker/reports/no-done.md"
grep -q "no '## Done' section" "$output"
item final-review PASS --commit "$tip" --report "$marker/reports/review.md" >/dev/null

# An item started before the scope rule existed is not held to it.
rm "$marker/final/phase" "$marker/docs/goal/solution-proposal.md"
item start old >/dev/null
rm "$marker/items/old/scope_required"
printf 'legacy\n' >>"$worktree/other.py"
printf 'x = 1\n' >"$worktree/unplanned.py"
commit_all "Legacy item"
item complete old "tests pass" >/dev/null
tip="$(git -C "$worktree" rev-parse HEAD)"
item review old PASS --commit "$tip" --report "$marker/reports/review.md" >/dev/null
item final-start >/dev/null
item final-review PASS --commit "$tip" --report "$marker/reports/review.md" >/dev/null

printf 'scope checks passed\n'
