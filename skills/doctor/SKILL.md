---
name: doctor
description: Check whether this project is ready for the agent flow - config valid, forge and tracker reachable, test hooks defined, QA tool installed and its targets matching. Read-only. Use when the user asks if agent-flow is set up, after /agent-flow:init, or when a flow run fails on something environmental.
allowed-tools: Bash, Read
---

# agent-flow doctor

Run it from the project root (or pass the root):

```
"${CLAUDE_PLUGIN_ROOT}/bin/doctor" --root "<project root>"
```

It is read-only: no pushes, no tracker writes, no QA rounds. It prints one JSON line per check,
`{check, status: ok|warn|fail, detail}`, then `{summary:{ok,warn,fail}}`. Exit 0 means nothing
fails, 1 means something fails, and 2 means doctor itself could not run.

Report it to the user as a short list: **every fail first, then the warns**, each with its fix.
Leave out the ok lines unless the user asks; give their count instead. Fixes by check:

| check | fix |
|---|---|
| `jq` | install jq 1.7 or newer; a distribution's own package can be older (Debian 12 ships 1.6), so take it from the jq releases page there |
| `config` | the problems listed; edit `.claude/agent-flow.json` (or rerun `/agent-flow:init`) |
| `config-shared` (warn) | the config is gitignored, so teammates and fresh clones lack it; commit it unless that is deliberate |
| `notes` | a notes file named in config is missing: create it or fix the path |
| `forge` | set `"forge"` to `gitlab` or `github` in `.claude/agent-flow.json` (`bin/detect` reports it) |
| `forge-cli` | install or log in to `gh` / `glab` (`gh auth login`, `glab auth login`) |
| `target:<t>` | the target's `path` is not a checkout |
| `repo:<t>` fail | the forge can't see the repo: CLI login, host, or the remote URL |
| `repo:<t>` warn, "remotes besides origin" | the flow uses only `origin`; stale remotes are worth removing |
| `repo:<t>` warn, "protected on the forge" | add the branch to `branches.protected` unless the flow may push there |
| `tracker`, `tracker-project` | credentials (the env var NAMES in `tracker.auth`), `tracker.url`, or `tracker.project` |
| `hook:<name>`, `hook:<t>:<name>` | a `test.pre` hook that is neither built in (`bin/hook --list`) nor described in a notes file; for `docker-alive`, start Docker |
| `qa` | install the QA tool, or set `qa.adapter` to `none` (every change request then waits for a person) |
| `qa:<target>` | `targets.<t>.qa_target` must name a target in the QA tool's own config, at the same path |
| `qa:<target>` fail, "worktree: true" | the qa-panel found is older than 0.6.0 and would check CR branches out in the shared checkout: update qa-panel, or point `AF_QA_PANEL_DIR` / `qa.dir` at a newer copy. The `qa` line says which copy was found |

Don't fix anything without asking: each fix is the user's config or environment.
