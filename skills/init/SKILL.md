---
name: init
description: Set up the agent flow in this project - detect the forge, tracker, and targets, interview the user for what detection can't know, write .claude/agent-flow.json, and run doctor. Use when the user asks to install, set up, or configure agent-flow in a repo.
disable-model-invocation: true
allowed-tools: Bash, Read, Write, AskUserQuestion
---

# agent-flow init

Goal: a valid `.claude/agent-flow.json` at the project root, and a doctor run with no fails.
Everything here goes through three scripts; never write the config file yourself.

## 1. Detect

```
"${CLAUDE_PLUGIN_ROOT}/bin/detect" --root "<project root>"
```

The root is the superproject when there are submodules, and the git toplevel otherwise. Detect
is read-only and prints one JSON object: `origin`, `forge` (null = ask), `cli`, `reachable`,
`default_branch`, `protected`, `issues_enabled`, `submodules`, proposed `targets` with build
`markers`, `tracker_hints`, `qa_panel`, `docker`, `existing_config`, and `same_as`.

If `existing_config` is true, ask whether to start over (the old file is copied to a backup
first) or stop. To change a few keys, editing the file is the better route. On start over, read
the old file: its value is each question's first option, marked "(Current)", ahead of detect's.

If `same_as` lists a project, this is another checkout of a repo the user already set up. Ask
first, before any interview: "Same as `<project>`" (its config and notes, as they are), or set it
up from scratch. On "same as":

```
"${CLAUDE_PLUGIN_ROOT}/bin/init-config" --root "<project root>" [--force] --from "<its root>"
```

It copies the notes files the config names, never over existing ones; `copied` lists them. The
other checkout's `.claude/agent-flow.local.json` is personal and is not copied. Then go to step 4.

If `forge` is null or `reachable` is false, fix that first: it's usually `gh auth login` /
`glab auth login`. Nothing else works without it.

## 2. Interview

Use AskUserQuestion, at most four questions per call. **Every question's first option is what
detect found**, marked "(Detected)". Don't ask about anything detect settled beyond doubt (for
example, the forge when the host is github.com). Ask in this order:

1. **Tracker.** Offer `tracker_hints` first: Jira, the forge's own issues, Forgejo issues, or none (the plan file
   holds the tickets). Then ask only what the chosen kind needs:
   - jira: `url`, `project`, and the env var **names** for the email and token (defaults
     `ATLASSIAN_USER_EMAIL` / `ATLASSIAN_API_TOKEN`; never ask for or store the values). Optionally
     the status names the coordinator moves tickets to: `in_progress` (implementer started),
     `in_review` (CR open, in QA, or merged into its epic), and `ready_for_qa` (merged into the
     base). Ask for all three together; an unset one is never transitioned.
   - github / gitlab: `project` only when the issues live in a different repo from the code.
   - forgejo: `url`, `project` (`owner/repo`), and the env var **name** for the token (default
     `FORGEJO_TOKEN`; never the value).
   See `${CLAUDE_PLUGIN_ROOT}/docs/TRACKERS.md` for the rest.
2. **Targets.** One per proposed target. For each, ask for the narrow test command (the one an
   implementer runs on the tests it touched), proposing one from `markers`: `package.json` →
   `npm test -- {tests}`, `go.mod` → `go test {tests}`, `Makefile` → `make -C {wt} test`. Ask
   too whether it needs Docker (then `test.pre: ["docker-alive"]`) and whether its exit status
   is trustworthy (if not, `exit_status_reliable: false`). Placeholders are listed in
   `${CLAUDE_PLUGIN_ROOT}/docs/AGENTS.md`.
3. **Branches.** `branches.protected`: propose detect's `protected` plus `default_branch`
   (globs are allowed). Branch name templates have defaults; ask only if the team has a convention.
4. **Autonomy.** `autonomy.may_merge_into`: which branches the coordinator may merge into without
   asking. Recommend `["epic/*"]`, so that tickets merge into their own epic branch and every
   merge into a shared branch waits for a person. `[]` means it never merges.
5. **QA.**
   - `qa_panel` found: `qa.adapter: "qa-panel"`, and each target's `qa_target` is the name
     qa-panel knows it by (`""` for a single repo). Targets missing from qa-panel's config are set
     up with `/qa-panel:qa-init`; tell the user to run it next. Don't run it from here.
   - Not found: offer `qa.adapter: "none"` (CI green, then a person reviews), or installing the
     qa-panel plugin. **Tell the user the install command; never install a plugin yourself.**

Keep secrets and personal paths out of the project file. Those go in
`.claude/agent-flow.local.json` (gitignored), which you only mention.

## 3. Write

Compose the JSON: `"version": 1`, `"forge"` (detect's, or the user's answer when detect found
none; it is required, and settled facts you didn't ask about still go in), and only the other keys
that differ from the plugin defaults in `${CLAUDE_PLUGIN_ROOT}/config/defaults.json`. Pipe it in:

```
"${CLAUDE_PLUGIN_ROOT}/bin/init-config" --root "<project root>" [--force] < composed.json
```

Use `--force` only after the user chose "start over". It backs the old file up and never
overwrites an earlier backup; leave every backup in place and name it in your report (deleting
files is the user's call). It validates **before** writing. On
`{error, problems}`, fix each problem with the user and run it again. Don't edit the file by
hand to get past the validator.

Example of a target, from a real project:

```json
"api": { "path": "apps/api", "qa_target": "api",
         "test": { "narrow": "make -C {wt} test TESTS='{tests}'", "class": "container-test",
                   "pre": ["docker-alive"], "exit_status_reliable": false },
         "gated_paths": ["db/schema.sql"] }
```

## 4. Check

Run `/agent-flow:doctor` (or `"${CLAUDE_PLUGIN_ROOT}/bin/doctor" --root …`) and report it as
that skill describes. Finish with the user's next steps: commit `.claude/agent-flow.json`, run
`/qa-panel:qa-init` if QA targets are missing, and start work with `/agent-flow:run`. Notes
files (`notes`, `targets.<t>.notes`) are optional. Don't set one here: they grow later from the
implementers' `config gaps:` lines, and doctor fails on a named file that doesn't exist.
