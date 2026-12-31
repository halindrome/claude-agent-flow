#!/usr/bin/env bash
# doctor.test.sh: bin/doctor against stubbed glab / curl / docker, plus af_remote's ssh-alias lookup.
#   Run: bash tests/doctor.test.sh
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SUITE_DIR/lib.sh"
stub_init
export ATLASSIAN_USER_EMAIL=me@example.com ATLASSIAN_API_TOKEN=tok

P="$TMP/p"; mkrepo "$P"; git -C "$P" remote add origin git@work-gl:grp/app.git
cat >"$P/.claude/agent-flow.json" <<'EOF'
{ "version": 1, "forge": "gitlab", "notes": "notes.md",
  "tracker": { "kind": "jira", "url": "https://x.atlassian.net", "project": "ABC" },
  "qa": { "adapter": "none" },
  "branches": { "protected": ["main", "rel_*"] },
  "targets": { "app": { "path": ".", "test": { "pre": ["docker-alive", "warm-cache"] } } } }
EOF
echo 'Setup: the `warm-cache` hook primes the build cache.' >"$P/notes.md"
doc() { bash "$REPO_SRC/bin/doctor" --root "$P"; }
st() { jq -r --arg c "$1" 'select(.check == $c) | .status' <<<"$2" | tr '\n' ' ' | sed 's/ $//'; }
det() { jq -r --arg c "$1" 'select(.check == $c) | .detail' <<<"$2"; }

echo '{"default_branch":"main","web_url":"https://gl.example/grp/app"}' | fx repo.json
echo '[{"name":"main"},{"name":"rel_*"},{"name":"hotfix"}]' | fx prot.json
echo '{"displayName":"Pat Q"}' | fx me.json
echo '{"name":"Alpha"}' | fx proj.json
echo '29.0' | fx docker.txt
setup_ok() {
  stub_reset
  rule "glab api --hostname gl.example projects/grp%2Fapp" repo.json
  rule "glab api --hostname gl.example projects/grp%2Fapp/protected_branches?per_page=100" prot.json
  rule "curl *rest/api/2/myself" me.json
  rule "curl *rest/api/2/project/ABC" proj.json
  rule "docker info *" docker.txt
}

echo "doctor tests"
echo "[a healthy project]"
setup_ok
out=$(doc); rc=$?
eq "warnings only: exit 0" "$rc" 0
eq "an ssh alias resolves to the real host the CLI is logged in to" "$(det 'repo:(root)' "$out" | sed -n 1p)" "https://gl.example/grp/app (default main)"
eq "forge-protected branch missing from config: warned, by name" "$(jq -r 'select(.status=="warn") | .detail' <<<"$out" | grep -c 'branches.protected: hotfix$')" 1
eq "... a config glob covers a forge pattern (rel_*)" "$(grep -c 'rel_' <<<"$(jq -r 'select(.status=="warn") | .detail' <<<"$out")")" 0
eq "jira reachable, as whom" "$(det tracker "$out")" "jira https://x.atlassian.net as Pat Q"
eq "jira project readable" "$(det tracker-project "$out")" "ABC: Alpha"
eq "docker-alive is actually run" "$(det hook:docker-alive "$out")" "docker 29.0"
eq "a hook bin/hook lacks, named in the notes: ok" "$(st hook:app:warm-cache "$out")" ok
eq "qa none: warned (a person merges)" "$(st qa "$out")" warn
eq "notes file present" "$(st notes "$out")" ok
eq "summary counts the lines" "$(tail -n 1 <<<"$out" | jq -c .summary)" "$(jq -sc '{ok:map(select(.status=="ok"))|length, warn:map(select(.status=="warn"))|length, fail:map(select(.status=="fail"))|length}' <<<"$(sed '$d' <<<"$out")")"
eq "a target that is the root is checked once" "$(grep -c '"repo:' <<<"$out")" 2
eq "read-only: nothing but GETs" "$(grep -cE -- '-X (POST|PUT|PATCH|DELETE)' "$STUB_DIR/calls")" 0
no_unmatched "healthy"

echo "[things that fail]"
echo 'nothing about it' >"$P/notes.md"
setup_ok; out=$(doc); rc=$?
eq "an unknown hook the notes don't name: fail, exit 1" "$(st hook:app:warm-cache "$out") $rc" "fail 1"
echo 'the `warm-cache` hook' >"$P/notes.md"
stub_reset
rule "glab api --hostname gl.example projects/grp%2Fapp" - 1
rule "curl *rest/api/2/myself" - 22
rule "curl *rest/api/2/project/ABC" - 22
rule "docker info *" - 1
out=$(doc); rc=$?
eq "forge unreachable: fail" "$(st 'repo:(root)' "$out")" fail
eq "jira refuses: fail" "$(st tracker "$out") $(st tracker-project "$out")" "fail fail"
eq "docker silent: fail" "$(st hook:docker-alive "$out")" fail
eq "exit 1" "$rc" 1
rm "$P/notes.md"; setup_ok; out=$(doc)
eq "a configured notes file that is missing: fail" "$(st notes "$out")" fail
echo 'the `warm-cache` hook' >"$P/notes.md"

echo "[config]"
echo '.claude/agent-flow.json' >"$P/.gitignore"
setup_ok; out=$(doc)
eq "a gitignored project config: warned" "$(st config-shared "$out")" warn
rm "$P/.gitignore"
cp "$P/.claude/agent-flow.json" "$TMP/good.json"
jq '.tracker.kind = "redmine"' "$TMP/good.json" >"$P/.claude/agent-flow.json"
setup_ok; out=$(doc); rc=$?
eq "invalid config: fail, stop there, exit 1" "$(st config "$out") $(grep -c check <<<"$out") $rc" "fail 2 1"
jq 'del(.tracker.url)' "$TMP/good.json" >"$P/.claude/agent-flow.json"
setup_ok; out=$(doc)
eq "jira without tracker.url: fail, with the fix" "$(det tracker "$out")" "tracker.kind jira needs tracker.url (https://<site>.atlassian.net)"
jq '.tracker = {kind:"forgejo", url:"https://fj.example", project:"acme/app"}' "$TMP/good.json" >"$P/.claude/agent-flow.json"
setup_ok; echo '{"has_issues":true}' | fx fj.json; rule "curl *fj.example/api/v1/repos/acme/app" fj.json
eq "forgejo: issues readable" "$(det tracker "$(FORGEJO_TOKEN=t doc)")" "forgejo issues on acme/app"
eq "forgejo without a token: fail" "$(st tracker "$(doc)")" fail
eq "no ready_for_qa: no tracker-states line" "$(st tracker-states "$(cp "$TMP/good.json" "$P/.claude/agent-flow.json"; setup_ok; doc)")" ""
jq '.tracker.ready_for_qa = "Needs QA" | .tracker.in_review = "In Review"' "$TMP/good.json" >"$P/.claude/agent-flow.json"
setup_ok; out=$(doc)
eq "ready_for_qa without in_progress: warned, by name" "$(st tracker-states "$out") $(det tracker-states "$out")" "warn ready_for_qa is set but not tracker.in_progress: tickets sit in their starting status until they merge"
jq '.tracker += {ready_for_qa: "Needs QA", in_review: "In Review", in_progress: "In Progress"}' "$TMP/good.json" >"$P/.claude/agent-flow.json"
setup_ok; out=$(doc)
eq "all three set: ok" "$(st tracker-states "$out")" ok
cp "$TMP/good.json" "$P/.claude/agent-flow.json"
echo "[qa-panel]"
QP="$TMP/qap"; mkdir -p "$QP/lib" "$QP/config" "$QP/.claude-plugin" "$TMP/qahome"
: >"$QP/lib/preflight.sh"; echo '{"version":"7.1"}' >"$QP/.claude-plugin/plugin.json"
echo "QA_CONFIG_DIR=$TMP/qahome" >"$QP/lib/config-dir.sh"
echo '{"targets":{"default":{"path":"."}}}' >"$QP/config/defaults.json"
echo '{"targets":{"api":{"path":"svc/api/"}}}' >"$TMP/qahome/config.json"
mkdir -p "$P/.claude/skills/qa-cycle"; echo '{"targets":{"web":{"path":"."}}}' >"$P/.claude/skills/qa-cycle/config.json"
jq '.qa = {adapter:"qa-panel"} | .targets += {a:{path:".", qa_target:"api"}, b:{path:".", qa_target:"web"}, c:{path:".", qa_target:"gone"}, d:{path:"."}}' \
  "$TMP/good.json" >"$P/.claude/agent-flow.json"
setup_ok; out=$(AF_QA_PANEL_DIR="$QP" doc)
eq "found, with its version" "$(det qa "$out")" "qa-panel 7.1 at $QP"
eq "qa_target from the user layer, path differs: warned" "$(st qa:a "$out")" warn
eq "qa_target from the project layer, same path: ok" "$(st qa:b "$out")" ok
eq "qa_target the QA tool lacks: fail" "$(st qa:c "$out")" fail
eq "no qa_target: ok, and said (a single repo needs no qa-panel target)" "$(st qa:d "$out")" ok
echo '{"targets":{"web":{"path":".","worktree":true}}}' >"$P/.claude/skills/qa-cycle/config.json"
out=$(AF_QA_PANEL_DIR="$QP" doc)
eq "worktree: true with qa-panel 7.1 (>= 0.6.0): ok, and said" "$(det qa:b "$out" | grep -c 'worktree mode')" 1
echo '{"version":"0.5.0"}' >"$QP/.claude-plugin/plugin.json"; out=$(AF_QA_PANEL_DIR="$QP" doc)
eq "worktree: true with qa-panel 0.5.0: fail" "$(st qa:b "$out")" fail
echo '{"version":"7.1"}' >"$QP/.claude-plugin/plugin.json"
echo '{"targets":{"web":{"path":"."}}}' >"$P/.claude/skills/qa-cycle/config.json"
out=$(AF_QA_PANEL_DIR="$TMP/nowhere" doc)
eq "not installed: fail, with the fix" "$(det qa "$out" | grep -c 'install the qa-panel plugin')" 1
mkdir -p "$TMP/plug"; cp -R "$REPO_SRC/bin" "$REPO_SRC/lib" "$REPO_SRC/config" "$REPO_SRC/schema" "$TMP/plug/"
echo 'af_qa_check() { :; }' >"$TMP/plug/lib/qa/silent.sh"
jq '.qa = {adapter:"silent"}' "$TMP/good.json" >"$P/.claude/agent-flow.json"
out=$(bash "$TMP/plug/bin/doctor" --root "$P")
eq "an adapter that reports nothing is a fail, not silence" "$(st qa "$out")" fail
cp "$TMP/good.json" "$P/.claude/agent-flow.json"
git -C "$P" remote add stale https://gl.example/other/x.git
setup_ok; out=$(doc)
eq "an extra remote: warned" "$(jq -r 'select(.detail // "" | startswith("remotes besides origin")) | .status' <<<"$out")" warn
jq 'del(.forge)' "$TMP/good.json" >"$P/.claude/agent-flow.json"
out=$(doc); rc=$?
eq "no forge: a fail row and exit 1, not a crash" "$rc $(st forge "$out") $(jq -r '.summary.fail // empty' <<<"$out")" "1 fail 1"
echo "[jq version]"
cp "$TMP/good.json" "$P/.claude/agent-flow.json"
REAL_JQ=$(command -v jq)
cat >"$STUB_DIR/bin/jq" <<EOF
#!/usr/bin/env bash
[ "\$1" = --version ] && { echo "\$FAKE_JQ_VERSION"; exit 0; }
exec "$REAL_JQ" "\$@"
EOF
chmod +x "$STUB_DIR/bin/jq"
jqv() { setup_ok; FAKE_JQ_VERSION=$1 doc; }
out=$(jqv jq-1.6); rc=$?
eq "jq 1.6: fail, exit 1" "$(st jq "$out") $rc" "fail 1"
eq "... names the version found and the minimum" "$(det jq "$out")" "jq 1.6 found, 1.7 or newer is required"
eq "... checked before the config" "$(head -n 1 <<<"$out" | jq -r .check)" jq
for v in jq-1.7 jq-1.7.1-apple jq-1.8.2 jq-1.10; do
  eq "$v: ok" "$(st jq "$(jqv "$v")")" ok
done
out=$(jqv jq-master); rc=$?
eq "a version with no number: fail, exit 1" "$(st jq "$out") $rc" "fail 1"
rm -f "$STUB_DIR/bin/jq"
finish
