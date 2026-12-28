<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/02-reversed-lockup.svg">
    <img alt="baton" src="assets/logo/01-primary-lockup.svg" width="560">
  </picture>
</p>

# baton

Talk to one Claude Code agent, the **conductor**, and let it run a team of
engineers for you.

You tell the conductor what you want built or which issue you want fixed. It
behaves like a principal engineer: it works out the real problem, decides how
the team should approach it, picks the model for every piece of work (Haiku,
Sonnet or Opus), and stays in conversation with each teammate while it works,
questioning findings, correcting code that doesn't fit the codebase, and
pulling in the principal when it needs a second senior opinion. Then it brings
you the bottom line: the recommendation, your real options, and what needs
your decision, so you don't have to review everything yourself.

```
            ┌───────────── you ─────────────┐
            │  goal · approval · decisions   │
            ▼                                │ bottom line
        conductor (opus) ────────────────────┘
   chooses a model per task, stays in the conversation, corrects, decides
     │          │            │              │               │
 researcher     principal     implementer      reviewer       tester
 haiku/sonnet   opus/sonnet   sonnet (opus)    sonnet/opus    sonnet
 root cause     scope,        builds, checks   independent    runs it as
                proposal,     in at plan,      verdict        it ships
                design,       commit
                advice
```

Every goal starts with a [proposal phase](#the-proposal-phase): the team
investigates and the conductor brings you a recommendation and a proposed
backlog. Nothing is built until you approve it. After that the conductor
delivers the backlog on its own, item by item, as reviewed commits on the
session's branch, then stops with a one-page guide to what the team did:
nothing is pushed, and no pull request opened, until you say ok.

Baton is built on Claude Code's [agent teams](https://code.claude.com/docs/en/agent-teams):
the conductor is the team lead, and each role is a teammate it spawns from an
agent definition baton generates. Baton itself provides the roles' prompts, the
isolated session worktree, the kata backlog, and the commit and PR checks
(`baton-item`) that keep the work honest.

- [Quick start](#quick-start)
- [How a session works](#how-a-session-works)
- [Requirements](#requirements) · [Install](#install)
- [Usage](#usage)
- [Configuration](#configuration)
- [How it works](#how-it-works)
- [Environment variables](#environment-variables) · [Tests](#tests)

## Quick start

```sh
git clone <this repo> ~/.baton
~/.baton/install.sh          # then open a new shell

cd ~/code/my-project
kata init                    # once per project
baton start                  # from a herdr pane: the conductor opens in that pane
```

Tell the conductor your goal, or describe an issue (`baton start --goal "..."`
does the same from the command line). It comes back with a proposal and a
desktop notification. Reply to approve it or ask for changes. Once you
approve, it builds the backlog and works through it, then comes back with the
finished branch and its [owner's guide](#the-owners-stop) before it pushes.

## How a session works

### You talk to the conductor

The conductor is the only agent that talks to you. It reports conclusions,
not transcripts:

```
Bottom line: sessions expire because the refresh job reads the old TTL key
Recommendation: read the TTL from the session config, migrate the old key
Tradeoffs: bump the TTL (hides the bug), rewrite refresh (too big for the gain)
Backlog: ttl-config - read TTL from config / ttl-migrate - migrate old key (checkpoint)
Decide: keep the old key readable for one release? (default: yes)
  - yes: sessions created before the upgrade keep working; one release of extra code
  - no: simpler change; anyone signed in before the upgrade is logged out once
Cost so far: opus 41k out, sonnet 120k out, haiku 18k out
```

### The board

The board shows where a session stands without scrolling the chat: its goal,
whether it is running, the stage (waiting for a goal, proposal phase,
building, final review, waiting for your ok, publishing, ready to merge), the
pull request, the conductor's latest update (what is happening now and what is
waiting on you) and the backlog.

In herdr, `start` and `resume` open it in a pane to the right of the
conductor, and the pane closes when the session stops. Outside herdr, run
`baton board --watch` yourself in another terminal. Without `--watch` it
prints once.

### It chooses the model for every task

You don't assign models. For each task the conductor picks the cheapest model
that can do it well:

| Model | Typical work |
|---|---|
| **haiku** | mapping where code lives, listing call sites, summarising the repo's rules and tooling, running tests and reporting failures |
| **sonnet** | investigation with a clear question, implementing an approved design, routine reviews |
| **opus** | stubborn root causes, proposals and designs with real architectural tradeoffs, review of risky changes, consultations |

When a teammate fails at something twice, the conductor replaces it with one
on the next model up. `worker.max-model` in `baton.conf` caps what it may use.

### It stays in the conversation

Teammates don't run hands-free:

- **Researchers** send their top hypotheses before tracing them, and the
  conductor pushes back until a root cause is backed by evidence.
- **The principal** checks its direction with the conductor before writing,
  and is the conductor's colleague for hard calls: the conductor consults it,
  debates it, then decides.
- **The implementer** sends its plan and waits for a "go", and waits again
  before committing with its diff stat, verification results and deviations.
  The conductor corrects it at either point ("this doesn't follow the
  error-handling pattern in `src/lib/result.ts`").
- **The conductor never reads code itself.** When a claim or a change needs
  checking, a checker teammate on Haiku (Sonnet when it takes judgement) reads
  the code and answers in three lines, so diffs never fill the conductor's
  context.
- **The reviewer** reviews independently, traces what existing features a
  change reaches and measures latency where it matters, and the conductor
  challenges a verdict that isn't backed by evidence.

### It keeps to the repository's rules

At the start of a session a Haiku teammate summarises the repository's rules
(`CLAUDE.md`, contributing guides, lint and test commands, visible
conventions) into a short house-rules brief that every teammate gets. Teammates
also load `CLAUDE.md` themselves, like any Claude Code session.
Baton also finds the repository's rule files itself (`CLAUDE.md`,
`AGENTS.md`, `.claude/rules`, `.cursor/rules` and the like, including ignored
ones such as `CLAUDE.local.md`), lists them to the conductor, and makes them
binding: teammates read the ones that apply in full, and the reviewer checks
the diff against them.

Instructions about how sessions in a project must work, rather than code rules
you would commit, go in `.baton/rules.md` in the project. Baton puts the text
into the conductor's prompt, the conductor quotes the relevant rules in
teammates' briefs, and every review report must have a `## Session rules`
section or `baton-item` refuses its PASS. For example, a rule requiring the
persona-review skill in every review.

`.baton/lessons.md` in the project holds what earlier sessions learned. Baton's
sessions write it, one line per lesson, and every later session in the project
reads it. You can edit or delete lines. `rules.md` stays yours alone.

Rules for every project go in `rules.md` in baton's own directory, next to
`baton.conf` (git-ignored like it; `BATON_RULES` points elsewhere). Both files
apply when both exist, and a project rule wins where the two conflict.

### It keeps to what you asked

A model that adds a second function you didn't ask for, or rewrites one you
already had, looks helpful and is hard to spot afterwards. Baton sorts
everything the team wants to do into three kinds, whatever model is doing it:

- **The request implies it** (you asked for an app, it needs its pages): the
  team goes ahead.
- **Extra** (a second function like the one you asked for, a tidy-up nearby):
  never built. If the team thinks it is worth having, it is listed for you at
  the end as a suggestion.
- **A change to something that already exists and that you didn't ask about:**
  the work stops and the conductor asks you first. The conductor may not
  approve it for you, and neither may any teammate.

Part of this is in baton's own code, where no model can argue with it:

- Before an item is built, the conductor records which existing files the
  approved plan touches (`baton-item scope`), each as *additions only* or
  *existing lines change*, and the request it serves. New files need no entry.
- `baton-item complete` refuses a commit that changes any other existing
  file, or that changes or removes existing lines in an additions-only file.
  After the build has begun the list grows only with your own words on record.
  The final review holds the whole branch to the same lists.
- Every review report needs a `## Unrequested` section, and unrequested work
  is a blocker, not a remark.
- When the final review passes, baton writes
  `.baton/s/<id>/docs/goal/changed-existing.md` itself, from git: every
  existing file that changed, how many lines, the function git places the
  change in, the request it was recorded for, and whether it was added after
  the plan on your say. Nobody on the team writes or edits that file.

What code cannot see is whether an edit inside a file the plan named was
needed. That is the reviewer's call, and the reason the list is sent to you.

### It watches the clock

Each stage has a time budget: 30 minutes for the proposal phase, 60 for each
backlog item, 90 for the final review (see [Configuration](#configuration)).
Baton times them from its own records, not from what an agent reports. A
watcher started with the session notifies you when a stage runs over, and
again each time another budget's worth of time passes, and the board shows
`Time: 72m of 60m - over budget`. Time spent waiting for your answer counts.

By default an overrun only tells you. With `budget.on-overrun=pause`, the
team's `baton-item` commands refuse until you run `baton extend`, so the work
stops and the conductor reports why it took longer.

### It watches the cost

Every conductor turn re-reads its whole context at Opus prices, so the
conductor takes as few turns as it can and keeps code out of its context:
teammates message it only at check-ins or with a question, idle notices get no
reply, and code is read by cheap checkers. Beyond that: cheap models for
mechanical work, warm teammates reused rather than respawned, paths passed
instead of documents pasted, a cap on review rounds, and teammates shut down
when their item closes. Every stop report includes the
session's token use, and `baton cost` shows it at any time.

### The roles

| Role | Job |
|---|---|
| **conductor** | Your point of contact. Plans the approach, chooses models, supervises, consults, decides, owns the kata backlog. Does no hands-on building. |
| **researcher** | Finds how the code works today and, for a problem, its root cause. Technical Brief. |
| **principal** | Settles product scope and open questions. Solution Proposals, Implementation Designs, and advice to the conductor. |
| **implementer** | Builds, verifies and commits one item at a time, as the commits the design planned. The only role that commits. |
| **reviewer** | Independent review of a proposal or an implementation, commit series and impact on existing features included: PASS or CHANGES REQUIRED. Writes the owner's guide at the final review. |
| **tester** | Runs the finished branch the way it ships and checks it as a user would. Writes the hand-test. |

The prompts live in `prompts/`. `team-protocol.md` is appended to every
teammate's prompt and defines how it talks to the conductor.

## Requirements

- [Claude Code](https://code.claude.com/), logged in. Baton turns on agent
  teams (`CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`) for its own sessions only.
- [`kata`](https://github.com/kenn-io/kata): the backlog lives in kata issues.
  Run `kata init` once per project. On a shared repository you can leave
  `.kata.toml` uncommitted: `baton start` keeps it out of git with
  `.git/info/exclude` and copies it into each session worktree. Revert the
  `.kata.local.toml` line `kata init` adds to `.gitignore` too.
- [`gh`](https://cli.github.com/), authenticated: only when the base is on a
  GitHub remote, where the goal ends in one pull request.
- [`herdr`](https://herdr.dev/) (recommended). Run `baton start` from a herdr
  pane and the conductor opens in that pane; run it anywhere else while herdr's
  server is running and baton opens a herdr workspace for the session. Without
  herdr, the conductor opens in the terminal you started it from.
- `omp` (oh-my-pi), optional: only for
  `--backend omp`. With herdr, run `herdr integration install omp` once so
  herdr tracks omp's turn state.
- `bash` 3.2+, `git`, `python3`.

## Install

```sh
git clone <this repo> ~/.baton
~/.baton/install.sh
```

`install.sh` is idempotent. It makes the scripts executable, creates
`baton.conf` from `baton.conf.example` if you don't have one (your
`baton.conf` is git-ignored), adds `~/.baton/bin` to your `PATH` in
`~/.zshrc` or `~/.bashrc`, and removes the Stop hook older baton releases
registered in `~/.claude/settings.json`.

Every `baton start` and `resume` writes the role agent definitions to
`~/.claude/agents/baton-<role>.md` from `prompts/`. Baton never overwrites a
file there that it didn't generate.

### Updating

```sh
baton update
```

Pulls the latest baton into your install (fast-forward only). It stops on
local changes to baton's files, a branch that doesn't track GitHub, or local
commits GitHub doesn't have. A running session keeps the prompts it started
with until you `baton stop` and `baton resume` it.

## Usage

```
baton start [--base BRANCH] [--think] [--goal TEXT] [--alias NAME]
            [--backend claude|omp] [DIR]
                             Start a session for DIR (default: cwd) in its own git worktree
                             and branch, and open the conductor (in this herdr pane, or a new
                             herdr workspace)
baton status [REF] [DIR]     List every session for DIR, running or stopped;
                             with REF, show that session in full
baton board [--watch] [REF] [DIR]
                             Show where a session stands; --watch redraws until it stops
baton resume [--alias NAME] [--backend claude|omp] [REF] [DIR]
                             Reopen a stopped session's conductor
baton stop [REF] [DIR]       End a running session's conductor
baton remove [REF] [DIR]     Stop and delete a session's Baton files and its worktree
baton cost [REF] [DIR]       Token use of a session, per model
baton extend [MINUTES] [REF] [DIR]
                             Give the stage a session is in more time than its budget
                             (default: the stage's budget again)
baton config [DIR]           Show the resolved settings for DIR
baton update                 Pull the latest baton into this install
```

`REF` is a session id or, once the conductor has named the goal, its slug. It
is optional when `DIR` has one session. A directory can have several
sessions, each with its own worktree and marker dir under
`DIR/.baton/s/<id>/`. `baton start` adds `.baton/` to the repository's local
`.git/info/exclude`.

### The proposal phase

1. The conductor creates the goal's kata issue and tells you, in a few lines,
   how it understood the goal.
2. A researcher investigates; for a reported problem, until the root cause is
   established.
3. The principal settles product scope and open questions, and writes a **Solution Proposal**: the real options (just one
   when only one is reasonable), a recommendation, the smallest backlog that
   delivers the goal, every way it changes what works today, and the decisions
   you should confirm.
4. When the goal has a real design choice or carries risk, the reviewer
   critiques the proposal once and the principal answers each point. The
   conductor decides whether a critique is needed and tells you up front.
5. The conductor brings you the bottom line and waits.

Reply with a question, a revision (which gets a fresh critique if it had
one), or an approval. On approval the conductor creates the backlog from the proposal and
starts delivering. Until then `baton-item start` refuses to begin any build.
Briefs, proposals and reviews live in the session's marker dir
(`.baton/s/<id>/docs/`) and are never committed.

### What done means

The proposal says what finished means for this goal and how it gets deployed,
and how much of a hand-test the goal needs, on a `Hand-test:` line you approve
with the proposal:

| Level | For | What happens |
|---|---|---|
| `full` | anything that changes how the product starts, deploys, migrates or stays running, or touches auth, billing or data | The tester runs it the way it ships, deploys it over the old version, restarts it at least three times, and runs it for hours when done means so |
| `once` | a change a user sees or calls, with nothing about start-up or deployment | The tester starts it once and checks it as a user would. No restarts, no long run |
| `none` | nothing that runs in production changes (documentation, a test, a function nothing calls yet) | No tester. The final review is one step and the tests are the evidence |

A proposal without the line gets the full hand-test. For `full` and `once` the
tester checks it as a user would (in a browser for a web UI) and records every
difference from production in `.baton/s/<id>/docs/goal/hand-test.md`, with the
commit it ran, and `baton-item` refuses the final PASS without it. The final
review report always says what was checked under `## Done`. A level smaller
than the goal needs is a blocker in the proposal critique and in the final
review.

### The owner's stop

When the backlog is done and the final reviewer has passed the whole branch
(code, acceptance criteria, rule files and the commit series, read top to
bottom), the conductor stops, always, also with `--think`. It sends you the path
of the **owner's guide**, `.baton/s/<id>/docs/goal/owner-guide.md`, written by
the final reviewer, with its bottom line and every gap it lists, and sends a
desktop notification. The guide is written for someone who has not followed the
session: plain words, no commit hashes or function names, at most 600 words.

```
Bottom line          what a user can do now, how many of the things you asked for were delivered, what you do next
Asked and delivered  one line per thing you asked for: Done, Partly or Not done, gaps first
Needs you            what to decide, check by hand or know before you say ok
Try it               up to three steps to see it working
Suggested, not built what the team thought worth adding and left out because you didn't ask
More                 where the full final review report and the list of changed existing code are
```

With the guide the conductor sends you the path of `changed-existing.md`,
[baton's own list](#it-keeps-to-what-you-asked) of the existing code the
branch changed, and each file in it whose existing lines changed.

The list of things you asked for comes from the proposal, which opens with
"What you asked for", "What you will get" and "What you will not get", plus
anything you ask for later. A request that is missing or half built without
your agreement fails the final review. Commits, verification, impact, decisions
and size are in the final review report, `docs/goal/final-review.md`.
`baton-item` refuses a final PASS without a guide in this shape, without
`## Unrequested` in the report, or while the branch changes an existing file
outside every recorded scope. When the proposal has a `## What done means`
section, it also refuses one without `## Done` in the report or, unless the
level is `none`, without a hand-test that has `## Differences from production`
and a `Commit:` or `Rechecked:` line for the reviewed commit.

Your reply decides what happens next:

- **"ok"**: the conductor records your approval (`baton-item approve`),
  comments `approved by owner: <sha>` on the goal issue, and has the
  implementer push and open the draft PR, whose body is built from the guide.
  Without a GitHub remote it closes the goal and reports the branch.
- **A question**: answered from the guide and the reports; nothing changes.
- **"change X"**: back to the implementer. Before the first push the fix is
  folded into whichever commit of the goal it belongs to; the final review runs
  again on the new range and you get an updated guide.

Pushed history is never rewritten. After the push, a fix (failing CI, PR
feedback) is a new commit with a meaningful message, re-reviewed and shown to
you again; approval is per commit, and `publish` only pushes an approved tip.

### Session worktrees

`DIR` must be a git repository. Each `baton start` creates a branch
`baton/<uuid>` and a git worktree for it (under `~/.baton-worktrees/`, or
`$BATON_WORKTREE_DIR`), then opens the conductor inside that worktree; every teammate works there too. Your own
checkout, branch, and uncommitted changes are never touched, and two sessions
never share files. The marker dir stays under `DIR/.baton/s/<uuid>/`, and every
`baton` command still works from inside a session's worktree.

The session branch starts from `--base`:

- `--base main` starts from that local branch's committed tip.
- `--base origin/main` first fetches that branch, then starts from it.
- Without `--base`, baton uses the remote's default branch (`origin/HEAD`). If
  that can't be determined, for example in a repository with no remote, it
  stops and asks for `--base`.
- Tags and commit ids are rejected. With several remotes, name the remote
  (`--base origin/main`) instead of a bare local branch.

The base, its commit, and its remote are recorded in the marker dir
(`base_branch`, `base_ref`, `base_commit`, `remote`), along with `pr_repo`
when the base is on a GitHub remote.

### One goal, one PR

A session works **one goal**, and a goal ends in **one pull request**. Once
the conductor has taken a goal it refuses a second one and tells you to run
`baton start --goal "..."`, which gives that goal its own worktree, branch and
PR. Follow-up changes to the same goal are fine.

When the base is on a GitHub remote the goal ends in one draft pull request
into the base branch; without one (no remote, or a remote that isn't GitHub),
it ends with the commits on the session branch, ready locally. The
conductor's backlog items are review steps, not PRs: the implementer commits
each item directly on the session branch, the reviewer checks that exact
commit, and only a PASS lets the next item start. Nothing is pushed per item.
The commits are planned in the principal's design (each one purpose and
building on its own, with the why in its body). Per item, the implementer
and reviewer run the fast checks, the tests that cover the change and the
tests guarding the existing features it reaches, plus a before/after
measurement where latency matters; slow suites (end-to-end, browser, full
integration) and load tests run once, in the final review.
While the commits are
unpushed a review fix is folded into the commit it belongs to
(`git commit --fixup` and an autosquash rebase, then `baton-item complete`
again), so a "fix review" commit never lands.
Baton never merges the PR. If a goal is too big for one PR, split it into
smaller sessions.

`baton start` needs `gh` installed and authenticated when the base is on a
GitHub remote, and stops before creating anything otherwise. `--workflow` is
gone and is an error. Per item, the implementer and reviewer run `baton-item`:

- `start` records the commit the item starts from and refuses unless the
  proposal was approved, the checkout is clean on the session branch, and
  every earlier item passed.
- `complete` records the item's completed commit and its verification summary.
- `review` records the verdict, the reviewed commit, and the report path, in
  the marker dir and as a Kata comment. Reports stay in the marker dir, so a
  review never changes the PR head.

`baton-item check "<command>"` runs a check once per state of the code. A pass
for the same command, directory and checkout content (uncommitted and untracked
files included, ignored ones not) is reused, so a reviewer doesn't repeat what
the implementer just passed on that code; a failure is always run again, and
`--again` reruns a pass. The run keeps going if the caller's shell is killed:
after `BATON_CHECK_WAIT_SECONDS` the command exits 75, and running it again
keeps waiting. It works in any phase and doesn't count as an item.

The conductor accepts a reviewer PASS only when `baton-item gate` confirms the reviewed commit is the item's
completed commit, is the current session tip, and the checkout is clean. The
conductor closes an item only after `baton-item verify` confirms the record.

When the backlog is exhausted the conductor starts finalization
(`baton-item final-start`): the reviewer reviews the combined diff against
the base, runs the full verification once (slow suites included), and records
a final PASS for the clean session tip. The final review and the hand-test run
at the same time, and only the tester starts the product. Nothing is pushed yet. The owner then decides
([the owner's stop](#the-owners-stop)): on their ok the conductor runs
`baton-item approve`, which records the tip they agreed to.

- `publish` pushes the approved tip (never force) and creates the draft PR
  once, or finds and reuses it, including after an interrupted create. It
  refuses any other tip, and refuses when history already pushed was rewritten
  (`complete` does too), so a fix after a push is a new commit that is
  reviewed and approved again. Before the first push, `--branch` renames the
  `baton/<uuid>` placeholder to a conventional name such as
  `feat/venue-shutdown`. A PR that was closed or merged outside the session
  stops the session instead of opening a replacement.
- `ready --wait` marks the same PR ready only if the final PASS and the
  approval are for the PR head and required checks passed. Failing checks go
  back to the implementer; pending checks leave finalization waiting (rerun
  `baton-item ready --wait`). The goal is reported as "ready to merge", not
  "shipped".

A session without a GitHub remote gets every command except `publish` and
`ready`, which say there is nowhere to publish.

Sessions started by an older baton keep working on resume: one that used
the old `feature` workflow follows these rules from its current state
(anything already pushed stays as it is), and one that used the `worktree`
workflow continues on its session branch, leaving its per-item branches
alone. An instance with no worktree (from before session worktrees) is
refused on resume; `baton remove` it.

`resume` leaves the checkout alone but refuses if it is on a different branch
than the session branch, then prints `baton-item status` (items, approval,
publication, PR, finalization). `remove` also refuses while commits on the
session branch aren't on the remote (for a session with a PR); the PR may
stay open.

A worktree is a fresh checkout, so it doesn't contain ignored files. `.env`
files, installed dependencies, databases, and port numbers are not shared or
isolated for you.

`baton stop` ends the conductor and keeps the checkout, branches, and state.
`baton resume` reopens the conductor in the same checkout. If startup
fails partway, the checkout is kept so `resume` can retry or `remove` can
clean up.

`baton remove` stops the session if it's running and any `baton-item check` it
left running, deletes the worktree, then
deletes only `DIR/.baton/s/<uuid>/`. It refuses if the worktree has uncommitted
changes or ignored files (such as a hand-copied `.env`). The `baton/<uuid>`
branch stays, so pushed or unpushed work isn't lost. Other runs, project files, kata items, and agent
transcripts stay.


### Resuming

`baton resume` reopens the conductor with a message telling it where the
session stands, so it picks up without being prompted. It is a fresh
conversation: Claude Code doesn't bring back agent-team teammates, so the
conductor spawns new ones as it needs them. Continuity comes from what's
durable: the kata backlog and its comments, the marker dir (briefs, reviews,
`baton-item` records), the worktree, and the **session log**
(`.baton/s/<id>/docs/session-log.md`), where the conductor writes down what you
asked for, what was decided and what it is waiting on you for.

The resume message names the stage the session was in: proposal, an item in
flight, final review underway, your ok pending, approved, or finished. The
conductor's first reply is always the same recap (goal, done, now, waiting on
you, next). Work that was in flight continues; anything waiting on you stays
waiting.

### Claude Code accounts (`--alias`)

To run a session on another Claude Code account, map a name to that
account's config dir in `baton.conf`:

```
alias.claude2=~/.claude-secondary
```

`baton start --alias claude2` (or `--alias=claude2`) then runs the conductor
with `CLAUDE_CONFIG_DIR` set to it, installs the role agents there and marks
the worktree trusted there. The alias is saved in `DIR/.baton/alias`, so later
`start`s and `resume`s in that directory use it too; `--alias claude` goes back
to plain `claude`, which is also the default when nothing is saved. Because a
resume is a fresh conversation, a session can switch accounts between
resumes, and `baton cost` counts the transcripts of every configured alias.

An alias can also point Claude Code at another Anthropic-compatible API,
such as z.ai's GLM models:

```
alias.zai=~/.zai
alias.zai.base-url=https://api.z.ai/api/anthropic
alias.zai.token-env=ZAI_API_KEY
```

The conductor then runs with `ANTHROPIC_BASE_URL` set to `base-url` and
`ANTHROPIC_AUTH_TOKEN` set to the value of the variable `token-env` names,
which must be exported wherever you run `baton start`/`resume`; baton refuses
to launch if it's empty rather than fall back to Anthropic's API. Teammates
inherit both. baton only ever asks for `haiku`, `sonnet` or `opus`, so map
those to the provider's models in the alias's `settings.json`:

```json
{
  "env": {
    "ANTHROPIC_DEFAULT_OPUS_MODEL": "glm-...",
    "ANTHROPIC_DEFAULT_SONNET_MODEL": "glm-...",
    "ANTHROPIC_DEFAULT_HAIKU_MODEL": "glm-..."
  }
}
```

In a herdr workspace the token is passed to the conductor's pane on the
`herdr workspace create` command line.

`permission-mode=auto` doesn't work against another provider: its safety
check only runs on Anthropic's API, so Claude Code refuses every command.
Use `default`, `acceptEdits` or `bypassPermissions` for such an alias. With
`bypassPermissions`, Claude Code asks once per config dir to accept the mode;
answer it in a session started from a herdr pane, since a new herdr workspace
treats the question as a failed startup.

### The omp backend (`--backend`)

`baton start --backend omp` (or `backend=omp` in `baton.conf`) runs the
conductor and its team on omp (oh-my-pi) instead of
Claude Code. A session records its backend in `.baton/s/<id>/backend`, and
`baton resume --backend claude|omp` switches a stopped session to the other
one; without the flag, resume keeps the session's backend. On omp the tiers map
to fixed models, and the conductor and `worker.max-model` keep using the tier
names:

| Tier | omp model |
|---|---|
| haiku | `kimi-developer/kimi-k2.6` |
| sonnet | `kimi-developer/kimi-k2.7-code` |
| opus | `kimi-developer/kimi-k3` |

`teammate-mode`, `permission-mode` and `--alias` are Claude Code only; `--alias`
with omp is an error, and a saved alias doesn't affect an omp session.

### `--think`

`baton start --think` makes the run autonomous: during delivery the conductor
asks you nothing, and teammates decide product questions themselves and record
each as `Q -> A` for you to audit. The proposal still waits for your approval.

### Trust and permissions

`start`/`resume` mark the session worktree as trusted in Claude Code's profile,
so the conductor doesn't stall on the trust dialog. Teammates start with the
conductor's permission mode, and their permission prompts appear in the
conductor's terminal. Set `permission-mode` in `baton.conf` (for example
`acceptEdits`) to approve file edits up front, and pre-approve your usual
commands in Claude Code's own permission settings.

### Several items in flight

The conductor keeps up to `BATON_MAX_IN_FLIGHT` backlog items open at once
(default 2), so research and design for the next item can run while the
current one is built. Only one implementer builds at a time, and a `checkpoint`
item always runs alone and stops the run when it passes.

## Configuration

`baton.conf` (copied from `baton.conf.example` by `install.sh`), with
per-project overrides in `DIR/.baton/config`:

| Key | Default | Meaning |
|---|---|---|
| `backend` | `claude` | The agent CLI for new sessions: `claude` or `omp` (see [the omp backend](#the-omp-backend---backend)) |
| `conductor.model` | `opus` | The conductor's model |
| `conductor.effort` | `medium` | The conductor's effort: `low` to `max` |
| `worker.max-model` | `opus` | The most expensive model a teammate may get: `haiku`, `sonnet` or `opus` |
| `teammate-mode` | `in-process` | Claude Code only. Where teammates appear: `in-process` runs them inside the conductor's pane. Claude Code's other modes (`auto`, `tmux`, `iterm2`) need tmux or iTerm2, not herdr |
| `permission-mode` | Claude Code's default | Claude Code only. Passed to the conductor's session, and so to its teammates |
| `alias.NAME` | none | Claude Code only. The Claude Code config dir `--alias NAME` runs on (see [Claude Code accounts](#claude-code-accounts---alias)) |
| `budget.proposal` | `30` | Minutes the proposal phase may take before baton tells you. `0` turns a budget off |
| `budget.item` | `60` | Minutes each backlog item may take, from `baton-item start` to its review PASS |
| `budget.final-review` | `90` | Minutes the final review may take, hand-test included. Raise it when done means a long run |
| `budget.on-overrun` | `notify` | `notify` tells you and lets the work carry on; `pause` also stops the team until you run `baton extend` |

Budgets are read at `baton start` and `baton resume`.

`baton config DIR` shows what a directory resolves to.

## Backlog tracking

The backlog lives in [kata](https://github.com/kenn-io/kata):

- Each goal is one kata issue labeled `baton-backlog`; each backlog item is a
  child issue labeled `backlog-<slug>`, linked to the items it depends on with
  `--blocked-by`.
- Every issue also carries `baton-session-<id>`, so a session only sees its
  own issues even when two pick the same slug.
- Status is kata state: open and unowned is pending, claimed is in flight,
  closed is done. Only the conductor claims, comments decisions on, and closes
  items.

`baton status` lists one line per session, running sessions first, then the
most recently active:

```
SESSION   STATE    GOAL                PROGRESS  PR    ACTIVE
9c191f0d  running  retire-mux-webhook  3/5       #142  2m ago
f9b8a6b9  stopped  root-cause-stall    proposal  -     3d ago
```

`PROGRESS` is closed/total backlog items, or `proposal` until you approve one.
`ACTIVE` is the last time baton wrote to the session's marker dir.
`baton status <id|slug>` shows one session in full: branch,
worktree, pull request and every backlog item. If `BATON_MAX_ITEMS` is set,
the conductor stops after that many items.

## How it works

- `baton start` creates the worktree and marker dir, writes the agent
  definitions, writes the conductor's system prompt (`prompts/conductor.prompt.md`
  plus the session's facts: paths, publication, allowed models, limits) to
  `.baton/s/<id>/conductor.prompt.md`, and starts `claude` in the worktree
  with agent teams enabled. From a herdr pane (`HERDR_ENV` set) it becomes
  `claude` in that pane and records its pid. Otherwise, with herdr's server
  running, it opens a herdr workspace, starts the conductor there as a herdr
  agent, records the workspace and tab, and switches you into herdr. That
  record is how `status`, `stop` and `remove` find the session.
- The conductor spawns teammates with the Agent tool from the
  `baton-<role>` definitions, naming the model per task. Messages between
  them use Claude Code's team mailbox, and arrive without polling.
- On the omp backend, `start` instead writes the role agents to
  `~/.omp/agent/agents/baton-<role>.md` (each lists all three tier models, the
  role's default first) and a settings overlay `.baton/s/<id>/omp.yml`, then
  starts `omp` with `--config`. The conductor spawns teammates with omp's
  `task` tool and messages them with `write agent://<name>`; the overlay allows
  per-spawn models up to `worker.max-model` and keeps idle teammates alive for
  a day instead of omp's 7 minutes.
- `baton-item` records the scope, commit, review, approval and PR evidence of
  a session and refuses steps that would break it. Teammates find the session
  through `BATON_MARKER_DIR` or, when their shell lacks it, a pointer baton
  writes into the worktree's git dir.
- `baton-notify` shows a desktop notification with the baton icon when the
  conductor needs you: `notify-send` on Linux, `terminal-notifier` on macOS.
  Without `terminal-notifier` (`brew install terminal-notifier`) macOS still
  notifies through `osascript`, but without the icon.
- `baton watch-budget`, started in the background by `start` and `resume`,
  is the session's clock. It reads the stage and its start time from the
  marker dir every 30 seconds, notifies on an overrun, and ends when the
  session stops.
- `baton cost` sums token use per model from the Claude Code and omp
  transcripts of every session that ran in the worktree, the conductor and
  its teammates alike. omp rows add a dollar cost from omp's own figures;
  Claude Code rows show tokens only.

## Environment variables

| Variable | Set by | Meaning |
|---|---|---|
| `BATON_ROOT` | `baton` | The session worktree |
| `BATON_MARKER_DIR` | `baton` | The session's `.baton/s/<id>/` dir |
| `BATON_PROMPT_DIR` | you (optional) | Where the `.prompt.md` files live |
| `BATON_CONF` | you (optional) | The global `baton.conf` path |
| `BATON_RULES` | you (optional) | The session rules for every project (default `rules.md` next to `baton.conf`) |
| `BATON_AGENTS_DIR` | you (optional) | Where agent definitions are written (default `~/.claude/agents`) |
| `BATON_CLAUDE` | you (optional) | The Claude Code command (default `claude`) |
| `BATON_OMP` | you (optional) | The omp command (default `omp`) |
| `BATON_OMP_AGENTS_DIR` | you (optional) | Where omp agent definitions are written (default `~/.omp/agent/agents`) |
| `BATON_WORKTREE_DIR` | you (optional) | Where session worktrees are created (default `~/.baton-worktrees`) |
| `BATON_MAX_ITEMS` | you (optional) | Cap on backlog items per run |
| `BATON_MAX_IN_FLIGHT` | you (optional) | Backlog items open at once (default 2) |
| `BATON_THINK` | you (optional) | `1` turns on autonomous mode, like `--think` |
| `BATON_CHECK_WAIT_SECONDS` | you (optional) | How long `baton-item check` waits on a running check before it exits 75 (default 270) |
| `BATON_CHECK_TIMEOUT_SECONDS` | you (optional) | How long `baton-item ready --wait` waits for PR checks (default 1800) |
| `BATON_CHECK_POLL_SECONDS` | you (optional) | How often it polls them (default 30) |
| `BATON_BOARD_REFRESH_SECONDS` | you (optional) | How often `baton board --watch` redraws (default 5) |
| `BATON_BOARD_WAIT_SECONDS` | you (optional) | How long it waits for the session to be running (default 60) |
| `BATON_BUDGET_POLL_SECONDS` | you (optional) | How often the time-budget watcher looks at the clock (default 30) |

The `BATON_MAX_*` and `BATON_THINK` values are read when you run
`baton start`/`resume` and written into the conductor's prompt; to change one,
`baton stop` and `baton resume` with the new value.

## Tests

Plain bash, no framework: `bash tests/<name>.sh` (`alias`, `board`, `budget`, `check`,
`conductor`, `feature`, `notify`, `omp`, `remove`, `scope`, `status`, `update`, `worktree`). They stub `claude`, `omp`, `herdr`, `kata` and `gh`,
and never launch real agents or touch GitHub.

## Limitations

- Agent teams are an experimental Claude Code feature; baton inherits its
  limits (no teammate resumption, one team per session, teammates can't spawn
  teammates).
- The conductor supervises through check-ins, checkers and the team mailbox.
  It sees what teammates report and what lands in the worktree, not every
  keystroke.
- The scope check works on files and lines. It stops a change to an existing
  file the plan didn't name and a rewrite inside an additions-only file. It
  cannot tell whether a change inside a file the plan marked as changing was
  needed, or stop new lines being inserted into an existing function; those
  rest on the reviewer and on the list baton sends you.
- Your approvals (the final ok, a wider scope) are recorded by the conductor
  on your word in the chat. Baton logs what it was told you said and shows it
  back to you; it cannot verify it.
- Each teammate is its own Claude Code session, so a team costs more tokens
  than one session doing everything; the model routing and limits above are
  what keep that in check.
- Two backends: Claude Code and omp. `--alias` is Claude Code only. `baton
  cost` covers both, with dollar cost for omp and tokens only for Claude
  Code. omp's models are the fixed tier map above.
