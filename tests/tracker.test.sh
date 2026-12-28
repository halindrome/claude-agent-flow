#!/usr/bin/env bash
# tracker.test.sh: bin/issue on GitHub and GitLab issues, stubbed gh/glab. Run: bash tests/tracker.test.sh
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SUITE_DIR/lib.sh"
stub_init
BIN="$REPO_SRC/bin"
P="$TMP/p"; mkrepo "$P"
cfg() { printf '%s\n' "$1" >"$P/.claude/agent-flow.json"; }
iss() { bash "$BIN/issue" "$@" --root "$P"; }
NL=$'\n'

echo "tracker tests"
echo "[where the issues live]"
git -C "$P" remote add origin git@ghe.example:acme/app.git
cfg '{"version":1,"forge":"github","tracker":{"kind":"github"}}'
fx gh-12.json <<'EOF'
{"number":12,"title":"T","body":"Do it.\nBlocked by #3\r\nBlocked by #40  \nnot Blocked by #5\nBlocked by #6 and #7","state":"open",
 "labels":[{"name":"target:api"},{"name":"status:In Progress"},{"name":"parent:9"},{"name":"bug"}],"html_url":"https://ghe.example/acme/app/issues/12"}
EOF
stub_reset; rule "gh api --hostname ghe.example repos/acme/app/issues/12" gh-12.json
out=$(iss get --key '#12')
eq "same forge: origin's host and repo" "$(jq -r .key <<<"$out")" "#12"
eq "router label, status label, parent label" "$(jq -c '[.target,.status,.parent]' <<<"$out")" '["api","In Progress","#9"]'
eq "Blocked by: whole lines only (CRLF and trailing space fine)" "$(jq -c .blocked_by <<<"$out")" '["#3","#40"]'
no_unmatched "github get"

cfg '{"version":1,"forge":"gitlab","tracker":{"kind":"github"}}'
eq "a tracker on another forge needs tracker.project" "$(iss get --key 1 | jq -r .error)" "tracker.kind github differs from forge gitlab: set tracker.project"
cfg '{"version":1,"forge":"gitlab","tracker":{"kind":"github","project":"acme/issues"}}'
stub_reset; rule "gh api --hostname github.com repos/acme/issues/issues/12" gh-12.json
eq "... then github.com by default" "$(iss get --key 12 | jq -r .key)" "#12"
cfg '{"version":1,"forge":"gitlab","tracker":{"kind":"github","project":"acme/issues","host":"gh.corp"}}'
stub_reset; rule "gh api --hostname gh.corp repos/acme/issues/issues/12" gh-12.json
eq "... or tracker.host" "$(iss get --key 12 | jq -r .key)" "#12"
cfg '{"version":1,"forge":"gitlab","tracker":{"kind":"jira","project":"ABC"}}'
eq "jira needs tracker.url" "$(iss get --key 1 | jq -r .error | grep -c 'needs tracker.url')" 1
cfg '{"version":1,"forge":"gitlab"}'
eq "none (the default): the plan file" "$(iss get --key 1 | jq -r .error | grep -c 'plan file')" 1
cfg '{"version":1,"forge":"github","tracker":{"kind":"github"}}'
eq "a key that is not a number" "$(iss get --key ABC-1 | jq -r .error)" "not a github issue key: ABC-1"
fx gh-pr.json <<<'{"number":5,"pull_request":{},"title":"x","body":"","state":"open","labels":[],"html_url":"u"}'
stub_reset; rule "gh api *issues/5" gh-pr.json
eq "a pull request is not an issue" "$(iss get --key 5 | jq -r .error)" "issue get failed: #5 is a pull request, not an issue"

for F in github gitlab; do
  echo "[$F]"
  if [ $F = github ]; then
    git -C "$P" remote set-url origin git@ghe.example:acme/app.git; cfg '{"version":1,"forge":"github","tracker":{"kind":"github"}}'
    G="gh api --hostname ghe.example repos/acme/app/issues"; BODY=body
    mk() { jq -c '{number:.n, title:"T", body:.b, state:(.s // "open"), labels:[.l[] | {name:.}], html_url:"u"}'; }
  else
    git -C "$P" remote set-url origin git@gl.example:grp/app.git; cfg '{"version":1,"forge":"gitlab","tracker":{"kind":"gitlab"}}'
    G="glab api --hostname gl.example projects/grp%2Fapp/issues"; BODY=description
    mk() { jq -c '{iid:.n, title:"T", description:.b, state:(if (.s // "open")=="open" then "opened" else .s end), labels:.l, web_url:"u"}'; }
  fi
  printf 'Do it.\n\nPart of #9\nBlocked by #3\nBlocked by #4' >"$TMP/full-body"
  jq -n --rawfile b "$TMP/full-body" '{n:20, b:$b, l:["bug","target:api","status:Ready","parent:9"]}' | mk | fx "$F-new.json"
  printf 'Do it.\n' >"$TMP/body.md"
  stub_reset; rule "$G -X POST *" "$F-new.json"
  out=$(iss create --title T --body-file "$TMP/body.md" --target api --status Ready --parent 9 --blocked-by 3 --blocked-by '#4' --label bug)
  eq "create: body carries Part of and Blocked by lines, exactly" "$(field_of $BODY)" "$(cat "$TMP/full-body")"
  if [ $F = github ]; then
    eq "create: one labels[] per label" "$(grep -o 'labels\[\]=[^ ]*' "$STUB_DIR/calls" | tr '\n' ' ')" "labels[]=bug labels[]=target:api labels[]=status:Ready labels[]=parent:9 "
  else
    eq "create: labels comma-joined" "$(field_of labels)" "bug,target:api,status:Ready,parent:9"
  fi
  eq "create: returns the normalised issue" "$(jq -c '[.key,.target,.status,.parent,.blocked_by]' <<<"$out")" '["#20","api","Ready","#9",["#3","#4"]]'
  no_unmatched "$F create"

  jq -n '{n:21, b:"Body", l:["status:Ready","status:Stale","bug"]}' | mk | fx "$F-21.json"
  jq -n '{n:21, b:"Body", l:["bug","status:Needs QA"]}' | mk | fx "$F-21b.json"
  stub_reset; rule "$G/21 -X P*" -; rule "$G/21" "$F-21.json,$F-21b.json"
  out=$(iss transition --key 21 --to "Needs QA")
  if [ $F = github ]; then
    eq "transition: the whole label set replaced, other status labels gone" "$(grep -c -- '-X PATCH -f labels\[\]=bug -f labels\[\]=status:Needs QA$' "$STUB_DIR/calls")" 1
  else
    eq "transition: add the new status, remove the old ones" "$(field_of add_labels) / $(field_of remove_labels)" "status:Needs QA / status:Ready,status:Stale"
  fi
  eq "transition: not closed unless asked" "$(grep -c 'state' "$STUB_DIR/calls")" 0
  eq "transition: returns the issue after" "$(jq -r .status <<<"$out")" "Needs QA"
  stub_reset; rule "$G/21 -X P*" -; rule "$G/21" "$F-21.json"
  iss transition --key 21 --to Done --close >/dev/null
  if [ $F = github ]; then eq "--close closes" "$(field_of state)" closed; else eq "--close closes" "$(field_of state_event)" close; fi
  no_unmatched "$F transition"

  jq -n '{n:22, b:"Body\nBlocked by #3", l:[]}' | mk | fx "$F-22.json"
  stub_reset; rule "$G/22 -X P*" -; rule "$G/22" "$F-22.json"
  iss link --blocker 7 --blocked 22 >/dev/null
  eq "link: appends a Blocked by line, existing body kept" "$(field_of $BODY)" "Body${NL}Blocked by #3${NL}Blocked by #7"
  stub_reset; rule "$G/22 -X P*" -; rule "$G/22" "$F-22.json"
  iss link --blocker '#3' --blocked 22 >/dev/null
  eq "link: already there, nothing written" "$(grep -c -- '-X P' "$STUB_DIR/calls")" 0
  eq "link: an issue cannot block itself" "$(iss link --blocker 22 --blocked 22 | jq -r .error)" "an issue cannot block itself"
  no_unmatched "$F link"

  jq -n '{n:23, b:"Old\r\n\r\nPart of #9\r\nBlocked by #3\nBlocked by #4", l:[]}' | mk | fx "$F-23.json"
  printf 'New text\n\nBlocked by #4\n' >"$TMP/up.md"
  stub_reset; rule "$G/23 -X P*" -; rule "$G/23" "$F-23.json"
  eq "update: returns the issue" "$(iss update --key 23 --body-file "$TMP/up.md" | jq -r .key)" "#23"
  eq "update: the new body, with the link lines it lacks carried over" "$(field_of $BODY)" "New text${NL}${NL}Blocked by #4${NL}${NL}Part of #9${NL}Blocked by #3"
  eq "update: a title not given is not sent" "$(field_of title)" ""
  stub_reset; rule "$G/23 -X P*" -; rule "$G/23" "$F-23.json"
  iss update --key 23 --title "New title" >/dev/null
  eq "update: a title alone leaves the body" "$(field_of title)/$(field_of $BODY)" "New title/"
  : >"$STUB_DIR/calls"
  eq "update: --fields refused before any write" "$(iss update --key 23 --title X --fields '{"a":1}' | jq -r .error | grep -c Jira-only) $(grep -c -- '-X P' "$STUB_DIR/calls")" "1 0"
  no_unmatched "$F update"

  if [ $F = github ]; then
    echo '[{"user":{"login":"ann"},"created_at":"t1","body":"root cause: X"}]' | fx "$F-cm.json"
    { jq -n '{n:30, b:"", l:["parent:9","status:Ready"]}' | mk; echo '{"number":31,"pull_request":{},"title":"PR","body":"","state":"open","labels":[{"name":"parent:9"}],"html_url":"u"}'
      jq -n '{n:32, b:"", s:"closed", l:["parent:9"]}' | mk; } | jq -sc . | fx "$F-ch.json"
    CM="$G/22/comments?per_page=100"; CH="$G?labels=parent:9&state=all&per_page=100"
  else
    echo '[{"author":{"username":"ann"},"created_at":"t1","body":"root cause: X","system":false},{"author":{"username":"bot"},"created_at":"t2","body":"added label","system":true}]' | fx "$F-cm.json"
    { jq -n '{n:30, b:"", l:["parent:9","status:Ready"]}' | mk; jq -n '{n:32, b:"", s:"closed", l:["parent:9"]}' | mk; } | jq -sc . | fx "$F-ch.json"
    CM="$G/22/notes?sort=asc&per_page=100"; CH="$G?labels=parent:9&per_page=100"
  fi
  stub_reset; rule "$G/22" "$F-22.json"; rule "$CM" "$F-cm.json"; rule "$CH" "$F-ch.json"
  eq "get --comments: author, created, body; no system notes" "$(iss get --key 22 --comments | jq -c '[.key, .comments]')" '["#22",[{"author":"ann","created":"t1","body":"root cause: X"}]]'
  eq "children: parent label, open and closed, no pull requests; status label else state" "$(iss children --key 9)" '[{"key":"#30","title":"T","status":"Ready"},{"key":"#32","title":"T","status":"closed"}]'
  no_unmatched "$F comments/children"

  echo '{"id":77,"html_url":"https://x/c77"}' | fx "$F-c.json"
  printf 'Merged in !5.\nCheck it after deploy.' >"$TMP/cmt.md"
  if [ $F = github ]; then CP="$G/22/comments -X POST *"; CU='"https://x/c77"'; else CP="$G/22/notes -X POST *"; CU=null; fi
  stub_reset; rule "$CP" "$F-c.json"
  out=$(iss comment --key '#22' --body-file "$TMP/cmt.md")
  eq "comment: the body sent exactly" "$(field_of body)" "$(cat "$TMP/cmt.md")"
  eq "comment: key, id, url" "$out" "{\"key\":\"#22\",\"id\":\"77\",\"url\":$CU}"
  no_unmatched "$F comment"
done
eq "update needs something to change" "$(iss update --key 22 | jq -r .error)" "issue update: needs --key and at least one of --title, --body-file, --fields"
: >"$TMP/empty.md"
eq "update: an empty body file never wipes the body" "$(iss update --key 22 --body-file "$TMP/empty.md" | jq -r .error)" "issue update: --body-file is missing or empty: $TMP/empty.md"
eq "comment needs a body file" "$(iss comment --key 22 --body-file "$TMP/none.md" | jq -r .error)" "issue comment: needs --key and an existing --body-file"
eq "issue forges refuse --fields, before any call" "$(: >"$STUB_DIR/calls"; iss create --title T --body-file "$TMP/body.md" --fields '{"a":1}' | jq -r .error) $(grep -c POST "$STUB_DIR/calls")" "issue create failed: --fields is Jira-only: issues here have labels, not fields 0"
eq "gitlab: a label with a comma is refused" "$(iss create --title T --body-file "$TMP/body.md" --label 'a,b' | jq -r .error | grep -c 'contains a comma')" 1

echo "[forgejo]"
cfg '{"version":1,"forge":"github","tracker":{"kind":"forgejo","project":"acme/app"}}'
eq "needs tracker.url" "$(iss get --key 1 | jq -r .error | grep -c 'needs tracker.url')" 1
cfg '{"version":1,"forge":"github","tracker":{"kind":"forgejo","url":"https://fj.example"}}'
eq "needs tracker.project" "$(iss get --key 1 | jq -r .error | grep -c 'needs tracker.project')" 1
cfg '{"version":1,"forge":"github","tracker":{"kind":"forgejo","url":"https://fj.example/","project":"acme/app"}}'
eq "a missing token names the env var" "$(iss get --key 1 | jq -r .error | grep -c 'set \$FORGEJO_TOKEN')" 1
export FORGEJO_TOKEN='f"tok'
FC="curl -K - -sS --fail-with-body -X"; FU="https://fj.example/api/v1/repos/acme/app"; FO="https://fj.example/api/v1/orgs/acme/labels"
fj() { jq -c '{number:.n, title:"T", body:.b, state:(.s // "open"), labels:[.l[] | {id:1, name:.}], html_url:"u", pull_request:.pr}'; }
echo '[]' | fx none.json
jq -n '{n:20, b:"Do it.\n\nPart of #9\nBlocked by #3", l:["bug","target:api","parent:9"]}' | fj | fx fj-20.json
stub_reset; rule "$FC GET * $FU/issues/20" fj-20.json
eq "get: a null pull_request is an issue" "$(iss get --key 20 | jq -c '[.key,.target,.parent,.blocked_by]')" '["#20","api","#9",["#3"]]'
eq "the token reaches curl on stdin, escaped" "$(cat "$STUB_DIR"/stdin.*)" 'header = "Authorization: token f\"tok"'
eq "... and never in argv" "$(grep -c 'f"tok' "$STUB_DIR/calls")" 0
jq -n '{n:5, b:"", l:[], pr:{merged:false}}' | fj | fx fj-pr.json
stub_reset; rule "$FC GET * $FU/issues/5" fj-pr.json
eq "a pull request is refused" "$(iss get --key 5 | jq -r .error)" "issue get failed: #5 is a pull request, not an issue"

echo '[{"id":1,"name":"bug"}]' | fx fj-l1.json; echo '[{"id":2,"name":"target:api"}]' | fx fj-l2.json
echo '[{"id":3,"name":"parent:9"}]' | fx fj-lo.json; echo '{"id":4,"name":"status:To Do"}' | fx fj-ln.json
labels_ok() { rule "$FC GET * $FU/labels?limit=50&page=*" fj-l1.json,fj-l2.json,none.json; rule "$FC GET * $FO?limit=50&page=*" fj-lo.json,none.json; rule "$FC POST * $FU/labels -H*" fj-ln.json; }
stub_reset; labels_ok; rule "$FC POST * $FU/issues -H*" fj-20.json
out=$(iss create --title T --body-file "$TMP/body.md" --target api --status "To Do" --parent 9 --blocked-by 3 --label bug)
eq "create: label ids, from every page, the organization, and a new label" "$(data_of "$FU/issues" | jq -c '.labels | sort')" '[1,2,3,4]'
eq "create: only the label that is nowhere is created" "$(called "-X POST") $(data_of "$FU/labels" | jq -r .name)" "2 status:To Do"
eq "create: body carries the link lines" "$(data_of "$FU/issues" | jq -r .body)" "Do it.${NL}${NL}Part of #9${NL}Blocked by #3"
eq "create: returns the issue" "$(jq -r .key <<<"$out")" "#20"
no_unmatched "forgejo create"
stub_reset; rule "$FC GET * $FU/labels?*" - 22; rule "$FC POST *" fj-ln.json
iss create --title T --body-file "$TMP/body.md" --label bug >/dev/null
eq "create: labels that can't be read stop it before any write" "$(called "-X POST")" 0
stub_reset; labels_ok; rule "$FC GET * $FO?*" - 22; rule "$FC POST * $FU/issues -H*" fj-20.json
iss create --title T --body-file "$TMP/body.md" >/dev/null
eq "create: no labels, no label calls" "$(called /labels)" 0

jq -n '{n:21, b:"", l:["bug","status:Ready"]}' | fj | fx fj-21.json
stub_reset; labels_ok; rule "$FC GET * $FU/issues/21" fj-21.json; rule "$FC PUT * $FU/issues/21/labels -H*" -; rule "$FC PATCH * $FU/issues/21 -H*" -
iss transition --key 21 --to "To Do" >/dev/null
eq "transition: the label set replaced, by id, old status gone" "$(data_of issues/21/labels)" '{"labels":[1,4]}'
eq "transition: not closed unless asked" "$(called "-X PATCH")" 0
stub_reset; labels_ok; rule "$FC GET * $FU/issues/21" fj-21.json; rule "$FC PUT * $FU/issues/21/labels -H*" -; rule "$FC PATCH * $FU/issues/21 -H*" -
iss transition --key 21 --to "To Do" --close >/dev/null
eq "--close closes" "$(data_of '"state"')" '{"state":"closed"}'
no_unmatched "forgejo transition"

stub_reset; rule "$FC GET * $FU/issues/20" fj-20.json; rule "$FC PATCH * $FU/issues/20 -H*" -
iss link --blocker 7 --blocked 20 >/dev/null
eq "link: a Blocked by line appended" "$(data_of issues/20 | jq -r .body)" "Do it.${NL}${NL}Part of #9${NL}Blocked by #3${NL}Blocked by #7"
printf 'New' >"$TMP/up.md"; iss update --key 20 --body-file "$TMP/up.md" >/dev/null
eq "update: link lines kept" "$(data_of issues/20 | jq -r .body)" "New${NL}${NL}Part of #9${NL}Blocked by #3"
iss update --key 20 --title "New title" >/dev/null
eq "update: a title alone" "$(data_of issues/20)" '{"title":"New title"}'
no_unmatched "forgejo link/update"

{ jq -n '{n:30, b:"", l:["parent:9","status:Ready"]}' | fj; jq -n '{n:33, b:"", l:["bug"]}' | fj; jq -n '{n:31, b:"", l:["parent:9"], pr:{}}' | fj; } | jq -sc . | fx fj-c1.json
jq -n '{n:32, b:"", s:"closed", l:["parent:9"]}' | fj | jq -sc . | fx fj-c2.json
echo '[{"user":{"login":"ann"},"created_at":"t1","body":"X"}]' | fx fj-cm.json
stub_reset; rule "$FC GET * $FU/issues?labels=parent:9&state=all&type=issues&limit=50&page=*" fj-c1.json,fj-c2.json,none.json
rule "$FC GET * $FU/issues/20/comments" fj-cm.json; rule "$FC GET * $FU/issues/20" fj-20.json
eq "children: every page, only this parent's, no pull requests" "$(iss children --key 9 | jq -c 'map([.key,.status])')" '[["#30","Ready"],["#32","closed"]]'
eq "get --comments" "$(iss get --key 20 --comments | jq -c .comments)" '[{"author":"ann","created":"t1","body":"X"}]'
echo '{"id":77,"html_url":"https://x/c77"}' | fx fj-c.json; rule "$FC POST * $FU/issues/20/comments -H*" fj-c.json
eq "comment: key, id, url" "$(iss comment --key 20 --body-file "$TMP/up.md")" '{"key":"#20","id":"77","url":"https://x/c77"}'
no_unmatched "forgejo children/comments"
echo '{"message":"token is required"}' | fx fj-401.json; stub_reset; rule "$FC GET *" fj-401.json 22
eq "a refusal carries Forgejo's reason" "$(iss get --key 20 | jq -r .error)" "issue get failed: Forgejo refused GET repos/acme/app/issues/20: token is required"

echo "[jira]"
cat >"$P/.claude/agent-flow.json" <<'EOF'
{ "version": 1, "forge": "gitlab",
  "tracker": { "kind": "jira", "url": "https://jira.example/", "project": "ABC",
               "router_field": { "id": "customfield_1" }, "required_fields": { "components": [ { "name": "C" } ] },
               "auth": { "email_env": "J_EMAIL", "token_env": "J_TOK" } },
  "targets": { "api": { "path": ".", "router_value": "(API) Service" } } }
EOF
export J_EMAIL=me@x.example J_TOK='s3"cr\t'
J="curl -K - -sS --fail-with-body -X"; U="https://jira.example/rest/api/2"
ji() { jq -c --arg k "$1" --arg st "$2" '{key:$k, fields:{summary:"S", description:"D", labels:["x"],
  status:{name:$st, statusCategory:{key:(if $st=="Done" then "done" else "indeterminate" end)}}, parent:{key:"ABC-1"},
  customfield_1:{value:"(API) Service"}, issuelinks:.}}'; }
echo '[{"type":{"name":"Blocks"},"inwardIssue":{"key":"ABC-3"}},{"type":{"name":"Blocks"},"outwardIssue":{"key":"ABC-99"}},{"type":{"name":"Relates"},"inwardIssue":{"key":"ABC-4"}}]' | ji ABC-12 "In Progress" | fx j-12.json
stub_reset; rule "$J GET * $U/issue/ABC-12?fields=summary,description,status,labels,parent,issuelinks,customfield_1" j-12.json
out=$(iss get --key abc-12)
eq "get: normalised, the router value mapped back to the target name" "$(jq -c '[.key,.title,.state,.target,.status,.parent,.url]' <<<"$out")" '["ABC-12","S","open","api","In Progress","ABC-1","https://jira.example/browse/ABC-12"]'
eq "get: blocked_by = Blocks links where this issue is the inward (blocked) side" "$(jq -c .blocked_by <<<"$out")" '["ABC-3"]'
eq "a bare number is a key in tracker.project" "$(iss get --key 12 | jq -r .key)" ABC-12
eq "credentials reach curl on stdin, escaped" "$(cat "$STUB_DIR"/stdin.* | sort -u)" 'user = "me@x.example:s3\"cr\\t"'
eq "... and never in argv" "$(grep -c 's3"cr' "$STUB_DIR/calls")" 0
eq "a GitHub-style key is refused" "$(iss get --key '#12' | jq -r .error)" "not a jira issue key: #12"
CRED_HINT=' in your own environment (shell profile, or the env block of your user settings; a per-project .envrc works too), then start a new session: a running session does not pick them up'
eq "missing credentials name the env vars" "$(J_TOK= iss get --key 12 | jq -r .error)" "issue get failed: Jira credentials missing: set \$J_EMAIL and \$J_TOK$CRED_HINT"
cp "$P/.claude/agent-flow.json" "$TMP/jira-cfg"
jq 'del(.tracker.auth)' "$TMP/jira-cfg" >"$P/.claude/agent-flow.json"
rm -f "$STUB_DIR"/stdin.*
out=$(ATLASSIAN_USER_EMAIL=env@x.example ATLASSIAN_API_TOKEN=envtok iss get --key 12)
eq "no tracker.auth: email and token from the Jira MCP's env vars" "$(jq -r .key <<<"$out") $(cat "$STUB_DIR"/stdin.*)" 'ABC-12 user = "env@x.example:envtok"'
eq "... and both are required" "$(ATLASSIAN_API_TOKEN=envtok iss get --key 12 | jq -r .error)" "issue get failed: Jira credentials missing: set \$ATLASSIAN_USER_EMAIL and \$ATLASSIAN_API_TOKEN$CRED_HINT"
cp "$TMP/jira-cfg" "$P/.claude/agent-flow.json"
no_unmatched "jira get"

echo '[]' | ji ABC-20 "To Do" | fx j-20.json
echo '{"id":"10020","key":"ABC-20"}' | fx j-created.json
echo '{"transitions":[{"id":"11","name":"Start","to":{"name":"In Progress"}},{"id":"31","name":"Ready for QA","to":{"name":"Needs QA"}}]}' | fx j-tr.json
stub_reset
rule "$J POST * $U/issue -H*" j-created.json
rule "$J GET * $U/issue/ABC-20?fields=*" j-20.json
rule "$J POST * $U/issueLink -H*" -
rule "$J GET * $U/issue/ABC-20/transitions" j-tr.json
rule "$J POST * $U/issue/ABC-20/transitions -H*" -
out=$(iss create --title T --body-file "$TMP/body.md" --target api --status "Needs QA" --parent abc-1 --blocked-by ABC-3 --label bug); rc=$?
eq "create: exit 0, returns the issue" "$rc $(jq -r .key <<<"$out")" "0 ABC-20"
eq "create: project, type, router value, parent, labels, required fields" \
  "$(data_of '"summary":"T"' | jq -c '.fields | [.project.key,.summary,.description,.issuetype.name,.labels,.customfield_1.value,.parent.key,.components]')" \
  '["ABC","T","Do it.","Task",["bug"],"(API) Service","ABC-1",[{"name":"C"}]]'
eq "create: blocked-by becomes a Blocks link, the blocker as inwardIssue (Jira's POST shape, checked live)" "$(data_of issueLink)" '{"type":{"name":"Blocks"},"inwardIssue":{"key":"ABC-3"},"outwardIssue":{"key":"ABC-20"}}'
eq "create: status by transition, matched on the target status name" "$(data_of ABC-20/transitions)" '{"transition":{"id":"31"}}'
no_unmatched "jira create"
iss create --title T --body-file "$TMP/body.md" --fields '{"fixVersions":[{"name":"1.2"}],"summary":"hijack","components":[{"name":"D"}]}' >/dev/null
eq "create --fields: added, overriding required_fields, never what create sets" \
  "$(data_of '"summary":"T"' | jq -c '.fields | [.fixVersions, .summary, .components]')" '[[{"name":"1.2"}],"T",[{"name":"D"}]]'
cp "$P/.claude/agent-flow.json" "$TMP/jira-cfg0"
jq '.tracker.inherit_fields = ["fixVersions","customfield_9"]' "$TMP/jira-cfg0" >"$P/.claude/agent-flow.json"
echo '{"key":"ABC-1","fields":{"fixVersions":[{"name":"1.1"}]}}' | fx j-par.json
rule "$J GET * $U/issue/ABC-1?fields=fixVersions,customfield_9" j-par.json
iss create --title T --body-file "$TMP/body.md" --parent abc-1 >/dev/null
eq "create: inherit_fields copied from the parent, absent ones skipped" "$(data_of '"summary":"T"' | jq -c '.fields | [.fixVersions, has("customfield_9")]')" '[[{"name":"1.1"}],false]'
iss create --title T --body-file "$TMP/body.md" --parent abc-1 --fields '{"fixVersions":[{"name":"2.0"}]}' >/dev/null
eq "... and --fields overrides them" "$(data_of '"summary":"T"' | jq -c '.fields.fixVersions')" '[{"name":"2.0"}]'
: >"$STUB_DIR/calls"; iss create --title T --body-file "$TMP/body.md" >/dev/null
eq "... and with no --parent nothing is read" "$(grep -c 'fields=fixVersions' "$STUB_DIR/calls")" 0
cp "$TMP/jira-cfg0" "$P/.claude/agent-flow.json"
echo '{"errorMessages":[],"errors":{"fixVersions":"Fix versions is required."}}' | fx j-400.json
stub_reset; rule "$J POST * $U/issue -H*" j-400.json 22
eq "a refusal carries Jira's reason" "$(iss create --title T --body-file "$TMP/body.md" | jq -r .error)" "issue create failed: Jira refused POST issue: fixVersions: Fix versions is required."
stub_reset; rule "$J PUT * $U/issue/ABC-20 -H*" -; rule "$J GET * $U/issue/ABC-20?fields=*" j-20.json
printf 'h3. New\n* see ABC-21' >"$TMP/ju.md"
eq "update: returns the issue" "$(iss update --key abc-20 --title T2 --body-file "$TMP/ju.md" --fields '{"fixVersions":[{"name":"1.2"}]}' | jq -r .key)" ABC-20
eq "update: title, body, and fields in one PUT" "$(data_of issue/ABC-20 | jq -c .fields)" '{"fixVersions":[{"name":"1.2"}],"summary":"T2","description":"h3. New\n* see ABC-21"}'
iss update --key abc-20 --fields '{"labels":["a"]}' >/dev/null
eq "update: only what was given is sent" "$(data_of issue/ABC-20 | jq -c .fields)" '{"labels":["a"]}'
no_unmatched "jira update"
stub_reset; rule "$J PUT * $U/issue/ABC-20 -H*" j-400.json 22
eq "update: a refusal carries Jira's reason" "$(iss update --key abc-20 --title X | jq -r .error)" "issue update failed: Jira refused PUT issue/ABC-20: fixVersions: Fix versions is required."
echo '{"id":"10001"}' | fx j-c.json
stub_reset; rule "$J POST * $U/issue/ABC-20/comment -H*" j-c.json
printf 'h3. Merged\n* !5' >"$TMP/jc.md"
out=$(iss comment --key abc-20 --body-file "$TMP/jc.md")
eq "comment: the body as wiki markup, as is" "$(data_of /comment | jq -r .body)" "$(cat "$TMP/jc.md")"
eq "comment: a link that lands on the comment" "$(jq -r .url <<<"$out")" "https://jira.example/browse/ABC-20?focusedCommentId=10001"
no_unmatched "jira comment"
eq "create --fields: not an object is refused" "$(iss create --title T --body-file "$TMP/body.md" --fields '[1]' | jq -r .error)" "issue create: --fields must be a JSON object"

stub_reset; rule "$J GET * $U/issue/ABC-12?fields=*" j-12.json
iss link --blocker ABC-3 --blocked ABC-12 >/dev/null
eq "link: already linked, nothing written" "$(grep -c POST "$STUB_DIR/calls")" 0
iss transition --key ABC-12 --to "in progress" >/dev/null
eq "transition: already in that status, nothing written" "$(grep -c -E 'POST|transitions' "$STUB_DIR/calls")" 0
rule "$J GET * $U/issue/ABC-12/transitions" j-tr.json
eq "transition: no such transition lists what is available" "$(iss transition --key ABC-12 --to Done | jq -r .error)" "issue transition failed: no transition to 'Done' from In Progress; available: Start, Ready for QA"
no_unmatched "jira link/transition"

echo '{"comments":[{"author":{"displayName":"Ann"},"created":"t1","body":"root cause: X"}]}' | fx j-cm.json
echo '{"issues":[{"key":"ABC-13","fields":{"summary":"C","status":{"name":"To Do"}}}]}' | fx j-ch.json
stub_reset; rule "$J GET * $U/issue/ABC-12?fields=*" j-12.json; rule "$J GET * $U/issue/ABC-12/comment?orderBy=created&maxResults=100" j-cm.json
rule "$J GET * $U/search/jql?jql=parent%20%3D%20ABC-12%20ORDER%20BY%20key&fields=summary,status&maxResults=100" j-ch.json
eq "get --comments" "$(iss get --key ABC-12 --comments | jq -c '[.key, .comments]')" '["ABC-12",[{"author":"Ann","created":"t1","body":"root cause: X"}]]'
eq "children: JQL parent = KEY over search/jql" "$(iss children --key ABC-12)" '[{"key":"ABC-13","title":"C","status":"To Do"}]'
stub_reset; rule "$J GET * $U/issue/ABC-12?fields=*" j-12.json; rule "$J GET * $U/issue/ABC-12/comment?*" - 22
eq "get --comments: a failed comment read fails the get" "$(iss get --key ABC-12 --comments | jq -r .error | grep -c 'issue get failed')" 1
no_unmatched "jira comments/children"

finish
