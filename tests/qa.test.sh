#!/usr/bin/env bash
# qa.test.sh: bin/qa against a FAKE qa-panel (scripts that record how they were called) and stubbed
# glab. Nothing real runs: no preflight sync, no push, no approval.   Run: bash tests/qa.test.sh
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SUITE_DIR/lib.sh"
stub_init
BIN="$REPO_SRC/bin"

# ---- fake qa-panel -------------------------------------------------------------------------------
QAP="$TMP/qap"; mkdir -p "$QAP/lib"; LOG="$TMP/qap.log"; : >"$LOG"
export FAKE_LOG="$LOG" FAKE_SCRATCH="$TMP/scratch"
cat >"$QAP/lib/preflight.sh" <<'EOF'
echo "preflight cwd=$(pwd -P) args=$*" >>"$FAKE_LOG"
[ "${FAKE_PF_SILENT:-0}" = 1 ] && { echo "boom: sync conflict" >&2; exit "${FAKE_PF_RC:-5}"; }
mkdir -p "$FAKE_SCRATCH"
cat >"$FAKE_SCRATCH/preflight.json" <<JSON
{"target_path":"${FAKE_TARGET_PATH:-}","project":"grp/api","expected_qa_user":"qa-bot",
 "qa_token_env":"FAKE_QA_TOKEN","qa_token_file":"/nonexistent","qa_token_ok":true}
JSON
printf '{"qa_scratch":"%s","target_worktree":'"${FAKE_TWT:-false}"',"round":2,"review_mode":"manager","approval_eligible":true,"sync":{"pushed":true,"head_sha":"bbb","reason":"merged target"},"diff_scope":{"is_tiny":false,"total_changed":120},"pipeline_status":"success","schema":{"detected":false},"sast":{"gate_state":"pass"},"warnings":[],"contract":{"candidate_tickets":["ABC-1","ABC-9"]},"manager_brief_path":"/b","effective_min_clean_round":1}\n' "$FAKE_SCRATCH"
exit "${FAKE_PF_RC:-0}"
EOF
cat >"$QAP/lib/gate-approve.sh" <<'EOF'
echo "gate cwd=$(pwd -P) args=$*" >>"$FAKE_LOG"
printf '%s\n' "$FAKE_GATE"; [ "$(printf '%s' "$FAKE_GATE" | jq -r .decision)" = approve ]
EOF
cat >"$QAP/lib/forge.sh" <<'EOF'
forge_init() { echo "forge_init $*" >>"$FAKE_LOG"; }
forge_post_note() { echo "post $1 $2 tok=$4 body=$(tr '\n' '|' <"$3")" >>"$FAKE_LOG"; echo "$FAKE_NOTE_URL"; [ "${FAKE_POST_FAIL:-0}" = 0 ]; }
# a name collision: if this leaked into the flow, the author check would read "clobbered"
af_forge_comment_author() { echo clobbered; }
EOF
cat >"$QAP/lib/qa-cleanup.sh" <<'EOF'
echo "cleanup args=$*" >>"$FAKE_LOG"; echo '{"removed":[{"mr":7}],"kept":[]}'
EOF
echo "QA_CONFIG_DIR=$TMP/qahome" >"$QAP/lib/config-dir.sh"   # never the operator's own qa-panel config
export AF_QA_PANEL_DIR="$QAP" FAKE_QA_TOKEN="qa-secret"

# ---- project: workspace with submodule target "api" (qa_target api) + epic merge autonomy -------
BARE="$TMP/api.git"; git init -q --bare "$BARE"
SRC="$TMP/apisrc"; mkrepo "$SRC"; git -C "$SRC" commit -q --allow-empty -m init; git -C "$SRC" push -q "$BARE" main
P="$TMP/ws"; mkrepo "$P"
git -C "$P" -c protocol.file.allow=always submodule add -q "$BARE" apps/api >/dev/null 2>&1
API="$P/apps/api"
git -C "$API" config remote.origin.url https://gl.example/grp/api.git
git -C "$API" config "url.$BARE.insteadOf" https://gl.example/grp/api.git
cat >"$P/.claude/agent-flow.json" <<'EOF'
{ "version": 1, "forge": "gitlab",
  "branches": { "protected": ["main"] }, "autonomy": { "may_merge_into": ["epic/*"] },
  "targets": { "api": { "path": "apps/api", "qa_target": "api" } } }
EOF
fx mr.json <<'EOF'
{"iid":7,"state":"opened","source_branch":"feat/x","target_branch":"epic/e","sha":"bbb","merge_commit_sha":null,"web_url":"u"}
EOF
sed 's/"epic\/e"/"main"/' "$STUB_DIR/mr.json" | fx mr-main.json
sed 's/"bbb"/"ccc"/' "$STUB_DIR/mr.json" | fx mr-moved.json
qa() { bash "$BIN/qa" "$@" --root "$P"; }

echo "qa tests"
echo "[start: workspace target]"
stub_reset; rule "glab api *merge_requests/7" mr.json; : >"$LOG"
out=$(qa start --target api --cr 7 --ticket abc-1); rc=$?
eq "exit 0" "$rc" 0
eq "preflight runs from the superproject with the QA target name" "$(grep preflight "$LOG")" "preflight cwd=$(cd "$P" && pwd -P) args=7 api"
eq "contract fields" "$(jq -c '[.outcome,.round,.branch_moved,.review_mode,.lines,.effective_min_clean_round]' <<<"$out")" '["ok",2,true,"manager",120,1]'
eq "ticket checked against the candidates (case-insensitive)" "$(jq -c '[.ticket,.ticket_is_candidate]' <<<"$out")" '["abc-1",true]'
eq "the round's root is recorded for later steps" "$(cat "$TMP/scratch/flow-root")" "$(cd "$P" && pwd -P)"
no_unmatched "start"

echo "[start: outcomes]"
for pair in "3 ask" "4 stop" "5 stop"; do
  FAKE_PF_RC=${pair% *} qa start --target api --cr 7 >"$TMP/o" 2>/dev/null
  eq "preflight rc ${pair% *} -> ${pair#* }" "$(jq -r .outcome "$TMP/o")" "${pair#* }"
done
out=$(FAKE_PF_SILENT=1 FAKE_PF_RC=4 qa start --target api --cr 7)
eq "no preflight output: error with its stderr" "$(jq -c '[.outcome,.rc,.error]' <<<"$out")" '["error",4,"boom: sync conflict"]'

echo "[start: single repo and refusals]"
SOLO="$TMP/solo"; mkrepo "$SOLO"; git -C "$SOLO" config remote.origin.url https://gl.example/grp/solo.git
: >"$LOG"; qa start --target "$SOLO" --cr 7 >/dev/null
eq "an absolute checkout runs from itself, no target name" "$(grep preflight "$LOG")" "preflight cwd=$(cd "$SOLO" && pwd -P) args=7"
: >"$LOG"; out=$(qa start --target api --checkout "$SOLO" --cr 7)
eq "a named QA target outside a superproject is refused" "$(jq -r .error <<<"$out" | grep -c 'not inside a superproject')" 1
eq "... and preflight never ran" "$(grep -c preflight "$LOG")" 0
eq "... and the error says to drop --checkout" "$(jq -r .error <<<"$out" | grep -c 'without --checkout')" 1

echo "[start: qa-panel worktree mode]"
QCC="$P/.claude/skills/qa-cycle"; mkdir -p "$QCC" "$QAP/.claude-plugin"
echo '{"targets":{"api":{"path":"apps/api","worktree":true}}}' >"$QCC/config.json"
echo '{"version":"0.5.0"}' >"$QAP/.claude-plugin/plugin.json"
: >"$LOG"; out=$(qa start --target api --cr 7)
eq "worktree: true with qa-panel 0.5.0: refused" "$(jq -r .error <<<"$out" | grep -c 'older than 0.6.0')" 1
eq "... before preflight ran" "$(grep -c preflight "$LOG")" 0
echo '{"version":"0.10.0"}' >"$QAP/.claude-plugin/plugin.json"
out=$(qa start --target api --cr 7)
eq "0.10.0 >= 0.6.0, but preflight reviewed outside a worktree: error" "$(jq -c '[.outcome,(.error|test("did not review in a worktree"))]' <<<"$out")" '["error",true]'
out=$(FAKE_TWT=true qa start --target api --cr 7)
eq "preflight reviewed in a worktree: ok" "$(jq -r .outcome <<<"$out")" ok
out=$(FAKE_TWT=true FAKE_PF_RC=3 qa start --target api --cr 7)
eq "... and its ask stays an ask (not the worktree error)" "$(jq -r .outcome <<<"$out")" ask
rm -r "$QCC" "$QAP/.claude-plugin"

echo "[start: diverged local branch]"
git -C "$SRC" switch -q -c feat/x; echo a >"$SRC/a"; git -C "$SRC" add a; git -C "$SRC" commit -q -m a
git -C "$SRC" push -q "$BARE" feat/x
git -C "$API" fetch -q origin feat/x; git -C "$API" branch -q feat/x FETCH_HEAD
git -C "$SRC" commit -q --amend -m a2; git -C "$SRC" push -q -f "$BARE" feat/x   # remote force-pushed
old=$(git -C "$API" rev-parse feat/x)
qa start --target api --cr 7 >"$TMP/o"
eq "diverged local copy deleted" "$(git -C "$API" show-ref -q --verify refs/heads/feat/x && echo kept || echo deleted)" deleted
eq "... after a backup under refs/stale" "$(git -C "$API" rev-parse refs/stale/feat/x)" "$old"
eq "... and reported" "$(jq -r .deleted_stale_local "$TMP/o")" "$old"
git -C "$API" fetch -q origin feat/x; git -C "$API" branch -q feat/x FETCH_HEAD
git -C "$API" switch -q feat/x; echo c >"$API/c"; git -C "$API" add c; git -C "$API" commit -q -m ahead
ahead=$(git -C "$API" rev-parse feat/x); git -C "$API" switch -q --detach
qa start --target api --cr 7 >/dev/null
eq "a local branch that is only AHEAD is kept (unpushed work)" "$(git -C "$API" rev-parse feat/x)" "$ahead"

# a scratch dir for post-note/gate whose tree is the api checkout
export FAKE_TARGET_PATH="apps/api"
qa start --target api --cr 7 >/dev/null; Q="$TMP/scratch"
gate_json() { printf '{"decision":"%s","ci":{"head_sha":"bbb"},"reasons":[{"check":"ci","state":"%s"}]}' "$1" "$2"; }

echo "[gate]"
stub_reset; rule "glab api *merge_requests/7" mr.json; : >"$LOG"
out=$(FAKE_GATE=$(gate_json refuse fail) qa gate --cr 7 --scratch "$Q" --round-blocking false); rc=$?
eq "refused: exit 1, failing checks listed" "$rc $(jq -c .fails <<<"$out")" '1 [{"check":"ci","state":"fail"}]'
eq "gate ran in the round's tree with the round state" "$(grep gate "$LOG")" "gate cwd=$(cd "$API" && pwd -P) args=$Q --round-blocking false"

out=$(FAKE_GATE="" qa gate --cr 7 --scratch "$Q" --round-blocking false); rc=$?
eq "silent gate: refused with a JSON line, never approved" "$rc $(jq -r '.decision + " " + .fails[0].state' <<<"$out")" "1 refuse no or unparseable output"

stub_reset; rule "glab api *merge_requests/7" mr.json
out=$(FAKE_GATE=$(gate_json approve pass) qa gate --cr 7 --scratch "$Q" --round-blocking false); rc=$?
eq "passed, gate only: exit 0, nothing approved" "$rc $(called approve)" "0 0"

fx approvals-ok.json <<<'{"approved_by":[{"user":{"username":"qa-bot"}}]}'
fx approvals-none.json <<<'{"approved_by":[]}'
stub_reset; rule "glab api *merge_requests/7" mr.json
rule "glab api *merge_requests/7/approve -X POST -f sha=bbb" -
rule "glab api *merge_requests/7/approvals" approvals-ok.json
out=$(FAKE_GATE=$(gate_json approve pass) qa gate --cr 7 --scratch "$Q" --round-blocking false --approve); rc=$?
eq "approve: exit 0, approved_by the QA agent" "$rc $(jq -c .approved_by <<<"$out")" '0 ["qa-bot"]'
eq "approve call carried the QA token, not the operator's" "$(token_of 'merge_requests/7/approve')" "qa-secret"
no_unmatched "approve"

stub_reset; rule "glab api *merge_requests/7" mr.json
rule "glab api *merge_requests/7/approve -X POST -f sha=bbb" -
rule "glab api *merge_requests/7/approvals" approvals-none.json
out=$(FAKE_GATE=$(gate_json approve pass) qa gate --cr 7 --scratch "$Q" --round-blocking false --approve); rc=$?
eq "approval not landed as the QA agent: exit 2, one JSON line" "$rc $(printf '%s\n' "$out" | wc -l | tr -d ' ') $(jq -r .error <<<"$out")" "2 1 approval did not land as the QA agent (qa-bot)"

stub_reset; rule "glab api *merge_requests/7" mr-moved.json
out=$(FAKE_GATE=$(gate_json approve pass) qa gate --cr 7 --scratch "$Q" --round-blocking false --approve); rc=$?
eq "head moved after the gate: exit 2, nothing approved" "$rc $(called approve)" "2 0"

fx merged.json <<<'{"state":"merged","merge_commit_sha":"mmm"}'
stub_reset; rule "glab api *merge_requests/7" mr.json
rule "glab api *merge_requests/7/approve -X POST -f sha=bbb" -
rule "glab api *merge_requests/7/approvals" approvals-ok.json
rule "glab api *merge_requests/7/merge -X PUT -f sha=bbb *" merged.json
out=$(FAKE_GATE=$(gate_json approve pass) qa gate --cr 7 --scratch "$Q" --round-blocking false --approve --merge); rc=$?
eq "merge into an allowed epic branch: pinned, merged" "$rc $(jq -c '[.merged,.merge_commit]' <<<"$out")" '0 [true,"mmm"]'

stub_reset; rule "glab api *merge_requests/7" mr-main.json; : >"$LOG"
out=$(FAKE_GATE=$(gate_json approve pass) qa gate --cr 7 --scratch "$Q" --round-blocking false --approve --merge); rc=$?
eq "merge into a protected branch: refused" "$rc $(jq -r .error <<<"$out" | grep -c 'may not merge into main')" "2 1"
eq "... before the gate ran or anything was approved" "$(grep -c gate "$LOG") $(called approve)" "0 0"
eq "--merge without --approve" "$(qa gate --cr 7 --scratch "$Q" --round-blocking false --merge | jq -r .error)" "--merge requires --approve"
eq "--round-blocking is required" "$(qa gate --cr 7 --scratch "$Q" | jq -r .error)" "qa gate: missing --round-blocking"

echo "[gate: a ticket that waits for the user]"
LOCAL="$P/.claude/agent-flow.local.json"
echo '{ "tracker": { "kind": "github", "project": "acme/issues", "host": "gh.corp" } }' >"$LOCAL"
fx held.json <<<'{"number":12,"title":"t","body":"","state":"open","labels":[{"name":"needs-user-approval"}],"html_url":"u"}'
fx free.json <<<'{"number":12,"title":"t","body":"","state":"open","labels":[{"name":"bug"}],"html_url":"u"}'
merge_rules() { # ISSUE-FIXTURE [EXIT]
  stub_reset; : >"$LOG"; rule "glab api *merge_requests/7" mr.json
  rule "gh api *issues/12" "$1" "${2:-0}"
  rule "glab api *merge_requests/7/approve -X POST -f sha=bbb" -
  rule "glab api *merge_requests/7/approvals" approvals-ok.json
  rule "glab api *merge_requests/7/merge -X PUT -f sha=bbb *" merged.json
}
gate7() { FAKE_GATE=$(gate_json approve pass) qa gate --cr 7 --scratch "$Q" --round-blocking false "$@"; }
untouched() { echo "$(grep -c gate "$LOG") $(called approve) $(called /merge\ )"; }
merge_rules held.json; out=$(gate7 --ticket 12 --approve --merge); rc=$?
eq "marked ticket: merge refused" "$rc $(jq -r .error <<<"$out" | grep -c 'needs-user-approval')" "2 1"
eq "... before the gate ran or anything was approved" "$(untouched)" "0 0 0"
merge_rules held.json; out=$(gate7 --ticket 12); rc=$?
eq "marked ticket: gate-only still answers" "$rc $(jq -r .decision <<<"$out")" "0 approve"
merge_rules free.json; out=$(gate7 --ticket 12 --approve --merge); rc=$?
eq "unmarked ticket: merged" "$rc $(jq -r .merged <<<"$out")" "0 true"
merge_rules free.json 1; out=$(gate7 --ticket 12 --approve --merge); rc=$?
eq "tracker lookup fails: merge refused, nothing approved" "$rc $(jq -r .error <<<"$out" | grep -c 'could not read ticket 12') $(untouched)" "2 1 0 0 0"
merge_rules held.json; out=$(gate7 --approve --merge); rc=$?
eq "no ticket known: merge refused, nothing approved" "$rc $(jq -r .error <<<"$out" | grep -c 'pass --ticket') $(untouched)" "2 1 0 0 0"
merge_rules held.json; qa start --target api --cr 7 --ticket 12 >/dev/null; : >"$LOG"
out=$(gate7 --approve --merge); rc=$?
eq "the ticket given to qa start is remembered" "$rc $(jq -r .error <<<"$out" | grep -c 'needs-user-approval') $(untouched)" "2 1 0 0 0"
qa start --target api --cr 7 >/dev/null
eq "... and not carried into a later round started without one" "$(gate7 --approve --merge | jq -r .error | grep -c 'pass --ticket')" 1
rm "$LOCAL"

echo "[post-note]"
fx note-qa.json <<<'{"id":4242,"author":{"username":"qa-bot"}}'
fx note-dev.json <<<'{"id":4242,"author":{"username":"dev"}}'
export FAKE_NOTE_URL="https://gl.example/grp/api/-/merge_requests/7#note_4242"
printf '## Round 2\nclean\n' >"$TMP/note.md"; printf '### Fixes applied this round\n- x\n' >"$TMP/fixes.md"
S1=$(printf 'a%.0s' $(seq 40))
stub_reset; rule "glab api *merge_requests/7/notes/4242" note-qa.json; : >"$LOG"
out=$(qa post-note --cr 7 --scratch "$Q" --note "$TMP/note.md" --fixes-file "$TMP/fixes.md" --fix-commit "$S1"); rc=$?
eq "posted as the QA agent: exit 0, author checked from the posted note's own id" "$rc $(jq -c '[.author,.ok]' <<<"$out")" '0 ["qa-bot",true]'
eq "... and says it used the QA identity" "$(jq -c .qa_identity <<<"$out")" true
eq "qa-panel's poster got the QA token" "$(grep -c 'tok=qa-secret' "$LOG")" 1
eq "qa-panel's sourced functions did not leak into the flow" "$(jq -r .author <<<"$out")" qa-bot
qa post-note --cr 7 --scratch "$Q" --note "$TMP/note.md" --fixes-file "$TMP/fixes.md" --fix-commit "$S1" >/dev/null
eq "a retry does not append the fixes or trailer twice" "$(grep -c 'Fixes applied' "$TMP/note.md") $(grep -c "^QA-Fix-Commit: $S1\$" "$TMP/note.md")" "1 1"
stub_reset; rule "glab api *merge_requests/7/notes/4242" note-dev.json
out=$(qa post-note --cr 7 --scratch "$Q" --note "$TMP/note.md"); rc=$?
eq "posted under the wrong author: exit 1, not ok" "$rc $(jq -c '[.qa_identity,.ok]' <<<"$out")" "1 [true,false]"
cp "$TMP/note.md" "$TMP/note.before"
out=$(qa post-note --cr 7 --scratch "$Q" --note "$TMP/note.md" --fixes-file "$TMP/fixes.md" --fix-commit abc123)
eq "a short sha is refused" "$(jq -r .error <<<"$out")" "fix commit must be a full 40-char sha: abc123"
eq "... before the note is touched" "$(cmp -s "$TMP/note.md" "$TMP/note.before" && echo same)" same
cp "$TMP/note.md" "$TMP/note.before"; : >"$LOG"
out=$(FAKE_QA_TOKEN= qa post-note --cr 7 --scratch "$Q" --note "$TMP/note.md" --fixes-file "$TMP/fixes.md" --fix-commit "$(printf 'b%.0s' $(seq 40))")
eq "no QA token: refused, never posts as the developer" "$(jq -r .error <<<"$out")" "QA token did not resolve; not posting as the developer"
eq "... before the note is touched or posted" "$(cmp -s "$TMP/note.md" "$TMP/note.before" && echo same) $(grep -c '^post' "$LOG")" "same 0"

echo "[a token preflight did not verify]"
cp "$Q/preflight.json" "$TMP/preflight.ok"
printf 'file-secret\n' >"$TMP/qa-token"
jq --arg f "$TMP/qa-token" '.qa_token_ok=false | .qa_token_file=$f' "$TMP/preflight.ok" >"$Q/preflight.json"
printf '## Round 2\nclean\n' >"$TMP/note.md"
stub_reset; rule "glab api *merge_requests/7/notes/4242" note-dev.json; : >"$LOG"
out=$(qa post-note --cr 7 --scratch "$Q" --note "$TMP/note.md"); rc=$?
eq "posted without a QA identity: exit 0, ok, the real author" "$rc $(jq -c '[.posted,.qa_identity,.ok,.author]' <<<"$out")" '0 [true,false,true,"dev"]'
eq "qa-panel's poster got an empty token" "$(grep -c 'tok= body=' "$LOG")" 1
eq "the stored token is sent nowhere" "$(cat "$LOG" "$STUB_DIR/calls" "$STUB_DIR/tokens" 2>/dev/null | grep -cE 'qa-secret|file-secret')" 0
for i in 1 2; do
  out=$(FAKE_POST_FAIL=1 qa post-note --cr 7 --scratch "$Q" --note "$TMP/note.md" --fixes-file "$TMP/fixes.md" --fix-commit "$S1"); rc=$?
done
eq "a failed post is an error" "$rc $(jq -r .error <<<"$out")" "2 post failed"
eq "... and running it again adds the fixes and trailer only once" "$(grep -c 'Fixes applied' "$TMP/note.md") $(grep -c "^QA-Fix-Commit: $S1\$" "$TMP/note.md")" "1 1"
stub_reset; rule "glab api *merge_requests/7/notes/4242" - 1
out=$(qa post-note --cr 7 --scratch "$Q" --note "$TMP/note.md"); rc=$?
eq "no QA identity and an unreadable author: not ok" "$rc $(jq -c .ok <<<"$out")" "1 false"
merge_rules free.json
out=$(gate7 --approve --merge); rc=$?
eq "the gate never approves or merges without a verified token" "$rc $(called approve) $(called /merge\ )" "2 0 0"
cp "$TMP/preflight.ok" "$Q/preflight.json"

echo "[cleanup]"
: >"$LOG"; out=$(qa cleanup --checkout "$API")
eq "delegates to the QA tool's sweep for that checkout" "$(grep cleanup "$LOG")" "cleanup args=--sweep --checkout $API"
eq "returns its result" "$(jq -c '.removed|length' <<<"$out")" 1
mv "$QAP/lib/qa-cleanup.sh" "$TMP/qc.off"
eq "an older qa-panel without qa-cleanup: skipped, not failed" "$(qa cleanup --checkout "$API" | jq -r .skipped | grep -c 'qa-cleanup.sh not in')" 1
mv "$TMP/qc.off" "$QAP/lib/qa-cleanup.sh"

echo "[locating qa-panel]"
CC="$TMP/cc"; mkdir -p "$CC/plugins"
printf '{"plugins":{"qa-panel@mkt":[{"installPath":"%s"}]}}' "$QAP" >"$CC/plugins/installed_plugins.json"
: >"$LOG"; ( unset AF_QA_PANEL_DIR; CLAUDE_CONFIG_DIR="$CC" qa cleanup --checkout "$API" >/dev/null )
eq "found through installed_plugins.json" "$(grep -c cleanup "$LOG")" 1
# a directory marketplace: Claude Code loads its folder, never the stale installPath copy
MK="$TMP/mkt"; mkdir -p "$MK/.claude-plugin"; ln -s "$QAP" "$MK/qa"
echo '{"plugins":[{"name":"qa-panel","source":"./qa"}]}' >"$MK/.claude-plugin/marketplace.json"
printf '{"plugins":{"qa-panel@mkt":[{"installPath":"%s"}]}}' "$TMP/stale-cache" >"$CC/plugins/installed_plugins.json"
printf '{"mkt":{"source":{"source":"directory","path":"%s"},"installLocation":"%s"}}' "$MK" "$MK" >"$CC/plugins/known_marketplaces.json"
: >"$LOG"; ( unset AF_QA_PANEL_DIR; CLAUDE_CONFIG_DIR="$CC" qa cleanup --checkout "$API" >/dev/null )
eq "directory marketplace: its folder + the plugin's source path, not installPath" "$(grep -c cleanup "$LOG")" 1
printf '{"mkt":{"source":{"source":"github","repo":"o/r"},"installLocation":"%s"}}' "$MK" >"$CC/plugins/known_marketplaces.json"
out=$( unset AF_QA_PANEL_DIR; CLAUDE_CONFIG_DIR="$CC" qa cleanup --checkout "$API" )
eq "github marketplace: installPath (here missing, so not found)" "$(jq -r .error <<<"$out" | grep -c 'qa-panel not found')" 1
out=$( unset AF_QA_PANEL_DIR; CLAUDE_CONFIG_DIR="$TMP/empty" qa cleanup --checkout "$API" )
eq "not found anywhere: a clear error" "$(jq -r .error <<<"$out" | grep -c 'qa-panel not found')" 1

echo "[none adapter]"
echo '{ "qa": { "adapter": "none" } }' >"$P/.claude/agent-flow.local.json"
stub_reset; : >"$LOG"
eq "start: stop, a person reviews" "$(qa start --target api --cr 7 | jq -r .outcome)" stop
out=$(qa gate --cr 7 --scratch "$Q" --round-blocking false --approve --merge); rc=$?
eq "gate: always refused" "$rc $(jq -r .decision <<<"$out")" "1 refuse"
eq "nothing called" "$(cat "$STUB_DIR/calls")$(cat "$LOG")" ""
rm "$P/.claude/agent-flow.local.json"

finish
