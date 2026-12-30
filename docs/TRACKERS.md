# Issue trackers

`tracker.kind` names where the tickets live: `jira`, `github`, `gitlab`, `forgejo`, or `none`. It is
independent of `forge`: code on GitLab with issues in Jira or on GitHub is fine.

The flow needs these operations from a tracker: **get**, **create**, **update**, **link (blocks)**,
**transition**, and, for reading, **comments** and **children**. `bin/issue` provides them for
every kind except `none`. get, create, update, link, and transition print the issue as one JSON line:
`{key, title, body, state: open|closed, labels, url, target, status, parent, blocked_by}`.
`get --comments` adds `comments: [{author, created, body}]`, oldest first. `children` prints
`[{key, title, status}]`, the issues whose parent is the key. Keys are `ABC-12` on Jira and
`#12` on GitHub, GitLab, and Forgejo.

These commands are the same for every tracker. For what each one is for, see "One set of commands for
every tool" in `docs/HOW-IT-WORKS.md`.

```
issue get        --key N [--comments]
issue children   --key N
issue create     --title T --body-file F [--target NAME] [--status NAME] [--parent N] [--blocked-by N]... [--label L]... [--fields JSON]
issue update     --key N [--title T] [--body-file F] [--fields JSON]
issue comment    --key N --body-file F
issue link       --blocker A --blocked B
issue transition --key N --to NAME [--close]
```

## GitHub, GitLab, and Forgejo issues

On GitHub and GitLab, the issues live in `tracker.project` (`owner/repo`, `group/project`) on `tracker.host`. When
`tracker.kind` equals `forge`, both default to the project root's `origin`. Otherwise
`tracker.project` is required, and `tracker.host` defaults to `github.com` / `gitlab.com`.

For Forgejo, see its own section below; the conventions here apply to it too.

Conventions. Each one works on every tier of GitHub and GitLab:

| Flow concept | On the issue |
|---|---|
| key | `#N` (GitLab: the iid) |
| router field (which target) | label `target:<name>` |
| workflow state | label `status:<name>`; a transition replaces any other `status:` label |
| done | `--close` on the transition |
| A blocks B | a line `Blocked by #A` in B's body, one per line |
| epic membership | label `parent:<N>` and a line `Part of #N`; `children` lists by that label, open and closed, never pull requests |
| update | replaces the title or the body; `Blocked by` and `Part of` lines the new body lacks are carried over, so an edit never drops a link |
| comments | issue comments (GitLab: notes, minus system notes) |

Native issue dependencies, GitHub sub-issues, and GitLab epics or `blocks` links depend on the
plan tier. They are not used until a live check on a scratch repo shows which are there.
**Checked live on GitHub (2026-12-17, a private scratch repo):**
- create, link, transition (with and without `--close`), comment, children, and `get --comments`
  all work;
- labels that don't exist yet are created on first use;
- linking an edge that is already there writes nothing;
- `children` finds issues by their parent label.

**`update` has run live only on Forgejo** so far; on the other trackers, only against stubs.

**UNVERIFIED on GitLab:** the same ops have run only against stubs. GitLab documents that a new
label is created on use, but this has not been checked live.

## The `needs-user-approval` label

On any tracker, `qa gate --merge` reads the ticket first and refuses while it has this label, or when
the ticket can't be read. The user removes it, or merges the change request, to approve. The name is
fixed. With `tracker.kind` `none` there is nothing to read, so the coordinator holds the merge.

## Forgejo

Tickets only. `forge` must still be `gitlab` or `github`: the flow can't open, review, or merge
Forgejo pull requests.

| Key | Meaning |
|---|---|
| `tracker.url` | the instance, e.g. `https://forgejo.example` (required; a port or sub-path is fine) |
| `tracker.project` | `owner/repo` (required) |
| `tracker.auth.token_env` | the **name** of the env var holding an access token (default `FORGEJO_TOKEN`). The token needs the scopes `write:issue`, `read:repository`, and, when an organization owns the repo, `read:organization` (without it, a label the organization already has is created again in the repo). It reaches curl on stdin, never in argv |

What differs from GitHub:
- Forgejo takes labels by id, so `bin/issue` looks each one up in the repo, then in the owning
  organization, and creates it in the repo if neither has it.
- Forgejo ignores a label filter it doesn't know and returns every issue, so `children` checks the
  label again itself.

**Checked live on Forgejo 17.0.5 (2026-12-28, a throwaway container):** every `issue` command, with
those scopes, on an organization's repo with more than one page of labels. Gitea's API is similar,
but it has not been tried.

## Jira, over the REST API

`bin/issue` talks to Jira's REST API v2 directly. It uses v2 because v2 bodies are plain text,
not ADF.

| Key | Meaning |
|---|---|
| `tracker.url` | the site, e.g. `https://example.atlassian.net` (required) |
| `tracker.project` | the project key; a bare `12` means `<project>-12` |
| `tracker.auth.email_env`, `tracker.auth.token_env` | the **names** of the env vars holding the account email and API token (default `ATLASSIAN_USER_EMAIL` / `ATLASSIAN_API_TOKEN`: the names the common Jira MCP server reads, so one environment serves both). The values never go in config |
| `tracker.router_field.id` | the field that names the target; `targets.<t>.router_value` maps a target to the field's option value, and back on get |
| `tracker.required_fields` | merged into every created issue's fields |
| `tracker.issue_type` | the type `create` uses (default `Task`) |
| `tracker.inherit_fields` | field ids `create` copies from `--parent` (e.g. `["fixVersions"]`, when the create screen requires a release); `--fields` overrides them |

When Jira refuses a call, the error carries Jira's own reason (`fixVersions: Fix versions is required.`).

How each operation maps:

| Operation | Jira |
|---|---|
| get | `GET issue/{key}`; `blocked_by` = `Blocks` links where this issue is the inward (blocked) side |
| get --comments | also `GET issue/{key}/comment`; bodies are wiki markup, like the description |
| comment | `POST issue/{key}/comment`; the body is wiki markup. GitHub: an issue comment; GitLab: a note (no URL comes back) |
| children | `GET search/jql` with `parent = KEY` (Cloud removed the old `search`) |
| create | `POST issue`, then one `Blocks` link per `--blocked-by`, then the `--status` transition. `--fields '{"fixVersions":[{"name":"1.2"}]}'` adds fields (merged after `required_fields`, before the ones create sets itself, so it cannot change those). The others refuse `--fields` |
| update | `PUT issue/{key}` with only the fields given. `--fields` sets each field to the value given, so a list replaces the old list |
| link (blocks) | `POST issueLink`, type `Blocks`, with **`inwardIssue` the blocker** and `outwardIssue` the blocked issue |
| transition | find the transition whose name or target-status name matches (case-insensitive), then `POST` its id. Ids differ per issue type, so none is hard-coded. A no-op if the issue is already in that status. `--close` is ignored, because Jira closes by status |

The credentials reach curl on stdin, never in argv.

- **A bad token** answers 401. On create it can instead answer a misleading
  `400 "project doesn't exist"`. Check `GET /rest/api/2/myself` before believing the project
  key is wrong.
- **Link direction:** checked live 2026-12-17, on both sides.
  - **Write:** six real POSTs of `{inwardIssue: A, outwardIssue: B}` are stored exactly as
    posted, and A's own view says it "blocks" B. So the blocker is `inwardIssue`. A common
    reading of Atlassian's docs puts the blocker on the outward side, and is wrong.
  - **Read:** B's view lists A as its `inwardIssue`, which is what `get` reads.
- **Without an API token:** a site reachable only through a Jira MCP server can still be used
  by agents, following the same mapping through the MCP.

## none

The plan file holds the tickets. `bin/issue` refuses, and says so.
