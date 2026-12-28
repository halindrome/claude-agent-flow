#!/usr/bin/env bash
# Forgejo issue primitives for _issues.sh, through the REST API v1 with curl (there is no CLI to lean on).
# Auth: an access token from the env var named by tracker.auth.token_env (default FORGEJO_TOKEN). It
# reaches curl on stdin, never in argv.
# Labels go by id and must exist first, so missing ones are created here.

_tf() { # METHOD PATH [JSON]
  local t k a out why
  t=$(af_get tracker.auth.token_env 2>/dev/null) || t=FORGEJO_TOKEN
  k=$(printenv "$t" || true)
  [ -n "$k" ] || { echo "Forgejo token missing: set \$$t in your own environment, then start a new session" >&2; return 1; }
  a=(-sS --fail-with-body -X "$1" -H 'Accept: application/json' "$AF_TR_URL/api/v1/$2")
  [ $# -ge 3 ] && a+=(-H 'Content-Type: application/json' --data-binary "$3")
  if out=$(printf 'header = "Authorization: token %s"\n' "$(sed 's/[\\"]/\\&/g' <<<"$k")" | curl -K - "${a[@]}"); then
    printf '%s\n' "$out"; return 0
  fi
  why=$(jq -r '.message // empty' <<<"$out" 2>/dev/null) || why=""
  echo "Forgejo refused $1 $2${why:+: $why}" >&2; return 1
}
_tf_all() { # PATH QUERY: every page as one array. The server caps the page size, so stop at an empty page
  local p=1 r n all='[]'
  while :; do
    r=$(_tf GET "$1?${2:+$2&}limit=50&page=$p") || return 1
    n=$(jq length <<<"$r") || return 1
    [ "$n" -gt 0 ] || break
    all=$(printf '%s\n%s\n' "$all" "$r" | jq -sc add); p=$((p+1))
  done
  printf '%s\n' "$all"
}
_tf_raw() { jq -c '{number, title, body, state, labels:[.labels[]?.name], url:.html_url}'; }
_tf_missing() { jq -sc '(.[0] - [.[1][].name]) | unique' <<<"$1"$'\n'"$2"; }   # WANTED_NAMES HAVE
_tf_ids() { # LABELS_JSON (names) -> their ids, creating the ones that are not there
  local have more miss l r
  [ "$(jq length <<<"$1")" -gt 0 ] || { echo '[]'; return 0; }
  have=$(_tf_all "repos/$AF_TR_SLUG/labels" "") || return 1
  miss=$(_tf_missing "$1" "$have")
  if [ "$miss" != '[]' ]; then   # the owner may be an organization with shared labels; a user has none (404)
    more=$(_tf_all "orgs/${AF_TR_SLUG%%/*}/labels" "" 2>/dev/null) || more='[]'
    have=$(printf '%s\n%s\n' "$have" "$more" | jq -sc add); miss=$(_tf_missing "$1" "$have")
  fi
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    r=$(_tf POST "repos/$AF_TR_SLUG/labels" "$(jq -nc --arg n "$l" '{name:$n, color:"#ededed"}')") || return 1
    have=$(printf '%s\n[%s]\n' "$have" "$r" | jq -sc add)
  done <<<"$(jq -r '.[]' <<<"$miss")"
  jq -sc '.[1] as $h | .[0] | unique | map(. as $n | [$h[] | select(.name == $n) | .id][0])' <<<"$1"$'\n'"$have"
}

_it_get() {
  local r; r=$(_tf GET "repos/$AF_TR_SLUG/issues/$1") || return 1
  # the key is there on plain issues too, as null
  jq -e '.pull_request != null' >/dev/null <<<"$r" && { echo "#$1 is a pull request, not an issue" >&2; return 1; }
  _tf_raw <<<"$r"
}
_it_create() {
  local ids r; ids=$(_tf_ids "$3") || return 1
  r=$(_tf POST "repos/$AF_TR_SLUG/issues" "$(jq -nc --arg t "$1" --arg b "$2" --argjson l "$ids" '{title:$t, body:$b, labels:$l}')") || return 1
  _tf_raw <<<"$r"
}
_it_comments() { local r; r=$(_tf GET "repos/$AF_TR_SLUG/issues/$1/comments") || return 1; jq -c '[.[] | {author:.user.login, created:.created_at, body}]' <<<"$r"; }
_it_comment() { local r; r=$(_tf POST "repos/$AF_TR_SLUG/issues/$1/comments" "$(jq -nc --arg b "$2" '{body:$b}')") || return 1; jq -c '{id:(.id|tostring), url:.html_url}' <<<"$r"; }
_it_children() { # Forgejo ignores a label filter it does not know and returns every issue: check the label here too
  local r; r=$(_tf_all "repos/$AF_TR_SLUG/issues" "labels=parent:$1&state=all&type=issues") || return 1
  jq -c --arg l "parent:$1" '.[] | select(.pull_request == null and any(.labels[]?; .name == $l))' <<<"$r" | _tf_raw | jq -sc .
}
_tf_patch() { _tf PATCH "repos/$AF_TR_SLUG/issues/$1" "$2" >/dev/null; }
_it_set_body() { _tf_patch "$1" "$(jq -nc --arg v "$2" '{body:$v}')"; }
_it_set_title() { _tf_patch "$1" "$(jq -nc --arg v "$2" '{title:$v}')"; }
_it_set_labels() { # the whole label set is replaced with NEW
  local ids; ids=$(_tf_ids "$3") || return 1
  _tf PUT "repos/$AF_TR_SLUG/issues/$1/labels" "$(jq -nc --argjson l "$ids" '{labels:$l}')" >/dev/null || return 1
  [ "${4:-}" != close ] || _tf_patch "$1" '{"state":"closed"}'
}
