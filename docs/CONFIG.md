# agent-flow configuration

The flow reads one merged JSON config. The shape is in `schema/agent-flow.schema.json`, and
`lib/config.sh` is the only reader.

## Layers (lowest first; later wins)

| # | File | Committed? | Holds |
|---|---|---|---|
| 1 | `<plugin>/config/defaults.json` | plugin | safe defaults: no tracker, `mr-target`, protects `main`/`master`, merges nothing |
| 2 | `$AGENT_FLOW_USER_CONFIG`, else `${CLAUDE_CONFIG_DIR:-~/.claude}/agent-flow.json` | no | `projects` map (routing a ticket to its repo, cross-repo epics), personal concurrency |
| 3 | `<root>/.claude/agent-flow.json` | **yes** | the project's facts: forge, tracker, branches, targets. **Required.** |
| 4 | `<root>/.claude/agent-flow.local.json` | no (gitignore it) | personal overrides |

Merge rule: jq `*`. Objects merge key by key. **Arrays and scalars are replaced whole**, so a local
`branches.protected` replaces the project's list and does not extend it.

## Root

`--root DIR`, else `$AGENT_FLOW_ROOT`, else the git superproject of the cwd, else its toplevel.
From a worktree outside the project, or from a standalone clone, pass `--root`: the cwd does not
lead back to the project.

## CLI

```
lib/config.sh [--root DIR] show              merged JSON
lib/config.sh [--root DIR] get KEY.PATH      one value (dot-separated keys)
lib/config.sh [--root DIR] validate          lists every problem, or prints ok
lib/config.sh [--root DIR] layers            files that took part, lowest first
```

`get` prints strings raw and everything else as compact JSON. It never substitutes a default: a
missing key exits 3, and `false`, `null` and `""` come back as themselves. That matters because
`exit_status_reliable: false` is a real setting.

Exit codes: 0 ok, 2 usage, 3 key missing, 4 no project root or no project config, 5 malformed JSON,
an unsupported `version`, or an invalid config. Errors name the layer file.

## What validate checks

These are the keys marked "checked" in the schema: the top-level key set (typos fail), `version`,
the `forge` / `tracker.kind` / `branches.topology` enums, the string-array keys, the positive-integer
concurrency values, the `projects` paths, and per target: `path`, `test.narrow`,
`test.exit_status_reliable`, and `gated_paths`. `targets.<t>` and `targets.<t>.test` are open on
purpose, because projects add their own keys (`full`, `pass_pattern`, `docker_tests`, `ui_verify`, ...).
There is no JSON-Schema validator dependency.

## Keys the scripts read that validate does not check

| Key | Read by | Meaning |
|---|---|---|
| `qa.dir` | `bin/qa`, `bin/post-merge` | the QA tool's directory, when it is not the installed plugin (e.g. a source checkout). `$AF_QA_PANEL_DIR` wins over it |
| `targets.<t>.qa_target` | `bin/qa start` | the name the QA tool knows the target by. When set, the round runs from the superproject with that name; when empty or unset, from the checkout itself |
| `plans`, `worktrees`, `branches.epic`, `branches.feature`, `concurrency.*`, `autonomy.may_merge_into` | the `run` skill (the coordinator) | where plan files go (default `.claude/agent-flow/plans`), the worktree and branch-name templates (`{root}`, `{target}`, `{key}`, `{key_lc}`, `{slug}`, `{type}`), how many implementers and test classes run at once, and which branches the coordinator may merge into unasked |
| `tracker.in_progress`, `tracker.in_review`, `tracker.ready_for_qa` | the `run` skill (the coordinator) | the status each ticket is moved to when its implementer starts, when its CR opens (it stays there through QA and a merge into its epic), and when it merges into the base. Each is optional: unset means no transition. See the ledger table in `skills/run/SKILL.md` §0 |
| `tracker.project`, `tracker.host`, `tracker.url`, `tracker.auth`, `tracker.issue_type`, `tracker.inherit_fields`, `targets.<t>.router_value` | `bin/issue` | where the issues live and how to reach them; see `docs/TRACKERS.md` |

## Not config

Judgment and code conventions belong to the project's CLAUDE.md or the target's `notes` file, not
here. `autonomy.may_merge_into` is the coordinator's autonomy: implementers never merge.

## Tests

`bash tests/config.test.sh` (works under macOS `/bin/bash` 3.2). Set
`AGENT_FLOW_REAL_ROOTS="/a:/b"` to also validate real project configs, read-only. To check that no private
name gets into the repo, put one regex per line in `agent-flow.private-names` next to your user config;
`tests/agents.test.sh` reads it and says so when it is missing.
