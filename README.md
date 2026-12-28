# agent-flow

An epic planner, a coordinator, and ticket implementers for Claude Code. The planner splits an
epic into small tickets with How to Verify sections. The main session coordinates. Implementers
each work one ticket in their own git worktree, up to an open change request. The coordinator then
waits for CI while a QA tool reviews the change request, and nothing merges until both pass.

- `/agent-flow:init` sets up a project. It detects the forge (GitLab or GitHub), the tracker
  (Jira, GitHub issues, GitLab issues, or none), and the targets, then writes
  `.claude/agent-flow.json`.
- `/agent-flow:doctor` checks that a project is ready. It is read-only.
- `/agent-flow:run <epic or ticket>...` coordinates the work.

**Claude can start `run` itself.** In a project with `.claude/agent-flow.json`, a session-start hook
(`bin/session-context`) tells Claude to use the flow when you ask for a ticket or epic to be
implemented, and to offer it once when an investigation turns into a code change. Say "do it here"
to skip it. Other projects see nothing.

**Needs:** bash, jq, git, and `gh` or `glab`, logged in. QA rounds use the qa-panel plugin;
without it, set `qa.adapter` to `none` and a person reviews every change request.

**Permissions:** run it in auto mode rather than bypass. The flow's actions are named scripts,
merges are limited to `autonomy.may_merge_into` and the QA gate, and protected branches, gated
paths, and production stop for a person, so auto mode rarely gets in the way. It also stops
what bypass would let through (an agent skipping the repo's git hooks, for example).

**A directory marketplace is live.** When the marketplace is a local checkout of this repo, recent
Claude Code (seen on 2.1.355) reads the plugin straight from that folder, so new sessions get
whatever is saved there, committed or not. Try changes out in a separate worktree. To see which copy is used,
run `claude plugin list`: "Read from" names the folder. Without that line, the plugin runs from a
copy in Claude Code's cache. To refresh the copy, bump `version` in `.claude-plugin/plugin.json` and
`marketplace.json`, then run `claude plugin marketplace update <marketplace>` and
`claude plugin update agent-flow@<marketplace>`. Either way, start a new session afterwards.

**Docs:**

- how it works, and how well: `docs/HOW-IT-WORKS.md`
- configuration: `docs/CONFIG.md`
- tickets in Jira, GitHub, GitLab, or Forgejo, through one `issue` command: `docs/TRACKERS.md`
- the contract with the agents: `docs/AGENTS.md`

Tests: `tests/run.sh`.

License: MIT, see `LICENSE`.
