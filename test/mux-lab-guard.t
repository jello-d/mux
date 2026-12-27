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

pass
