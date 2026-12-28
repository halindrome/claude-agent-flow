#!/usr/bin/env bash
# config.sh: the agent-flow layered config loader.
#
#   config.sh [--root DIR] show              merged config, as JSON
#   config.sh [--root DIR] get KEY.PATH      one value: strings raw, the rest as compact JSON
#   config.sh [--root DIR] validate          checks the merged config; lists every problem
#   config.sh [--root DIR] layers            the files that took part, lowest first
#   config.sh [--root DIR] root              the resolved project root
#
# Layers, lowest first (later wins; objects merge key by key, arrays and scalars are replaced):
#   1. <plugin>/config/defaults.json
#   2. user:    $AGENT_FLOW_USER_CONFIG, else ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/agent-flow.json
#   3. project: <root>/.claude/agent-flow.json      (required)
#   4. local:   <root>/.claude/agent-flow.local.json
#
# Root: --root, else $AGENT_FLOW_ROOT, else the git superproject, else the git toplevel of the cwd.
# Pass it explicitly from a worktree or a standalone clone: the cwd can name the wrong repo.
#
# KEY.PATH is dot-separated keys (targets.api.test.exit_status_reliable). `get` never
# substitutes a default: a missing key exits 3, and false/null come back as false/null.
#
# Exit: 0 ok, 2 usage, 3 key missing, 4 no project config, 5 malformed or invalid config.
# Bash 3.2 compatible (macOS /bin/bash).
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { local rc=$1; shift; printf 'agent-flow config: %s\n' "$*" >&2; exit "$rc"; }

root=""
while [ $# -gt 0 ]; do
  case "$1" in
    --root) [ $# -ge 2 ] || die 2 "--root needs a directory"; root=$2; shift 2 ;;
    --root=*) root=${1#--root=}; shift ;;
    -h|--help) sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die 2 "unknown option: $1" ;;
    *) break ;;
  esac
done
[ $# -ge 1 ] || die 2 "usage: config.sh [--root DIR] show|get KEY.PATH|validate|layers"
cmd=$1; shift

if [ -z "$root" ]; then root=${AGENT_FLOW_ROOT:-}; fi
if [ -z "$root" ]; then
  root=$(git rev-parse --show-superproject-working-tree 2>/dev/null || true)
  [ -n "$root" ] || root=$(git rev-parse --show-toplevel 2>/dev/null || true)
fi
[ -n "$root" ] || die 4 "no project root: pass --root (not in a git checkout)"
[ -d "$root" ] || die 4 "project root is not a directory: $root"
root=$(cd "$root" && pwd)

user_cfg=${AGENT_FLOW_USER_CONFIG:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/agent-flow.json}
project_cfg="$root/.claude/agent-flow.json"
local_cfg="$root/.claude/agent-flow.local.json"
[ -f "$project_cfg" ] || die 4 "no project config: $project_cfg (run /agent-flow:init)"

layers=("$PLUGIN_DIR/config/defaults.json")
[ -f "$user_cfg" ] && layers+=("$user_cfg")
layers+=("$project_cfg")
[ -f "$local_cfg" ] && layers+=("$local_cfg")

# Every layer must be a JSON object, and any version it sets must be 1. Name the file that fails.
for f in "${layers[@]}"; do
  jq -e 'type == "object"' "$f" >/dev/null 2>&1 || die 5 "not a JSON object: $f"
  v=$(jq -c 'if has("version") then .version else 1 end' "$f")
  [ "$v" = "1" ] || die 5 "unsupported version $v in $f (this loader reads version 1)"
done

merged() { jq -s 'reduce .[] as $l ({}; . * $l)' "${layers[@]}"; }

case "$cmd" in
  layers) printf '%s\n' "${layers[@]}" ;;
  root) printf '%s\n' "$root" ;;
  show) merged ;;
  get)
    [ $# -eq 1 ] && [ -n "$1" ] || die 2 "usage: config.sh get KEY.PATH"
    rc=0
    out=$(merged | jq -r --arg p "$1" '
      reduce ($p | split("."))[] as $k ({ok: true, v: .};
        if .ok and (.v | type) == "object" and (.v | has($k)) then .v = .v[$k] else .ok = false end)
      | if .ok then (if (.v | type) == "string" then .v else (.v | tojson) end)
        else ("" | halt_error(3)) end') || rc=$?
    [ "$rc" -eq 3 ] && die 3 "no such key: $1"
    [ "$rc" -eq 0 ] || die 5 "jq failed reading the config ($rc)"
    printf '%s\n' "$out"
    ;;
  validate)
    allowed=$(jq -c '.properties | keys' "$PLUGIN_DIR/schema/agent-flow.schema.json")
    errs=$(merged | jq -r --argjson allowed "$allowed" '
      def strs: type == "array" and all(.[]; type == "string");
      def posint: type == "number" and . == floor and . >= 1;
      # Wrong-typed sections are reported and then blanked, so the checks below see objects.
      [ "qa","tracker","branches","autonomy","concurrency","projects","targets" ] as $secs
      | [ $secs[] as $s | select(has($s) and (.[$s] | type) != "object") | "\($s) must be an object" ] as $typeerrs
      | (reduce $secs[] as $s (.; if has($s) and (.[$s] | type) != "object" then .[$s] = {} else . end))
      | [ $typeerrs[],
        (keys - $allowed | .[] | "unknown top-level key: \(.)"),
        (if .version != 1 then "version must be 1" else empty end),
        (if has("forge") and (.forge | IN("gitlab","github") | not) then "forge must be gitlab or github" else empty end),
        (if (.tracker.kind // "none") | IN("jira","github","gitlab","forgejo","none") | not then "tracker.kind must be jira, github, gitlab, forgejo, or none" else empty end),
        (if (.branches.topology // "mr-target") | IN("branchconfig","mr-target") | not then "branches.topology must be branchconfig or mr-target" else empty end),
        (if (.branches.protected // []) | strs | not then "branches.protected must be an array of strings" else empty end),
        (if (.autonomy.may_merge_into // []) | strs | not then "autonomy.may_merge_into must be an array of strings" else empty end),
        (if (.concurrency | has("implementers")) and (.concurrency.implementers | posint | not) then "concurrency.implementers must be a positive integer" else empty end),
        ((.concurrency.classes // {}) | to_entries[] | select(.value | posint | not) | "concurrency.classes.\(.key) must be a positive integer"),
        ((.projects // {}) | to_entries[] | select(.value | type != "string") | "projects.\(.key) must be a path string"),
        (if has("notes") and (.notes | type) != "string" then "notes must be a path string" else empty end),
        (if has("plans") and (.plans | type) != "string" then "plans must be a path string" else empty end),
        (if (.targets | type) != "object" then "targets must be an object" else
          (.targets | to_entries[] | .key as $t | .value |
            if type != "object" then "targets.\($t) must be an object" else
              (if (.path | type) != "string" then "targets.\($t).path is required (a string)" else empty end),
              (if has("test") and (.test | type) != "object" then "targets.\($t).test must be an object" else empty end),
              (if (.test | type) == "object" and (.test | has("narrow")) and (.test.narrow | type) != "string" then "targets.\($t).test.narrow must be a string" else empty end),
              (if (.test | type) == "object" and (.test | has("exit_status_reliable")) and (.test.exit_status_reliable | type) != "boolean" then "targets.\($t).test.exit_status_reliable must be true or false" else empty end),
              (if has("gated_paths") and (.gated_paths | strs | not) then "targets.\($t).gated_paths must be an array of strings" else empty end)
            end)
        end)
      ] | .[]')
    if [ -n "$errs" ]; then
      printf '%s\n' "$errs" | sed 's/^/invalid: /' >&2
      die 5 "config invalid (layers: ${layers[*]})"
    fi
    echo "ok: $root"
    ;;
  *) die 2 "unknown command: $cmd" ;;
esac
