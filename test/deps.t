#!/bin/sh
# test/deps.t - `setup.sh deps` and the deps section of `check`
# (shared-notes _install-placement.md, "setup.sh deps"). An integrator reads
# exit 2 from `deps` as "not adopted" and any other failure as a broken
# package, so both exits are pinned; so is check's VERDICT against a clean
# install, and the test skip naming the package from the list.
_name=deps
. "$(dirname "$0")/harness_lib"
# shellcheck source=/dev/null
. "$HERE/lib/deps_lib"
S=$HERE/setup.sh

# --- deps: the validated list, no option, and the usage exit ---------------
_o=$(sh "$S" deps) || fail "setup.sh deps failed"
[ -n "$_o" ] || fail "deps printed nothing"
[ "$_o" = "$(deps_lines < "$HERE/share/deps")" ] \
  || fail "deps did not print the validated share/deps"
case $_o in *"runtime cmd tmux tmux"*) ;;
  *) fail "the list does not declare tmux, mux's one hard dep: $_o" ;; esac
_rc=0; sh "$S" deps --system >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps took an option (exit $_rc, want 1)"
_rc=0; sh "$S" no-such-verb >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "an unknown verb exited $_rc, not the usage exit 2"

# A PATH with every command on this one except `ps`, a runtime dep.
mkdir -p "$T/nops"
_ifs=$IFS; IFS=:
for _d in $PATH; do
  IFS=$_ifs
  for _f in "$_d"/*; do
    _n=${_f##*/}
    [ "$_n" != ps ] && [ -x "$_f" ] && [ ! -e "$T/nops/$_n" ] || continue
    ln -s "$_f" "$T/nops/$_n"
  done
done
IFS=$_ifs
[ ! -e "$T/nops/ps" ] || fail "fixture: ps is still on the reduced PATH"

# --- check's VERDICT, against a clean (staged) system install ---------------
# The per-user check also runs `mux check`, which FAILs in a jail for its
# own reasons (no tmux server to ask), so an exit asserted there would say
# nothing about the deps fold. A staged system install's check is clean
# here, and a runtime miss alone must turn it red.
D=$T/dest
env DESTDIR="$D" NO_COLOR=1 sh "$S" install --system >"$T/inst" 2>&1 \
  || fail "staged system install failed: $(cat "$T/inst")"
_rc=0
env DESTDIR="$D" NO_COLOR=1 sh "$S" check --system >"$T/c" 2>&1 || _rc=$?
[ "$_rc" = 0 ] || fail "a clean install with its deps present failed:
$(cat "$T/c")"
grep -q '^== mux (system deps, share/deps) ==$' "$T/c" \
  || fail "check has no deps section: $(cat "$T/c")"
grep -q '\[OK\]   [0-9]* runtime and test deps present' "$T/c" \
  || fail "the deps section counted nothing: $(cat "$T/c")"
_rc=0
env PATH="$T/nops" DESTDIR="$D" NO_COLOR=1 sh "$S" check --system \
  >"$T/c" 2>&1 || _rc=$?
[ "$_rc" != 0 ] || fail "a runtime miss did not fail an otherwise clean
check: $(cat "$T/c")"
grep -qF '[FAIL] missing runtime dep: cmd ps (install procps)' "$T/c" \
  || fail "the missing runtime dep was not named with its package:
$(cat "$T/c")"

# --- dep_skip: the skip names the package FROM THE LIST ---------------------
_rc=0
# shellcheck disable=SC2123  # a PATH without ps IS the fixture
( PATH=$T/nops; dep_skip cmd ps 'it reads processes' ) >"$T/s" 2>&1 || _rc=$?
[ "$_rc" = 0 ] || fail "dep_skip on a missing dep did not skip: $(cat "$T/s")"
grep -qF "skip $_name (it reads processes; needs cmd ps: install procps)" \
  "$T/s" || fail "the skip did not name the package: $(cat "$T/s")"
_rc=0
( dep_skip cmd no-such-dep 'x' ) >"$T/s" 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "dep_skip took a dep share/deps does not declare"
_rc=0
( dep_skip cmd sh 'present' ) >"$T/s" 2>&1 || _rc=$?
[ "$_rc" = 0 ] && [ ! -s "$T/s" ] || fail "dep_skip on a present dep said:
$(cat "$T/s")"

pass
