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
   current with its base, and the target branch is on your allowed list. The list starts empty.
5. **Clean up.** The worktree and branch are removed, unless they hold work that was never merged.
   The ticket moves on in the tracker, with a comment saying what to check after deploy.

## When it stops for you

- a merge into a protected branch, or an epic into its base
- a change to a path the project marked as gated
- a product decision, or anything in production
- review that has stopped converging

## Why it is built this way

- **The author doesn't review.** A separate panel checks the work against the ticket.
- **State lives in a file.** Each plan file has a ledger with one row per ticket. A long run can fill
  Claude's context and be summarized; the coordinator then reads the ledger, not its memory.
- **Scripts do the mechanics.** Merging, cleaning up, and tracker updates are commands in `bin/` that
  check first and refuse when something is off.
- **Project facts live in the project.** Branches, test commands, and limits come from
  `.claude/agent-flow.json` and the notes it names, not from the plugin.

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
