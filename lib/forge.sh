#!/usr/bin/env bash
# forge.sh: loads the forge adapter named by config `forge`. Source after common.sh + af_init.
#
# A "change request" (CR) is a GitLab MR or a GitHub PR. Every adapter implements, for a checkout
# DIR (host and project come from its origin remote, nothing else):
#   af_forge_cr_get DIR N                 -> CR JSON
#   af_forge_cr_find_open DIR SRC         -> CR JSON of the open CR from branch SRC, or nothing
#   af_forge_cr_create DIR SRC INTO TITLE DESC_FILE -> CR JSON
#   af_forge_cr_set_description DIR N DESC_FILE
#   af_forge_ci DIR N                     -> {sha, pipeline, status, failed_jobs:[{id,name}]}
#                                            status: success|failed|canceled|running|none
#                                            (CI for the CR's CURRENT head sha only)
#   af_forge_ci_retry_failed DIR N        -> retries the failed jobs of the head's CI, once
#   af_forge_merge DIR N SHA              -> {merged, merge_commit}; pinned to SHA
#   af_forge_approve DIR N SHA TOKEN      -> approves AS THE TOKEN'S USER, pinned to SHA (the QA agent)
#   af_forge_approvers DIR N SHA          -> JSON array of usernames whose approval covers SHA
#   af_forge_comment_author DIR N URL     -> username of the comment at URL (a URL the forge returned)
#   af_forge_repo DIR                     -> {default_branch, web_url}; also proves the project is reachable
#   af_forge_protected DIR                -> JSON array of protected branch names (GitLab keeps wildcards)
# CR JSON: {number, state (opened|merged|closed), source_branch, target_branch, head_sha,
#           merge_commit, web_url}
# Adapters return non-zero on an API failure and print nothing then.

af_forge_load() {
  local k
  k=$(af_get forge) || af_die "config has no forge (gitlab or github)"
  [ -f "$AF_LIB/forge/$k.sh" ] || af_die "no forge adapter: $k"
  # shellcheck source=/dev/null
  . "$AF_LIB/forge/$k.sh"
  AF_FORGE=$k
}
