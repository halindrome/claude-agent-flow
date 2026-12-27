#!/usr/bin/env bash
# init.test.sh: bin/detect (read-only facts for the interview) and bin/init-config (validate, then write).
#   Run: bash tests/init.test.sh
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SUITE_DIR/lib.sh"
stub_init
BIN="$REPO_SRC/bin"
export CLAUDE_CONFIG_DIR="$TMP/cc"; mkdir -p "$CLAUDE_CONFIG_DIR/plugins"
echo '{"plugins":{"qa-panel@m":[{"installPath":"/opt/qa-panel/9.9"}]}}' >"$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"

echo "init tests"
echo "[detect: a github repo with submodules]"
G="$TMP/g"; mkrepo "$G"; git -C "$G" remote add origin git@github.com:own/app.git
printf '[submodule "svc-api"]\n\tpath = services/api\n\turl = x\n[submodule "web"]\n\tpath = web\n\turl = y\n' >"$G/.gitmodules"
mkdir -p "$G/services/api" "$G/web"; : >"$G/services/api/go.mod"; : >"$G/web/package.json"; : >"$G/web/Makefile"
echo '{"default_branch":"trunk","html_url":"https://github.com/own/app"}' | fx g-repo.json
echo '[{"name":"trunk"}]' | fx g-prot.json
echo 'true' | fx true.txt
rule "gh api --hostname github.com repos/own/app --jq .has_issues" true.txt
rule "gh api --hostname github.com repos/own/app" g-repo.json
rule "gh api --hostname github.com repos/own/app/branches?protected=true&per_page=100" g-prot.json
out=$(bash "$BIN/detect" --root "$G"); rc=$?
eq "exit 0, one JSON object" "$rc $(jq -r type <<<"$out")" "0 object"
eq "forge from the host" "$(jq -c '[.forge, .origin.slug, .reachable]' <<<"$out")" '["github","own/app",true]'
eq "default and protected branches from the forge" "$(jq -c '[.default_branch, .protected]' <<<"$out")" '["trunk",["trunk"]]'
eq "issues enabled is a tracker hint" "$(jq -c '[.issues_enabled, .tracker_hints]' <<<"$out")" '[true,["github issues are enabled on own/app"]]'
eq "one target per submodule, named by its dir, with markers" "$(jq -c .targets <<<"$out")" '{"api":{"path":"services/api","markers":["go.mod"]},"web":{"path":"web","markers":["package.json","Makefile"]}}'
eq "qa-panel found where the adapter looks" "$(jq -r .qa_panel <<<"$out")" /opt/qa-panel/9.9
eq "no config yet" "$(jq -r .existing_config <<<"$out")" false
eq "read-only: nothing but GETs" "$(grep -cE -- '-X (POST|PUT|PATCH|DELETE)' "$STUB_DIR/calls")" 0
no_unmatched "github detect"

echo "[detect: no origin, unknown host]"
N="$TMP/n"; mkrepo "$N"; : >"$N/Cargo.toml"
stub_reset
out=$(ATLASSIAN_API_TOKEN=x bash "$BIN/detect" --root "$N")
eq "no origin: forge null, the root is the one target" "$(jq -c '[.origin, .forge, .reachable, .targets]' <<<"$out")" "[null,null,false,{\"n\":{\"path\":\".\",\"markers\":[\"Cargo.toml\"]}}]"
eq "a Jira token in the env is a hint" "$(jq -r '.tracker_hints[0]' <<<"$out")" "ATLASSIAN_API_TOKEN is set (Jira over REST)"
git -C "$N" remote add origin https://code.example/team/n.git
rule "glab auth status --hostname code.example" - 1; rule "gh auth status --hostname code.example" - 1
out=$(bash "$BIN/detect" --root "$N")
no_unmatched "unknown host"
eq "a host no CLI is logged in to: forge null (the interview asks)" "$(jq -c '[.origin.host, .forge]' <<<"$out")" '["code.example",null]'
eq "no projects in the user config: same_as empty" "$(jq -c .same_as <<<"$out")" '[]'
N2="$TMP/n2"; mkrepo "$N2"; git -C "$N2" remote add origin git@code.example:team/n.git; echo '{"version":1,"forge":"gitlab"}' >"$N2/.claude/agent-flow.json"
O="$TMP/o"; mkrepo "$O"; git -C "$O" remote add origin https://code.example/team/other.git; echo '{"version":1,"forge":"gitlab"}' >"$O/.claude/agent-flow.json"
N3="$TMP/n3"; mkrepo "$N3"; git -C "$N3" remote add origin https://code.example/team/n.git
jq -n --arg t "$TMP" '{version:1, projects:{self:"\($t)/n", twin:"\($t)/n2", other:"\($t)/o", bare:"\($t)/n3"}}' >"$AGENT_FLOW_USER_CONFIG"
out=$(bash "$BIN/detect" --root "$N")
eq "same_as: another checkout of this origin with a config; not itself, another origin, or one with no config" "$(jq -c '[.same_as[].project]' <<<"$out")" '["twin"]'
rm -f "$AGENT_FLOW_USER_CONFIG"
eq "not a git checkout: an error" "$(bash "$BIN/detect" --root "$TMP/cc" | jq -r .error)" "not a git checkout: $(cd "$TMP/cc" && pwd -P)"

echo "[init-config]"
W="$TMP/w"; mkdir -p "$W"
good='{"version":1,"forge":"github","tracker":{"kind":"github"},"targets":{"w":{"path":"."}}}'
out=$(bash "$BIN/init-config" --root "$W" <<<"$good"); rc=$?
eq "valid: written" "$rc $(jq -c '[.written, .backup]' <<<"$out")" "0 [true,null]"
eq "... and it validates in place" "$(bash "$REPO_SRC/lib/config.sh" --root "$W" validate >/dev/null 2>&1 && echo ok)" ok
out=$(bash "$BIN/init-config" --root "$W" <<<'{"version":1,"forge":"bitbucket","targets":{}}'); rc=$?
eq "invalid: refused, every problem listed" "$rc $(jq -r '.problems[]' <<<"$out" | grep -c 'forge must be gitlab or github')" "1 1"
eq "... nothing written" "$(jq -r .forge "$W/.claude/agent-flow.json")" github
out=$(bash "$BIN/init-config" --root "$W" <<<"${good/github\"/gitlab\"}"); rc=$?
eq "an existing config is kept without --force" "$rc $(jq -r .forge "$W/.claude/agent-flow.json")" "1 github"
out=$(bash "$BIN/init-config" --root "$W" --force <<<"${good/github\"/gitlab\"}")
eq "--force replaces it, backing up the old one" "$(jq -r .forge "$W/.claude/agent-flow.json") $(jq -r .forge "$(jq -r .backup <<<"$out")")" "gitlab github"
eq "... named .bak" "$(jq -r .backup <<<"$out")" "$W/.claude/agent-flow.json.bak"
out=$(bash "$BIN/init-config" --root "$W" --force <<<"$good")
eq "a second --force keeps the first backup and makes a new one" "$(jq -r .forge "$W/.claude/agent-flow.json.bak") $(jq -r .forge "$(jq -r .backup <<<"$out")") $(jq -r .backup <<<"$out" | grep -c '\.bak\.[0-9]\{14\}$')" "github gitlab 1"
mkdir -p "$TMP/nf"
out=$(bash "$BIN/init-config" --root "$TMP/nf" <<<'{"version":1,"tracker":{"kind":"github"},"targets":{}}'); rc=$?
eq "no forge: refused, saying where it comes from" "$rc $(jq -r '.problems[0]' <<<"$out")" "1 forge is missing: set it to the forge detect reported (gitlab or github)"
eq "... nothing written" "$(ls -A "$TMP/nf")" ""
eq "not JSON: refused" "$(bash "$BIN/init-config" --root "$W" <<<'nope' | jq -r .error)" "init-config: stdin is not a JSON object"

echo "[init-config --from]"
S="$TMP/src"; mkdir -p "$S/.claude/agent-flow"
echo '{"version":1,"forge":"gitlab","notes":".claude/agent-flow/ws.md","targets":{"a":{"path":"a","notes":".claude/agent-flow/a.md"},"b":{"path":"b","notes":"../escape.md"}}}' >"$S/.claude/agent-flow.json"
echo ws >"$S/.claude/agent-flow/ws.md"; echo a >"$S/.claude/agent-flow/a.md"; echo '{"x":1}' >"$S/.claude/agent-flow.local.json"
D2="$TMP/dst"; mkdir -p "$D2/.claude/agent-flow"; echo mine >"$D2/.claude/agent-flow/a.md"
out=$(bash "$BIN/init-config" --root "$D2" --from "$S"); rc=$?
eq "--from: the other checkout's config, as is" "$rc $(cmp -s <(jq -S . "$S/.claude/agent-flow.json") <(jq -S . "$D2/.claude/agent-flow.json") && echo same)" "0 same"
eq "... its missing notes copied; an existing one kept; none outside the root" "$(jq -c .copied <<<"$out") $(cat "$D2/.claude/agent-flow/a.md") $(ls "$TMP/escape.md" 2>/dev/null | wc -l | tr -d ' ')" '[".claude/agent-flow/ws.md"] mine 0'
eq "... its .local.json not copied" "$(ls "$D2/.claude/agent-flow.local.json" 2>/dev/null)" ""
eq "--from a dir with no config: an error" "$(bash "$BIN/init-config" --root "$D2" --from "$TMP/nf" | jq -r .error)" "init-config: no project config in $TMP/nf"
finish
