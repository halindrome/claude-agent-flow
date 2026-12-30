#!/usr/bin/env bash
# qa.sh: loads the QA adapter named by config `qa.adapter` (default qa-panel; "none" = no QA tool).
# Source after common.sh + af_init + forge.sh/af_forge_load.
#
# The flow never reads a QA tool's files itself; only its adapter does. Every adapter implements
# (arguments come from bin/qa's parsed flags, in the QA_* globals):
#   af_qa_start      -> one JSON line: {outcome: ok|ask|stop|error, rc, round, head, branch_moved, ...}
#   af_qa_post_note  -> {posted, url, author, qa_identity, ok}
#   af_qa_gate       -> {decision, fails, sha, target, approved_by, merged, merge_commit}
#                       exit 0 passed (and every requested action done), 1 refused, 2 action failed
#   af_qa_cleanup    -> {removed, kept, ...}: leftovers of finished rounds on a checkout
#   af_qa_check      -> [{check, status: ok|warn|fail, detail}]: doctor's QA lines (read-only)
#   af_qa_prompt_regex CR -> a Perl regex that the spawn prompt of every QA agent on CR matches
#                       (bin/metrics finds their logs with it); nothing when there are none

# af_qa_user_hold KEY: every adapter that merges calls this before it approves anything. It exits
# with an error unless the tracker says ticket KEY is not marked as waiting for the user.
# shortcut: tracker.kind none has no labels to read, so there only the coordinator holds the merge
AF_USER_LABEL=needs-user-approval
af_qa_user_hold() {
  local k i; k=$(af_get tracker.kind) || k=none
  [ "$k" != none ] || return 0
  [ -n "$1" ] || af_die "which ticket is this? pass --ticket KEY: the merge is refused until its $AF_USER_LABEL label can be checked. Nothing was approved."
  i=$(bash "$AF_LIB/../bin/issue" get --key "$1" --root "$AF_ROOT") && jq -e '.labels | type == "array"' >/dev/null 2>&1 <<<"$i" ||
    af_die "could not read ticket $1, so its $AF_USER_LABEL label was not checked: $(jq -r '.error // empty' 2>/dev/null <<<"$i") Nothing was approved."
  ! jq -e --arg l "$AF_USER_LABEL" '.labels | index($l) != null' >/dev/null <<<"$i" ||
    af_die "ticket $1 is labelled $AF_USER_LABEL: the user looks at the result, then merges it or removes the label. Nothing was approved."
}

af_qa_load() {
  local a; a=$(af_get qa.adapter) || a=qa-panel
  [ -f "$AF_LIB/qa/$a.sh" ] || af_die "no QA adapter: $a"
  # shellcheck source=/dev/null
  . "$AF_LIB/qa/$a.sh"
  AF_QA=$a
}
