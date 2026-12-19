#!/bin/sh
# test/mux-envhooks.t - the four SHIPPED validators in share/envhooks.d.
#
# WHY THIS FILE EXISTS, and it is the same reason as the last time: the four
# shipped hooks had NEVER EXECUTED IN A TEST. Both files that mention
# envhooks.d write their own scratch hooks, correctly, because they are
# testing the LIBRARY. So the seam was proven and the shipped implementation
# of it had never run, which is this package's most repeated finding (both
# latch hooks were dark the same way, and so was the indicator's transport
# config key).
#
# IT COST A REAL BUG, found by running `mux update-env` against a live
# desktop rather than by any assertion here: the WAYLAND_DISPLAY hook asked
# `wayland-info` about the hook's OWN environment rather than about the value
# it was handed, so with WAYLAND_DISPLAY unset (a login shell over ssh, a
# systemd unit, an agent pane) it probed `wayland-0`, found nothing, and
# reported a live `wayland-1` as dead. `mux update-env --all` would then have
# REMOVED a working display from every session on the box.
#
# THE CONTRACT UNDER TEST IS THREE-ANSWERED, and the third answer is the
# point: 0 live, 1 DEAD, 2 CANNOT TELL. mux must never read 2 as dead, so a
# hook with no tool available has to say 2 and not guess. Every case below
# names which of the three it is asserting.
set -eu
_name=mux-envhooks
. "$(dirname "$0")/harness_lib"

H=$HERE/share/envhooks.d
for _h in SSH_AUTH_SOCK XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS \
          WAYLAND_DISPLAY WAYFIRE_SOCKET; do
  [ -x "$H/$_h" ] || fail "share/envhooks.d/$_h is missing or not executable,
so mux ships a name it cannot judge and every value for it reads as
undetermined"
done

# `run` keeps the hook's own exit code, which a pipe would eat. That trap has
# cost this session three wrong readings, so it is not done here.
run() {   # <hook> [value...]
  _rc=0
  env -u WAYLAND_DISPLAY -u XDG_RUNTIME_DIR \
    "$H/$1" ${2+"$2"} >/dev/null 2>&1 || _rc=$?
  printf '%s' "$_rc"
}

# A socket FILE with nobody behind it, which is the shape every presence test
# gets wrong: a unix socket outlives its listener.
_mkso=$T/mksock.py
cat >"$_mkso" <<'PY'
import socket, sys, os
for p in sys.argv[1:]:
    if os.path.exists(p):
        os.unlink(p)
    s = socket.socket(socket.AF_UNIX)
    s.bind(p)
    s.close()
PY
python3 "$_mkso" "$T/dead.sock" "$T/wayland-7" 2>/dev/null || {
  printf 'skip %s (no python3 to make a socket)\n' "$_name"; exit 0; }

# --- SSH_AUTH_SOCK: presence, and that is DELIBERATELY lenient -------------
# It answers on `[ -S ]` while its sibling argues a presence test is not
# enough, and the asymmetry is on purpose: for an agent socket a false LIVE
# costs one honest "could not open a connection to your authentication
# agent", while a false DEAD withholds a working socket from every session.
# Presence errs in the lenient direction, which is the safe one here.
[ "$(run SSH_AUTH_SOCK "$T/dead.sock")" = 0 ] \
  || fail "SSH_AUTH_SOCK must accept a socket that exists: the hook is
deliberately lenient, and tightening it is a change with its own measurement"
[ "$(run SSH_AUTH_SOCK "$T/nope.sock")" = 1 ] \
  || fail "SSH_AUTH_SOCK must call an absent socket DEAD (1), or mux will
propagate a pointer to nothing into every new session"
printf 'x' >"$T/plain"
[ "$(run SSH_AUTH_SOCK "$T/plain")" = 1 ] \
  || fail "a plain FILE is not a socket and must be DEAD (1)"
[ "$(run SSH_AUTH_SOCK)" = 1 ] \
  || fail "an empty value must be DEAD (1), never undetermined"

# --- XDG_RUNTIME_DIR: a directory, and only a directory -------------------
[ "$(run XDG_RUNTIME_DIR "$T")" = 0 ] || fail "an existing directory is live"
[ "$(run XDG_RUNTIME_DIR "$T/plain")" = 1 ] \
  || fail "a FILE is not a runtime directory and must be DEAD (1)"
[ "$(run XDG_RUNTIME_DIR "$T/nothing-here")" = 1 ] \
  || fail "an absent path must be DEAD (1)"

# --- DBUS_SESSION_BUS_ADDRESS: three answers, all three reachable ---------
# THIS HOOK IS THE CLEAREST CASE FOR THE THIRD ANSWER, which is why each arm
# is asserted separately rather than as "it did not say 0".
[ "$(run DBUS_SESSION_BUS_ADDRESS "unix:path=$T/dead.sock")" = 0 ] \
  || fail "a unix:path= address whose socket exists must be live"
[ "$(run DBUS_SESSION_BUS_ADDRESS "unix:path=$T/dead.sock,guid=ab12")" = 0 ] \
  || fail "a real bus address carries more fields after the path and the hook
must read only the path: dbus writes unix:path=/run/user/1000/bus,guid=..."
[ "$(run DBUS_SESSION_BUS_ADDRESS "unix:path=$T/gone")" = 1 ] \
  || fail "a unix:path= address pointing at nothing must be DEAD (1)"
[ "$(run DBUS_SESSION_BUS_ADDRESS 'unix:abstract=/tmp/dbus-xyz')" = 2 ] \
  || fail "an ABSTRACT socket has no filesystem entry to test, so the only
honest answer is CANNOT TELL (2). Answering 1 would make mux withhold a
perfectly good bus address on any system that uses them"
[ "$(run DBUS_SESSION_BUS_ADDRESS 'tcp:host=localhost,port=1')" = 2 ] \
  || fail "a transport this hook does not understand must be CANNOT TELL (2),
not dead: the hook's ignorance is not evidence about the bus"
[ "$(run DBUS_SESSION_BUS_ADDRESS)" = 1 ] \
  || fail "an empty value must be DEAD (1)"

# --- WAYLAND_DISPLAY -------------------------------------------------------
# A NAME, NOT A PATH, so it needs another variable's value to become one.
[ "$(run WAYLAND_DISPLAY)" = 1 ] || fail "an empty display must be DEAD (1)"
MUX_RESOLVED_XDG_RUNTIME_DIR=$T; export MUX_RESOLVED_XDG_RUNTIME_DIR
[ "$(run WAYLAND_DISPLAY nothing-here)" = 1 ] \
  || fail "a display name with no socket at all must be DEAD (1)"

# THE REGRESSION, AND THE ONE ASSERTION IN THIS FILE THAT COST A BUG.
# Asserted on WHAT THE TOOL WAS ASKED, not on the verdict: a hook that
# probed the wrong display would still answer 0 on a box whose live display
# happens to be the one in the environment, so an outcome check passes on
# the broken code. Same reasoning as asserting the argv of the BSD `script`
# arm rather than its output.
mkdir -p "$T/bin"
cat >"$T/bin/wayland-info" <<'STUB'
#!/bin/sh
printf '%s\n' "${WAYLAND_DISPLAY:-(unset)}" >"$MUX_T_ASKED"
exit 0
STUB
chmod +x "$T/bin/wayland-info"
MUX_T_ASKED=$T/asked; export MUX_T_ASKED
# A CURATED PATH, so the stub is the only wayland-info and `nc` cannot be
# picked instead: the technique this suite already uses in mux-check.t.
mkdir -p "$T/curated"
for _t in sh env printf command timeout; do
  _p=$(command -v "$_t" 2>/dev/null) || continue
  ln -sf "$_p" "$T/curated/$_t" 2>/dev/null || true
done
ln -sf "$T/bin/wayland-info" "$T/curated/wayland-info"
_rc=0
env -u WAYLAND_DISPLAY PATH="$T/curated" MUX_T_ASKED="$T/asked" \
  MUX_RESOLVED_XDG_RUNTIME_DIR="$T" \
  "$H/WAYLAND_DISPLAY" wayland-7 >/dev/null 2>&1 || _rc=$?
[ -s "$T/asked" ] || fail "the hook never ran the connect tool, so this case
proves nothing about which display it probes: [rc=$_rc]"
[ "$(cat "$T/asked")" = wayland-7 ] \
  || fail "THE HOOK PROBED THE WRONG DISPLAY. It asked about
[$(cat "$T/asked")] when it was handed [wayland-7], so it is judging its own
environment rather than the value under test. With WAYLAND_DISPLAY unset (ssh,
a unit, an agent pane) that means reporting a LIVE display dead, and
'mux update-env' then removes a working one from every session."

# AN ABSOLUTE VALUE IS THE SOCKET, and XDG_RUNTIME_DIR points ELSEWHERE: the
# shape of a security-context socket handed to another account. Prefixing it
# named a path that never exists, so the live display was judged DEAD and
# env-ready never passed. Asserted on what the tool was asked, as above.
mkdir -p "$T/share" "$T/elsewhere"
python3 "$_mkso" "$T/share/wayland-0"
rm -f "$T/asked"
_rc=0
env -u WAYLAND_DISPLAY PATH="$T/curated" MUX_T_ASKED="$T/asked" \
  MUX_RESOLVED_XDG_RUNTIME_DIR="$T/elsewhere" \
  "$H/WAYLAND_DISPLAY" "$T/share/wayland-0" >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 0 ] || fail "an ABSOLUTE display whose socket is served must be
LIVE (0), got $_rc: the hook prefixed XDG_RUNTIME_DIR to a full path"
[ "$(cat "$T/asked" 2>/dev/null)" = "$T/share/wayland-0" ] \
  || fail "an absolute display must be probed AS GIVEN, asked
[$(cat "$T/asked" 2>/dev/null)]"
# ...and it needs no XDG_RUNTIME_DIR at all, as libwayland does not.
_rc=0
env -u WAYLAND_DISPLAY -u XDG_RUNTIME_DIR -u MUX_RESOLVED_XDG_RUNTIME_DIR \
  PATH="$T/curated" MUX_T_ASKED="$T/asked" \
  "$H/WAYLAND_DISPLAY" "$T/share/wayland-0" >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 0 ] || fail "an absolute display must not need XDG_RUNTIME_DIR,
got $_rc"
[ "$(run WAYLAND_DISPLAY "$T/share/nothing")" = 1 ] \
  || fail "an absolute display with no socket must be DEAD (1)"

# --- WAYFIRE_SOCKET --------------------------------------------------------
# THE VALUE IS THE PATH, like SSH_AUTH_SOCK, but the verdict follows
# WAYLAND_DISPLAY: this socket lives in XDG_RUNTIME_DIR and OUTLIVES its
# compositor, so a presence test says yes about a session that ended hours
# ago. Leniency is right for an agent socket, which dies with its session,
# and wrong here.
[ "$(run WAYFIRE_SOCKET)" = 1 ] || fail "an empty socket path must be DEAD (1)"
[ "$(run WAYFIRE_SOCKET "$T/nope.sock")" = 1 ] \
  || fail "an absent socket must be DEAD (1)"
[ "$(run WAYFIRE_SOCKET "$T/plain")" = 1 ] \
  || fail "a plain FILE is not a socket and must be DEAD (1)"
# CAN THIS `nc` ANSWER ABOUT A UNIX SOCKET AT ALL? Probed against a listener
# this test owns, and probed DIRECTLY rather than through the hook, which is
# what keeps it from being circular: the detector tests the TOOL and the
# assertions below test the HOOK. Where nc works, a hook that got it wrong
# still fails; where nc cannot answer, both assertions are skipped and said.
#
# IT IS NOT HYPOTHETICAL. macOS CI failed here on 2026-10-02 with the LIVE
# case reading `dead`, and measured on Linux (OpenBSD netcat 1.234) the probe
# is right: `-zU` gives 0 live and 1 stale, while dropping `-z` HANGS on a
# live socket (rc 124 under `timeout 3`), exactly as the hook's own comment
# predicts. So `-z` is necessary and the hook is correct for the fleet; what
# differs is whether a given nc implements that flag pair for unix sockets.
#
# AND GATING *BOTH* ASSERTIONS IS THE POINT. The dead-socket case used to run
# unconditionally, so on a platform where every `nc -zU` fails it passed for
# the WRONG REASON: the one assertion this hook exists for was decoration
# there. A vacuous pass is worse than a skip, because it reads as coverage.
_NC_UNIX=no
if command -v nc >/dev/null 2>&1; then
  rm -f "$T/live.sock" "$T/up"
  python3 -c '
import socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1]); s.listen(1)
open(sys.argv[2], "w").write("up")
time.sleep(20)
' "$T/live.sock" "$T/up" &
  _srv=$!
  _i=0
  while [ ! -f "$T/up" ] && [ "$_i" -lt 50 ]; do _i=$((_i + 1)); sleep 0.1; done
  if [ -f "$T/up" ] && nc -zU "$T/live.sock" >/dev/null 2>&1; then
    _NC_UNIX=yes
  fi
  # THE HOOK IS ASKED WHILE THE LISTENER IS STILL UP, so the live assertion
  # below needs no second server.
  _lrc=$(run WAYFIRE_SOCKET "$T/live.sock")
  kill "$_srv" 2>/dev/null || true
  wait "$_srv" 2>/dev/null || true
fi

if [ "$_NC_UNIX" = no ]; then
  printf 'note %s: this nc cannot answer for a unix socket, so the LIVE and\n' \
    "$_name"
  printf 'note %s: DEAD verdicts are unchecked here (the hook falls to 1)\n' \
    "$_name"
else
  # THE ASSERTION THAT MATTERS, and the one a presence test fails: dead.sock
  # was bound and abandoned above, so it exists, is a socket, and has nobody
  # behind it. `[ -S ]` calls that live; this hook must not.
  [ "$(run WAYFIRE_SOCKET "$T/dead.sock")" = 1 ] \
    || fail "WAYFIRE_SOCKET accepted a socket with NO LISTENER. That is the
one case the hook exists for: wayfire's socket is not removed when the
compositor exits, so a presence test keeps a dead session's path alive in
every pane and wf-view then dies blaming the ipc plugin."

  # ...AND A LIVE ONE MUST BE LIVE, or the hook is broken in the safe
  # direction and withholds a working value from every session.
  [ "$_lrc" = 0 ] || fail "a socket with a real listener must be LIVE (0), got
$_lrc, while a direct \`nc -zU\` on the same socket answered 0. So the tool can
see the listener and the hook cannot, which would remove a usable
WAYFIRE_SOCKET from every pane."
fi

# --- NO TOOL IS NOT A VERDICT ---------------------------------------------
# The case that must not degrade to a guess: the socket is there and mux has
# no way to ask whether anyone is behind it. 2, never 1.
mkdir -p "$T/bare"
for _t in sh env printf command; do
  _p=$(command -v "$_t" 2>/dev/null) || continue
  ln -sf "$_p" "$T/bare/$_t" 2>/dev/null || true
done
_rc=0
env -u WAYLAND_DISPLAY PATH="$T/bare" \
  MUX_RESOLVED_XDG_RUNTIME_DIR="$T" \
  "$H/WAYLAND_DISPLAY" wayland-7 >/dev/null 2>&1 || _rc=$?
_arc=0
env -u WAYLAND_DISPLAY PATH="$T/bare" \
  "$H/WAYLAND_DISPLAY" "$T/share/wayland-0" >/dev/null 2>&1 || _arc=$?
[ "$_arc" = 2 ] || fail "an absolute display with no connect tool must say
CANNOT TELL (2), got $_arc"
# THE SAME CONTRACT ON THE PATH-SHAPED HOOK: the socket is present, nothing
# can ask whether it is served, so CANNOT TELL and never dead.
_wrc=0
env -u WAYLAND_DISPLAY PATH="$T/bare" \
  "$H/WAYFIRE_SOCKET" "$T/dead.sock" >/dev/null 2>&1 || _wrc=$?
[ "$_wrc" = 2 ] || fail "WAYFIRE_SOCKET with no connect tool on PATH must say
CANNOT TELL (2), got $_wrc: reading that as dead makes a box without nc lose a
working compositor socket from every pane."
# AND WITH NO TOOL, A NON-SOCKET IS STILL DEAD, which is the one case where
# the `-S` test earns its keep rather than being belt and braces: with a
# connect available `nc` rejects a plain file anyway, so only this path can
# tell `-S` from `-e`. A plain file is not "cannot tell", it is wrong.
_prc=0
env -u WAYLAND_DISPLAY PATH="$T/bare" \
  "$H/WAYFIRE_SOCKET" "$T/plain" >/dev/null 2>&1 || _prc=$?
[ "$_prc" = 1 ] || fail "with no connect tool a PLAIN FILE must still be DEAD
(1), got $_prc: that is knowable without any tool, and answering CANNOT TELL
passes a value that can never work."
[ "$_rc" = 2 ] || fail "with no connect tool on PATH the socket exists and
nothing can say whether it is served, so the answer is CANNOT TELL (2). This
returned $_rc; reading that as dead makes a box without wayland-info or nc
lose a working display, which is the trap latch's probe already documents
from the other side."

pass
