# agent-flow

**Give Claude Code a ticket or a whole epic, and get back reviewed change requests.**

agent-flow is a Claude Code plugin. It plans the work, builds each ticket in its own git worktree, and has
a separate QA tool review every change. It merges only where you allow it, and asks you about the rest.

```mermaid
flowchart LR
    P[Plan] --> Y{{You approve}}
    Y --> B[Build]
    B --> R[QA and CI]
    R -- findings --> B
    R --> G{Gate}
    G -- allowed --> M([Merged])
    G -- the rest --> U{{You decide}}
```

## Why use it

- **The author never reviews its own work.** A separate QA tool checks each change against the ticket.
- **Tickets run in parallel.** Each has its own worktree, so your checkout is left alone.
- **You set the limits.** The list of branches it may merge into starts empty. Protected branches, gated
  paths, and production always wait for you.
- **Some results need your eyes.** Label a ticket `needs-user-approval`, and it won't merge until you've
  looked at the result.
- **It works with your tools.** Code on GitHub or GitLab (Forgejo isn't supported for code yet). Tickets
  in Jira, in GitHub, GitLab, or Forgejo issues, or in a plain plan file.

## Install

You need Claude Code, `bash`, `jq` 1.7 or newer, `git`, and either `gh` or `glab`, logged in.

```
claude plugin marketplace add halindrome/claude-agent-flow
claude plugin install agent-flow@halindrome-flow
```

QA reviews use the [qa-panel](https://github.com/halindrome/qa-panel) plugin:

```
claude plugin marketplace add halindrome/qa-panel
claude plugin install qa-panel@halindrome
```

Without it, set `qa.adapter` to `none`, and a person reviews every change request.

## Quick start

Start a new Claude Code session in your project:

1. **Set it up:** `/agent-flow:init` finds your code host, tracker, and test commands, asks about the
   rest, and writes `.claude/agent-flow.json`.
2. **Check it:** `/agent-flow:doctor` lists anything that isn't ready. It changes nothing.
3. **Run it:** `/agent-flow:run ABC-12`, with your own ticket or epic.

You can also just ask Claude to implement a ticket. In a project that's set up, it uses the flow by
itself, and offers it when an investigation turns into a code change. Say "do it here" to skip it.

**Permissions:** use auto mode, not bypass. The flow is built from named scripts that rarely need a
prompt, and auto mode still stops things bypass would allow, such as an agent skipping your git hooks.

## How well does it work?

Over 114 merged change requests in December 2026, each took 2.3 QA rounds on average. That's one person's
projects with nothing to compare against, so read
[what the numbers do and don't show](docs/HOW-IT-WORKS.md#results-so-far).

## Learn more

- [How it works](docs/HOW-IT-WORKS.md): the roles, the life of a ticket, and when it stops for you
- [Configuration](docs/CONFIG.md): the settings in `.claude/agent-flow.json`
- [Trackers](docs/TRACKERS.md): setting up Jira, GitHub, GitLab, or Forgejo tickets
- [Agents](docs/AGENTS.md): what the coordinator and the agents tell each other
- [Working on agent-flow](docs/DEVELOPING.md): tests, and running from a local checkout

## License

[MIT](LICENSE)
