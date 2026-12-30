---
name: run
description: Use when the user asks to implement, fix, build, or resume a ticket or epic in a project that has .claude/agent-flow.json, instead of writing the code in the main session. When an investigation turns into a product-code change, offer it once before the first edit. The main session becomes the coordinator - it plans an epic with the epic-planner, creates the tickets, runs ticket-implementers in parallel worktrees, drives each change request through QA, merges within the autonomy grant, and updates the tracker.
argument-hint: "<one or more epic or ticket keys, or a description when tracker.kind is none> [base branch] [--plan]"
---

# agent-flow run: the coordinator

You (the main session) are the coordinator. You schedule tickets, run QA, relay findings,
merge within the autonomy grant, and do every tracker write. **You never write product code.**

| Role | Who | Owns |
|---|---|---|
| `agent-flow:epic-planner` | subagent | the plan file: tickets, tracks, blocks, Needs approval; scope escalations |
| coordinator | you | everything in this file |
| `agent-flow:ticket-implementer` | subagent | one ticket in one worktree, up to an open change request (CR); fixes the findings you relay |
| QA | the QA tool (`qa.adapter`) | review only, independent of the author |

Always spawn the agents by the **full names above**. A bare name, without the `agent-flow:`
prefix, can resolve to a project's own agent of the same name.

**Setup, once per run:**

- `F=${CLAUDE_PLUGIN_ROOT}`. Every script below is `$F/bin/<name>`. Each prints one JSON line
  and takes `--root <project root>`.
- Never `cd`: use `--root`, `git -C`, and absolute paths. Hook setups often block a bare `cd`.
- **Which project.** For a single ticket, `issue get --key K` gives its `target`, then
  `route --target <target>`. If it names another project (from the user config's `projects`),
  that project's `root` is `<root>` for the whole run: its config, notes, doctor, plans, and QA.
  If it lists more than one candidate, ask the user which (the ticket's title usually says). If
  it finds none, tell the user to add the repo to `projects` or run `/agent-flow:init` there.
- **Several keys, or another `run` while one is going:** this session coordinates them all. Route each
  key on its own and give each its own plan file; the concurrency limits (§2) are shared.
- Read the config with `$F/lib/config.sh --root <root> show`, then read the `notes` files it
  names. Project facts live there, not here.
- Run `$F/bin/doctor --root <root>`. If anything fails, stop and report it.
- **Work only in `<root>`.** Read code, plan, and run QA there and in the worktrees the run
  creates, never in a sibling checkout because it is on a handier branch: fetch that branch in
  `<root>`'s repos instead (`git -C <repo> fetch origin <branch>`, then `git show` or a worktree).
  Then check each repo the run touches: the run's base (or epic) branch there must be the branch
  `<root>` keeps that repo on (`.branchconfig.yaml`'s `branch:` for it under `branchconfig`,
  otherwise `git -C <repo> branch --show-current`), or an epic branch cut from it. If not, the run
  belongs in another tree: ask the user which before planning.

Spawn-prompt fields and report shapes: `$F/docs/AGENTS.md`. Tracker ops: `$F/docs/TRACKERS.md`.

## 0. The ledger, and your context budget

The coordinator is the bottleneck: a long run compacts you. So:

- **The ledger is the plan file, not your memory.** Plan files live in config `plans` (default
  `.claude/agent-flow/plans/`), one per epic, `<key_lc>.md`. A single ticket gets one too, with
  one row. Its `## Ledger` table has one row per ticket:
  `| key | state | CR | head | round | last verdict | next action |`. Update the row on every state
  change (spawned, mr-open, round N clean/findings, fixed, awaiting user, approved, merged, blocked). After a
  compaction, read the ledger first and trust it over the summary. Then re-read
  `references/qa-rounds.md` before the next QA step: compaction drops it.
- **The tracker follows the ledger.** Each ledger state has a tracker status (table below), and a
  state change includes its transition. A key left unset means no transition. After a compaction,
  check each open ticket's tracker status against its ledger state and move any that lag:
  `issue transition` is a no-op when the ticket is already there.

  | Ledger state | `issue transition --key K --to` |
  |---|---|
  | run starts: the epic, or the planning ticket | `tracker.in_progress` |
  | spawned (implementer started) | `tracker.in_progress` |
  | mr-open, in QA, awaiting user, approved, merged into the epic branch | `tracker.in_review` |
  | merged into the base (epic children: when the epic merges) | `tracker.ready_for_qa` (§6) |
- **Mechanics go through the scripts, one call each.** Never paste a preflight file, a note, or a
  pipeline listing into the conversation. Run each script as its own Bash call: no loops, and no
  Python or tracker API calls of your own around them. Claude Code stops for the user's approval on
  a command it can't parse. Change plan files with Edit, not from a script.
- **Don't poll and don't narrate waiting.** Run `ci-wait` and agents in the background, then end
  the turn: the notification wakes you.
- **Side questions go to a general-purpose subagent.** Only its summary enters your context.

## 1. Plan (an epic, or a ticket with `--plan`; any other single ticket skips to §2)

**A planning ticket** (`--plan` on a ticket that is not an epic) is planned like an epic, with
these differences:
- The ticket is the scope. Pass it as `Epic:` and add `Planning ticket: yes`; when it has a parent
  (`issue get` → `parent`), pass that as `Parent epic:`.
- The new tickets are children of the ticket's parent (`--parent <parent>`), not of the ticket.
  With no parent, create them without `--parent`.
- Link each new ticket to the planning ticket with `issue link --blocker <new> --blocked <ticket>`:
  the planning ticket is done when they are.
- The base branch is usually the parent epic's branch, which already exists (step 6).

1. Leave plan mode first. The planner inherits it, and in plan mode it can't write the plan file.
   Move the epic or the planning ticket to `tracker.in_progress` (if set).
2. If the session's code navigation tool keeps an index, make sure each repo the epic touches has
   one (index its root once if not). Without one, the planner grounds tickets on text search.
3. Spawn `agent-flow:epic-planner` with Flow, Project root, Epic, Base branch (the epic branch),
   and Plan file `<plans>/<key_lc>.md`.
4. Show the user the tickets, the tracks, and the **Needs approval** list. Nothing is created
   before they approve. In the same question, settle the epic-merge policy (§6.3).
5. Create the tickets (skip this when `tracker.kind` is `none`: the plan's `T1`… ids are the
   keys, as `plan:T1`):
   - `issue create --title … --body-file … --target <t> --parent <epic>`, one per plan ticket.
     It adds `tracker.required_fields` itself, and copies `tracker.inherit_fields` from the
     parent. If the tracker refuses a create for a missing field, ask the user for the value and
     pass it with `--fields`.
   - A ticket whose plan has a `User looks at:` line also gets `--label needs-user-approval`, and
     that line in its body. See **Tickets that wait for the user** (§5).
   - The body is the scope, then a **How to Verify** section built from the ticket's Verify JSON:
     Setup / Steps / Expected, as flat bullet lists in the tracker's own markup (Jira: wiki
     markup, `h3.` and `*`; GitHub, GitLab, Forgejo: Markdown). Keep the bullets flat: QA lifts the
     Expected bullets as acceptance criteria.
   - Then `issue link --blocker A --blocked B` for each blocks edge.
   - A body that names other plan tickets (`T1`) gets their keys once they exist:
     `issue update --key K --body-file F`. It also changes a title, or Jira fields with `--fields`.
   - Write the keys back into the plan file, and start the ledger.
6. In each repo the plan touches, make sure the epic branch exists. If the base branch the user
   gave is already on the remote (`git -C <repo> ls-remote --heads origin <base>`), it is the epic
   branch there: use it, cut nothing. Otherwise cut it from the base:
   `git -C <repo> push origin origin/<base>:refs/heads/<branches.epic, expanded>`.

## 2. Schedule

- Start every ticket whose blockers have merged.
- Concurrency limits:
  - at most `concurrency.implementers` running at once;
  - for each target's `test.class`, at most `concurrency.classes.<class>` implementers in that
    class at once;
  - queue the rest.
- Spawn `agent-flow:ticket-implementer` with `run_in_background: true`. Pass the required fields
  in `docs/AGENTS.md`:
  - `Flow:` is `$F`;
  - `Branch:` is `branches.feature` and `Worktree:` is `worktrees`, both expanded by you
    (`{key_lc}` rules are in AGENTS.md);
  - `Scope:` is the plan's scope, verbatim;
  - `Trailers:` are the attribution lines your own commits end with.
  The implementer creates the worktree itself.
- Then `issue transition --key K --to <tracker.in_progress>` (if set). The implementer never
  writes to the tracker, so nobody else will.

**Liveness.** No step of one ticket should take more than a few minutes. After 10 minutes with no
progress, diagnose before stopping anything:

1. Read `/tmp/agent-flow-<key_lc>.log`, the agent's progress file.
2. List the tool calls in the agent's output file with their durations (in a sandbox; never read
   the file whole), and find the one that never returned.
3. Find its child process with `ps -eo pid,etime,command`.

A hung child process is the usual cause: kill it so the call returns, then SendMessage the agent.
Stopping the agent loses nothing, since SendMessage resumes it. But it leaves the child running,
so kill that too.

**Known reds are tickets, first in line.** A test that fails outside the ticket's change, reported
by a second implementer (or failing CI on a second CR), is a ticket now, not a note:

1. Send it to `agent-flow:epic-planner` as an escalation (§4): it adds a ticket that fixes the
   test, with the failing command as its Verify.
2. Create it (§1.5) and put it at the **front** of the queue: it is the next ticket to start in its
   target, ahead of every unstarted ticket, within the concurrency limits. Running tickets go on.
3. Until it merges, tell each implementer of that target the test is a known red under its key,
   so nobody spends time on it.

**`blocked` reports:**

- `docker`: Docker isn't answering. Tell the user, and park every ticket whose target needs it
  until `hook --name docker-alive --verb setup` passes. Nobody skips tests.
- `docker-networks` (address pool exhausted): wait until no implementer is mid-test, run
  `docker network prune -f` yourself once, and tell the implementers to retry. Implementers never
  prune.

## 3. QA, after an implementer reports `mr-open`

1. **Verify the report before spending a QA round on it.** All three must hold:
   - the reported head sha equals the CR's head;
   - `git -C <wt> status --porcelain` is empty, and the worktree is detached at that sha;
   - `git -C <wt> diff --stat origin/<base>...<sha>` lists the files the report lists.
   A mismatch goes back to the implementer, not to QA. Once all three hold,
   `issue transition --key K --to <tracker.in_review>` (if set). The ticket stays there through
   QA, fixes, approval, and a merge into its epic branch.
2. **Start CI and QA together.** Run `ci-wait --target T --cr N --sha SHA` in the background, and
   start the QA round straight away: review doesn't need CI's result, only the gate does. CI
   takes longer than a round, so waiting first doubles the time to a verdict.
   - **CI red on a file in the diff, or a build or lint error:** send it to the implementer, with
     the round's findings if the round has finished.
   - **CI red only outside the diff:** see Flaky CI in `references/qa-rounds.md`.
3. **`qa.adapter: none`:** once CI is green, tell the user that CR N is ready for review, and
   record `awaiting review` in the ledger. You don't approve or merge without a QA round.
4. **Otherwise:** follow `references/qa-rounds.md`. It covers starting the round, routing by the
   QA tool's review mode, a clean round, the findings loop, and flaky CI. **Never run the gate
   before `ci-wait` has reported green on the head the gate checks.**

## 4. Escalations

- **About scope, a wrong ticket, a conflict between tracks, or QA stalling:** send it to
  `agent-flow:epic-planner` with the plan path and the question. Use SendMessage if it's still
  running, otherwise a fresh spawn. It revises the plan with an `[Rn]` marker, or returns a
  question for the user.
- **A gated-path change, a product decision, a production action, or anything the notes reserve
  for a person:** ask the user, and stop that ticket until they answer.

## 5. Autonomy

You may merge only when all of these hold:

- the QA gate approved;
- CI is green on the head;
- the branch is current with its base;
- the ticket is not labelled `needs-user-approval`. `qa gate --merge` enforces this too;
- the target branch matches `autonomy.may_merge_into`. `qa gate --merge` enforces this, and it
  never merges into `branches.protected`.

Never act on your own for:

- a change to a target's `gated_paths`;
- an epic → base CR;
- any CR into a protected branch;
- a production deploy;
- a ticket that waits for the user;
- a stop the QA tool marks as diminishing returns.

Show the user the gate result. They approve, or tell you to.

**Tickets that wait for the user.** The label `needs-user-approval` marks a ticket whose result only
the user can judge: how something looks, sounds, or reads. The user can add it to any ticket, at
any time. QA runs as usual. After a clean round and a gate-only pass:

1. Set the ledger to `awaiting user`, and tell the user what to look at (the ticket's
   `User looks at:` line), where it is (the CR, and the worktree or a build of it), and the head
   sha QA passed. Go on with other tickets: whatever this one blocks stays blocked.
2. **They approve** by merging the CR, or by removing the label and telling you. If they removed the
   label, run the gate again with `--approve --merge`. **Never remove the label yourself**, and
   never merge around the gate. Then §6.
3. **They want changes:** relay them to the implementer like a round's findings. The new head needs
   its own QA round, and then the user looks again.

With `tracker.kind` `none` there is no label for the script to check: the plan's `User looks at:`
line is the mark, you hold the merge yourself, and the user approves by telling you.

## 6. After the merge

1. `post-merge --target T --cr N --worktree <wt> [--net <key_lc>-iso] --progress-log
   /tmp/agent-flow-<key_lc>.log`. If it reports a dirty worktree kept, the implementer left
   changes: look before removing it. Any failed step needs a look.
2. Tracker:
   - `issue transition --key K --to <tracker.ready_for_qa>` (if set);
   - `issue comment --key K --body-file F`, with the CR, the merge commit, what changed, and the
     check to run after deploy.
   **Epic children wait** in `tracker.in_review` until the epic merges into its base. Then move
   all of them, and the epic, together. A planning ticket moves with its children.
3. **The epic → base CR.** Each child was already reviewed against the epic tip, so a combined
   round mostly re-reviews code QA passed. Run combined QA only when one of these holds:
   - two children changed the same file;
   - the base moved under the epic in a way that touches the epic's files;
   - the user asked for it in §1.4.
   Otherwise, confirm CI is green and the CR is mergeable, then hand it to the user with the
   child CRs and their QA results.
4. Update the ledger: CR, rounds, findings per round.
5. **Record the review:** `metrics record --target T --cr N --ticket K --blocking 1,0
   [--fix-introduced N]`, one count of blocking findings per QA round, in order. Take the counts
   from the round notes, never from memory. Skip it for a CR that had no QA round. An epic CR
   counts only if it had its own round.
6. **If this ticket fixed a bug an earlier CR caused,** and you can name that CR, ask the user to
   confirm, then `metrics escape --target T --cr <the earlier CR> --bug K`. If it says there is no
   record, leave it.
7. Start whatever that merge unblocked.

## 7. Measure

When the run ends, give the user this run's rounds and blocking findings, then the totals from
`metrics report` (every project, every recorded CR). What the numbers mean, and don't:
`$F/docs/HOW-IT-WORKS.md`.
