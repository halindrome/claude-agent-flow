#!/usr/bin/env bash
# metrics.test.sh: bin/metrics records a CR's review rounds and escaped bugs, and totals them.
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; . "$SUITE_DIR/lib.sh"
proj() { # DIR SLUG: a single-repo project whose origin is SLUG
  mkrepo "$1"; git -C "$1" remote add origin "https://gl.example/$2.git"
  echo '{"version":1,"forge":"gitlab","targets":{"app":{"path":"."}}}' >"$1/.claude/agent-flow.json"
}
proj "$TMP/a" grp/api; proj "$TMP/a2" grp/api; proj "$TMP/b" grp/web
F="${AGENT_FLOW_USER_CONFIG%.json}.metrics.jsonl"
m() { local op=$1 p=$2; shift 2; bash "$REPO_SRC/bin/metrics" "$op" --root "$TMP/$p" --target app "$@"; }
rep() { (cd / && bash "$REPO_SRC/bin/metrics" report) | jq -c "$1"; }

echo "[empty]"
eq "a report with nothing recorded" "$(rep '[.crs, .rounds.mean, .blocking.findings, .escaped.bugs]')" "[0,null,0,0]"

echo "[record]"
out=$(m record a --cr 7 --ticket ABC-1 --blocking 1,0); rc=$?
eq "records the repo, CR, ticket, and rounds" "$rc $(jq -c '[.repo,.cr,.ticket,.blocking,.fix_introduced]' <<<"$out")" '0 ["gl.example/grp/api",7,"ABC-1",[1,0],0]'
m record a2 --cr 7 --ticket ABC-1 --blocking 2,1,0 --fix-introduced 1 >/dev/null
m record b --cr 7 --ticket ABC-2 --blocking 0 >/dev/null
eq "again from another checkout replaces it; the same number in another repo doesn't" "$(rep '[.crs,.repos]')" "[2,2]"
eq "rounds: mean and distribution" "$(rep .rounds)" '{"mean":2,"crs_by_count":{"1":1,"3":1}}'
eq "blocking findings" "$(rep .blocking)" '{"findings":3,"crs_with_any":1,"fix_introduced":1}'

echo "[escape]"
m escape a --cr 7 --bug ABC-9 >/dev/null; m escape a2 --cr 7 --bug ABC-9 >/dev/null; m escape a --cr 7 --bug ABC-10 >/dev/null
eq "bugs count once each, and their CR once" "$(rep .escaped)" '{"bugs":2,"crs":1}'
eq "an unrecorded CR: refused" "$(m escape a --cr 8 --bug ABC-9 >/dev/null; echo $?)" 2

echo "[models]"
export CLAUDE_CONFIG_DIR="$TMP/cc" CLAUDE_CODE_SESSION_ID=s1
L="$TMP/cc/projects/my proj"; mkdir -p "$L/s1/subagents" "$L/s0/subagents"; : >"$L/s1.jsonl"
log() { # FILE PROMPT MODEL...
  local f="$L/$1.jsonl"; jq -nc --arg p "$2" '{type:"user",message:{role:"user",content:$p}}' >"$f"; shift 2
  local x; for x in "$@"; do jq -nc --arg m "$x" '{type:"assistant",message:{model:$m,usage:{iterations:[{model:"advisor-9"}]}}}' >>"$f"; done; }
log s0/subagents/a1 $'Target: app\nTicket: ABC-3 (app: a note)\nScope: x' sonnet-1 "<synthetic>"   # an earlier session
log s1/subagents/a2 $'Target: app\nTicket: ABC-30\nScope: x' wrong-ticket
log s1/subagents/a3 'brief_path=/tmp/qa-cycle-0ab1-9/brief.txt' opus-1 opus-2
log s1/subagents/a4 'brief_path=/tmp/qa-cycle-0ab1-91/brief.txt' wrong-cr
echo '{damaged' >>"$L/s1/subagents/a3.jsonl"
eq "read from the logs of the ticket and the CR only, in any session" "$(m record a --cr 9 --ticket ABC-3 --blocking 1,0 | jq -c .models)" \
  '{"implementer":["sonnet-1"],"qa":["opus-1","opus-2"]}'
m escape a --cr 9 --bug ABC-11 >/dev/null
eq "the report splits by them; records without any are unknown" "$(rep '.by_model | map([.implementer,.qa,.crs,.rounds_mean,.findings,.escaped_bugs])')" \
  '[["unknown","unknown",2,2,3,2],["sonnet-1","opus-1+opus-2",1,2,1,1]]'
CLAUDE_CODE_SESSION_ID=gone
eq "no logs: recorded all the same" "$(m record a --cr 9 --ticket ABC-3 --blocking 1,0 | jq -c '[.cr,.models]')" '[9,{"implementer":[],"qa":[]}]'

echo "[bad input writes nothing]"
n=$(wc -l <"$F")
bad_in() { eq "$1" "$(shift; m "$@" | jq -r 'has("error")'; echo "${PIPESTATUS[0]}")" "true
2"; }
bad_in "no rounds" record a --cr 1 --ticket ABC-1
bad_in "a round that is not a count" record a --cr 1 --ticket ABC-1 --blocking 1,x
bad_in "a CR that is not a number" record a --cr '!1' --ticket ABC-1 --blocking 0
bad_in "more fix-introduced findings than findings" record a --cr 1 --ticket ABC-1 --blocking 1,0 --fix-introduced 2
bad_in "a flag with no value" record a --cr 1 --ticket ABC-1 --blocking
bad_in "an unknown command" nope a --cr 1
eq "the file is unchanged" "$(wc -l <"$F")" "$n"
echo '{broken' >>"$F"
eq "a damaged file: an error, not wrong totals" "$(rep 'has("error")')" true
finish
