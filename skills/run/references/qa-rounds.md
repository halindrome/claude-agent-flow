# QA rounds (qa.adapter: qa-panel)

**The policy is qa-panel's `/qa-panel:qa-cycle` skill. `bin/qa` is only its mechanics.** Load
`/qa-panel:qa-cycle <CR> [qa_target]` once per session, and again after a compaction. Follow its
steps, and use `bin/qa` wherever an op replaces a step's shell work. "Step 3B", "Step 3D" and the
like refer to that skill.

- Add `--auto-approve` only for a CR into a branch `autonomy.may_merge_into` allows.
- Never use `--non-interactive`: you still ask the user what the skill says to ask.

| Step | Op |
|---|---|
| preflight | `qa start --target T --cr N --ticket KEY` |
| post the round note | `qa post-note --cr N --scratch Q --note PATH [--fixes-file F] [--fix-commit SHA]` |
| approval gate | `qa gate --cr N --scratch Q --round-blocking true\|false [--approve [--merge]] [--ticket KEY]` |
| CI wait | `ci-wait --target T --cr N --sha SHA [--retry-failed]`, in the background. Exit 5 (`superseded`) means a newer push replaced SHA: not a CI failure; the wait on the new head is the one that counts |

## Start the round

Run `qa start` with no `--checkout`: QA runs from the project's own checkout of the target, and
qa-panel's worktree mode (`targets.<t>.worktree: true` in its config) reviews in a tree of its
own, so that checkout never moves. **Never pass the implementer's worktree**: it is outside the
project, so qa-panel's project config (worktree mode, schema gate, lenses) would not apply.
`qa start` refuses a qa-panel too old for worktree mode, and reports `error` if preflight did not
use a worktree; then check the target's checkout before anything else.

Then act on `outcome`:

- `ok`: go on.
- `ask`: ask the user.
- `stop` / `error`: stop, and report `sync_reason` or `error`.

Then check these fields:

- **`deleted_stale_local`** (a sha): a diverged local copy of the branch was removed. Its tip is
  saved as `refs/stale/<branch>`, since diverged can also mean real unpushed work. Mention it.
- **`head_matches_checkout: false`:** the tree is not at the CR head. Fetch, detach at
  `origin/<branch>`, and start again. Never review a different tree.
- **`branch_moved: true`:** the tool merged the base into the branch and pushed, so CI restarted.
  Run `ci-wait --sha <sync_head>` again before the gate.
- **`ticket_is_candidate: false`:** the CR doesn't name the ticket. Fix the CR description first.

**The contract.** Write `<qa_scratch>/contract.md` from the ticket's Expected bullets
(`issue get --key K`). For an epic CR, use the union of the children's contracts, plus "the
children compose".

## Route by `review_mode`

- **`manager`:** spawn `qa-panel:qa-manager` in the background, with the brief (`brief`) and the
  fields the skill lists.
- **`sequential`** (a tiny diff): follow the skill's sequential path
  (`references/sequential-and-multimodel.md` in qa-panel). You do its bookkeeping yourself.
  - Where it says to write a file with a `>` redirect, use `tee` instead
    (`date +%s | tee "$QA_SCRATCH/fanout"`). Some hook setups block redirects.
  - Post the note with `qa post-note`.

## A clean round

Once `ci-wait` has reported green on the head, run `qa gate --round-blocking false`, which is gate-only.

- **The ticket is labelled `needs-user-approval`:** stop at gate-only and follow "Tickets that wait
  for the user" (SKILL.md §5).
- **Into a branch `autonomy.may_merge_into` allows:** if the gate approves, add `--approve --merge`.
- **Into anything else:** show the user the gate result. Only after they say yes, run `--approve`.
  A person merges.
- **A refusal for the minimum clean round:** another round is required. Start again. Any commit
  after the review, even a minor one, needs another round.

## A round with findings (Step 3B, the coordinator's side)

1. **Triage** with Step 3B's table:
   - critical or major: send it to the implementer;
   - a minor that QA's own change introduced in a test file: put it in the observations, don't
     send it;
   - **a minor outside production code, any round: carry it forward.** Tests, fixtures, mocks,
     docs and comments, CI config, dev-only scripts: code no customer runs (the finding's
     `in_test_file` flag marks the test files). Don't send it and don't ask: that is the user's
     standing answer, because a fix there buys another round to review the fix;
   - a minor in production code, rounds 1-2: send it when another round is mandatory anyway.
     Otherwise ask the user, as the skill says;
   - **a minor in production code, round 3 on: carry it forward**, the same way;
   - **the ticket or its How to Verify is wrong:** not an implementer fix. It goes to the planner
     (SKILL.md §4), or to the user for a single ticket.

   A carried-forward minor goes in the round note's carried-forward section and in the ledger's
   `last verdict`. A round whose findings are all minors is then not blocking
   (`qa gate --round-blocking false`).
2. **SendMessage the implementer:**
   - the round number;
   - each finding (title, `file:line`, text);
   - the commit subject the QA tool gives;
   - the round's push rule:
     - **round 1:** commit, push, detach, report (you run `ci-wait` on the new head);
     - **round ≥ 2:** commit and **don't push**; report the full sha first.

   Remind it to fetch and detach at `origin/<branch>` first, because the sync may have moved the
   branch, and to add a commit, never squash or force-push.
3. **Round ≥ 2:** run the skill's fix-review (one `qa-panel:qa-reviewer` over `<sha>^..<sha>`).
   If it has findings, send them back with "amend, don't add a commit". Then tell the implementer
   to push, detach, and report.
4. **After every fix push,** run `ci-wait` on the new head in the background, and go on with the
   steps below without waiting for it (SKILL.md §3.2). Only the gate waits for green.
5. **Verify the fix report** as in SKILL.md §3.1, then write a short `### Fixes applied this round`
   file:
   - what changed;
   - the red/green evidence, with the exact command;
   - where each piece of evidence ran;
   - that the security scan was for the pre-fix head;
   - that the implementer applied it.

   Then run `qa post-note … --fixes-file F --fix-commit <full sha>`. It must print `ok: true`.
   `qa_identity: false` means preflight verified no QA token: the note was posted from the user's
   own account, with qa-panel's "Automated QA review" banner, and the gate will refuse to approve.
6. **Step 3D:** run round N+1 when all of these hold:
   - the round wasn't clean;
   - fixes were applied;
   - the round is below 4;
   - there is no diminishing-returns call.

   Otherwise stop and ask the user. The next round starts with `qa start`; never bump the round
   number by hand.
7. **If the implementer reports `escalate` on its third round of findings,** stop the cycle and
   bring in the planner or the user.

## Flaky CI

When `ci-wait` reports `failed`, read the failed jobs' logs in a sandbox, asking which test files
failed.

- **Every failing file is outside the CR's diff:** run `ci-wait --retry-failed` (one retry), and
  note the flaky test in the ledger. Red again means it's real. The second time the same test
  fails, on any CR, it is a known red: SKILL.md §2.
- **A failing file is in the diff, or it's a build or lint error:** send it back to the
  implementer.

## Cleanup

The QA tool owns its round leftovers. `post-merge` runs `qa cleanup`; look at anything it reports
as `kept`. Never remove a QA tree or its index by hand. For a CR closed without merging, run
`qa cleanup --checkout <dir>` at the end of the run.
