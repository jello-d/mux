#!/bin/sh
# test/mux-hook-lab.t - run test/lab against whatever this box can bring up.
#
# OPT-IN: IT RUNS ONLY WITH MUX_LAB=1, and skips loudly otherwise. The lab
# starts REAL compositors (headless sway and wayfire, Hyprland nested in a
# headless wayfire, Xvfb) on whatever box the suite runs on, and on a box
# whose GPU drives a live desk that is not harmless: run from a severance
# enclave, which shares the host's GPU, every suite run flickered the host's
# panel (xe "Timed out waiting for PSR Idle"). A test suite must not be able
# to do that by default, so the lab is something you ask for:
#
#     MUX_LAB=1 sh test/run        or        sh test/lab/lab run
#
# Even opted in, the lab re-execs itself inside a bubblewrap namespace where
# the card nodes, input devices, seatd and the system bus do not exist (see
# test/lab/lab), and refuses to run without one.
#
# It also skips loudly on a box with no compositor, which is both CI runners.
# The skip says which case it is, because a skip that does not say why is
# invisible. With MUX_LAB=1 the cost is about 9 seconds per environment.

# ITS SCRATCH ROOT IS INSIDE $T, so two concurrent suite runs cannot share a
# compositor socket. The one piece that is GLOBAL is the X11 display number,
# and env/x11 refuses loudly rather than searching for a free one.
set -eu
_name=mux-hook-lab
. "$(dirname "$0")/harness_lib"

if [ "${MUX_LAB:-}" != 1 ]; then
  printf 'skip %s (opt-in: MUX_LAB=1 runs real compositors on this box)\n' \
    "$_name"
  exit 0
fi

LAB=$HERE/test/lab
[ -x "$LAB/lab" ] || fail "test/lab/lab is missing or not executable, so the
hook lab cannot be driven at all"

# THE INVENTORY IS ASKED FIRST, because it is also an assertion: `list` has
# to answer without a scratch directory, which it could not do at first (the
# environments demanded LAB_DIR at source time, so asking what a box can run
# required inventing somewhere to run it).
MUX_LAB_DIR=$T/lab "$LAB/lab" list >"$T/list" 2>"$T/list.err" \
  || fail "lab list failed:
$(sed 's/^/  /' "$T/list.err")"
grep -q '^environments' "$T/list" || fail "lab list printed no environment
section, so its output has changed shape and the parse below is blind:
$(sed 's/^/  /' "$T/list")"

_avail=$(grep -c ' available ' "$T/list" || :)
if [ "$_avail" -eq 0 ]; then
  # NAMED, NOT SILENT: the apt line for each missing piece is the whole
  # value of the skip, and it is what turns "the lab does not run here" into
  # a shopping list.
  printf 'skip %s (no environment or daemon available)\n' "$_name"
  sed 's/^/     /' "$T/list"
  exit 0
fi

# BOUNDED, because every probe here waits on something external: a
# compositor claiming a socket, a daemon claiming a bus name, a window
# appearing. A poll that never finishes would hang the runner rather than
# failing it, which test/mutate's own header warns about and this suite has
# paid 151 seconds for once.
# NOT `$T/run`, WHICH IS THE SANDBOX'S OWN XDG_RUNTIME_DIR. harness_lib pins
# it there, so a log file of that name collides with the directory every
# compositor in the lab puts its socket in, and the failure reads as the lab
# producing no output.
_rc=0
if command -v timeout >/dev/null 2>&1; then
  MUX_LAB_DIR=$T/lab timeout 300 "$LAB/lab" run \
    >"$T/labrun" 2>&1 || _rc=$?
else
  MUX_LAB_DIR=$T/lab "$LAB/lab" run >"$T/labrun" 2>&1 || _rc=$?
fi
[ "$_rc" -ne 124 ] || fail "the lab did not finish in 300s. The probes poll
for a window, a socket and a bus name; one of those never arrived:
$(tail -15 "$T/labrun")"
[ "$_rc" -eq 0 ] || fail "the lab reported failures:
$(sed 's/^/  /' "$T/labrun")"

# AND IT MUST HAVE ASSERTED SOMETHING. The lab's own `run` refuses when no
# environment was available, which covers the empty case, but not a probe
# that passed vacuously by making no assertions at all: that is how a
# rewritten probe would read as green forever. Counting the `ok` lines is
# what catches it.
_oks=$(grep -c '^    ok ' "$T/labrun" || :)
[ "$_oks" -ge 4 ] || fail "the lab passed with only $_oks assertions, which
is fewer than one environment's focus probe alone makes. A probe that
asserts nothing reports success:
$(sed 's/^/  /' "$T/labrun")"

pass "$_oks assertions across $_avail available environment(s)/daemon(s)"
