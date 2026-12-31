#!/usr/bin/env bash
# common.sh: shared helpers for the agent-flow commands. Source it; don't run it.
#
# Call af_init "$root_arg" first ("" = let config.sh resolve the root). It sets AF_ROOT.
# Every failure goes through af_die: one JSON line {"error": ...} on stdout, exit 2.
# Bash 3.2 compatible. Function names carry the af_ prefix so this can sit next to a QA tool's
# own sourced libraries without clobbering them.

AF_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AF_CONFIG="$AF_LIB/config.sh"

af_die() { jq -nc --arg e "$*" '{error:$e}'; exit 2; }
# af_fail CAPTURED: re-emit an error captured from a $(...) call and exit. Pattern:
#   d=$(af_target_dir "$t") || af_fail "$d"
af_fail() { printf '%s\n' "$1"; exit 2; }

# af_timeout SECONDS CMD...: a hard timeout (macOS has no timeout(1)).
af_timeout() { local s=$1; shift; perl -e 'alarm shift; exec @ARGV' "$s" "$@"; }

# af_ver_ge A B: 0 if dotted version A >= B, compared as numbers (first three fields).
af_ver_ge() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | head -n 1)" = "$2" ]; }

af_init() {
  local r
  if [ -n "${1:-}" ]; then r=$(bash "$AF_CONFIG" --root "$1" root 2>&1) || af_die "$r"
  else r=$(bash "$AF_CONFIG" root 2>&1) || af_die "$r"; fi
  AF_ROOT=$r
}

# af_get KEY.PATH: one config value (config.sh get). Exit 3 from config.sh = missing, passed through.
af_get() { bash "$AF_CONFIG" --root "$AF_ROOT" get "$1" 2>/dev/null; }

# af_get_list KEY.PATH: a string array, one per line; nothing if the key is missing.
af_get_list() { local v; v=$(af_get "$1") || return 0; jq -r '.[]' <<<"$v"; }

# af_target_dir TARGET: absolute checkout dir of a configured target, or an absolute path as given
# (a worktree or a standalone clone). The dir must be its OWN git toplevel: an uninitialised
# submodule resolves to the parent repo, and acting on that is how the wrong MR got picked.
af_target_dir() {
  local t=$1 d top
  case $t in
    /*) d=$t ;;
    *) local p; p=$(af_get "targets.$t.path") || af_die "unknown target: $t (not in targets)"
       case $p in /*) d=$p ;; .) d=$AF_ROOT ;; *) d="$AF_ROOT/$p" ;; esac ;;
  esac
  [ -d "$d" ] || af_die "target dir does not exist: $d"
  d=$(cd "$d" && pwd -P)
  top=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) || af_die "not a git checkout: $d"
  top=$(cd "$top" && pwd -P)
  [ "$top" = "$d" ] || af_die "$d is not its own repo (git toplevel is $top): uninitialised submodule?"
  printf '%s\n' "$d"
}

# af_remote DIR: "<host> <slug>" from the origin remote. Only origin: other remotes can point at
# another project (a stale one made `glab mr create` act on the wrong repo).
af_remote() {
  local u h s
  # the configured url, not `remote get-url` (that expands insteadOf rewrites; the project is the url as written)
  u=$(git -C "$1" config --get remote.origin.url 2>/dev/null) || af_die "no origin remote in $1"
  case $u in
    https://*|http://*) h=${u#*://}; h=${h#*@}; s=${h#*/}; h=${h%%/*} ;;
    ssh://*) h=${u#ssh://}; h=${h#*@}; s=${h#*/}; h=${h%%/*}; h=${h%%:*} ;;
    *@*:*) h=${u#*@}; s=${h#*:}; h=${h%%:*} ;;
    *) af_die "unrecognised origin url: $u" ;;
  esac
  s=${s%.git}; s=${s%/}
  [ -n "$h" ] && [ -n "$s" ] || af_die "unrecognised origin url: $u"
  # A dotless ssh host is a ~/.ssh/config alias (git@work-gitlab:grp/app); the forge CLI is logged
  # in to the real host behind it. ssh -G only reads config; it never connects. A dotted host is
  # kept as written: resolving github.com could yield ssh.github.com (the port-443 setup).
  case $u in http*) ;; *) case $h in *.*) ;; *)
    local r; r=$(ssh -G "$h" 2>/dev/null | awk '$1=="hostname"{print $2; exit}'); [ -z "$r" ] || h=$r ;; esac ;; esac
  case $h in ssh.github.com) h=github.com ;; altssh.gitlab.com) h=gitlab.com ;; esac
  printf '%s %s\n' "$h" "$s"
}

# af_glob_match BRANCH GLOB...: 0 if any glob matches (shell glob; * also matches /).
af_glob_match() {
  local b=$1 g; shift
  for g in "$@"; do
    # shellcheck disable=SC2254
    case $b in $g) return 0 ;; esac
  done
  return 1
}

# af_is_protected BRANCH: branches.protected from config.
af_is_protected() {
  local gl=() g
  while IFS= read -r g; do [ -n "$g" ] && gl+=("$g"); done <<EOF
$(af_get_list branches.protected)
EOF
  [ ${#gl[@]} -gt 0 ] && af_glob_match "$1" "${gl[@]}"
}

# af_may_merge BRANCH: 0 only if BRANCH matches autonomy.may_merge_into AND is not protected.
# The default list is empty, so a project that sets nothing merges nothing.
af_may_merge() {
  local gl=() g
  af_is_protected "$1" && return 1
  while IFS= read -r g; do [ -n "$g" ] && gl+=("$g"); done <<EOF
$(af_get_list autonomy.may_merge_into)
EOF
  [ ${#gl[@]} -gt 0 ] && af_glob_match "$1" "${gl[@]}"
}
