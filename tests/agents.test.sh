#!/usr/bin/env bash
# agents.test.sh: the agents and the plugin hold no project's facts, and what the agents point at exists.
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; . "$SUITE_DIR/lib.sh"
[ -n "$REPO_SRC" ] && cd "$REPO_SRC" || { echo "no repo root" >&2; exit 2; }
AG=(agents/ticket-implementer.md agents/epic-planner.md)

echo "[no project's facts]"
# The maintainer's own project names, one regex per line, in a file that is never in the repo.
NAMES=${AGENT_FLOW_PRIVATE_NAMES:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/agent-flow.private-names}
if [ -s "$NAMES" ]; then
  hits=$(grep -rniE -f "$NAMES" --exclude-dir=.git . 2>&1)
  eq "nothing in the repo matches the private names" "$hits" ""
else echo "  skip the private names check: no $NAMES"; fi
# The agents, stricter: no target names, schema files, branch names, or tracker tool names.
hits=$(grep -n -E '_patches|fixVersion|glab|gh pr|mcp__jira|jira_get|Sources/' "${AG[@]}")
eq "the agents name no target, branch, schema file, or forge/tracker CLI" "$hits" ""

echo "[what the agents point at exists]"
missing=""
for p in $(grep -h -o -E '<Flow>/(bin|lib|docs)/[A-Za-z0-9_.-]+' "${AG[@]}" docs/AGENTS.md | sort -u); do
  [ -e "${p#<Flow>/}" ] || missing="$missing ${p#<Flow>/}"
done
eq "every <Flow>/... path is in the plugin" "$missing" ""
eq "... and the agents use each flow command they need" \
  "$(for c in bin/issue bin/cr-create bin/hook lib/config.sh; do grep -q "<Flow>/$c" agents/ticket-implementer.md || echo "$c"; done)" ""

S=schema/agent-flow.schema.json
eq "the config keys the agents read are in the schema" "$(
  for k in notes worktrees branches tracker; do jq -e --arg k "$k" '.properties | has($k)' $S >/dev/null || echo "$k"; done
  for k in path notes gated_paths never_edit router_value test; do jq -e --arg k "$k" '.properties.targets.additionalProperties.properties | has($k)' $S >/dev/null || echo "targets.$k"; done
  for k in narrow exit_status_reliable pre; do jq -e --arg k "$k" '.properties.targets.additionalProperties.properties.test.properties | has($k)' $S >/dev/null || echo "test.$k"; done)" ""
eq "the hooks the agents name are ones bin/hook knows" \
  "$(for h in docker-alive isolated-network; do grep -q "^  $h)" bin/hook || echo "$h"; done)" ""

echo "[frontmatter]"
for f in "${AG[@]}"; do
  n=$(basename "$f" .md)
  eq "$n: name matches the file" "$(awk '/^name:/{print $2; exit}' "$f")" "$n"
  eq "$n: has a description" "$(grep -c -E '^description: .+' "$f")" 1
  eq "$n: no tools list, so it inherits the session's tools" "$(grep -c '^tools:' "$f")" 0
  for t in Agent Workflow; do
    eq "$n: cannot use $t" "$(grep '^disallowedTools:' "$f" | grep -c -w "$t")" 1
  done
done
for t in Edit NotebookEdit; do
  eq "epic-planner: cannot use $t" "$(grep '^disallowedTools:' "${AG[1]}" | grep -c -w "$t")" 1
done

echo "[no setup's tools]"
# The user's own rules say which navigation and context tools to use.
hits=$(grep -rniE 'codebase-memory|\bcmm\b|context[-_ ]?mode|ctx_|intent=|get_architecture|search_graph|get_code_snippet|trace_path|search_code|query_graph|list_projects|index_repository' agents skills)
eq "the agents and skills name no code navigation or context tool" "$hits" ""

echo "[skills]"
SK=$(find skills -name '*.md' | sort)
eq "skills exist" "$(echo "$SK" | grep -c SKILL.md)" 3
hits=$(grep -n -E '_patches|mcp__jira|Sources/' $SK)
eq "the skills name no target, branch, or schema file" "$hits" ""
eq "every agent a skill names is the plugin's own (agent-flow:...): a bare name can hit a project's agent" \
  "$(grep -h -o -E '`(agent-flow:)?(ticket-implementer|epic-planner)`' $SK | grep -v '^`agent-flow:' | sort -u)" ""
eq "... and the run skill names both" "$(grep -o -E '`agent-flow:(ticket-implementer|epic-planner)`' skills/run/SKILL.md | sort -u | wc -l | tr -d ' ')" 2
# Each `script --flag` a skill mentions (in backticks or a code block) is in that script's usage header.
bad=$(perl -ne '
  BEGIN { opendir D, "bin"; %b = map { $_ => 1 } grep { !/^\./ } readdir D }
  $fence = !$fence, next if /^```/;
  for my $s ($fence ? ($_) : /`([^`]+)`/g) {
    next unless $s =~ m{(?:^|bin/|\s)([a-z][a-z-]*)"?(?=\s|$)} && $b{$1};
    my $n = $1; print "$ARGV: $n $_\n" for $s =~ /(--[a-z][a-z-]*)/g;
  }' $SK | sort -u | while read -r f n fl; do
    awk 'NR>1 && /^#/{print; next} NR>1{exit}' "bin/$n" | grep -q -- "$fl" || echo "$f $n $fl"; done)
eq "every bin/<script> --flag a skill uses is in that script's usage" "$bad" ""
eq "... and every \${CLAUDE_PLUGIN_ROOT}/ path exists" "$(grep -h -o -E '\$\{CLAUDE_PLUGIN_ROOT\}/[A-Za-z0-9_./-]+' $SK | sort -u |
  while read -r p; do [ -e "${p#\$\{CLAUDE_PLUGIN_ROOT\}/}" ] || echo "$p"; done)" ""
for f in $SK; do case $f in */SKILL.md)
  n=$(basename "$(dirname "$f")")
  eq "$n: name matches the directory" "$(awk '/^name:/{print $2; exit}' "$f")" "$n"
  eq "$n: has a description" "$(grep -c -E '^description: .+' "$f")" 1 ;; esac; done
eq "only init is user-only: Claude must be able to see and start run" "$(grep -l 'disable-model-invocation: true' $SK)" skills/init/SKILL.md
ledger='| key | state | CR | head | round | last verdict | next action |'
eq "the planner's ledger has the coordinator's columns" "$(grep -l -F "$ledger" agents/epic-planner.md skills/run/SKILL.md | wc -l | tr -d ' ')" 2

finish
