#!/usr/bin/env bash
# Shared by the GitHub, GitLab, and Forgejo issue adapters: the tier-agnostic conventions.
#   label target:<name>  = the router field      label status:<name> = the workflow state
#   label parent:<N> + body line "Part of #N"     = epic membership
#   body line "Blocked by #N" (one per line)       = a blocks link
# Each forge file provides the primitives: _it_get N (raw {number,title,body,state,labels,url}),
# _it_create TITLE BODY LABELS_JSON (raw), _it_set_body N BODY, _it_set_title N TITLE, _it_set_labels N OLD NEW [close],
# _it_comments N ([{author,created,body}]), _it_comment N BODY ({id,url}), _it_children N (raw array).
# ponytail: native dependencies, sub-issues, and GitLab epics wait for a live tier check.

af_tr_key() { local n=${1#\#}; [[ $n =~ ^[0-9]+$ ]] || return 1; AF_TR_KEY="#$n"; }
_it_n() { printf %s "${1#\#}"; }

_tr_norm() { jq -c '
  (.body // "") as $b | [.labels[]?] as $l
  | def lv(p): [$l[] | select(startswith(p)) | ltrimstr(p)][0];
  {key:("#"+(.number|tostring)), title, body:$b, state, labels:$l, url,
   target:lv("target:"), status:lv("status:"), parent:(lv("parent:") | if . then "#"+. else null end),
   blocked_by:[$b | scan("(?m)^Blocked by #([0-9]+)\\s*$") | "#"+.[0]]}'; }

af_tr_get() { local r; r=$(_it_get "$(_it_n "$1")") || return 1; _tr_norm <<<"$r"; }

af_tr_create() { # TITLE BODY TARGET STATUS PARENT LABELS BLOCKED
  local body=$2 tail="" n labels r
  [ -z "${AF_TR_FIELDS:-}" ] || { echo "--fields is Jira-only: issues here have labels, not fields" >&2; return 1; }
  [ -n "$5" ] && tail+=$'\n'"Part of #$(_it_n "$5")"
  for n in $(jq -r '.[]' <<<"$7"); do tail+=$'\n'"Blocked by #$(_it_n "$n")"; done
  [ -n "$tail" ] && body+=$'\n'"$tail"
  labels=$(jq -c --arg t "$3" --arg s "$4" --arg p "$(_it_n "$5")" '.
    + (if $t=="" then [] else ["target:"+$t] end) + (if $s=="" then [] else ["status:"+$s] end)
    + (if $p=="" then [] else ["parent:"+$p] end)' <<<"$6")
  r=$(_it_create "$1" "$body" "$labels") || return 1; _tr_norm <<<"$r"
}

af_tr_update() { # KEY TITLE BODY: link lines the new body lacks are carried over from the old one
  local n cur body; n=$(_it_n "$1")
  [ -z "${AF_TR_FIELDS:-}" ] || { echo "--fields is Jira-only: issues here have labels, not fields" >&2; return 1; }
  if [ -n "$3" ]; then
    cur=$(af_tr_get "$n") || return 1
    body=$(jq -r --arg b "$3" 'def links: [split("\n")[] | sub("\\s+$"; "") | select(test("^(Blocked by|Part of) #[0-9]+$"))];
      ((.body | links) - ($b | links)) as $keep | $b + (if $keep == [] then "" else "\n\n" + ($keep | join("\n")) end)' <<<"$cur") || return 1
    _it_set_body "$n" "$body" || return 1
  fi
  if [ -n "$2" ]; then _it_set_title "$n" "$2" || { [ -z "$3" ] || echo "the body was updated, but the title was not" >&2; return 1; }; fi
  af_tr_get "$n"
}

af_tr_link() { # BLOCKER BLOCKED: a "Blocked by" line in BLOCKED's body
  local a b cur; a="#$(_it_n "$1")" b=$(_it_n "$2")
  cur=$(af_tr_get "$b") || return 1
  if jq -e --arg a "$a" '.blocked_by | index($a) != null' >/dev/null <<<"$cur"; then printf '%s\n' "$cur"; return 0; fi
  _it_set_body "$b" "$(jq -r .body <<<"$cur")"$'\n'"Blocked by $a" || return 1
  af_tr_get "$b"
}

af_tr_comments() { _it_comments "$(_it_n "$1")"; }   # [{author,created,body}], oldest first
af_tr_comment() { # KEY BODY -> {key, id, url}
  local r; r=$(_it_comment "$(_it_n "$1")" "$2") || return 1; jq -c --arg k "#$(_it_n "$1")" '{key:$k} + .' <<<"$r"
}

af_tr_children() { # KEY: open and closed issues labelled parent:N
  local r; r=$(_it_children "$(_it_n "$1")") || return 1
  jq -c '.[]' <<<"$r" | _tr_norm | jq -sc 'map({key, title, status:(.status // .state)})'
}

af_tr_transition() { # KEY NAME CLOSE: status:NAME replaces any other status: label
  local n cur old new; n=$(_it_n "$1")
  cur=$(af_tr_get "$n") || return 1
  old=$(jq -c .labels <<<"$cur")
  new=$(jq -c --arg s "status:$2" '[.[] | select(startswith("status:") | not)] + [$s]' <<<"$old")
  _it_set_labels "$n" "$old" "$new" $([ "$3" = 1 ] && echo close) || return 1
  af_tr_get "$n"
}
