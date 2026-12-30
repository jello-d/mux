#!/bin/sh
# test/mux-lab-guard.t - the hook lab's alarm for a compositor that reached
# a /dev/dri/card* node, the PRIMARY node that drives a panel.
#
# WHY IT EXISTS: run from a severance enclave, which shares the host's GPU,
# lab runs flickered the host's panel. The lab now pins renderers to a
# render node and nests Hyprland on a headless parent; `lab_no_card` is the
# alarm behind both, killing any compositor found holding a card node.
#
# IT NEVER OPENS A REAL CARD NODE, because that is the harm itself.
# LAB_CARD_GLOB points the match at a scratch file, and a process holding
# that file stands in for a compositor holding the GPU. Runs in the default
# suite: it starts no compositor and touches no device.
set -eu
_name=mux-lab-guard
. "$(dirname "$0")/harness_lib"

# The alarm reads /proc/PID/fd, and the lab it guards runs only where that
# exists (Linux compositors, bwrap): elsewhere there is nothing to hold.
[ -d /proc/self/fd ] || {
  printf 'skip %s (no /proc: the lab is Linux-only)\n' "$_name"; exit 0; }

_me=test
deps() { :; }
# shellcheck source=test/lab/avail_lib
. "$HERE/test/lab/avail_lib"

: >"$T/fakecard0"
: >"$T/innocent"

# A PARENT whose CHILD holds the node: the check must walk the tree, because
# Hyprland forks a second process and that one can be the holder. Each child
# drops a flag once it holds its file, so the test waits on that rather than
# scanning every process on the box.
# The holder writes its own pid as the flag, so cleanup reaches it too.
printf '%s\n' 'exec 3<"$1"; echo $$ >"$2"; exec sleep 30' >"$T/holder"
_hold() {   # <file> <flag>
  sh -c 'sh "$1" "$2" "$3" & wait' sh "$T/holder" "$1" "$2" &
}
_hold "$T/fakecard0" "$T/bad.ready"; _bad=$!
_hold "$T/innocent" "$T/good.ready"; _good=$!
t_trap 'kill "$_bad" "$_good" $(cat "$T"/*.ready 2>/dev/null) 2>/dev/null \
  || :'
_i=0
while [ "$_i" -lt 50 ]; do
  [ -s "$T/bad.ready" ] && [ -s "$T/good.ready" ] && break
  _i=$((_i + 1)); sleep 0.1
done
[ -s "$T/bad.ready" ] && [ -s "$T/good.ready" ] \
  || fail "precondition: the stand-in compositors never held their files"

_rc=0
_err=$(LAB_CARD_GLOB="$T/fakecard*" lab_no_card "$_bad" sway 2>&1) \
  || _rc=$?
[ "$_rc" -eq 1 ] \
  || fail "a child holding the card node was not refused (rc $_rc): [$_err]"
case $_err in
  *'REFUSED: sway opened a /dev/dri/card* node'*) ;;
  *) fail "the refusal does not name the compositor: [$_err]" ;;
esac
sleep 0.3
kill -0 "$_bad" 2>/dev/null \
  && fail "a compositor holding the card node was left running"

_rc=0
_err=$(LAB_CARD_GLOB="$T/fakecard*" lab_no_card "$_good" wayfire 2>&1) \
  || _rc=$?
[ "$_rc" -eq 0 ] || fail "a clean compositor was refused: [$_err]"
kill -0 "$_good" 2>/dev/null \
  || fail "a clean compositor was killed by the guard"

# --- the WHOLE LAB runs in a namespace where the hardware does not exist ----
# Measured from the host: nested and working, Hyprland still reached seatd,
# which opened card0 for it and made it seat0's active client. So `run`
# re-execs under bwrap with the card, input, framebuffer, seatd and the
# system bus hidden, and checks from INSIDE before starting anything.
LAB=$HERE/test/lab/lab
# The check refuses when it can see hardware. Forging the flag outside a
# namespace is exactly that case, on any box that has a card or input node.
_seen=
for _x in /dev/dri/card* /dev/input/event*; do
  [ -e "$_x" ] && { _seen=$_x; break; }
done
if [ -n "$_seen" ]; then
  _rc=0
  _err=$(MUX_LAB_SANDBOXED=1 MUX_LAB_DIR="$T/lab" "$LAB" sandbox-check 2>&1) \
    || _rc=$?
  [ "$_rc" -ne 0 ] || fail "the sandbox check passed with $_seen visible"
  case $_err in
    *"REFUSED: the sandbox still exposes:"*"$_seen"*) ;;
    *) fail "the refusal does not name $_seen: [$_err]" ;;
  esac
else
  printf 'note: no card or input node on this box, refusal case skipped\n'
fi
# `run` really re-execs into the namespace and the check holds there. A name
# matching no environment starts nothing, so this is safe anywhere.
if command -v bwrap >/dev/null 2>&1 && [ -n "$(ls /dev/dri/renderD* \
  2>/dev/null)" ]; then
  _o=$(MUX_LAB_DIR="$T/lab" "$LAB" run 'no such env' 2>&1 || true)
  case $_o in
    *'sandboxed: no card, input'*) ;;
    *) fail "lab run did not run inside the sandbox: [$_o]" ;;
  esac
else
  printf 'note: no bwrap or render node here, sandboxed-run case skipped\n'
fi
# Without bwrap the lab REFUSES rather than running unprotected. A curated
# PATH holds the tools the driver needs and no bwrap.
mkdir -p "$T/nobw"
for _t in sh dirname find sed sort mkdir cat env grep; do
  _p=$(command -v "$_t") && ln -s "$_p" "$T/nobw/$_t"
done
_rc=0
_err=$(env PATH="$T/nobw" MUX_LAB_DIR="$T/lab" "$T/nobw/sh" "$LAB" run 2>&1) \
  || _rc=$?
[ "$_rc" -ne 0 ] || fail "the lab ran without bwrap"
case $_err in
  *'REFUSED: bwrap is not'*) ;;
  *) fail "running without bwrap is not refused by name: [$_err]" ;;
esac

pass
