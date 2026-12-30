# How agent-flow works

You name a ticket or an epic. Your Claude session coordinates agents that plan it, write the code,
and get it reviewed. It merges only where you have allowed it to, and asks you about the rest.

This page is the overview. The exact rules are in `skills/run/SKILL.md`.

## Who does what

| Role | Does | Never does |
|---|---|---|
| **You** | approve the plan, answer product questions, merge into protected branches | |
| **Coordinator**, your main session | schedules tickets, runs QA, relays findings, merges, updates the tracker | writes product code |
| **Epic planner**, an agent | splits an epic into small tickets, each with checks that prove it works | creates tickets, or writes anything but the plan file |
| **Ticket implementer**, one agent per ticket | writes a failing test, then the fix, and opens a change request | merges, or writes to the tracker |
| **QA**, a separate tool | reviews the change request against the ticket | reviews its own code: it is independent of the author |

## The life of a ticket

```
epic ──> plan ──> you approve ──> tickets
                                     │
ticket ──────────────────────────────┤
                                     v
                 implementer: failing test ──> fix ──> change request
                                     │
                        ┌────────────┴────────────┐
                        v                         v
                       CI                     QA round <──┐
                        │                         │       │ fix
                        │                         ├───────┘ blocking findings
                        └────────────┬────────────┘
                                     v
                                    gate ──> merge ──> clean up, update the tracker
```

1. **Plan.** The planner reads the code and writes a plan file: tickets, what blocks what, and the
   questions only you can answer. Nothing reaches the tracker until you approve. A single ticket
   skips this step unless you pass `--plan`.
2. **Build.** Each ticket gets its own agent in its own git worktree, so tickets that don't depend
   on each other run at the same time and your checkout is left alone. The test must fail for the
   right reason before the fix is written.
3. **Review.** QA and CI start together. Blocking findings go back to the implementer, and QA
   reviews again. Minor findings outside production code are noted, not fixed, because each fix
   needs another review.
4. **Merge.** All of these must hold: QA approved, CI is green on that exact commit, the branch is
   current with its base, the target branch is on your allowed list, and the ticket isn't marked as
   waiting for you. The list starts empty.
5. **Clean up.** The worktree and branch are removed, unless they hold work that was never merged.
   The ticket moves on in the tracker, with a comment saying what to check after deploy.

## When it stops for you

- a merge into a protected branch, or an epic into its base
- a change to a path the project marked as gated
- a product decision, or anything in production
- a ticket labelled `needs-user-approval`: one whose result only you can judge, such as a design or
  a video. The planner proposes these, and you can label any ticket yourself. After QA passes, you
  look at the result, then merge it or remove the label. Tickets it blocks wait until then
- review that has stopped converging

## Why it is built this way

- **The author doesn't review.** A separate panel checks the work against the ticket.
- **State lives in a file.** Each plan file has a ledger with one row per ticket. A long run can fill
  Claude's context and be summarized; the coordinator then reads the ledger, not its memory.
- **Scripts do the mechanics.** Merging, cleaning up, and tracker updates are commands in `bin/` that
  check first and refuse when something is off.
- **Project facts live in the project.** Branches, test commands, and limits come from
  `.claude/agent-flow.json` and the notes it names, not from the plugin.

## One set of commands for every tool

Teams keep tickets and code in different places. The agents don't need to know where: they run the
flow's own commands, and an adapter picked by `.claude/agent-flow.json` turns each one into the right
API calls. There are two separate layers, because tickets and code needn't live together. Code on
GitLab with tickets in Jira is fine.

**Tickets: `bin/issue`,** set by `tracker.kind`:

| Command | What it does | Jira | GitHub, GitLab, and Forgejo issues |
|---|---|---|---|
| `issue get` | reads a ticket, with `--comments` if asked | issue fields | issue and its labels |
| `issue children` | lists an epic's tickets | issues whose parent is the epic | issues labelled `parent:<N>` |
| `issue create` | creates a ticket for a target | the project's required fields are filled in | labels for target, status, and parent |
| `issue update` | changes the title or body, and Jira fields | only the fields given | keeps the lines that hold links |
| `issue comment` | adds a comment | comment | comment (GitLab: note) |
| `issue link` | marks that one ticket blocks another | a `Blocks` link | a `Blocked by #N` line in the body |
| `issue transition` | moves a ticket to a status | finds the workflow transition by name | swaps the `status:` label |

`get`, `create`, `update`, `link`, and `transition` all answer with the same JSON, whichever tracker is
behind them. For example:

```
bin/issue get --root <project> --key ABC-12
{"key":"ABC-12","title":"...","body":"...","state":"open","labels":[],"url":"...",
 "target":"api","status":"In Progress","parent":"ABC-1","blocked_by":["ABC-3"]}
```

Forgejo is supported for tickets only: the code itself must be on GitLab or GitHub.

With `tracker.kind` `none`, the plan file holds the tickets and `issue` refuses to run. Setup, and
exactly how each command maps, is in `docs/TRACKERS.md`.

**Code: the change request commands,** set by `forge`. A change request is a GitLab merge request or a
GitHub pull request:

| Command | What it does |
|---|---|
| `cr-create` | opens a change request, or updates the description of the open one |
| `ci-wait` | waits for CI on one exact commit, and can retry failed jobs once |
| `qa` | runs review rounds, posts their notes, and holds the gate that approves and merges |
| `post-merge` | cleans up the worktree and branches after a merge |

Each command's options are in the comment at the top of its file in `bin/`.

These commands also hold the safety checks. For example, `qa gate` won't merge into a branch you
haven't allowed, and Jira credentials are never put on a command line, where other programs could see
them. An agent that calls Jira or GitLab directly skips those checks, so the `run` skill tells the
coordinator not to.

## Results so far

A snapshot from 17 to 27 December 2026, one person's projects, counted by hand from the plan files.

**114 merged change requests took 2.3 QA rounds each on average.**

| Rounds | Change requests | Share |
|---|---|---|
| 1 | 13 | 11% |
| 2 | 65 | 57% |
| 3 | 27 | 24% |
| 4 or 5 | 9 | 8% |

Two epics, 33 change requests in all, also recorded the blocking findings in every round:

- 15 of the 33 (45%) had at least one. There were 29 in total.
- 5 of the 29 (17%) were caused by a fix made during review, which is why fixes are reviewed too.
- On one ticket, checks in a browser found 2 more major problems that QA had not.

**What this doesn't show:**

- **How one model does.** The agents ask for `opus` and `sonnet`, not a version, so they move to a new
  release on their own. That happened around 22 December, from 5.5 to 5.6, and these numbers mix both.
- **Whether it beats working without it.** There is no comparison, and time and cost weren't measured.
- **How many bugs got through.** Nobody counted them. `metrics escape` now does.
- **That two rounds means one problem.** QA often requires a second round even when the first is
  clean.

## Measuring it from here

The coordinator runs `bin/metrics record` after each merge. To see the totals for all your projects:

```
bin/metrics report
```

| Field | Meaning |
|---|---|
| `crs`, `repos`, `since`, `until` | what the totals cover |
| `rounds` | the mean QA rounds per change request, and how many took 1, 2, 3... |
| `blocking.findings`, `blocking.crs_with_any` | blocking findings in total, and how many change requests had any |
| `blocking.fix_introduced` | how many of those findings an earlier fix caused |
| `escaped` | bugs found after merge, and how many change requests they came from |
| `by_model` | the same numbers for each pair of implementer and QA models |

The models are read from Claude Code's own session logs at merge. `unknown` means they weren't found,
and two names joined by `+` mean both worked on the change request, usually because a release landed
midway. Compare models only once each has a few dozen change requests: the tickets differ too, and
small groups swing on one hard ticket.

When a bug turns out to come from a merged change request, record it:

```
bin/metrics escape --root <project> --target <target> --cr <number> --bug <ticket>
```

`escaped` only counts what someone reports, so read it as a minimum. The records stay on your
machine, in `agent-flow.metrics.jsonl` next to your user config. The snapshot above is not in them.
