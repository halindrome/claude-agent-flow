#!/usr/bin/env bash
# GitHub issue primitives for _issues.sh, through `gh api`.
_tg() { local p=$1; shift; gh api --hostname "$AF_TR_HOST" "repos/$AF_TR_SLUG/$p" "$@"; }
_tg_raw() { jq -c '{number, title, body, state, labels:[.labels[]?.name], url:.html_url}'; }
_tg_labels() { jq -r '.[] | "labels[]=" + .' <<<"$1"; }   # LABELS_JSON -> -f args, one per line

_it_get() {
  local r; r=$(_tg "issues/$1") || return 1
  jq -e 'has("pull_request")' >/dev/null <<<"$r" && { echo "#$1 is a pull request, not an issue" >&2; return 1; }
  _tg_raw <<<"$r"
}
_it_create() {
  local a=() l r
  while IFS= read -r l; do [ -n "$l" ] && a+=(-f "$l"); done <<<"$(_tg_labels "$3")"
  r=$(_tg issues -X POST -f title="$1" -f body="$2" ${a[@]+"${a[@]}"}) || return 1; _tg_raw <<<"$r"
}
_it_comments() { local r; r=$(_tg "issues/$1/comments?per_page=100") || return 1; jq -c '[.[] | {author:.user.login, created:.created_at, body}]' <<<"$r"; }
_it_comment() { local r; r=$(_tg "issues/$1/comments" -X POST -f body="$2") || return 1; jq -c '{id:(.id|tostring), url:.html_url}' <<<"$r"; }
_it_children() { # pull requests carry labels too: drop them
  local r; r=$(_tg "issues?labels=parent:$1&state=all&per_page=100") || return 1
  jq -c '.[] | select(has("pull_request") | not)' <<<"$r" | _tg_raw | jq -sc .
}
_it_set_body() { _tg "issues/$1" -X PATCH -f body="$2" >/dev/null; }
_it_set_title() { _tg "issues/$1" -X PATCH -f title="$2" >/dev/null; }
_it_set_labels() { # GitHub replaces the whole label set with NEW
  local a=() l
  while IFS= read -r l; do [ -n "$l" ] && a+=(-f "$l"); done <<<"$(_tg_labels "$3")"
  [ "${4:-}" = close ] && a+=(-f state=closed)
  _tg "issues/$1" -X PATCH ${a[@]+"${a[@]}"} >/dev/null
}
