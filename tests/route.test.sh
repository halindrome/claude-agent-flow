#!/usr/bin/env bash
# route.test.sh: bin/route sends a ticket to this project or to a `projects` entry.
#   Run: bash tests/route.test.sh
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SUITE_DIR/lib.sh"
R="$REPO_SRC/bin/route"

proj() { # DIR TARGETS_JSON
  mkrepo "$1"
  jq -n --argjson t "$2" '{version:1, forge:"gitlab", targets:$t}' >"$1/.claude/agent-flow.json"
}
proj "$TMP/ws"    '{"api":{"path":"apps/api","router_value":"(RA) API"},"web":{"path":"apps/web","router_value":"(W) Web"}}'
proj "$TMP/ws2"   '{"api":{"path":"apps/api","router_value":"(RA) API"}}'
proj "$TMP/gw"    '{"gw":{"path":".","router_value":"(GW) Gateway"}}'
proj "$TMP/build" '{"build":{"path":".","router_value":"(GW) Gateway"}}'
proj "$TMP/tool"  '{"tool":{"path":"."}}'
mkdir -p "$TMP/noconf"
jq -n --arg t "$TMP" '{version:1, projects:{ws:"\($t)/ws", ws2:"\($t)/ws2", gw:"\($t)/gw", tool:"\($t)/tool", gone:"\($t)/noconf"}}' >"$AGENT_FLOW_USER_CONFIG"

echo "route tests"
r() { bash "$R" --root "$TMP/ws" --target "$1"; }
eq "a local target name stays here" "$(r web | jq -c .)" "{\"project\":null,\"root\":\"$(cd "$TMP/ws" && pwd)\",\"target\":\"web\"}"
eq "a raw router value of a local target stays here, though ws2 has it too" "$(r '(RA) API' | jq -r '.project, .target' | tr '\n' ' ')" "null api "
out=$(r '(GW) Gateway'); rc=$?
eq "a router value only another project has goes there" "$rc $(jq -r '.project, .target' <<<"$out" | tr '\n' ' ')" "0 gw gw "
eq "... with that project's root" "$(jq -r .root <<<"$out")" "$(cd "$TMP/gw" && pwd)"
eq "a target name of another project matches too" "$(r tool | jq -r .project)" "tool"
out=$(r nothing); rc=$?
eq "no match: exit 2, empty candidates" "$rc $(jq -c .candidates <<<"$out")" "2 []"
jq '.projects.build = "'"$TMP"'/build"' "$AGENT_FLOW_USER_CONFIG" >"$TMP/u" && mv "$TMP/u" "$AGENT_FLOW_USER_CONFIG"
out=$(r '(GW) Gateway'); rc=$?
eq "two projects match: exit 2, both listed, none picked" "$rc $(jq -r '[.candidates[].project] | sort | join(",")' <<<"$out")" "2 build,gw"
eq "no --target: usage error" "$(bash "$R" --root "$TMP/ws" | jq -r .error)" "usage: route [--root DIR] --target VALUE"
finish
