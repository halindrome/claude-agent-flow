#!/usr/bin/env bash
# GitLab adapter for forge.sh, through `glab api` (never `glab mr create`: it resolves the project
# from every remote, and it hung 15 min after creating an MR). See forge.sh for the interface.

_gl() { # DIR PATH [glab api args...]   (AF_GL_TIMEOUT=N: hard timeout on this one call)
  local d=$1 p=$2 hs h s; shift 2
  hs=$(af_remote "$d") || return 1; h=${hs%% *}; s=${hs#* }
  set -- glab api --hostname "$h" "projects/$(printf %s "$s" | sed 's#/#%2F#g')${p:+/$p}" "$@"
  if [ -n "${AF_GL_TIMEOUT:-}" ]; then af_timeout "$AF_GL_TIMEOUT" "$@"; else "$@"; fi
}

_gl_cr() { jq -c '{number:.iid, state:(if .state=="locked" then "opened" else .state end),
  source_branch, target_branch, head_sha:.sha, merge_commit:(.merge_commit_sha // ""), web_url}'; }

af_forge_cr_get() { local r; r=$(_gl "$1" "merge_requests/$2") || return 1; _gl_cr <<<"$r"; }

af_forge_cr_find_open() {
  local r src; src=$(jq -rn --arg s "$2" '$s|@uri')
  r=$(_gl "$1" "merge_requests?state=opened&source_branch=$src") || return 1
  r=$(jq -c '.[0] // empty' <<<"$r"); [ -z "$r" ] || _gl_cr <<<"$r"
}

af_forge_cr_create() { # DIR SRC INTO TITLE DESC_FILE
  local r
  r=$(AF_GL_TIMEOUT=60 _gl "$1" merge_requests -X POST -f source_branch="$2" -f target_branch="$3" \
        -f title="$4" -F description=@"$5" -f remove_source_branch=true) || return 1
  _gl_cr <<<"$r"
}

af_forge_cr_set_description() { _gl "$1" "merge_requests/$2" -X PUT -F description=@"$3" >/dev/null; }

af_forge_ci() {
  local mr sha pid st psha fj='[]'
  mr=$(_gl "$1" "merge_requests/$2") || return 1
  sha=$(jq -r .sha <<<"$mr"); pid=$(jq -r '.head_pipeline.id // empty' <<<"$mr")
  st=$(jq -r '.head_pipeline.status // "none"' <<<"$mr"); psha=$(jq -r '.head_pipeline.sha // empty' <<<"$mr")
  # a pipeline for an older sha (before a sync push) is not this head's CI yet
  if [ -n "$pid" ] && [ "$psha" != "$sha" ]; then st=running; fi
  case $st in
    success|failed|canceled|none) ;;
    skipped) st=success ;;
    *) st=running ;;
  esac
  if [ "$st" = failed ] || [ "$st" = canceled ]; then
    fj=$(_gl "$1" "pipelines/$pid/jobs?scope%5B%5D=failed&per_page=100" | jq -c '[.[]|{id,name}]') || return 1
  fi
  jq -nc --arg s "$sha" --arg p "$pid" --arg st "$st" --argjson f "$fj" \
    '{sha:$s, pipeline:$p, status:$st, failed_jobs:$f}'
}

af_forge_ci_retry_failed() {
  local c j; c=$(af_forge_ci "$1" "$2") || return 1
  for j in $(jq -r '.failed_jobs[].id' <<<"$c"); do _gl "$1" "jobs/$j/retry" -X POST >/dev/null || return 1; done
}

af_forge_approve() { # DIR N SHA TOKEN   (GitLab refuses if SHA is not the head)
  [ -n "${4:-}" ] || return 1
  GITLAB_TOKEN=$4 _gl "$1" "merge_requests/$2/approve" -X POST -f sha="$3" >/dev/null
}

af_forge_approvers() { # GitLab approvals are dropped on a new push, so the head check is the caller's
  local r; r=$(_gl "$1" "merge_requests/$2/approvals") || return 1
  jq -c '[.approved_by[]?.user.username] | unique' <<<"$r"
}

af_forge_comment_author() { # URL ends in #note_<id>
  local id; id=$(sed -nE 's/.*#note_([0-9]+)$/\1/p' <<<"$3"); [ -n "$id" ] || return 1
  _gl "$1" "merge_requests/$2/notes/$id" | jq -r '.author.username // empty'
}

af_forge_repo() { local r; r=$(_gl "$1" "") || return 1; jq -c '{default_branch, web_url}' <<<"$r"; }

af_forge_protected() { # names as GitLab stores them: wildcards like *_patches stay patterns
  local r; r=$(_gl "$1" "protected_branches?per_page=100") || return 1; jq -c '[.[].name]' <<<"$r"
}

af_forge_merge() { # DIR N SHA
  local m; m=$(_gl "$1" "merge_requests/$2/merge" -X PUT -f sha="$3" -f should_remove_source_branch=true) || return 1
  jq -c '{merged:(.state=="merged"), merge_commit:(.merge_commit_sha // "")}' <<<"$m"
}
