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
# The apt and sudo stubs first (below), set before any subshell edits PATH.
DPATH=$T/dstub:$PATH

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
# deps_lib words it per system (`cmd ps (install procps)` on Debian and
# Ubuntu, `the command ps (...: procps)` elsewhere): asked for its parts.
grep -q '^ *\[FAIL\] missing runtime dep: .*ps.*(.*procps)' "$T/c" \
  || fail "the missing runtime dep was not named with its package:
$(cat "$T/c")"

# --- dep_skip: the skip names the package FROM THE LIST ---------------------
_rc=0
# shellcheck disable=SC2123,SC2030  # a PATH without ps IS the fixture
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

# --- deps install, and install's deps hook (deps_install, deps_ensure) ------
# A scratch copy of the tree whose share/deps holds one runtime dep, a file
# a stub apt-get creates; sudo and apt only log. The stub sudo RESETS the
# environment as the real one does, so nothing reaches apt by inheritance.
ST=$T/tree
mkdir -p "$ST"
( cd "$HERE" && tar -cf - setup.sh bin lib libexec share man ) \
  | ( cd "$ST" && tar -xf - )
mkdir -p "$T/dstub"
# shellcheck disable=SC2016  # stub bodies: they expand when the stub runs
printf '%s\n' '#!/bin/sh' 'echo "apt-get $*" >> "$DLOG"' 'shift' \
  'for p; do : > "$DHAVE-${p#pkg-}"; done' > "$T/dstub/apt-get"
# shellcheck disable=SC2016  # stub bodies: they expand when the stub runs
printf '%s\n' '#!/bin/sh' 'echo "sudo $*" >> "$DLOG"' \
  'exec env -i PATH="$PATH" HOME="$HOME" DLOG="$DLOG" DHAVE="$DHAVE" "$@"' \
  > "$T/dstub/sudo"
chmod +x "$T/dstub/apt-get" "$T/dstub/sudo"
DLOG=$T/dlog DHAVE=$T/dhave
export DLOG DHAVE
printf 'runtime file %s-a pkg-a\n' "$DHAVE" > "$ST/share/deps"
# deps_lib picks the manager from os-release, not PATH: pin a Debian one
# (macOS has none, and a Fedora host would ask for dnf).
printf 'ID=debian\n' > "$T/os-release"
di() {
  env PATH="$DPATH" NO_COLOR=1 DEPS_OS_RELEASE="$T/os-release" \
    sh "$ST/setup.sh" "$@"
}

_rc=0; di deps install bogus >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps install took a bad scope (exit $_rc)"
_rc=0; di deps frob >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps took a word other than install (exit $_rc)"
rm -f "$DLOG" "$DHAVE-a"
di deps install >"$T/di.out" 2>&1 \
  || fail "deps install failed: $(cat "$T/di.out")"
[ -e "$DHAVE-a" ] || fail "deps install did not install the missing dep"
grep -qx 'sudo apt-get install pkg-a' "$DLOG" \
  || fail "deps install did not run sudo apt-get: $(cat "$DLOG" 2>/dev/null)"
grep -q 'needs root' "$T/di.out" \
  || fail "deps install did not say it needs root: $(cat "$T/di.out")"

# install, off a terminal, with the dep missing: FAILS before placing
# anything, naming the command, and runs no apt.
rm -f "$DLOG" "$DHAVE-a"
D2=$T/dest2
_rc=0
env DESTDIR="$D2" PATH="$DPATH" NO_COLOR=1 \
  sh "$ST/setup.sh" install --system </dev/null >"$T/i.out" 2>&1 || _rc=$?
[ "$_rc" != 0 ] || fail "install passed with a runtime dep missing"
grep -q 'deps install (it needs root' "$T/i.out" \
  || fail "install off a terminal did not name the remedy: $(cat "$T/i.out")"
[ ! -e "$DLOG" ] || fail "install off a terminal ran apt: $(cat "$DLOG")"
[ ! -e "$D2/opt/mux" ] || fail "install placed the payload before its deps"
# Under an integrator it only warns, and installs.
_rc=0
env DEPS_INTEGRATOR=drydock DESTDIR="$D2" PATH="$DPATH" NO_COLOR=1 \
  sh "$ST/setup.sh" install --system </dev/null >"$T/i.out" 2>&1 || _rc=$?
[ "$_rc" = 0 ] || fail "install under an integrator failed: $(cat "$T/i.out")"
grep -q 'WARNING: missing runtime dep' "$T/i.out" \
  || fail "install under an integrator did not warn: $(cat "$T/i.out")"
[ ! -e "$DLOG" ] || fail "install under an integrator ran apt"
# check's FAIL names the remedy.
_rc=0
env DESTDIR="$D2" NO_COLOR=1 sh "$ST/setup.sh" check --system \
  >"$T/c2" 2>&1 || _rc=$?
grep -q 'deps install' "$T/c2" \
  || fail "check's missing-dep FAIL names no remedy: $(cat "$T/c2")"

pass
