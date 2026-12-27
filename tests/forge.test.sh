#!/usr/bin/env bash
# forge.test.sh: cr-create, ci-wait and the merge call against stubbed glab and gh.
#   Run: bash tests/forge.test.sh
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SUITE_DIR/lib.sh"
stub_init
export AF_POLL_SEC=0
BIN="$REPO_SRC/bin"

mkproj() { # DIR FORGE ORIGIN
  mkrepo "$1"; git -C "$1" remote add origin "$3"
  printf '{ "version": 1, "forge": "%s", "targets": { "app": { "path": "." } } }\n' "$2" >"$1/.claude/agent-flow.json"
}
GL="$TMP/gl"; mkproj "$GL" gitlab https://gl.example/grp/app.git
GH="$TMP/gh"; mkproj "$GH" github git@github.com:own/app.git
echo "desc body" >"$TMP/desc.md"
cr() { bash "$BIN/cr-create" --root "$1" --target app --source feat/x --into epic/e --title T --description-file "$TMP/desc.md"; }
# --max-min 0 by default: a regression that never reaches a terminal state fails at the first
# deadline check instead of hanging the suite (a case's own --max-min / --none-grace-min wins: last flag).
ciw() { local r=$1; shift; bash "$BIN/ci-wait" --root "$r" --target app --cr 7 --max-min 0 "$@"; }
in_forge() { ( . "$REPO_SRC/lib/common.sh" && af_init "$1" && . "$AF_LIB/forge.sh" && af_forge_load && eval "$2" ) 2>&1; }

echo "forge tests"
# =============================== GitLab ===============================
fx gl-mr.json <<'EOF'
{"iid":7,"state":"opened","source_branch":"feat/x","target_branch":"epic/e","sha":"aaa","merge_commit_sha":null,"web_url":"https://gl.example/grp/app/-/merge_requests/7"}
EOF
fx gl-mr-list.json <<'EOF'
[{"iid":7,"state":"opened","source_branch":"feat/x","target_branch":"epic/e","sha":"aaa","merge_commit_sha":null,"web_url":"https://gl.example/grp/app/-/merge_requests/7"}]
EOF
echo '[]' | fx empty-list.json

echo "[gitlab cr-create]"
stub_reset
rule "glab api --hostname gl.example projects/grp%2Fapp/merge_requests?state=opened&source_branch=feat%2Fx" empty-list.json
rule "glab api --hostname gl.example projects/grp%2Fapp/merge_requests -X POST *" gl-mr.json
out=$(cr "$GL"); rc=$?
eq "new MR: exit 0" "$rc" 0
eq "new MR: normalized" "$(jq -c '[.number,.state,.head_sha,.existed]' <<<"$out")" '[7,"opened","aaa",false]'
eq "new MR: description sent from the file" "$(called 'description=@'"$TMP/desc.md")" 1
eq "new MR: host comes from origin, not a default" "$(called '--hostname gl.example')" 2
no_unmatched "gitlab create"

stub_reset
rule "glab api --hostname gl.example projects/grp%2Fapp/merge_requests?state=opened*" gl-mr-list.json
rule "glab api --hostname gl.example projects/grp%2Fapp/merge_requests/7 -X PUT -F description=@*" -
out=$(cr "$GL")
eq "existing MR: returned, description updated" "$(jq -c '[.number,.existed,.description_updated]' <<<"$out")" '[7,true,true]'
eq "existing MR: no second create" "$(called '-X POST')" 0
no_unmatched "gitlab existing"

stub_reset
rule "glab api *merge_requests?state=opened*" empty-list.json,gl-mr-list.json
rule "glab api *merge_requests -X POST *" - 1
out=$(cr "$GL"); rc=$?
eq "create failed but landed: found on re-check" "$(jq -c '[.number,.existed,.description_updated]' <<<"$out")" '[7,true,false]'
eq "create failed but landed: exit 0" "$rc" 0
stub_reset
rule "glab api *merge_requests?state=opened*" empty-list.json
rule "glab api *merge_requests -X POST *" - 1
out=$(cr "$GL"); rc=$?
eq "create failed and absent: exit 2" "$rc" 2
eq "create failed and absent: error" "$(jq -r .error <<<"$out")" "CR create failed or timed out"

echo "[gitlab ci-wait]"
pipe() { printf '{"iid":7,"sha":"%s","head_pipeline":%s}' "$1" "$2"; }
pipe aaa '{"id":55,"sha":"aaa","status":"success"}' | fx gl-ok.json
pipe aaa '{"id":54,"sha":"old","status":"success"}' | fx gl-oldsha.json
pipe aaa '{"id":55,"sha":"aaa","status":"failed"}' | fx gl-failed.json
pipe aaa '{"id":55,"sha":"aaa","status":"running"}' | fx gl-running.json
pipe aaa 'null' | fx gl-none.json
pipe old '{"id":54,"sha":"old","status":"success"}' | fx gl-prevhead.json
echo '[{"id":901,"name":"test 3/4","stage":"test","status":"failed"}]' | fx gl-jobs.json

stub_reset; rule "glab api *merge_requests/7" gl-ok.json
out=$(ciw "$GL"); rc=$?
eq "success: exit 0" "$rc" 0
eq "success: json" "$(jq -c '[.sha,.pipeline,.status,.retried]' <<<"$out")" '["aaa","55","success",false]'

stub_reset; rule "glab api *merge_requests/7" gl-oldsha.json,gl-ok.json
out=$(ciw "$GL" --max-min 1); rc=$?
eq "an older sha's green pipeline is not accepted" "$(called 'merge_requests/7')" 2
eq "then the head's own pipeline: success" "$rc" 0

stub_reset; rule "glab api *merge_requests/7" gl-failed.json; rule "glab api *pipelines/55/jobs*" gl-jobs.json
out=$(ciw "$GL"); rc=$?
eq "failed: exit 1" "$rc" 1
eq "failed: lists the failed jobs" "$(jq -c .failed_jobs <<<"$out")" '[{"id":901,"name":"test 3/4"}]'

stub_reset
rule "glab api *merge_requests/7" gl-failed.json,gl-failed.json,gl-ok.json
rule "glab api *pipelines/55/jobs*" gl-jobs.json
rule "glab api *jobs/901/retry -X POST" -
out=$(ciw "$GL" --retry-failed); rc=$?
eq "retry-failed: retried once, then green" "$(jq -c '[.status,.retried]' <<<"$out")" '["success",true]'
eq "retry-failed: exit 0" "$rc" 0
eq "retry-failed: exactly one retry call" "$(called 'jobs/901/retry')" 1

stub_reset; rule "glab api *merge_requests/7" gl-none.json
out=$(ciw "$GL" --none-grace-min 0); rc=$?
eq "no pipeline at all: exit 4, not a 45-min wait" "$rc" 4
eq "no pipeline: status none" "$(jq -r .status <<<"$out")" none

stub_reset; rule "glab api *merge_requests/7" gl-running.json
out=$(ciw "$GL" --max-min 0); rc=$?
eq "still running at the deadline: exit 3" "$rc" 3
eq "timeout says what it was waiting on" "$(jq -r .status <<<"$out")" "timeout:running"

stub_reset; rule "glab api *merge_requests/7" gl-prevhead.json
out=$(ciw "$GL" --sha aaa --max-min 0); rc=$?
eq "--sha: the previous head's green CI is not success" "$rc" 3
eq "--sha: status names the wait" "$(jq -r .status <<<"$out")" "timeout:waiting-for-head"

pipe bbb '{"id":56,"sha":"bbb","status":"running"}' | fx gl-newhead.json
stub_reset; rule "glab api *merge_requests/7" gl-running.json,gl-newhead.json
out=$(ciw "$GL" --sha aaa --max-min 1); rc=$?
eq "--sha: the head moves on after it was seen: exit 5, superseded, not a failure" "$rc $(jq -c '[.status,.waited_for,.sha]' <<<"$out")" '5 ["superseded","aaa","bbb"]'

stub_reset; rule "glab api *merge_requests/7" '!1,!1,gl-ok.json'
out=$(ciw "$GL" --max-min 1); rc=$?
eq "a failed status fetch (forge 5xx) is retried, not an error" "$rc $(jq -r .status <<<"$out")" "0 success"
stub_reset; rule "glab api *merge_requests/7" '!1'
out=$(ciw "$GL" --max-min 1); rc=$?
eq "... five in a row is an error" "$rc $(jq -r .error <<<"$out")" "2 CI status fetch failed for #7, 5 times in a row"
no_unmatched "gitlab ci-wait"

echo "[gitlab merge + get]"
stub_reset
echo '{"state":"merged","merge_commit_sha":"mmm"}' | fx gl-merged.json
rule "glab api *merge_requests/7/merge -X PUT -f sha=aaa *" gl-merged.json
eq "merge is pinned to the sha" "$(in_forge "$GL" 'af_forge_merge "$AF_ROOT" 7 aaa')" '{"merged":true,"merge_commit":"mmm"}'
no_unmatched "gitlab merge"

# =============================== GitHub ===============================
fx gh-pr.json <<'EOF'
{"number":7,"state":"open","merged_at":null,"head":{"ref":"feat/x","sha":"bbb"},"base":{"ref":"epic/e"},"merge_commit_sha":"tmp","html_url":"https://github.com/own/app/pull/7"}
EOF
fx gh-pr-list.json <<'EOF'
[{"number":7,"state":"open","merged_at":null,"head":{"ref":"feat/x","sha":"bbb"},"base":{"ref":"epic/e"},"merge_commit_sha":"tmp","html_url":"https://github.com/own/app/pull/7"}]
EOF
fx gh-pr-merged.json <<'EOF'
{"number":7,"state":"closed","merged_at":"2026-01-01T00:00:00Z","head":{"ref":"feat/x","sha":"bbb"},"base":{"ref":"epic/e"},"merge_commit_sha":"mmm","html_url":"u"}
EOF

echo "[github cr-create]"
stub_reset
rule "gh api --hostname github.com repos/own/app/pulls?state=open&head=own%3Afeat%2Fx" empty-list.json
rule "gh api --hostname github.com repos/own/app/pulls -X POST -f head=feat/x -f base=epic/e -f title=T -F body=@*" gh-pr.json
out=$(cr "$GH"); rc=$?
eq "new PR: exit 0" "$rc" 0
eq "new PR: normalized (open -> opened, head sha)" "$(jq -c '[.number,.state,.head_sha,.merge_commit,.existed]' <<<"$out")" '[7,"opened","bbb","",false]'
no_unmatched "github create"

stub_reset
rule "gh api *pulls?state=open&head=own%3Afeat%2Fx" gh-pr-list.json
rule "gh api *repos/own/app/pulls/7 -X PATCH -F body=@*" -
out=$(cr "$GH")
eq "existing PR: body updated, no second create" "$(jq -c '[.existed,.description_updated]' <<<"$out")$(called '-X POST')" '[true,true]0'
no_unmatched "github existing"

echo "[github cr state]"
stub_reset; rule "gh api *pulls/7" gh-pr-merged.json
eq "merged PR -> merged with its merge commit" "$(in_forge "$GH" 'af_forge_cr_get "$AF_ROOT" 7' | jq -c '[.state,.merge_commit]')" '["merged","mmm"]'

echo "[github ci-wait]"
runs() { printf '{"total_count":1,"check_runs":%s}' "$1"; }
runs '[]' | fx gh-runs-none.json
runs '[{"id":1,"name":"build","status":"completed","conclusion":"success"},{"id":2,"name":"lint","status":"completed","conclusion":"skipped"}]' | fx gh-runs-ok.json
runs '[{"id":1,"name":"build","status":"completed","conclusion":"success"},{"id":3,"name":"test","status":"completed","conclusion":"failure"}]' | fx gh-runs-failed.json
runs '[{"id":1,"name":"build","status":"in_progress","conclusion":null}]' | fx gh-runs-running.json
echo '{"workflow_runs":[{"id":77,"conclusion":"failure"},{"id":78,"conclusion":"success"}]}' | fx gh-wf.json

stub_reset; rule "gh api *pulls/7" gh-pr.json; rule "gh api *commits/bbb/check-runs*" gh-runs-ok.json
out=$(ciw "$GH"); rc=$?
eq "success (skipped counts as passing): exit 0" "$rc" 0
eq "success: sha is the PR head" "$(jq -r .sha <<<"$out")" bbb

stub_reset; rule "gh api *pulls/7" gh-pr.json; rule "gh api *commits/bbb/check-runs*" gh-runs-failed.json
out=$(ciw "$GH"); rc=$?
eq "failure: exit 1 with the failed check" "$rc $(jq -c .failed_jobs <<<"$out")" '1 [{"id":3,"name":"test"}]'

stub_reset
rule "gh api *pulls/7" gh-pr.json
rule "gh api *commits/bbb/check-runs*" gh-runs-failed.json,gh-runs-ok.json
rule "gh api *actions/runs?head_sha=bbb*" gh-wf.json
rule "gh api *actions/runs/77/rerun-failed-jobs -X POST" -
out=$(ciw "$GH" --retry-failed); rc=$?
eq "retry-failed: re-runs only the failed workflow run" "$(called 'runs/77/rerun')$(called 'runs/78/rerun')" 10
eq "retry-failed: then green" "$rc $(jq -c '[.status,.retried]' <<<"$out")" '0 ["success",true]'

stub_reset; rule "gh api *pulls/7" gh-pr.json; rule "gh api *commits/bbb/check-runs*" gh-runs-none.json
out=$(ciw "$GH" --none-grace-min 0); rc=$?
eq "a repo with no checks: exit 4, not a 45-min wait" "$rc" 4

stub_reset; rule "gh api *pulls/7" gh-pr.json; rule "gh api *commits/bbb/check-runs*" gh-runs-running.json
out=$(ciw "$GH" --max-min 0); rc=$?
eq "running at the deadline: exit 3" "$rc $(jq -r .status <<<"$out")" "3 timeout:running"
no_unmatched "github ci-wait"

echo "[github merge]"
stub_reset
echo '{"merged":true,"sha":"mmm","message":"Pull Request successfully merged"}' | fx gh-merge.json
rule "gh api *pulls/7/merge -X PUT -f sha=bbb -f merge_method=merge" gh-merge.json
eq "merge is pinned to the sha" "$(in_forge "$GH" 'af_forge_merge "$AF_ROOT" 7 bbb')" '{"merged":true,"merge_commit":"mmm"}'
no_unmatched "github merge"

echo "[github QA-agent operations]"
stub_reset; rule "gh api *pulls/7/reviews -X POST -f event=APPROVE -f commit_id=bbb" -
in_forge "$GH" 'af_forge_approve "$AF_ROOT" 7 bbb qa-tok' >/dev/null; rc=$?
eq "approve: an APPROVE review pinned to the commit" "$rc $(called 'commit_id=bbb')" "0 1"
eq "approve: as the QA agent, also on an Enterprise Server host" "$(token_of 'pulls/7/reviews') $(ent_token_of 'pulls/7/reviews')" "qa-tok qa-tok"
eq "approve: no token, no call" "$(in_forge "$GH" 'af_forge_approve "$AF_ROOT" 7 bbb ""; echo rc=$?') $(called 'reviews -X POST')" "rc=1 1"
rv() { printf '{"user":{"login":"%s"},"state":"%s","commit_id":"%s"}' "$1" "$2" "$3"; }
printf '[%s]' "$(rv qa APPROVED bbb),$(rv qa COMMENTED bbb),$(rv old APPROVED aaa),$(rv flip APPROVED bbb),$(rv flip CHANGES_REQUESTED bbb),$(rv gone APPROVED bbb),$(rv gone DISMISSED bbb),$(rv back CHANGES_REQUESTED bbb),$(rv back APPROVED bbb)" | fx gh-reviews.json
stub_reset; rule "gh api *pulls/7/reviews?per_page=100" gh-reviews.json
eq "approvers: latest deciding review, APPROVED on this commit (a later comment does not withdraw)" \
  "$(in_forge "$GH" 'af_forge_approvers "$AF_ROOT" 7 bbb')" '["back","qa"]'
echo '{"id":55,"user":{"login":"qa"}}' | fx gh-comment.json
stub_reset; rule "gh api *repos/own/app/issues/comments/55" gh-comment.json
eq "comment author from #issuecomment-<id>" "$(in_forge "$GH" 'af_forge_comment_author "$AF_ROOT" 7 https://github.com/own/app/pull/7#issuecomment-55')" qa
eq "a URL that is not a comment: no author" "$(in_forge "$GH" 'af_forge_comment_author "$AF_ROOT" 7 https://github.com/own/app/pull/7; echo rc=$?')" "rc=1"
no_unmatched "github QA-agent"

echo "[gitlab QA-agent operations]"
stub_reset; rule "glab api *merge_requests/7/approve -X POST -f sha=aaa" -
in_forge "$GL" 'af_forge_approve "$AF_ROOT" 7 aaa qa-tok' >/dev/null
eq "approve: pinned to the sha, as the QA agent" "$(called 'approve -X POST -f sha=aaa') $(token_of 'merge_requests/7/approve')" "1 qa-tok"
echo '{"approved_by":[{"user":{"username":"qa"}},{"user":{"username":"dev"}},{"user":{"username":"qa"}}]}' | fx gl-approvals.json
stub_reset; rule "glab api *merge_requests/7/approvals" gl-approvals.json
eq "approvers" "$(in_forge "$GL" 'af_forge_approvers "$AF_ROOT" 7 aaa')" '["dev","qa"]'
echo '{"id":66,"author":{"username":"qa"}}' | fx gl-note.json
stub_reset; rule "glab api *merge_requests/7/notes/66" gl-note.json
eq "comment author from #note_<id>" "$(in_forge "$GL" 'af_forge_comment_author "$AF_ROOT" 7 https://gl.example/grp/app/-/merge_requests/7#note_66')" qa
no_unmatched "gitlab QA-agent"

echo "[repo + protected branches]"
stub_reset
echo '{"default_branch":"main","web_url":"https://gl.example/grp/app","x":1}' | fx gl-proj.json
echo '[{"name":"main"},{"name":"rel_*"}]' | fx gl-prot.json
echo '{"default_branch":"trunk","html_url":"https://github.com/own/app","url":"api"}' | fx gh-repo.json
echo '[{"name":"trunk","protected":true}]' | fx gh-prot.json
rule "glab api --hostname gl.example projects/grp%2Fapp" gl-proj.json
rule "glab api --hostname gl.example projects/grp%2Fapp/protected_branches?per_page=100" gl-prot.json
rule "gh api --hostname github.com repos/own/app" gh-repo.json
rule "gh api --hostname github.com repos/own/app/branches?protected=true&per_page=100" gh-prot.json
eq "gitlab repo: the project itself, no trailing slash" "$(in_forge "$GL" 'af_forge_repo "$AF_ROOT"')" '{"default_branch":"main","web_url":"https://gl.example/grp/app"}'
eq "gitlab protected: wildcard names kept" "$(in_forge "$GL" 'af_forge_protected "$AF_ROOT"')" '["main","rel_*"]'
eq "github repo: html_url is the web url" "$(in_forge "$GH" 'af_forge_repo "$AF_ROOT"')" '{"default_branch":"trunk","web_url":"https://github.com/own/app"}'
eq "github protected" "$(in_forge "$GH" 'af_forge_protected "$AF_ROOT"')" '["trunk"]'
no_unmatched "repo + protected"

echo "[argument handling]"
eq "positional arguments are refused" "$(bash "$BIN/ci-wait" app 7 | jq -r .error)" "unknown argument: app"
eq "missing --cr is usage" "$(bash "$BIN/ci-wait" --root "$GL" --target app | jq -r .error | grep -c usage)" 1
printf '{ "version": 1, "targets": { "app": { "path": "." } } }\n' >"$GL/.claude/agent-flow.local.json"
cp "$GL/.claude/agent-flow.json" "$TMP/gl.bak"
printf '{ "version": 1, "targets": { "app": { "path": "." } } }\n' >"$GL/.claude/agent-flow.json"
eq "no forge configured is an error" "$(bash "$BIN/ci-wait" --root "$GL" --target app --cr 7 | jq -r .error)" "config has no forge (gitlab or github)"
cp "$TMP/gl.bak" "$GL/.claude/agent-flow.json"; rm "$GL/.claude/agent-flow.local.json"

finish
