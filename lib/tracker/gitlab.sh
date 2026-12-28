#!/usr/bin/env bash
# GitLab issue primitives for _issues.sh, through `glab api`. Labels are comma-joined, so a
# label containing a comma is refused.
_tl() { local p=$1 e; shift; e=$(jq -rn --arg s "$AF_TR_SLUG" '$s|@uri'); glab api --hostname "$AF_TR_HOST" "projects/$e/$p" "$@"; }
_tl_raw() { jq -c '{number:.iid, title, body:.description, state:(if .state=="opened" then "open" else .state end), labels, url:.web_url}'; }
_tl_csv() { jq -er 'if any(.[]; contains(",")) then error("a label contains a comma") else join(",") end' <<<"$1"; }

_it_get() { local r; r=$(_tl "issues/$1") || return 1; _tl_raw <<<"$r"; }
_it_create() {
  local l r a=(); l=$(_tl_csv "$3") || return 1; [ -n "$l" ] && a=(-f "labels=$l")
  r=$(_tl issues -X POST -f title="$1" -f description="$2" ${a[@]+"${a[@]}"}) || return 1; _tl_raw <<<"$r"
}
_it_comments() { # notes, minus GitLab's own system notes (label changes and the like)
  local r; r=$(_tl "issues/$1/notes?sort=asc&per_page=100") || return 1
  jq -c '[.[] | select(.system | not) | {author:.author.username, created:.created_at, body}]' <<<"$r"
}
_it_comment() { local r; r=$(_tl "issues/$1/notes" -X POST -f body="$2") || return 1; jq -c '{id:(.id|tostring), url:null}' <<<"$r"; }
_it_children() { local r; r=$(_tl "issues?labels=parent:$1&per_page=100") || return 1; jq -c '.[]' <<<"$r" | _tl_raw | jq -sc .; }
_it_set_body() { _tl "issues/$1" -X PUT -f description="$2" >/dev/null; }
_it_set_title() { _tl "issues/$1" -X PUT -f title="$2" >/dev/null; }
_it_set_labels() { # GitLab adds and removes in place: the difference between OLD and NEW
  local rm add a=()
  add=$(_tl_csv "$(jq -nc --argjson o "$2" --argjson n "$3" '$n - $o')") || return 1
  rm=$(_tl_csv "$(jq -nc --argjson o "$2" --argjson n "$3" '$o - $n')") || return 1
  [ -n "$add" ] && a+=(-f "add_labels=$add"); [ -n "$rm" ] && a+=(-f "remove_labels=$rm")
  [ "${4:-}" = close ] && a+=(-f state_event=close)
  [ ${#a[@]} -gt 0 ] || return 0
  _tl "issues/$1" -X PUT "${a[@]}" >/dev/null
}
