#!/usr/bin/env bash
# post-merge.test.sh: bin/hook (stubbed docker) and bin/post-merge (real local git, stubbed glab,
# fake qa-panel). Run: bash tests/post-merge.test.sh
set -uo pipefail
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SUITE_DIR/lib.sh"
stub_init
BIN="$REPO_SRC/bin"

echo "hook tests"
echo "[docker-alive]"
fx ver <<<'27.3.1'
fx down <<<'Cannot connect to the Docker daemon'
stub_reset; rule "docker info*" ver
out=$(bash "$BIN/hook" --name docker-alive --verb setup); rc=$?
eq "daemon answers: ok" "$rc $(jq -c '[.ok,.detail]' <<<"$out")" '0 [true,"docker 27.3.1"]'
stub_reset; rule "docker info*" down 1
out=$(bash "$BIN/hook" --name docker-alive --verb setup); rc=$?
eq "daemon down: exit 4, blocked docker (never skip tests)" "$rc $(jq -r .blocked <<<"$out")" "4 docker"
stub_reset
eq "teardown is a no-op" "$(bash "$BIN/hook" --name docker-alive --verb teardown | jq -r .ok) $(wc -l <"$STUB_DIR/calls" | tr -d ' ')" "true 0"

echo "[isolated-network]"
fx gone <<<'Error: No such network: t1-iso'
fx pool <<<'Error response from daemon: all predefined address pools have been fully subnetted'
stub_reset; rule "docker network rm t1-iso" gone 1; rule "docker network create t1-iso" -
out=$(bash "$BIN/hook" --name isolated-network --verb setup --net t1-iso); rc=$?
eq "setup: an absent old network is fine, then created" "$rc $(jq -r .ok <<<"$out")" "0 true"
eq "removes only its own network, never prunes" "$(grep -c 'docker network rm t1-iso' "$STUB_DIR/calls") $(grep -c prune "$STUB_DIR/calls")" "1 0"
stub_reset; rule "docker network rm t1-iso" -; rule "docker network create t1-iso" pool 1
out=$(bash "$BIN/hook" --name isolated-network --verb setup --net t1-iso); rc=$?
eq "address pool exhausted: exit 4, blocked docker-networks" "$rc $(jq -r .blocked <<<"$out")" "4 docker-networks"
eq "... and still no prune" "$(grep -c prune "$STUB_DIR/calls")" 0
stub_reset; rule "docker network rm t1-iso" -
out=$(bash "$BIN/hook" --name isolated-network --verb teardown --net t1-iso); rc=$?
eq "teardown removes, creates nothing" "$rc $(grep -c create "$STUB_DIR/calls")" "0 0"
eq "a network name that is not a plain name is refused" "$(bash "$BIN/hook" --name isolated-network --verb setup --net 'a b;rm' | jq -r .error | grep -c 'needs --net')" 1
no_unmatched "hook"

echo
echo "post-merge tests"
# fake qa-panel cleanup that records its call
QAP="$TMP/qap"; mkdir -p "$QAP/lib"; : >"$QAP/lib/preflight.sh"
printf 'echo "cleanup $*" >>"%s/qa.log"; echo %s\n' "$TMP" "'{\"removed\":[1,2],\"kept\":[]}'" >"$QAP/lib/qa-cleanup.sh"
export AF_QA_PANEL_DIR="$QAP"

# workspace with submodule apps/api; branchconfig topology; api declared on "rel"
BARE="$TMP/api.git"; git init -q --bare "$BARE"
SRC="$TMP/apisrc"; mkrepo "$SRC"; git -C "$SRC" commit -q --allow-empty -m init
git -C "$SRC" push -q "$BARE" main main:rel
P="$TMP/ws"; mkrepo "$P"
git -C "$P" -c protocol.file.allow=always submodule add -q "$BARE" apps/api >/dev/null 2>&1
API="$P/apps/api"; APIC=$(cd "$API" && pwd -P)
git -C "$API" config remote.origin.url https://gl.example/grp/api.git
git -C "$API" config "url.$BARE.insteadOf" https://gl.example/grp/api.git
git -C "$API" config user.email t@t.t; git -C "$API" config user.name t
cat >"$P/.claude/agent-flow.json" <<'EOF'
{ "version": 1, "forge": "gitlab", "branches": { "topology": "branchconfig", "protected": ["main", "rel"] },
  "targets": { "api": { "path": "apps/api" } } }
EOF
cat >"$P/.branchconfig.yaml" <<'EOF'
submodule_branches:
  apps/api:
    base_branch: main
  apps/other:
    branch: wrong
EOF
mkmerged() { # $1 source branch, $2 head sha -> fixture mr-$1.json
  printf '{"iid":7,"state":"merged","source_branch":"%s","target_branch":"main","sha":"%s","merge_commit_sha":"m1","web_url":"u"}' "$1" "$2" | fx "mr-${1//\//-}.json"
}
pm() { bash "$BIN/post-merge" --root "$P" --target api --cr 7 "$@"; }

echo "[branchconfig parse]"
git -C "$API" switch -q -c feat/a; git -C "$API" commit -q --allow-empty -m a; git -C "$API" push -q origin feat/a
mkmerged feat/a "$(git -C "$API" rev-parse HEAD)"
stub_reset; rule "glab api *merge_requests/7" mr-feat-a.json
out=$(pm)
eq "an entry with no branch: does not borrow the next entry's" "$(jq -r .error <<<"$out")" "no branch for apps/api in .branchconfig.yaml"
printf 'submodule_branches:\n  apps/api:\n    branch: rel  # declared\n  apps/other:\n    branch: wrong\n' >"$P/.branchconfig.yaml"

echo "[the full tidy-up]"
WT="$TMP/wt-a"; git -C "$API" worktree add -q "$WT" -b wt-scratch 2>/dev/null
PL="$TMP/progress.log"; echo x >"$PL"; : >"$TMP/qa.log"
stub_reset; rule "glab api *merge_requests/7" mr-feat-a.json
rule "docker network rm t7-iso" -
out=$(pm --worktree "$WT" --net t7-iso --progress-log "$PL"); rc=$?
eq "exit 0" "$rc" 0
eq "linked worktree removed through its own repo" "$(jq -r .worktree <<<"$out") $([ -d "$WT" ] && echo present || echo gone)" "removed gone"
eq "shared checkout back on its declared branch (from .branchconfig.yaml)" "$(jq -r .checkout <<<"$out" | cut -d@ -f1) $(git -C "$API" rev-parse --abbrev-ref HEAD)" "reset:rel rel"
eq "merged branch deleted locally and on origin" "$(jq -c '[.local_branch,.remote_branch]' <<<"$out") $(git -C "$BARE" show-ref -q --verify refs/heads/feat/a && echo remote-still-there || echo remote-gone)" '["deleted","deleted"] remote-gone'
eq "QA tool swept the shared checkout" "$(cat "$TMP/qa.log") $(jq -r .qa_cleanup.removed <<<"$out")" "cleanup --sweep --checkout $APIC 2"
eq "network and progress log removed" "$(jq -c '[.network,.progress_log]' <<<"$out") $([ -f "$PL" ] && echo present || echo gone)" '["removed","removed"] gone'
no_unmatched "post-merge"

echo "[what it leaves alone]"
git -C "$API" switch -q -c feat/b; git -C "$API" commit -q --allow-empty -m b; git -C "$API" push -q origin feat/b
mkmerged feat/b "$(git -C "$API" rev-parse HEAD)"; git -C "$API" switch -q -c other-round
WT="$TMP/wt-b"; git -C "$API" worktree add -q "$WT" -b wt-b 2>/dev/null; echo dirt >"$WT/dirt"
stub_reset; rule "glab api *merge_requests/7" mr-feat-b.json
out=$(pm --worktree "$WT")
eq "a dirty worktree is kept" "$(jq -r .worktree <<<"$out") $([ -d "$WT" ] && echo present)" "dirty-kept present"
eq "a shared checkout another round holds is left where it is" "$(jq -r .checkout <<<"$out" | cut -d@ -f1)" "left:other-round"
out=$(pm --worktree "$API")
eq "the shared checkout is never removed" "$(jq -r .worktree <<<"$out") $([ -d "$API" ] && echo present)" "refused-shared-checkout present"
out=$(pm --worktree "$P")
eq "nor the project root" "$(jq -r .worktree <<<"$out")" "refused-shared-checkout"

echo "[standalone clones]"
C="$TMP/clone"; git clone -q "$BARE" "$C"; git -C "$C" config user.email t@t.t; git -C "$C" config user.name t
out=$(pm --worktree "$C")
eq "a clone is kept without --remove-clone" "$(jq -r .worktree <<<"$out")" "clone-kept"
git -C "$C" switch -q -c local-only; git -C "$C" commit -q --allow-empty -m unpushed
out=$(pm --worktree "$C" --remove-clone)
eq "a clone with unpushed work is kept even with --remove-clone" "$(jq -r .worktree <<<"$out") $([ -d "$C" ] && echo present)" "clone-kept-unpushed present"
git -C "$C" switch -q main; git -C "$C" branch -q -D local-only
out=$(pm --worktree "$C" --remove-clone)
eq "a clean, fully pushed clone is removed with --remove-clone" "$(jq -r .worktree <<<"$out") $([ -d "$C" ] && echo present || echo gone)" "clone-removed gone"

echo "[branches past the merged head survive]"
git -C "$API" switch -q rel
git -C "$API" switch -q -c feat/c; git -C "$API" commit -q --allow-empty -m c; git -C "$API" push -q origin feat/c
mkmerged feat/c "$(git -C "$API" rev-parse HEAD)"
git -C "$API" commit -q --allow-empty -m follow-up; ahead=$(git -C "$API" rev-parse HEAD)   # local, unpushed
O="$TMP/other"; git clone -q -b feat/c "$BARE" "$O"; git -C "$O" -c user.email=t@t.t -c user.name=t commit -q --allow-empty -m late
git -C "$O" push -q origin feat/c; late=$(git -C "$O" rev-parse HEAD)                       # pushed after the merge
git -C "$API" switch -q rel
stub_reset; rule "glab api *merge_requests/7" mr-feat-c.json
out=$(pm)
eq "a local branch ahead of the merged head is kept" "$(jq -r .local_branch <<<"$out") $(git -C "$API" rev-parse feat/c)" "kept-ahead $ahead"
eq "a remote branch that moved after the merge is kept" "$(jq -r .remote_branch <<<"$out") $(git -C "$BARE" rev-parse refs/heads/feat/c)" "kept-moved-or-refused $late"

echo "[github]"
echo '{ "forge": "github" }' >"$P/.claude/agent-flow.local.json"
git -C "$API" switch -q -c feat/d; git -C "$API" commit -q --allow-empty -m d; git -C "$API" push -q origin feat/d
d=$(git -C "$API" rev-parse HEAD)
printf '{"number":7,"state":"closed","merged_at":"2026-01-01T00:00:00Z","head":{"ref":"feat/d","sha":"%s"},"base":{"ref":"main"},"merge_commit_sha":"m2","html_url":"u"}' "$d" | fx pr-d.json
stub_reset; rule "gh api --hostname gl.example repos/grp/api/pulls/7" pr-d.json
out=$(pm); rc=$?
eq "a merged PR (merged_at) is tidied the same way" "$rc $(jq -c '[.merge_commit,.local_branch,.remote_branch]' <<<"$out") $(jq -r .checkout <<<"$out" | cut -d@ -f1)" '0 ["m2","deleted","deleted"] reset:rel'
no_unmatched "github post-merge"
rm "$P/.claude/agent-flow.local.json"

echo "[refusals]"
printf '{"iid":7,"state":"opened","source_branch":"feat/c","target_branch":"main","sha":"s","merge_commit_sha":null,"web_url":"u"}' | fx open.json
stub_reset; rule "glab api *merge_requests/7" open.json
eq "an unmerged CR: refused" "$(pm | jq -r .error)" "CR #7 is not merged"
mkmerged rel "x"; stub_reset; rule "glab api *merge_requests/7" mr-rel.json
eq "a protected source branch: refused" "$(pm | jq -r .error)" "source branch rel is protected; not deleting anything"
eq "... and the protected branch survives" "$(git -C "$BARE" show-ref -q --verify refs/heads/rel && echo kept)" kept

finish
