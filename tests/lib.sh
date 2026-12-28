#!/usr/bin/env bash
# Shared test helpers. Source from a suite after setting SUITE_DIR.
REPO_SRC="$(cd "$SUITE_DIR/.." && pwd)"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }
finish() { echo; echo "passed $PASS, failed $FAIL"; [ "$FAIL" -eq 0 ]; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export AGENT_FLOW_USER_CONFIG="$TMP/no-user-layer.json"
unset AGENT_FLOW_ROOT GITLAB_TOKEN GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN AF_QA_PANEL_DIR ATLASSIAN_USER_EMAIL ATLASSIAN_API_TOKEN FORGEJO_TOKEN

# --- network stubs: glab, gh, docker, curl answer only from fixtures -----------------------------
stub_init() {
  export STUB_DIR="$TMP/stub"; rm -rf "$STUB_DIR"; mkdir -p "$STUB_DIR/bin"
  local n; for n in glab gh docker curl; do ln -s "$REPO_SRC/tests/stub/stub" "$STUB_DIR/bin/$n"; done
  : >"$STUB_DIR/rules"; : >"$STUB_DIR/calls"
  # ssh -G, so no suite reads the developer's ~/.ssh/config: "work-gl" is an alias for gl.example,
  # "gh443" one for ssh.github.com (the port-443 setup); any other host is itself
  cat >"$STUB_DIR/bin/ssh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = -G ] || exit 99
case $2 in work-gl) echo "hostname gl.example";; gh443) echo "hostname ssh.github.com";; *) echo "hostname $2";; esac
EOF
  chmod +x "$STUB_DIR/bin/ssh"
  case ":$PATH:" in *":$STUB_DIR/bin:"*) ;; *) export PATH="$STUB_DIR/bin:$PATH" ;; esac
}
data_of() { # URL-SUBSTRING: the --data-binary payload of the latest call whose arguments contain it
  local f; for f in $(ls -r "$STUB_DIR"/argv.* 2>/dev/null); do
    perl -0ne 'BEGIN{$u=shift} chomp; push @a, $_; END{ exit 1 unless grep { index($_, $u) >= 0 } @a;
      for $i (0 .. $#a - 1) { if ($a[$i] eq "--data-binary") { print $a[$i+1]; exit 0 } } exit 1 }' "$1" "$f" && return 0
  done; return 1; }
stub_reset() { rm -f "$STUB_DIR"/hits.* "$STUB_DIR"/argv.* "$STUB_DIR"/stdin.* "$STUB_DIR/seq" "$STUB_DIR/unmatched" "$STUB_DIR/tokens"; : >"$STUB_DIR/rules"; : >"$STUB_DIR/calls"; }
field_of() { # KEY: the value of the last "KEY=..." argument sent, exactly (newlines kept)
  local f; for f in $(ls -r "$STUB_DIR"/argv.* 2>/dev/null); do
    perl -0ne 'BEGIN{$k=shift} chomp; if (/\A\Q$k\E=(.*)\z/s) {print $1; $f=1} END{exit !$f}' "$1" "$f" && return 0
  done; return 1; }
token_of() { awk -F'\t' -v c="$1" 'index($1, c) {print $2}' "$STUB_DIR/tokens" 2>/dev/null; }  # token sent with a call containing TEXT
ent_token_of() { awk -F'\t' -v c="$1" 'index($1, c) {print $3}' "$STUB_DIR/tokens" 2>/dev/null; }  # its GH_ENTERPRISE_TOKEN
rule() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-0}" >>"$STUB_DIR/rules"; }   # GLOB RESPONSES [EXIT]
fx() { cat >"$STUB_DIR/$1"; }                                               # NAME <<EOF json
called() { grep -cF -- "$1" "$STUB_DIR/calls"; }                            # how many calls contain TEXT
no_unmatched() { eq "$1: no unstubbed network call" "$(cat "$STUB_DIR/unmatched" 2>/dev/null)" ""; }

mkrepo() { # $1 dir
  git init -q -b main "$1"
  git -C "$1" config user.email t@t.t; git -C "$1" config user.name t
  mkdir -p "$1/.claude"
}
