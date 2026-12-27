#!/usr/bin/env bash
# common.test.sh: hermetic tests for lib/common.sh.   Run: bash tests/common.test.sh
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SUITE_DIR/lib.sh"
stub_init   # the fake ssh -G

# A project with a real submodule target (api), a target whose dir is not initialised (web),
# and a single-repo style "." target.
P="$TMP/proj"; mkrepo "$P"
SUB="$TMP/apisrc"; mkrepo "$SUB"; git -C "$SUB" commit -q --allow-empty -m init
git -C "$P" -c protocol.file.allow=always submodule add -q "$SUB" apps/api >/dev/null 2>&1
mkdir -p "$P/apps/web"
cat >"$P/.claude/agent-flow.json" <<'EOF'
{ "version": 1,
  "branches": { "protected": ["main", "*_patches", "epic/frozen-*"] },
  "autonomy": { "may_merge_into": ["epic/*"] },
  "targets": { "api": { "path": "apps/api" }, "web": { "path": "apps/web" }, "self": { "path": "." } } }
EOF

# run a snippet with common.sh sourced and af_init done
in_af() { ( cd "$TMP" && . "$REPO_SRC/lib/common.sh" && af_init "$P" && eval "$1" ) 2>&1; }

echo "common.sh tests"
echo "[target resolution]"
eq "configured target -> its dir" "$(in_af 'af_target_dir api')" "$(cd "$P/apps/api" && pwd -P)"
eq "'.' target -> the root" "$(in_af 'af_target_dir self')" "$(cd "$P" && pwd -P)"
eq "absolute path is taken as given" "$(in_af "af_target_dir $SUB")" "$(cd "$SUB" && pwd -P)"
eq "unknown target is an error" "$(in_af 'af_target_dir nope' | jq -r .error)" "unknown target: nope (not in targets)"
eq "uninitialised submodule is refused, not resolved to the parent" \
  "$(in_af 'af_target_dir web' | jq -r .error | grep -c 'is not its own repo')" 1
eq "missing dir is an error" "$(in_af "af_target_dir $TMP/none" | jq -r .error | grep -c 'does not exist')" 1
eq "af_fail passes a captured error through" \
  "$(in_af 'd=$(af_target_dir nope) || af_fail "$d"; echo unreachable' | jq -r .error)" "unknown target: nope (not in targets)"

echo "[origin remote parsing]"
R="$TMP/remotes"; mkrepo "$R"
remote_is() { git -C "$R" remote remove origin 2>/dev/null; git -C "$R" remote add origin "$1"; in_af "af_remote $R"; }
eq "https" "$(remote_is https://gitlab.example.com/grp/sub/repo.git)" "gitlab.example.com grp/sub/repo"
eq "https with user and no .git" "$(remote_is https://user@github.com/o/r)" "github.com o/r"
eq "scp-style ssh" "$(remote_is git@github.com:o/r.git)" "github.com o/r"
eq "ssh:// with a port" "$(remote_is ssh://git@gitlab.example.com:2222/grp/repo.git)" "gitlab.example.com grp/repo"
eq "a dotless ssh host is an ~/.ssh/config alias: resolved" "$(remote_is git@work-gl:grp/app.git)" "gl.example grp/app"
eq "... and an alias for the port-443 host maps back to the forge" "$(remote_is git@gh443:o/r.git)" "github.com o/r"
eq "a dotted host is kept as written" "$(remote_is git@gitlab.example.com:o/r.git)" "gitlab.example.com o/r"
eq "an https host never goes through ssh" "$(remote_is https://work-gl/grp/app.git)" "work-gl grp/app"
git -C "$R" remote remove origin
eq "no origin is an error" "$(in_af "af_remote $R" | jq -r .error | grep -c 'no origin')" 1
git -C "$R" remote add other https://gitlab.example.com/x/y.git
eq "other remotes are ignored" "$(in_af "af_remote $R" | jq -r .error | grep -c 'no origin')" 1

echo "[merge guard]"
may() { in_af "af_may_merge '$1' && echo yes || echo no"; }
eq "epic child target may merge" "$(may epic/ABC-1-thing)" yes
eq "main never" "$(may main)" no
eq "*_patches never" "$(may release_patches)" no
eq "protected wins over may_merge_into" "$(may epic/frozen-x)" no
eq "a feature branch is not in the allow-list" "$(may feature/x)" no
eq "glob is anchored (not a substring match)" "$(may xepic/y)" no
cat >"$P/.claude/agent-flow.local.json" <<'EOF'
{ "autonomy": { "may_merge_into": [] } }
EOF
eq "empty allow-list merges nothing" "$(may epic/ABC-1-thing)" no
rm "$P/.claude/agent-flow.local.json"
eq "protected check alone" "$(in_af "af_is_protected main && echo yes || echo no")" yes

finish
