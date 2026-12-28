#!/usr/bin/env bash
# config.test.sh: hermetic tests for lib/config.sh.
#
# Run:  bash tests/config.test.sh          (also under macOS /bin/bash 3.2)
#
# Drives the REAL loader against temp repos; never re-implements its logic. The user layer is
# pointed at a temp file so the operator's own ~/.config never leaks in.
#
# Opt-in: AGENT_FLOW_REAL_ROOTS="/path/a:/path/b" also validates those real project configs,
# read-only (show + validate only), and skips any root that has no .claude/agent-flow.json.
set -uo pipefail

SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_SRC="$(cd "$SUITE_DIR/.." && pwd)"
CFG="$REPO_SRC/lib/config.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export AGENT_FLOW_USER_CONFIG="$TMP/user.json"
REAL_CLAUDE_CONFIG_DIR=${CLAUDE_CONFIG_DIR:-}   # restored for the opt-in real-config check only
unset AGENT_FLOW_ROOT CLAUDE_CONFIG_DIR

mkrepo() { # $1 dir
  git init -q -b main "$1"
  git -C "$1" config user.email t@t.t; git -C "$1" config user.name t
  mkdir -p "$1/.claude"
}
cfg() { bash "$CFG" "$@" 2>"$TMP/err"; }   # stdout only; stderr kept in $TMP/err
rc()  { bash "$CFG" "$@" >/dev/null 2>"$TMP/err"; echo $?; }

# --- fixtures: a workspace and a single repo -------------------------------------------------------
# A: multi-target workspace, branchconfig topology, no implementers count of its own.
cat >"$TMP/user.json" <<'EOF'
{ "version": 1, "projects": { "ws": "/x/ws", "single": "/x/single" }, "concurrency": { "implementers": 5 } }
EOF
WS="$TMP/ws"; mkrepo "$WS"
cat >"$WS/.claude/agent-flow.json" <<'EOF'
{
  "version": 1, "forge": "gitlab", "qa": { "adapter": "qa-panel" },
  "tracker": { "kind": "jira", "project": "ABC", "router_field": { "id": "customfield_1", "name": "Area" },
               "required_fields": { "components": [{ "name": "X" }] }, "ready_for_qa": "Needs QA" },
  "branches": { "topology": "branchconfig", "protected": ["main", "master", "*_patches"],
                "epic": "epic/{key}-{slug}", "feature": "{type}/{key}-{area}-{slug}" },
  "autonomy": { "may_merge_into": ["epic/*"] },
  "concurrency": { "classes": { "container-test": 3, "karma": 1, "browser": 1 } },
  "worktrees": "{root}/../{target}-{key_lc}",
  "targets": {
    "api": { "path": "apps/api", "router_value": "(API)", "qa_target": "api", "notes": ".claude/agent-flow/api.md",
             "test": { "narrow": "make -C {wt} test TESTS='{tests}'", "exit_status_reliable": false,
                       "class": "container-test", "pre": ["docker-alive", "isolated-network"] },
             "gated_paths": ["t/template.sql"] },
    "web": { "path": "apps/web", "setup": ["npm ci"],
             "test": { "narrow": "npm run test:changed", "full": "npx ng test", "pass_pattern": "TOTAL: [0-9]+ SUCCESS",
                       "exit_status_reliable": true, "class": "karma", "pre": ["node-modules"] },
             "ui_verify": { "how": "headed browser", "class": "browser" }, "gated_paths": [] }
  }
}
EOF
# B: single-repo project, mr-target topology, target "." with open test keys.
SINGLE="$TMP/single"; mkrepo "$SINGLE"
cat >"$SINGLE/.claude/agent-flow.json" <<'EOF'
{
  "version": 1, "forge": "gitlab", "qa": { "adapter": "qa-panel" },
  "tracker": { "kind": "jira", "project": "ABC", "ready_for_qa": "Needs QA" },
  "branches": { "topology": "mr-target", "protected": ["master"], "epic": "epic/{key}-{slug}", "feature": "{key}-{slug}" },
  "autonomy": { "may_merge_into": ["epic/*"] },
  "concurrency": { "classes": { "docker-test": 1 } },
  "worktrees": "{root}-wt/{key}",
  "targets": { "single": { "path": ".", "qa_target": "",
    "test": { "narrow": "bash {wt}/tests/{tests}", "exit_status_reliable": true,
              "docker_tests": ["check-a.sh"], "class_if_docker": "docker-test", "pre_if_docker": ["docker-alive"],
              "lint": "shellcheck {files}" }, "gated_paths": [] } }
}
EOF

echo "config.sh tests"

echo "[fixtures validate]"
eq "multi-target branchconfig validates" "$(rc --root "$WS" validate)" 0
eq "single-target mr-target validates" "$(rc --root "$SINGLE" validate)" 0

echo "[layering]"
eq "implementers from the user layer" "$(cfg --root "$WS" get concurrency.implementers)" 5
eq "classes from the project layer" "$(cfg --root "$WS" get concurrency.classes.container-test)" 3
eq "projects map from the user layer" "$(cfg --root "$SINGLE" get projects.single)" "/x/single"
eq "defaults fill a key no layer above sets" "$(cfg --root "$SINGLE" get qa.adapter)" "qa-panel"
eq "layers lists defaults, user, project" "$(cfg --root "$WS" layers | wc -l | tr -d ' ')" 3
echo '{ "branches": { "protected": ["only-this"] }, "concurrency": { "implementers": 2 } }' >"$WS/.claude/agent-flow.local.json"
eq "local layer REPLACES arrays" "$(cfg --root "$WS" get branches.protected)" '["only-this"]'
eq "local layer beats user layer" "$(cfg --root "$WS" get concurrency.implementers)" 2
eq "local layer keeps sibling keys" "$(cfg --root "$WS" get branches.topology)" "branchconfig"
eq "layers lists the local file last" "$(cfg --root "$WS" layers | tail -n 1)" "$WS/.claude/agent-flow.local.json"
rm "$WS/.claude/agent-flow.local.json"
mv "$TMP/user.json" "$TMP/user.off"
eq "missing user layer is fine" "$(cfg --root "$WS" get concurrency.implementers)" 3
mv "$TMP/user.off" "$TMP/user.json"

echo "[get]"
eq "false comes back as false, not a default" "$(cfg --root "$WS" get targets.api.test.exit_status_reliable)" "false"
eq "true comes back as true" "$(cfg --root "$WS" get targets.web.test.exit_status_reliable)" "true"
eq "strings are raw" "$(cfg --root "$WS" get targets.api.path)" "apps/api"
eq "empty string is a value, not missing" "$(rc --root "$SINGLE" get targets.single.qa_target)" 0
eq "objects are compact JSON" "$(cfg --root "$WS" get tracker.router_field)" '{"id":"customfield_1","name":"Area"}'
eq "target names with dashes and dots-free keys" "$(cfg --root "$WS" get concurrency.classes.container-test)" 3
eq "missing key exits 3" "$(rc --root "$WS" get targets.api.nope)" 3
eq "path through a scalar exits 3" "$(rc --root "$WS" get targets.api.path.x)" 3
eq "get with no key is usage" "$(rc --root "$WS" get)" 2

echo "[root resolution]"
mkdir -p "$WS/apps/api/deep"
eq "cwd in a subdirectory finds the toplevel" "$( cd "$WS/apps/api/deep" && bash "$CFG" get targets.api.path 2>/dev/null )" "apps/api"
eq "--root beats the cwd" "$( cd "$WS" && bash "$CFG" --root "$SINGLE" get targets.single.path 2>/dev/null )" "."
eq "AGENT_FLOW_ROOT is used without --root" "$( cd "$TMP" && AGENT_FLOW_ROOT="$SINGLE" bash "$CFG" get targets.single.path 2>/dev/null )" "."
SUB="$TMP/subsrc"; mkrepo "$SUB"; git -C "$SUB" commit -q --allow-empty -m init
git -C "$WS" -c protocol.file.allow=always submodule add -q "$SUB" apps/sub >/dev/null 2>&1
eq "cwd in a submodule finds the superproject" "$( cd "$WS/apps/sub" && bash "$CFG" get targets.api.path 2>/dev/null )" "apps/api"
eq "outside any repo without --root exits 4" "$( cd "$TMP" && bash "$CFG" show >/dev/null 2>&1; echo $? )" 4

echo "[fail closed]"
NOCFG="$TMP/nocfg"; mkrepo "$NOCFG"
eq "no project config exits 4" "$(rc --root "$NOCFG" show)" 4
echo '{ "version": 1, "targets": ' >"$NOCFG/.claude/agent-flow.json"
eq "malformed project JSON exits 5" "$(rc --root "$NOCFG" show)" 5
eq "the error names the file" "$(grep -c "$NOCFG/.claude/agent-flow.json" "$TMP/err")" 1
echo '[1,2]' >"$NOCFG/.claude/agent-flow.json"
eq "a non-object layer exits 5" "$(rc --root "$NOCFG" show)" 5
echo '{ "version": 1, "targets": {} }' >"$NOCFG/.claude/agent-flow.json"
echo '{ "version": 2 }' >"$NOCFG/.claude/agent-flow.local.json"
eq "version 2 in any layer exits 5" "$(rc --root "$NOCFG" show)" 5
eq "the version error names the layer" "$(grep -c 'agent-flow.local.json' "$TMP/err")" 1
rm "$NOCFG/.claude/agent-flow.local.json"
eq "minimal project config validates" "$(rc --root "$NOCFG" validate)" 0

echo "[validate rejects]"
bad_case() { # $1 label, $2 local-layer JSON, $3 expected stderr fragment
  echo "$2" >"$NOCFG/.claude/agent-flow.local.json"
  local r; r=$(rc --root "$NOCFG" validate)
  if [ "$r" = 5 ] && grep -qF "$3" "$TMP/err"; then ok "$1"; else bad "$1" "rc=$r err=$(cat "$TMP/err")"; fi
  rm "$NOCFG/.claude/agent-flow.local.json"
}
bad_case "unknown top-level key (typo)" '{ "taregts": {} }' "unknown top-level key: taregts"
bad_case "forge prefix is not a forge" '{ "forge": "git" }' "forge must be gitlab or github"
bad_case "bad tracker kind" '{ "tracker": { "kind": "linear" } }' "tracker.kind"
for k in jira github gitlab forgejo none; do
  echo "{ \"tracker\": { \"kind\": \"$k\" }, \"forge\": \"github\" }" >"$NOCFG/.claude/agent-flow.local.json"
  eq "tracker.kind $k validates (with a github forge)" "$(rc --root "$NOCFG" validate)" 0
done
rm "$NOCFG/.claude/agent-flow.local.json"
bad_case "bad topology" '{ "branches": { "topology": "trunk" } }' "branches.topology"
bad_case "protected as a string" '{ "branches": { "protected": "main" } }' "branches.protected"
bad_case "may_merge_into with a number" '{ "autonomy": { "may_merge_into": [1] } }' "autonomy.may_merge_into"
bad_case "implementers zero" '{ "concurrency": { "implementers": 0 } }' "concurrency.implementers"
bad_case "class count not an integer" '{ "concurrency": { "classes": { "karma": 1.5 } } }' "concurrency.classes.karma"
bad_case "project path not a string" '{ "projects": { "a": 1 } }' "projects.a"
bad_case "target without a path" '{ "targets": { "t": { "test": {} } } }' "targets.t.path is required"
bad_case "exit_status_reliable as a string" '{ "targets": { "t": { "path": ".", "test": { "exit_status_reliable": "no" } } } }' "exit_status_reliable must be true or false"
bad_case "narrow not a string" '{ "targets": { "t": { "path": ".", "test": { "narrow": ["a"] } } } }' "test.narrow must be a string"
bad_case "gated_paths as a string" '{ "targets": { "t": { "path": ".", "gated_paths": "x.sql" } } }' "gated_paths"
bad_case "a section of the wrong type is listed, not a jq crash" '{ "concurrency": 5 }' "concurrency must be an object"
bad_case "a wrong-typed section does not hide later problems" '{ "tracker": "jira", "forge": "x" }' "forge must be gitlab or github"
bad_case "project-wide notes must be a path" '{ "notes": ["a.md"] }' "notes must be a path string"
bad_case "the plans directory must be a path" '{ "plans": true }' "plans must be a path string"
bad_case "every problem is listed, not just the first" '{ "forge": "x", "branches": { "topology": "y" } }' "branches.topology"

echo "[schema and loader agree]"
eq "validator's top-level keys are the schema's" \
  "$(jq -c '.properties | keys' "$REPO_SRC/schema/agent-flow.schema.json")" \
  '["autonomy","branches","concurrency","forge","notes","plans","projects","qa","targets","tracker","version","worktrees"]'
eq "defaults validate on their own" "$(jq -e 'type=="object" and .version==1' "$REPO_SRC/config/defaults.json" >/dev/null; echo $?)" 0

echo "[no hard-coded API paths]"
hits=$(grep -rnE 'api/v4/pro''jects' "$REPO_SRC" --exclude-dir=.git -l || true)
eq "no GitLab API host path" "$hits" ""

if [ -n "${AGENT_FLOW_REAL_ROOTS:-}" ]; then
  echo "[real configs, read-only]"
  unset AGENT_FLOW_USER_CONFIG   # the real user layer, as the flow would load it
  [ -n "$REAL_CLAUDE_CONFIG_DIR" ] && export CLAUDE_CONFIG_DIR="$REAL_CLAUDE_CONFIG_DIR"
  real_user="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/agent-flow.json"
  old_ifs=$IFS; IFS=:; set -f
  for r in $AGENT_FLOW_REAL_ROOTS; do
    IFS=$old_ifs
    if [ ! -f "$r/.claude/agent-flow.json" ]; then echo "  skip $r (no config)"; continue; fi
    eq "validates: $r" "$(rc --root "$r" validate)" 0
    [ -s "$TMP/err" ] && sed 's/^/       /' "$TMP/err"
    if [ -f "$real_user" ]; then
      eq "merges the real user layer: $r" "$(cfg --root "$r" layers | grep -cxF "$real_user")" 1
    fi
  done
  IFS=$old_ifs; set +f
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
