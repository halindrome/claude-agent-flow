#!/usr/bin/env bash
# session-context.test.sh: the SessionStart hook speaks only in a configured project.
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; . "$SUITE_DIR/lib.sh"
H="$REPO_SRC/bin/session-context"
run_in() { OUT=$(cd "$1" && "$H" 2>&1); RC=$?; }
G=(git -c user.name=t -c user.email=t@example.com -c protocol.file.allow=always)

echo "[silent without a config]"
mkdir -p "$TMP/plain"; run_in "$TMP/plain"; eq "outside git: nothing, exit 0" "$RC:$OUT" "0:"
git init -q "$TMP/sub"; "${G[@]}" -C "$TMP/sub" commit -q --allow-empty -m x
run_in "$TMP/sub"; eq "a repo without a config: nothing, exit 0" "$RC:$OUT" "0:"

echo "[speaks with one]"
git init -q "$TMP/proj"; "${G[@]}" -C "$TMP/proj" submodule --quiet add "$TMP/sub" app 2>/dev/null
mkdir -p "$TMP/proj/.claude"; echo '{"version":1,"forge":"github"}' >"$TMP/proj/.claude/agent-flow.json"
run_in "$TMP/proj"; eq "names the run skill" "$RC:$(grep -c 'invoke the `agent-flow:run` skill' <<<"$OUT")" "0:1"
[ -e "$TMP/proj/app/.git" ] && ok "the submodule fixture exists" || bad "the submodule fixture exists"
run_in "$TMP/proj/app"; eq "from a submodule too" "$RC:$(grep -c 'agent-flow:run' <<<"$OUT")" "0:1"
echo '{broken' >"$TMP/proj/.claude/agent-flow.json"
run_in "$TMP/proj"; eq "a malformed config: nothing, exit 0" "$RC:$OUT" "0:"

echo "[hooks.json]"
J="$REPO_SRC/hooks/hooks.json"
eq "runs at startup, clear, and compact" "$(jq -r '.hooks.SessionStart[0].matcher' "$J")" "startup|clear|compact"
c=$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$J")
eq "its command runs as Claude Code would run it" "$(cd "$TMP/plain" && CLAUDE_PLUGIN_ROOT="$REPO_SRC" sh -c "$c"; echo $?)" 0
finish
