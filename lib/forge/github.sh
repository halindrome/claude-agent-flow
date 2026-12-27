#!/usr/bin/env bash
# GitHub adapter for forge.sh, through `gh api` with an explicit --hostname (GitHub Enterprise works
# the same). See forge.sh for the interface. CI = the check runs on the PR's head sha.

_gh() { # DIR PATH [gh api args...]   (AF_GH_TIMEOUT=N: hard timeout on this one call)
  local d=$1 p=$2 hs h s; shift 2
  hs=$(af_remote "$d") || return 1; h=${hs%% *}; s=${hs#* }
  set -- gh api --hostname "$h" "repos/$s${p:+/$p}" "$@"
  if [ -n "${AF_GH_TIMEOUT:-}" ]; then af_timeout "$AF_GH_TIMEOUT" "$@"; else "$@"; fi
}

_gh_cr() { jq -c '{number, state:(if .merged_at then "merged" elif .state=="open" then "opened" else "closed" end),
  source_branch:.head.ref, target_branch:.base.ref, head_sha:.head.sha,
  merge_commit:(if .merged_at then (.merge_commit_sha // "") else "" end), web_url:.html_url}'; }

af_forge_cr_get() { local r; r=$(_gh "$1" "pulls/$2") || return 1; _gh_cr <<<"$r"; }

af_forge_cr_find_open() { # the list filter needs owner:branch
  local hs owner r q; hs=$(af_remote "$1") || return 1; owner=${hs#* }; owner=${owner%%/*}
  q=$(jq -rn --arg s "$owner:$2" '$s|@uri')
  r=$(_gh "$1" "pulls?state=open&head=$q") || return 1
  r=$(jq -c '.[0] // empty' <<<"$r"); [ -z "$r" ] || _gh_cr <<<"$r"
}

af_forge_cr_create() { # DIR SRC INTO TITLE DESC_FILE
  local r
  r=$(AF_GH_TIMEOUT=60 _gh "$1" pulls -X POST -f head="$2" -f base="$3" -f title="$4" -F body=@"$5") || return 1
  _gh_cr <<<"$r"
}

af_forge_cr_set_description() { _gh "$1" "pulls/$2" -X PATCH -F body=@"$3" >/dev/null; }

af_forge_ci() {
  local pr sha runs
  pr=$(_gh "$1" "pulls/$2") || return 1; sha=$(jq -r .head.sha <<<"$pr")
  runs=$(_gh "$1" "commits/$sha/check-runs?per_page=100") || return 1
  jq -c --arg s "$sha" '
    [ .check_runs[]? ] as $r
    | (if   ($r|length) == 0 then "none"
       elif any($r[]; .conclusion == "failure" or .conclusion == "timed_out") then "failed"
       elif any($r[]; .conclusion == "cancelled" or .conclusion == "action_required" or .conclusion == "stale") then "canceled"
       elif any($r[]; .status != "completed") then "running"
       else "success" end) as $st
    | {sha:$s, pipeline:"", status:$st,
       failed_jobs:[ $r[] | select(.conclusion=="failure" or .conclusion=="timed_out") | {id, name} ]}' <<<"$runs"
}

af_forge_ci_retry_failed() { # re-run the failed jobs of every failed Actions run on the head sha
  local pr sha runs id
  pr=$(_gh "$1" "pulls/$2") || return 1; sha=$(jq -r .head.sha <<<"$pr")
  runs=$(_gh "$1" "actions/runs?head_sha=$sha&per_page=100") || return 1
  for id in $(jq -r '.workflow_runs[]? | select(.conclusion=="failure") | .id' <<<"$runs"); do
    _gh "$1" "actions/runs/$id/rerun-failed-jobs" -X POST >/dev/null || return 1
  done
}

af_forge_approve() { # DIR N SHA TOKEN: an APPROVE review on commit SHA
  [ -n "${4:-}" ] || return 1
  # gh reads GH_ENTERPRISE_TOKEN, not GH_TOKEN, for a GitHub Enterprise Server host: set both
  GH_TOKEN=$4 GH_ENTERPRISE_TOKEN=$4 _gh "$1" "pulls/$2/reviews" -X POST -f event=APPROVE -f commit_id="$3" >/dev/null
}

af_forge_approvers() { # users whose latest deciding review is APPROVED on this very commit
  # (a later COMMENTED review does not withdraw an approval on GitHub, so only deciding states count)
  # ponytail: first 100 reviews only; page if a PR ever carries more.
  local r; r=$(_gh "$1" "pulls/$2/reviews?per_page=100") || return 1
  jq -c --arg s "$3" 'map(select(.state=="APPROVED" or .state=="CHANGES_REQUESTED" or .state=="DISMISSED"))
    | group_by(.user.login) | map(last) | map(select(.state=="APPROVED" and .commit_id==$s) | .user.login)' <<<"$r"
}

af_forge_comment_author() { # URL ends in #issuecomment-<id>
  local id; id=$(sed -nE 's/.*#issuecomment-([0-9]+)$/\1/p' <<<"$3"); [ -n "$id" ] || return 1
  _gh "$1" "issues/comments/$id" | jq -r '.user.login // empty'
}

af_forge_repo() { local r; r=$(_gh "$1" "") || return 1; jq -c '{default_branch, web_url:.html_url}' <<<"$r"; }

af_forge_protected() { # classic branch protection, listed as branch names
  # ponytail: repository rulesets are not read; add repos/{r}/rulesets when a project protects by ruleset only.
  local r; r=$(_gh "$1" "branches?protected=true&per_page=100") || return 1; jq -c '[.[].name]' <<<"$r"
}

af_forge_merge() { # DIR N SHA
  local m; m=$(_gh "$1" "pulls/$2/merge" -X PUT -f sha="$3" -f merge_method=merge) || return 1
  jq -c '{merged:(.merged == true), merge_commit:(.sha // "")}' <<<"$m"
}
