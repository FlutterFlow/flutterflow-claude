#!/usr/bin/env bash
# Security-property tests for store-key-from-clipboard.sh.
#
# Uses FF_CLIPBOARD_FILE (the script's test-only source override) so the real
# clipboard is never read or cleared. Asserts the leak-freedom and lifecycle
# guarantees the design review made binding. Exits non-zero on any failure.
#
#   bash plugins/flutterflow/scripts/store-key-from-clipboard.test.sh
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/store-key-from-clipboard.sh"
HOOK="$HERE/../hooks/session-start.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

KEY="f54aaaaa-1111-2222-3333-444455556666"

# run <HOME> <clipfile> <outfile> — captures stdout+stderr together
run() { HOME="$1" FF_CLIPBOARD_FILE="$2" bash "$SCRIPT" >"$3" 2>&1; }

echo "== A: valid key -> stored, 600, sources correctly, never printed =="
H="$WORK/A"; mkdir -p "$H"
printf '%s\n' "$KEY" > "$WORK/a.clip"
run "$H" "$WORK/a.clip" "$WORK/a.out"; RC=$?
EF="$H/.config/flutterflow/claude-env.sh"
[ "$RC" -eq 0 ] && pass "exit 0 on valid key" || fail "exit $RC on valid key"
[ -f "$EF" ] && [ "$(mode "$EF")" = "600" ] && pass "env file written with mode 600" || fail "env file missing or wrong mode"
GOT=$(env -i bash -c ". '$EF'; printf '%s' \"\$FF_API_KEY\"")
[ "$GOT" = "$KEY" ] && pass "sourcing yields the exact key" || fail "sourced key mismatch"
grep -q "$KEY" "$WORK/a.out" && fail "KEY LEAKED into script output" || pass "key absent from script output"
grep -q 'key: STORED' "$WORK/a.out" && pass "fixed STORED status printed" || fail "STORED status missing"

echo
echo "== B: header is NOT the hook's managed marker; hook must not delete it =="
head -1 "$EF" | grep -q '^# managed-by: flutterflow-claude plugin' \
  && fail "header collides with the hook's auto-delete marker" \
  || pass "header distinct from the hook marker"
mkdir -p "$WORK/bin"; printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/flutterflow"; chmod +x "$WORK/bin/flutterflow"
HOME="$H" PATH="$WORK/bin:$PATH" CLAUDE_PLUGIN_OPTION_API_TOKEN='' bash "$HOOK" 2>/dev/null
[ -f "$EF" ] && pass "hook (no token) preserves the clipboard-stored file" \
  || fail "hook deleted the clipboard-stored file"

echo
echo "== C: messy-but-valid clipboards are normalized =="
H="$WORK/C"; mkdir -p "$H"
printf '  %s\r\n\n' "$KEY" > "$WORK/c.clip"   # padding, CRLF, trailing blank line
run "$H" "$WORK/c.clip" "$WORK/c.out" \
  && GOT=$(env -i bash -c ". '$H/.config/flutterflow/claude-env.sh'; printf '%s' \"\$FF_API_KEY\"") \
  && [ "$GOT" = "$KEY" ] && pass "whitespace/CRLF trimmed to exact key" || fail "normalization failed"

echo
echo "== D: invalid clipboards -> nothing written, content never echoed =="
H="$WORK/D"; mkdir -p "$H"
printf '' > "$WORK/d1.clip"
run "$H" "$WORK/d1.clip" "$WORK/d1.out" && fail "empty clipboard accepted" || pass "empty clipboard rejected"
printf 'line one\nline two\n' > "$WORK/d2.clip"
run "$H" "$WORK/d2.clip" "$WORK/d2.out" && fail "multi-line accepted" || pass "multi-line clipboard rejected"
SECRET='hunter2 with spaces $(rm -rf ~) `boom`'
printf '%s\n' "$SECRET" > "$WORK/d3.clip"
run "$H" "$WORK/d3.clip" "$WORK/d3.out" && fail "shell-metachar content accepted" || pass "non-key content rejected"
printf 'ghp_abcdefghij1234567890abcdefghij123456\n' > "$WORK/d4.clip"   # key-length but not a UUID
run "$H" "$WORK/d4.clip" "$WORK/d4.out" && fail "non-UUID token accepted" || pass "non-UUID token (e.g. foreign PAT) rejected"
grep -qF 'hunter2' "$WORK/d1.out" "$WORK/d2.out" "$WORK/d3.out" 2>/dev/null \
  && fail "REJECTED CONTENT LEAKED into output" || pass "rejected content never echoed"
[ -e "$H/.config/flutterflow/claude-env.sh" ] && fail "env file written despite rejection" \
  || pass "nothing written on rejection"
ls "$H/.config/flutterflow/".clip.* 2>/dev/null | grep -q . \
  && fail "temp file left behind" || pass "no temp files left behind"

echo
echo "== E: symlinked config dir -> refuse =="
H="$WORK/E"; mkdir -p "$H/.config" "$WORK/E_real"
ln -s "$WORK/E_real" "$H/.config/flutterflow"
printf '%s\n' "$KEY" > "$WORK/e.clip"
run "$H" "$WORK/e.clip" "$WORK/e.out" && fail "wrote through symlinked dir" || pass "refused symlinked config dir"
grep -rq "$KEY" "$WORK/E_real" 2>/dev/null && fail "KEY LEAKED through symlink" || pass "symlink target untouched"

echo
echo "== F: leak-freedom static checks on the script itself =="
grep -nE '\$\((pbpaste|wl-paste|xclip|xsel|powershell)' "$SCRIPT" >/dev/null \
  && fail "clipboard read via command substitution (variable capture)" \
  || pass "no command-substitution clipboard reads"
grep -nE '\$\(\s*(cat|head|tail|awk|sed)\b[^)]*TMP|\$\(<' "$SCRIPT" >/dev/null \
  && fail "key file read via command substitution (enters argv/variables)" \
  || pass "key file never read into a variable or argv"
grep -nE '\$\([^)]*(CLIPDEV|/dev/clipboard)' "$SCRIPT" >/dev/null \
  && fail "clipboard device read via command substitution" \
  || pass "clipboard device never read into a variable"

echo
echo "== G: Git Bash / MSYS2 / Cygwin -> clipboard device mode (stubbed) =="
# A copy of the script whose device path points at a plain file, plus a stub
# uname and clip.exe first on PATH: no real clipboard is read or cleared.
G="$WORK/G"; mkdir -p "$G/bin"
DEV="$G/clipboard"
sed "s|^CLIPDEV=\"/dev/clipboard\"|CLIPDEV=\"$DEV\"|" "$SCRIPT" > "$G/store.sh"
printf '#!/bin/sh\nprintf "%%s\\n" "$FAKE_UNAME"\n' > "$G/bin/uname"
# Like the real clip.exe: only piped input sets the clipboard; NUL gets usage.
cat > "$G/bin/clip.exe" <<'STUB'
#!/bin/sh
if [ -p /dev/stdin ]; then cat > "$CLIP_IN"; echo called >> "$CLIP_LOG"
else echo 'INFO: Type "CLIP /?" for usage.'; fi
STUB
chmod +x "$G/bin/uname" "$G/bin/clip.exe"
# rung <HOME> <uname -s> <outfile>
rung() {
  env -u SSH_CONNECTION -u SSH_TTY -u FF_CLIPBOARD_FILE HOME="$1" PATH="$G/bin:$PATH" \
    FAKE_UNAME="$2" CLIP_IN="$G/clip.in" CLIP_LOG="$G/clip.log" bash "$G/store.sh" >"$3" 2>&1
}
if ! grep -q "^CLIPDEV=\"$DEV\"\$" "$G/store.sh"; then
  fail "could not point the script copy at a fake clipboard device (CLIPDEV line changed?)"
else
  n=0
  for U in MINGW64_NT-10.0-26100 MINGW64_NT-10.0-26300-ARM64 MINGW32_NT-10.0-26100 \
           MSYS_NT-10.0-26100 CYGWIN_NT-10.0-26100 UCRT64_NT-10.0-26100; do
    n=$((n + 1)); H="$WORK/G$n"; mkdir -p "$H"; rm -f "$G/clip.in" "$G/clip.log"
    printf '%s\r\n' "$KEY" > "$DEV"
    rung "$H" "$U" "$G/$n.out"; RC=$?
    EF="$H/.config/flutterflow/claude-env.sh"
    GOT=$(env -i bash -c ". '$EF' 2>/dev/null; printf '%s' \"\${FF_API_KEY:-}\"")
    if [ "$RC" -eq 0 ] && grep -q '^key: STORED' "$G/$n.out" && [ "$GOT" = "$KEY" ] \
       && [ "$(mode "$EF")" = "600" ]; then
      pass "$U: key stored from the clipboard device (600)"
    else
      fail "$U: exit $RC, store failed"
    fi
    grep -q "$KEY" "$G/$n.out" && fail "$U: KEY LEAKED into script output" || pass "$U: key absent from output"
    [ "$(grep -c . "$G/$n.out")" -eq 2 ] && pass "$U: only the status line and note printed" \
      || fail "$U: unexpected output lines"
    { [ -f "$G/clip.log" ] && [ -f "$G/clip.in" ] && [ ! -s "$G/clip.in" ]; } \
      && pass "$U: clipboard cleared with empty input" || fail "$U: clipboard not cleared"
  done

  # A clear that fails (clip.exe exits 1, or there is no clip.exe): the key is
  # stored, but the status says the clipboard still holds it.
  mkdir -p "$G/binfail" "$G/binnone"
  cp "$G/bin/uname" "$G/binfail/uname"; cp "$G/bin/uname" "$G/binnone/uname"
  printf '#!/bin/sh\nexit 1\n' > "$G/binfail/clip.exe"
  chmod +x "$G/binfail/uname" "$G/binfail/clip.exe" "$G/binnone/uname"
  for B in binfail binnone; do
    H="$WORK/G$B"; mkdir -p "$H"
    printf '%s\n' "$KEY" > "$DEV"
    env -u SSH_CONNECTION -u SSH_TTY -u FF_CLIPBOARD_FILE HOME="$H" PATH="$G/$B:/usr/bin:/bin" \
      FAKE_UNAME=MINGW64_NT-10.0-26100 bash "$G/store.sh" >"$G/$B.out" 2>&1; RC=$?
    EF="$H/.config/flutterflow/claude-env.sh"
    GOT=$(env -i bash -c ". '$EF' 2>/dev/null; printf '%s' \"\${FF_API_KEY:-}\"")
    { [ "$RC" -eq 0 ] && [ "$GOT" = "$KEY" ]; } && pass "$B: key still stored when the clear fails" \
      || fail "$B: exit $RC, key not stored"
    grep -qx 'key: STORED (clipboard NOT cleared, copy something else now)' "$G/$B.out" \
      && ! grep -q 'clipboard cleared)' "$G/$B.out" \
      && pass "$B: says the clipboard was NOT cleared" || fail "$B: claims the clipboard was cleared"
    grep -q "$KEY" "$G/$B.out" && fail "$B: KEY LEAKED into script output" || pass "$B: key absent from output"
  done

  H="$WORK/Ginv"; mkdir -p "$H"; rm -f "$G/clip.log"
  printf '%s\n' "$SECRET" > "$DEV"
  rung "$H" MINGW64_NT-10.0-26100 "$G/inv.out" && fail "device mode accepted non-key content" \
    || pass "device mode rejects non-key content"
  grep -q '^key: INVALID' "$G/inv.out" && ! grep -qF 'hunter2' "$G/inv.out" \
    && pass "device mode: INVALID printed, content never echoed" || fail "device mode: invalid output wrong or leaked"
  [ -e "$H/.config/flutterflow/claude-env.sh" ] && fail "device mode wrote a rejected value" \
    || pass "device mode: nothing written on rejection"

  rm -f "$DEV"; H="$WORK/Gnodev"; mkdir -p "$H"
  rung "$H" MINGW64_NT-10.0-26100 "$G/nodev.out" && fail "no device but exit 0" \
    || { grep -q '^clipboard: UNAVAILABLE' "$G/nodev.out" && pass "no clipboard device -> UNAVAILABLE"; } \
    || fail "no clipboard device: wrong message"

  printf '%s\n' "$KEY" > "$DEV"; H="$WORK/Gssh"; mkdir -p "$H"
  SSH_CONNECTION="10.0.0.1 1 10.0.0.2 22" HOME="$H" PATH="$G/bin:$PATH" FAKE_UNAME=MINGW64_NT-10.0-26100 \
    CLIP_IN="$G/clip.in" CLIP_LOG="$G/clip.log" bash "$G/store.sh" >"$G/ssh.out" 2>&1 \
    && fail "SSH session in Git Bash read the clipboard" \
    || { grep -q 'remote (SSH) session' "$G/ssh.out" && pass "SSH session in Git Bash still refused"; } \
    || fail "SSH session in Git Bash: wrong message"

  H="$WORK/Gbsd"; mkdir -p "$H"
  rung "$H" FreeBSD "$G/bsd.out" && fail "device mode used outside Windows" \
    || pass "device mode only on Windows runtimes (other OS -> UNAVAILABLE)"
fi

echo
if [ "$fails" -eq 0 ]; then echo "All clipboard-script tests passed."; else echo "$fails assertion(s) failed."; fi
exit $([ "$fails" -eq 0 ] && echo 0 || echo 1)
