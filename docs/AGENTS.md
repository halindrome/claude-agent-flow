# Agents: spawn prompts, placeholders, and reports

The flow has two agents, plus the coordinator (the main session):

- **`epic-planner`** splits an epic into tickets in a plan file. It writes nothing else.
- **`ticket-implementer`** takes one ticket up to an open change request (CR), then reports.

The coordinator runs QA, merges, and does every tracker write. This file is the contract between
it and the two agents. The agents hold only what is true for every project. A project's own facts
come from its config and its notes files, which every agent reads:

1. `notes`: the project-wide notes file, relative to the project root.
2. `targets.<t>.notes`: the target's own notes file.
3. The CLAUDE.md files of the target and of the project root.

Notes files are read from the **project root**, not from the worktree. That way a lesson takes
effect without an MR into the base branch first.

## Spawn prompt: ticket-implementer

One `Field: value` line each. **Required:**

| Field | Meaning |
|---|---|
| `Flow:` | the agent-flow plugin's absolute path; the agent runs `<Flow>/bin/*` and `<Flow>/lib/config.sh` |
| `Project root:` | the directory holding `.claude/agent-flow.json` |
| `Target:` | a key of `targets` |
| `Ticket:` | the tracker key (`ABC-12`, `#12`), or `plan:T3` when `tracker.kind` is `none` |
| `Base branch:` | what the branch is cut from and the CR merges into |
| `Branch:` | the feature branch, already expanded from `branches.feature` |
| `Worktree:` | the absolute worktree path, already expanded from `worktrees` |
| `Scope:` | the ticket's scope from the plan, verbatim |
| `Trailers:` | the lines every commit message ends with |

**Optional:**

| Field | Meaning |
|---|---|
| `Plan:` | the plan file path. Required when `Ticket:` is `plan:…` |
| `Run notes:` | one-off facts for this run, e.g. "the user authorised pushing in this repo" |

An implementer whose prompt lacks a required field stops and asks; it never guesses.

## Spawn prompt: epic-planner

**Mode 1 (plan):**

| Field | Meaning |
|---|---|
| `Flow:`, `Project root:` | as above |
| `Epic:` | the tracker key, or a description when `tracker.kind` is `none` |
| `Base branch:` | the epic branch |
| `Plan file:` | the absolute path to write; the only file the planner writes |
| `Projects:` (optional) | `name=root` pairs, for an epic that spans repos |
| `Planning ticket:` (optional) | `yes` when `Epic:` is a single ticket to break down (`run --plan`) |
| `Parent epic:` (optional) | with a planning ticket: its parent epic, read for context only |

**Mode 2 (escalation):** `Flow:`, `Project root:`, `Plan file:`, and `Escalation:`, followed by the
question and its evidence.

## Placeholders in config commands

The agent expands these in `targets.<t>.test.*` and `targets.<t>.test.lint`:

| Placeholder | Value |
|---|---|
| `{wt}` | the worktree path |
| `{base}` | the base branch |
| `{tests}` | the test files or directory being run, relative to the worktree |
| `{files}` | the changed files, relative to the worktree |
| `{net}` | `<key_lc>-iso` (e.g. `abc-12-iso`) |
| `{key}` | the ticket key as is: `ABC-12`, `#12`, `plan:T3` |
| `{key_lc}` | the key made safe for paths, branch names, and docker names: lower case, each run of characters outside `a-z0-9` replaced by `-`, no leading or trailing `-`. `ABC-12` → `abc-12`, `#12` → `12`, `plan:T3` → `plan-t3` |

`worktrees` and `branches.*` take `{root}`, `{target}`, `{key}`, `{key_lc}`, `{type}`, `{area}`, and
`{slug}`. The coordinator expands those.

## Reports

**Implementer** (under ~400 words). Its first line is `status:`, one of:

- `mr-open`: the CR is open. CI may still be running: the coordinator waits on it, in parallel
  with the QA round.
- `fixed-round-N`: QA findings are fixed. Round 2 and later is committed but not pushed.
- `escalate`: a question, with options.
- `blocked`: a named reason, e.g. `docker` or `docker-networks`.

Then: ticket, branch, worktree, CR URL, and the head sha in full. Then
what changed and why it is the root cause, the exact test commands with the red line and the
green line, and follow-ups outside scope.

It names every **red outside the change** on its own `known red:` line: the test, the command, and
the failure line. A red it worked around is still reported, never dropped as "pre-existing":
the coordinator turns a repeat into a ticket (run skill §2).

It ends with **`config gaps:`**: anything the agent needed that neither the config nor the notes
held. Those lines are how the notes files grow, so "none" is a real answer, not a blank.

**Planner** (under ~300 words): the plan path and revision, the ticket count and tracks, the Needs
approval items verbatim, and the risks.

## Progress file

The coordinator can't see an agent's transcript. Each agent appends one timestamped line per
step to `/tmp/agent-flow-<key_lc>.log`: the epic's key for the planner, the ticket's for
an implementer.
