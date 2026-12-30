#!/bin/sh
# test/mux-theme-hash.t - a session with no `theme` of its own gets one derived
# from its NAME, so a project wears a stable colour with nothing configured.
# Pinning a colour was the single most common reason to write a profile at all.
#
# The contract is STABILITY, not uniqueness: the same name must always land on
# the same theme (you learn "api is the green one"), and two names colliding is
# accepted and fixed with `mux theme`. Priority: an explicit theme in the
# profile wins, then the context's, then this, then the global default.
#
# tmux is stubbed, so no server is started.
set -eu
_name=mux-theme-hash
. "$(dirname "$0")/harness_lib"

mkdir -p "$T/bin" "$T/conf/partitions" "$T/conf/profiles.d" "$T/proj"
cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
printf '%s\n' "$*" >>"$TMUXLOG"
case "$*" in
*list-sessions*|*has-session*) exit 1 ;;
*window_index*) printf '0\n' ;;
*pane_id*)      printf '%%1\n' ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux"
TMUXLOG=$T/log; export TMUXLOG
PATH=$T/bin:$PATH; export PATH

# themeof NAME -> the theme mux set on the session, or empty. `new --force` is
# the vehicle: a typed name nothing knows is refused by design, and --force
# keeps a repeated call from tripping the already-bound guard.
themeof() {
  : >"$TMUXLOG"
  ( cd "$T/proj" && env -u MUX_SHARE -u TMUX MUX_DIR="$T/conf" \
    MUX_CACHE="$T/cache" "$HERE/bin/mux" new --force "$@" ) \
    >/dev/null 2>&1 || fail "mux new $* exited $?"
  awk '/@mux-theme /{print $NF; exit}' "$TMUXLOG"
}

# --- derived, and STABLE ----------------------------------------------------
_a=$(themeof alpha)
[ -n "$_a" ] || fail "no theme derived for an unconfigured session"
_a2=$(themeof alpha)
[ "$_a" = "$_a2" ] || fail "unstable: alpha got [$_a] then [$_a2]"

# A different name generally lands elsewhere. Not guaranteed for any given
# pair (collisions are accepted), so assert over a spread instead: several
# distinct names must not all collapse onto one theme.
_seen=$(for _n in alpha bravo charlie delta echo foxtrot; do
  themeof "$_n"
done | sort -u | grep -c .)
[ "$_seen" -ge 3 ] \
  || fail "6 names produced only $_seen distinct themes; hash is degenerate"

# --- the derived theme must be a REAL one -----------------------------------
[ -n "$(MUX_DIR=$T/conf; . "$HERE/lib/mux-data_lib"
  MUX_SHARE=$HERE/share mux_data_find themes "$_a" .theme)" ] \
  || fail "derived theme [$_a] is not a themes/*.theme that exists"

# --- an explicit theme in the profile wins ----------------------------------
# `go` here, not `new`: the breakout profile IS the evidence this name exists,
# so it resolves at step 3 and never reaches the refusal.
printf 'theme   red\n' >"$T/conf/profiles.d/pinned.profile"
: >"$TMUXLOG"
( cd "$T/proj" && env -u MUX_SHARE -u TMUX MUX_DIR="$T/conf" \
  MUX_CACHE="$T/cache" "$HERE/bin/mux" go pinned ) >/dev/null 2>&1 \
  || fail "mux go pinned exited $?"
_p=$(awk '/@mux-theme /{print $NF; exit}' "$TMUXLOG")
[ "$_p" = red ] || fail "explicit theme lost: got [$_p], want red"

# --- `derive off` falls back to the context's own theme ---------------------
# Set EXPLICITLY on the session rather than left to a global tmux option: with
# themes/defaults retired nothing pushes @theme-default any more, so the
# resolved context theme is the answer and mux records it.
printf 'theme purple\nderive off\n' >"$T/conf/partitions/global.partition"
_o=$(themeof offcase)
[ "$_o" = purple ] || fail "derive off should give the context theme: [$_o]"
# ... and turning it back on resumes the SAME colour the name had before.
# No `theme` key: an explicitly configured context theme now BEATS the hash,
# so setting one here would defeat the thing under test.
printf 'derive hash\n' >"$T/conf/partitions/global.partition"
_a3=$(themeof alpha)
[ "$_a3" = "$_a" ] || fail "derive re-enabled: got [$_a3], want [$_a]"

pass
