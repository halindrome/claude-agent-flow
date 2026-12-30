#!/usr/bin/env bash
# qa-panel adapter: maps the flow's QA operations onto qa-panel's scripts. This file is the ONLY
# place that knows qa-panel's files (lib/preflight.sh, lib/gate-approve.sh, lib/forge.sh,
# lib/qa-cleanup.sh) and its preflight.json fields.
#
# Where qa-panel lives, the copy Claude Code itself loads: $AF_QA_PANEL_DIR, else config qa.dir,
# else the qa-panel@<marketplace> install under ${CLAUDE_CONFIG_DIR:-~/.claude}/plugins. A
# *directory* marketplace is loaded from its own folder (known_marketplaces.json installLocation,
# plus the plugin's source path in its marketplace.json); the installPath copy made at install time
# is never refreshed for one, so it is used only for git/github sources. A needed file that is not
# there is an error, never a skipped step (cleanup excepted: it reports "skipped").

_qap_dir() {
  local d="${AF_QA_PANEL_DIR:-}" pd key loc rel
  [ -n "$d" ] || d=$(af_get qa.dir 2>/dev/null) || d=""
  if [ -z "$d" ]; then
    pd="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins"
    key=$(jq -r '[.plugins | keys[] | select(startswith("qa-panel@"))][0] // empty' "$pd/installed_plugins.json" 2>/dev/null)
    if [ -n "$key" ]; then
      loc=$(jq -r --arg m "${key#qa-panel@}" '.[$m] | select(.source.source == "directory") | .installLocation // .source.path // empty' "$pd/known_marketplaces.json" 2>/dev/null)
      if [ -n "$loc" ]; then
        rel=$(jq -r '[.plugins[] | select(.name == "qa-panel") | .source | strings][0] // "./"' "$loc/.claude-plugin/marketplace.json" 2>/dev/null) || rel=./
        d="$loc/${rel#./}"; d=${d%/}
      else
        d=$(jq -r --arg k "$key" '.plugins[$k][0].installPath // empty' "$pd/installed_plugins.json")
      fi
    fi
  fi
  d=${d/#\~/$HOME}
  [ -n "$d" ] && [ -f "$d/lib/preflight.sh" ] || af_die "qa-panel not found: set qa.dir in agent-flow config or install the qa-panel plugin"
  printf '%s\n' "$d"
}
_qap_need() { [ -f "$QAP/lib/$1" ] || af_die "qa-panel at $QAP has no lib/$1 (too old?)"; }
_qap_version() { jq -r '.version // "0"' "$1/.claude-plugin/plugin.json" 2>/dev/null || echo 0; }
_ver_ge() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | head -n 1)" = "$2" ]; }   # $1 >= $2
QAP_WORKTREE_MIN=0.6.0   # first qa-panel with targets.<t>.worktree (and qa-cleanup.sh, ci-wait.sh)

# qa-panel's own config layers, deep-merged: its defaults, <its config dir>/config.json,
# <root>/.claude/skills/qa-cycle/config.json.
_qap_cfg() {
  local d=$1 cd ls=() f
  cd=$( . "$d/lib/config-dir.sh" 2>/dev/null; printf %s "${QA_CONFIG_DIR:-$HOME/.config/qa-panel}")
  for f in "$d/config/defaults.json" "$cd/config.json" "$AF_ROOT/.claude/skills/qa-cycle/config.json"; do [ -f "$f" ] && ls+=("$f"); done
  [ ${#ls[@]} -gt 0 ] || { echo '{}'; return 0; }   # jq with no files would read stdin
  jq -s 'reduce .[] as $l ({}; . * $l)' "${ls[@]}" 2>/dev/null || echo '{}'
}

# worktree path(s) of repo $1 that have branch $2 checked out
_wt_holding() { git -C "$1" worktree list --porcelain | awk -v b="branch refs/heads/$2" '/^worktree /{p=substr($0,10)} $0==b{print p}'; }

# The round's tree, from a scratch dir: preflight.json's target_path, against the root the round ran from.
_qap_tree() {
  local q=$1 tp root
  [ -f "$q/preflight.json" ] || af_die "no preflight.json in $q"
  tp=$(jq -r '.target_abs // .target_path // empty' "$q/preflight.json")
  root=$(cat "$q/flow-root" 2>/dev/null) || root=$AF_ROOT
  case $tp in /*) printf '%s\n' "$tp" ;; "") printf '%s\n' "$root" ;; *) printf '%s\n' "$root/$tp" ;; esac
}

_qap_token_ok() { jq -e '.qa_token_ok == true' "$1/preflight.json" >/dev/null 2>&1; }

# QA token: env named by preflight.json first, then its file. Printed for capture, never logged.
# Nothing unless preflight verified it: an unverified token must not be sent anywhere.
_qap_token() {
  local q=$1 e f t=""
  _qap_token_ok "$q" || return 0
  e=$(jq -r '.qa_token_env // empty' "$q/preflight.json"); f=$(jq -r '.qa_token_file // empty' "$q/preflight.json")
  [ -n "$e" ] && t=$(printenv "$e" 2>/dev/null || true)
  [ -n "$t" ] || { [ -n "$f" ] && t=$(tr -d '[:space:]' <"${f/#\~/$HOME}" 2>/dev/null); }
  printf %s "$t"
}

af_qa_start() {
  QAP=$(_qap_dir) || af_fail "$QAP"; _qap_need preflight.sh
  local D cr src qt root stale="" h out err rc q head co tree wt=false v
  if [ -n "$QA_CHECKOUT" ]; then D=$(af_target_dir "$QA_CHECKOUT") || af_fail "$D"
  else D=$(af_target_dir "$QA_TARGET") || af_fail "$D"; fi
  cr=$(af_forge_cr_get "$D" "$QA_CR") || af_die "CR #$QA_CR fetch failed"
  src=$(jq -r .source_branch <<<"$cr")
  git -C "$D" fetch -q origin "$src" 2>/dev/null
  # A local copy of the CR branch that has DIVERGED from the remote (force-pushed or squashed)
  # makes preflight stop. Back it up under refs/stale/, detach whoever holds it, then delete it.
  # A local branch that is merely ahead holds unpushed work: kept.
  if git -C "$D" show-ref -q --verify "refs/heads/$src" &&
     ! git -C "$D" merge-base --is-ancestor "refs/heads/$src" "origin/$src" 2>/dev/null &&
     ! git -C "$D" merge-base --is-ancestor "origin/$src" "refs/heads/$src" 2>/dev/null; then
    stale=$(git -C "$D" rev-parse "refs/heads/$src")
    git -C "$D" update-ref "refs/stale/$src" "$stale" || af_die "could not back up $src; not deleting it"
    for h in $(_wt_holding "$D" "$src"); do git -C "$h" switch -q --detach || af_die "$h holds $src and could not detach"; done
    git -C "$D" branch -q -D "$src"
  fi
  # A target the QA tool knows by name runs from the superproject with that name; a single repo
  # (qa_target "" or an absolute checkout) runs from its own root with no name.
  qt=""; case $QA_TARGET in /*) ;; *) qt=$(af_get "targets.$QA_TARGET.qa_target" 2>/dev/null) || qt="" ;; esac
  if [ -n "$qt" ]; then
    root=$(git -C "$D" rev-parse --show-superproject-working-tree 2>/dev/null)
    [ -n "$root" ] || af_die "target $QA_TARGET has qa_target '$qt' but $D is not inside a superproject. Run qa start without --checkout: QA runs from the project's own checkout of the target (qa-panel's worktree mode reviews in a tree of its own), never from an implementer's worktree"
    # worktree mode keeps the shared checkout where it is; an older qa-panel ignores the flag and
    # checks the CR branch out there instead, so refuse before preflight touches anything
    wt=$(_qap_cfg "$QAP" | jq -r --arg t "$qt" '.targets[$t].worktree // false')
    if [ "$wt" = true ]; then
      v=$(_qap_version "$QAP")
      _ver_ge "$v" "$QAP_WORKTREE_MIN" || af_die "qa-panel target $qt sets worktree: true, but qa-panel $v at $QAP is older than $QAP_WORKTREE_MIN and would check the CR branch out in the shared checkout. Nothing ran. Point AF_QA_PANEL_DIR or qa.dir at a newer qa-panel"
    fi
  else root=$D; fi
  out=$(mktemp); err=$(mktemp)
  ( cd "$root" && bash "$QAP/lib/preflight.sh" "$QA_CR" ${qt:+"$qt"} >"$out" 2>"$err" ); rc=$?
  if [ ! -s "$out" ]; then
    jq -nc --argjson rc "$rc" --arg e "$(head -c 400 "$err")" '{outcome:"error", rc:$rc, error:$e}'; rm -f "$out" "$err"; return 0
  fi
  if [ "$wt" = true ] && [ "$(jq -r '.target_worktree // false' "$out")" != true ]; then
    jq -nc --arg q "$(jq -r '.qa_scratch // ""' "$out")" '{outcome:"error", rc:1, qa_scratch:$q, error:"worktree: true is set but preflight did not review in a worktree (no target_worktree): the shared checkout may have been switched to the CR branch. Check it before going on"}'
    rm -f "$out" "$err"; return 0
  fi
  q=$(jq -r '.qa_scratch // empty' "$out"); [ -n "$q" ] && [ -d "$q" ] && { printf '%s\n' "$root" >"$q/flow-root"; printf '%s\n' "$QA_TICKET" >"$q/flow-ticket"; }
  head=$(af_forge_cr_get "$D" "$QA_CR" | jq -r .head_sha)
  tree=$(jq -r '.target_abs // empty' "$out"); [ -n "$tree" ] || tree=$D
  co=$(git -C "$tree" rev-parse HEAD 2>/dev/null || echo "")
  jq -c --argjson rc "$rc" --arg head "$head" --arg co "$co" --arg stale "$stale" --arg t "$QA_TICKET" '
    {outcome:(if $rc==0 then "ok" elif $rc==3 then "ask" elif $rc==4 or $rc==5 then "stop" else "error" end),
     rc:$rc, round, head:$head, head_matches_checkout:($head==$co),
     branch_moved:(.sync.pushed // false), sync_head:(.sync.head_sha // null), sync_reason:.sync.reason,
     review_mode, approval_eligible, effective_min_clean_round:(.effective_min_clean_round // null),
     tree:(.target_abs // null), qa_scratch, brief:.manager_brief_path,
     tiny:.diff_scope.is_tiny, lines:.diff_scope.total_changed, pipeline_status,
     schema:.schema.detected, sast:.sast.gate_state, warnings,
     candidates:.contract.candidate_tickets,
     ticket:(if $t=="" then null else $t end),
     ticket_is_candidate:(if $t=="" then null else ([.contract.candidate_tickets[]? | tostring | ascii_upcase] | index($t|ascii_upcase) != null) end),
     deleted_stale_local:(if $stale=="" then null else $stale end)}' "$out"
  rm -f "$out" "$err"
}

af_qa_post_note() {
  QAP=$(_qap_dir) || af_fail "$QAP"; _qap_need forge.sh
  local q=$QA_SCRATCH n=$QA_NOTE s tok id=false ok=false tree proj exp url au first=1
  [ -f "$n" ] || af_die "note not found: $n"
  [ -z "$QA_FIXES" ] || [ -f "$QA_FIXES" ] || af_die "fixes file not found: $QA_FIXES"
  for s in ${QA_SHAS[@]+"${QA_SHAS[@]}"}; do
    printf %s "$s" | grep -Eq '^[0-9a-f]{40}$' || af_die "fix commit must be a full 40-char sha: $s"
  done
  # every check runs before the note is touched, so a failed run can simply be retried
  # no verified identity: an empty token posts as the user, and qa-panel labels the note as automated
  tok=$(_qap_token "$q")
  if _qap_token_ok "$q"; then
    id=true; [ -n "$tok" ] || af_die "QA token did not resolve; not posting as the developer"
  fi
  tree=$(_qap_tree "$q") || af_fail "$tree"
  proj=$(jq -r .project "$q/preflight.json"); exp=$(jq -r .expected_qa_user "$q/preflight.json")
  if [ -n "$QA_FIXES" ] && ! grep -q '^### Fixes applied this round' "$n"; then { printf '\n'; cat "$QA_FIXES"; } >>"$n"; fi
  for s in ${QA_SHAS[@]+"${QA_SHAS[@]}"}; do
    grep -q "^QA-Fix-Commit: $s\$" "$n" && continue
    [ $first = 1 ] && { printf '\n' >>"$n"; first=0; }
    printf 'QA-Fix-Commit: %s\n' "$s" >>"$n"
  done
  # qa-panel formats and posts its own note; its sourced functions stay inside this subshell
  url=$( . "$QAP/lib/forge.sh" && forge_init "$(git -C "$tree" config --get remote.origin.url)" "$QAP/lib" >/dev/null &&
         forge_post_note "$proj" "$QA_CR" "$n" "$tok" ) || af_die "post failed"
  url=$(printf '%s\n' "$url" | grep -Eo 'https?://[^ ]+' | tail -n 1)
  au=$(af_forge_comment_author "$tree" "$QA_CR" "$url") || au=""
  if [ "$id" = true ]; then [ "$au" = "$exp" ] && ok=true; else [ -n "$au" ] && ok=true; fi
  jq -nc --arg u "$url" --arg a "$au" --argjson i "$id" --argjson o "$ok" '{posted:true, url:$u, author:$a, qa_identity:$i, ok:$o}'
  [ $ok = true ] || exit 1
}

af_qa_gate() {
  QAP=$(_qap_dir) || af_fail "$QAP"; _qap_need gate-approve.sh
  local q=$QA_SCRATCH tree cr tgt cur g dec sha fails tok ab m exp
  [ -n "$QA_RB" ] || af_die "--round-blocking <true|false> is required"
  [ "$QA_MERGE" = 1 ] && [ "$QA_APPROVE" = 0 ] && af_die "--merge requires --approve"
  tree=$(_qap_tree "$q") || af_fail "$tree"
  cr=$(af_forge_cr_get "$tree" "$QA_CR") || af_die "CR #$QA_CR fetch failed"
  tgt=$(jq -r .target_branch <<<"$cr"); cur=$(jq -r .head_sha <<<"$cr")
  # the merge permission is decided from config before anything is approved
  if [ "$QA_MERGE" = 1 ] && ! af_may_merge "$tgt"; then
    af_die "the flow may not merge into $tgt (autonomy.may_merge_into / branches.protected): a person merges it. Nothing was approved."
  fi
  if [ "$QA_MERGE" = 1 ]; then
    [ -n "$QA_TICKET" ] || QA_TICKET=$(cat "$q/flow-ticket" 2>/dev/null)
    af_qa_user_hold "$QA_TICKET"
  fi
  g=$(cd "$tree" && bash "$QAP/lib/gate-approve.sh" "$q" --round-blocking "$QA_RB" ${QA_GATE_ARGS[@]+"${QA_GATE_ARGS[@]}"})
  if jq -e 'type == "object"' >/dev/null 2>&1 <<<"$g"; then
    dec=$(jq -r '.decision // "refuse"' <<<"$g"); sha=$(jq -r '.ci.head_sha // ""' <<<"$g")
    fails=$(jq -c '[.reasons[]? | select(.state!="pass")]' <<<"$g")
  else dec=refuse sha="" fails='[{"check":"gate","state":"no or unparseable output"}]'; fi
  out() { jq -nc --arg d "$dec" --argjson f "$fails" --arg s "$sha" --arg t "$tgt" --argjson a "${1:-[]}" \
            --argjson m "${2:-false}" --arg mc "${3:-}" '{decision:$d, fails:$f, sha:$s, target:$t, approved_by:$a, merged:$m, merge_commit:$mc}'; }
  failed() { out "$1" | jq -c --arg e "$2" '. + {error:$e}'; exit 2; }   # one line, result + error
  [ "$dec" = approve ] || { out; exit 1; }
  [ "$QA_APPROVE" = 1 ] || { out; exit 0; }
  [ "$cur" = "$sha" ] || failed '[]' "head moved after the gate ($sha -> $cur); start the round again"
  exp=$(jq -r .expected_qa_user "$q/preflight.json")
  tok=$(_qap_token "$q"); [ -n "$tok" ] || failed '[]' "QA token did not resolve; not approving as anyone else"
  af_forge_approve "$tree" "$QA_CR" "$sha" "$tok" || failed '[]' "approve call failed"
  ab=$(af_forge_approvers "$tree" "$QA_CR" "$sha") || ab='[]'
  jq -e --arg e "$exp" 'index($e) != null' <<<"$ab" >/dev/null || failed "$ab" "approval did not land as the QA agent ($exp)"
  [ "$QA_MERGE" = 1 ] || { out "$ab"; exit 0; }
  m=$(af_forge_merge "$tree" "$QA_CR" "$sha") || m='{"merged":false}'
  if [ "$(jq -r .merged <<<"$m")" = true ]; then out "$ab" true "$(jq -r .merge_commit <<<"$m")"; exit 0; fi
  failed "$ab" "merge failed"
}

# doctor: the QA tool is found, and every targets.<t>.qa_target names a qa-panel target at the
# same path. Prints a JSON array of {check, status, detail}. qa-panel's own layers: its defaults,
# <its config dir>/config.json, <root>/.claude/skills/qa-cycle/config.json (deep-merged).
af_qa_check() {
  local d v cfg wtok=true; d=$(_qap_dir) || { jq -nc --arg e "$(jq -r .error <<<"$d")" '[{check:"qa", status:"fail", detail:$e}]'; return 0; }
  v=$(_qap_version "$d"); cfg=$(_qap_cfg "$d")
  _ver_ge "$v" "$QAP_WORKTREE_MIN" || wtok=false
  jq -nc --arg d "$d" --arg v "$v" --arg min "$QAP_WORKTREE_MIN" --argjson wtok "$wtok" --argjson qc "$cfg" --argjson tg "$(af_get targets 2>/dev/null || echo '{}')" '
    [{check:"qa", status:"ok", detail:"qa-panel \($v) at \($d)"}]
    + [ $tg | to_entries[] | .key as $t | .value as $v
        | ($qc.targets[$v.qa_target // ""] // null) as $q | ($q.path // null) as $qp
        | if ($v.qa_target // "") == "" then {check:"qa:\($t)", status:"ok", detail:"no qa_target: qa-panel runs in this target'"'"'s own checkout, so it needs no qa-panel target"}
          elif $qp == null then {check:"qa:\($t)", status:"fail", detail:"qa_target \($v.qa_target) is not a target in qa-panel'"'"'s config (.claude/skills/qa-cycle/config.json)"}
          elif ($q.worktree // false) == true and ($wtok | not) then {check:"qa:\($t)", status:"fail", detail:"qa-panel target \($v.qa_target) sets worktree: true, which needs qa-panel >= \($min); the one found is older, and would check CR branches out in the shared checkout"}
          elif ($qp | sub("/+$";"")) != ($v.path | sub("/+$";"")) then {check:"qa:\($t)", status:"warn", detail:"qa-panel target \($v.qa_target) has path \($qp), this target has \($v.path)"}
          else {check:"qa:\($t)", status:"ok", detail:"qa-panel target \($v.qa_target), path \($qp)\(if ($q.worktree // false) then ", worktree mode" else "" end)"} end ]'
}

af_qa_cleanup() {
  QAP=$(_qap_dir) || af_fail "$QAP"
  if [ ! -f "$QAP/lib/qa-cleanup.sh" ]; then
    jq -nc --arg d "$QAP" '{removed:[], kept:[], skipped:("qa-cleanup.sh not in "+$d)}'; return 0
  fi
  local c; c=$(af_timeout 300 bash "$QAP/lib/qa-cleanup.sh" --sweep --checkout "$QA_CHECKOUT" 2>/dev/null) || true
  jq -e . >/dev/null 2>&1 <<<"$c" || c='{"removed":[],"kept":[],"error":"qa-cleanup failed"}'
  printf '%s\n' "$c"
}

# Every reviewer prompt names the round's scratch dir, qa-cycle-<hash of the repo>-<CR>.
# shortcut: matches CR in any repo of the project, fine while their CR numbers don't overlap
af_qa_prompt_regex() { printf 'qa-cycle-[0-9a-f]+-%s(?![0-9])' "$1"; }
