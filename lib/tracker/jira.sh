#!/usr/bin/env bash
# Jira adapter for tracker.sh, through the REST API v2 (plain-text bodies, not ADF).
# Auth: Basic, email + API token, read from the env vars tracker.auth.email_env / token_env
# (default ATLASSIAN_USER_EMAIL / ATLASSIAN_API_TOKEN, the names the common Jira MCP server reads, so one environment serves both). They reach curl on stdin, never in argv.
# A wrong token answers 401, or on create a misleading 400 "project doesn't exist": check
# GET /rest/api/2/myself before believing the project is wrong.
AF_TR_RF=$(af_get tracker.router_field.id 2>/dev/null) || AF_TR_RF=""
AF_TR_TARGETS=$(af_get targets 2>/dev/null) || AF_TR_TARGETS='{}'

_jr() { # METHOD PATH [JSON]
  local e t u k a
  e=$(af_get tracker.auth.email_env 2>/dev/null) || e=ATLASSIAN_USER_EMAIL
  t=$(af_get tracker.auth.token_env 2>/dev/null) || t=ATLASSIAN_API_TOKEN
  u=$(printenv "$e" || true); k=$(printenv "$t" || true)
  [ -n "$u" ] && [ -n "$k" ] || { echo "Jira credentials missing: set \$$e and \$$t in your own environment (shell profile, or the env block of your user settings; a per-project .envrc works too), then start a new session: a running session does not pick them up" >&2; return 1; }
  a=(-sS --fail-with-body -X "$1" -H 'Accept: application/json' "$AF_TR_URL/rest/api/2/$2")
  [ $# -ge 3 ] && a+=(-H 'Content-Type: application/json' --data-binary "$3")
  local out why
  if out=$(printf 'user = "%s:%s"\n' "$(sed 's/[\\"]/\\&/g' <<<"$u")" "$(sed 's/[\\"]/\\&/g' <<<"$k")" | curl -K - "${a[@]}"); then
    printf '%s\n' "$out"; return 0
  fi
  # Jira says why in the body ("fixVersions: Fix versions is required."): pass it on
  why=$(jq -r '[.errorMessages[]?, ((.errors // {}) | to_entries[] | "\(.key): \(.value)")] | join("; ")' <<<"$out" 2>/dev/null) || why=""
  echo "Jira refused $1 $2${why:+: $why}" >&2; return 1
}

_jr_norm() { jq -c --arg url "$AF_TR_URL" --arg rf "$AF_TR_RF" --argjson tg "$AF_TR_TARGETS" '
  .fields as $f
  | (if $rf == "" then null else $f[$rf] end
     | if type == "object" then .value elif type == "array" then (.[0] | if type == "object" then .value else . end) else . end) as $rv
  | {key, title:$f.summary, body:($f.description // ""),
     state:(if $f.status.statusCategory.key == "done" then "closed" else "open" end),
     labels:($f.labels // []), url:($url + "/browse/" + .key),
     target:(if $rv == null then null else ([$tg | to_entries[] | select(.value.router_value == $rv) | .key][0] // $rv) end),
     status:$f.status.name, parent:($f.parent.key // null),
     blocked_by:[$f.issuelinks[]? | select(.type.name == "Blocks" and .inwardIssue) | .inwardIssue.key]}'; }

af_tr_key() { # ABC-12, abc-12, or a bare 12 in tracker.project
  local k p; k=$(tr '[:lower:]' '[:upper:]' <<<"$1")
  if [[ $k =~ ^[0-9]+$ ]]; then p=$(af_get tracker.project 2>/dev/null) || return 1; k="$p-$k"; fi
  [[ $k =~ ^[A-Z][A-Z0-9_]*-[0-9]+$ ]] || return 1; AF_TR_KEY=$k
}

af_tr_get() {
  local r; r=$(_jr GET "issue/$1?fields=summary,description,status,labels,parent,issuelinks${AF_TR_RF:+,$AF_TR_RF}") || return 1
  _jr_norm <<<"$r"
}

af_tr_create() { # TITLE BODY TARGET STATUS PARENT LABELS BLOCKED
  local p it req tv="" f r k n
  p=$(af_get tracker.project 2>/dev/null) || { echo "tracker.project (the Jira project key) is required to create" >&2; return 1; }
  it=$(af_get tracker.issue_type 2>/dev/null) || it=Task
  req=$(af_get tracker.required_fields 2>/dev/null) || req='{}'
  local ex=${AF_TR_FIELDS:-}; [ -n "$ex" ] || ex='{}'   # bin/issue --fields
  local inh='{}' ids                                     # tracker.inherit_fields: copied from --parent
  ids=$(af_get tracker.inherit_fields 2>/dev/null | jq -r 'join(",")') || ids=""
  if [ -n "$5" ] && [ -n "$ids" ]; then
    inh=$(_jr GET "issue/$5?fields=$ids") || { echo "reading $ids from parent $5 failed" >&2; return 1; }
    inh=$(jq -c --arg ids "$ids" '.fields as $f | reduce ($ids | split(","))[] as $i ({}; if $f[$i] == null then . else .[$i] = $f[$i] end)' <<<"$inh")
  fi
  if [ -n "$3" ]; then
    [ -n "$AF_TR_RF" ] || { echo "a target needs tracker.router_field.id" >&2; return 1; }
    tv=$(af_get "targets.$3.router_value" 2>/dev/null) || tv=$3
  fi
  f=$(jq -nc --arg p "$p" --arg t "$1" --arg b "$2" --arg it "$it" --arg rf "$AF_TR_RF" --arg tv "$tv" \
        --arg par "$5" --argjson l "$6" --argjson req "$req" --argjson inh "$inh" --argjson ex "$ex" '{fields: ($req + $inh + $ex
      + {project:{key:$p}, summary:$t, description:$b, issuetype:{name:$it}, labels:$l}
      + (if $tv == "" then {} else {($rf):{value:$tv}} end)
      + (if $par == "" then {} else {parent:{key:$par}} end))}')
  r=$(_jr POST issue "$f") || return 1; k=$(jq -r .key <<<"$r")
  for n in $(jq -r '.[]' <<<"$7"); do af_tr_link "$n" "$k" >/dev/null || { echo "created $k, but linking $n failed" >&2; return 1; }; done
  if [ -n "$4" ]; then af_tr_transition "$k" "$4" 0 >/dev/null || { echo "created $k, but the transition failed" >&2; return 1; }; fi
  af_tr_get "$k"
}

af_tr_update() { # KEY TITLE BODY
  local ex=${AF_TR_FIELDS:-}; [ -n "$ex" ] || ex='{}'
  _jr PUT "issue/$1" "$(jq -nc --arg t "$2" --arg b "$3" --argjson ex "$ex" '{fields: ($ex
    + (if $t == "" then {} else {summary:$t} end) + (if $b == "" then {} else {description:$b} end))}')" >/dev/null || return 1
  af_tr_get "$1"
}

af_tr_link() { # BLOCKER BLOCKED
  # POST {inwardIssue: A, outwardIssue: B} of type Blocks means "A blocks B". Checked 2026-12-17 on six
  # live links: Jira stores the body as posted, and A's own view says "blocks" B. (A common reading
  # of Atlassian's docs has it the other way round, and is wrong.)
  local cur; cur=$(af_tr_get "$2") || return 1
  if jq -e --arg a "$1" '.blocked_by | index($a) != null' >/dev/null <<<"$cur"; then printf '%s\n' "$cur"; return 0; fi
  _jr POST issueLink "$(jq -nc --arg a "$1" --arg b "$2" '{type:{name:"Blocks"}, inwardIssue:{key:$a}, outwardIssue:{key:$b}}')" >/dev/null || return 1
  af_tr_get "$2"
}

af_tr_comments() { # KEY: oldest first; bodies are wiki markup (REST v2)
  local r; r=$(_jr GET "issue/$1/comment?orderBy=created&maxResults=100") || return 1
  jq -c '[.comments[] | {author:(.author.displayName // ""), created, body}]' <<<"$r"
}

af_tr_comment() { # KEY BODY -> {key, id, url}; the body is wiki markup, like the description
  local r; r=$(_jr POST "issue/$1/comment" "$(jq -nc --arg b "$2" '{body:$b}')") || return 1
  jq -c --arg k "$1" --arg u "$AF_TR_URL" '{key:$k, id, url:($u + "/browse/" + $k + "?focusedCommentId=" + .id)}' <<<"$r"
}
af_tr_children() { # KEY: the issues whose parent is KEY (search/jql: Cloud removed the old /search)
  local q r; q=$(jq -rn --arg k "$1" '"parent = \($k) ORDER BY key" | @uri')
  r=$(_jr GET "search/jql?jql=$q&fields=summary,status&maxResults=100") || return 1
  jq -c '[.issues[] | {key, title:.fields.summary, status:.fields.status.name}]' <<<"$r"
}

af_tr_transition() { # KEY NAME CLOSE (Jira closes by status; CLOSE is ignored)
  local cur ts id
  cur=$(af_tr_get "$1") || return 1
  if jq -e --arg n "$2" '(.status | ascii_downcase) == ($n | ascii_downcase)' >/dev/null <<<"$cur"; then printf '%s\n' "$cur"; return 0; fi
  ts=$(_jr GET "issue/$1/transitions") || return 1
  # by transition name or target status name; ids differ per issue type, so never hard-code one
  id=$(jq -r --arg n "$2" '[.transitions[] | select([.name, .to.name] | map(ascii_downcase) | index($n | ascii_downcase)) | .id][0] // empty' <<<"$ts")
  [ -n "$id" ] || { echo "no transition to '$2' from $(jq -r .status <<<"$cur"); available: $(jq -r '[.transitions[].name] | join(", ")' <<<"$ts")" >&2; return 1; }
  _jr POST "issue/$1/transitions" "$(jq -nc --arg i "$id" '{transition:{id:$i}}')" >/dev/null || return 1
  af_tr_get "$1"
}
