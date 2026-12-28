#!/usr/bin/env bash
# Issue tracker layer: Jira (REST), GitHub, GitLab, and Forgejo issues. Independent of the code forge.
# Kind "none": the plan file holds the tickets.
#
# Interface (each prints the issue JSON on success, returns non-zero on failure):
#   af_tr_key RAW                       -> the canonical key (sets AF_TR_KEY), or fails
#   af_tr_get KEY
#   af_tr_create TITLE BODY TARGET STATUS PARENT LABELS_JSON BLOCKED_BY_JSON
#                                       (env AF_TR_FIELDS: extra Jira fields, a JSON object)
#   af_tr_update KEY TITLE BODY         an empty TITLE or BODY is left as it is (AF_TR_FIELDS as above)
#   af_tr_link BLOCKER BLOCKED          idempotent
#   af_tr_comment KEY BODY              -> {key, id, url} (url null on GitLab)
#   af_tr_transition KEY NAME CLOSE     CLOSE=1: close it too (issue forges; Jira closes by status)
# Issue JSON: {key, title, body, state: open|closed, labels, url, target, status, parent, blocked_by:[keys]}
# Keys: Jira "ABC-12"; the issue forges "#12".

af_tracker_load() {
  local k f s h
  k=$(af_get tracker.kind 2>/dev/null) || k=none
  case $k in
    none) af_die "tracker.kind is none: the plan file holds the tickets" ;;
    jira)
      AF_TR_URL=$(af_get tracker.url 2>/dev/null) || af_die "tracker.kind jira needs tracker.url (https://<site>.atlassian.net)"
      AF_TR_URL=${AF_TR_URL%/} ;;
    forgejo)
      AF_TR_URL=$(af_get tracker.url 2>/dev/null) || af_die "tracker.kind forgejo needs tracker.url (https://<your instance>)"
      AF_TR_SLUG=$(af_get tracker.project 2>/dev/null) || af_die "tracker.kind forgejo needs tracker.project (owner/repo)"
      AF_TR_URL=${AF_TR_URL%/}
      . "$AF_LIB/tracker/_issues.sh" ;;
    github|gitlab)
      f=$(af_get forge 2>/dev/null) || f=""
      s=$(af_get tracker.project 2>/dev/null) || s=""
      h=$(af_get tracker.host 2>/dev/null) || h=""
      if [ "$k" = "$f" ]; then
        local hs; hs=$(af_remote "$AF_ROOT") || af_fail "$hs"
        [ -n "$h" ] || h=${hs%% *}; [ -n "$s" ] || s=${hs#* }
      else
        [ -n "$s" ] || af_die "tracker.kind $k differs from forge $f: set tracker.project"
        [ -n "$h" ] || h=$k.com
      fi
      AF_TR_HOST=$h AF_TR_SLUG=$s
      . "$AF_LIB/tracker/_issues.sh" ;;
    *) af_die "unknown tracker.kind: $k" ;;
  esac
  AF_TRACKER=$k
  . "$AF_LIB/tracker/$k.sh"
}
