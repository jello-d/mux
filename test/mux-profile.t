#!/bin/sh
# test/mux-profile.t - the profile/layout split. A PROFILE carries identity and
# appearance (root, theme, agent, notify) and NAMES an arrangement; a LAYOUT
# carries the arrangement (window/pane/bottom) and nothing else. A directive in
# the wrong file must fail loud rather than half-work, and `include` (which one
# recursive splice replaced) must point at the migrator.
#
# tmux is stubbed in $T/bin and logs the build calls, so no server is started
# and no real session is touched.
set -eu
_name=mux-profile
. "$(dirname "$0")/harness_lib"

mkdir -p "$T/bin" "$T/conf/layouts" "$T/conf/profiles.d" "$T/proj"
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

# go NAME... -> run `mux go`, echoing combined output; log reset each time.
go() {
  : >"$TMUXLOG"
  ( cd "$T/proj" && env -u MUX_SHARE -u TMUX MUX_DIR="$T/conf" \
    MUX_CACHE="$T/cache" "$HERE/bin/mux" go "$@" ) 2>&1
}
has() {  # LABEL PATTERN
  grep -q "$2" "$TMUXLOG" || fail "$1: no [$2] in the tmux log"
}
fails() { # LABEL WANT ARGS...
  _l=$1 _w=$2; shift 2
  _o=$(go "$@") && fail "$_l: expected a non-zero exit"
  case $_o in *"$_w"*) ;; *) fail "$_l: want [$_w], got [$_o]" ;; esac
}

# --- a profile may be nothing but a theme ----------------------------------
# The arrangement then comes from the shipped layouts/default, which is the
# whole point: a profile records a DEVIATION, not a whole session.
printf 'theme   cyan\n' >"$T/conf/profiles.d/themeonly.profile"
go themeonly >/dev/null || fail "a theme-only profile should build"
has themeonly-builds 'new-session -d -s themeonly'
has themeonly-bottom 'split-window -v -f'
has themeonly-theme  '@mux-theme cyan'

# --- a profile names a layout ----------------------------------------------
printf 'window solo\npane    agent\n' >"$T/conf/layouts/solo.layout"
printf 'layout  solo\nroot    %s\n' "$T/proj" \
  >"$T/conf/profiles.d/named.profile"
go named >/dev/null || fail "a profile naming a layout should build"
has named-window 'new-session -d -s named -n solo'
grep -q 'split-window -v -f' "$TMUXLOG" \
  && fail "named: the solo layout has no bottom, one was built anyway"

# --- a bottom may carry a COMMAND, and both halves reach tmux --------------
# `bottom MIN-MAX [CMD]` is the one build arm nothing exercised: every shipped
# layout declares a bare `bottom 5-10`, so the arm that appends a command had
# no fixture, and the height it uses had no assertion either. Both were
# measured as gaps while the build machinery moved into lib/mux-build_lib
# (2026-10-05), and they are the same gap: which end of the range reaches
# tmux, and whether the command does.
#
# NOT A HYPOTHETICAL DIRECTIVE. `mux save` WRITES this form, because
# emit_window reads the bottom pane's running command and emits
# `bottom <spec> <cmd>` whenever it is not a shell, so a round trip through
# save produces it. (The man page describes a bottom as a "shell pane" and
# says nothing about the command, which is a separate finding.)
printf 'window logs\npane\nbottom  4-9 tail -F /dev/null\n' \
  >"$T/conf/layouts/withcmd.layout"
printf 'layout  withcmd\nroot    %s\n' "$T/proj" \
  >"$T/conf/profiles.d/withcmd.profile"
go withcmd >/dev/null || fail "a bottom with a command should build"
has withcmd-max 'split-window -v -f -l 9 '
case "$(grep 'split-window -v -f' "$TMUXLOG")" in
  *'tail -F /dev/null'*) ;;
  *) fail \
    "the bottom's command never reached tmux: [$(grep 'split-window -v -f' \
  "$TMUXLOG")]" ;;
esac

# --- the split is enforced BOTH ways ---------------------------------------
printf 'window nope\npane\n' >"$T/conf/profiles.d/inprofile.profile"
fails arrangement-in-profile "belongs in a layout, not a profile" inprofile

printf 'theme red\nwindow w\npane\n' >"$T/conf/layouts/bad.layout"
printf 'layout  bad\n' >"$T/conf/profiles.d/inlayout.profile"
fails identity-in-layout "belongs in a profile, not a layout" inlayout

# --- retired syntax points at the fix, it does not silently ignore ---------
printf 'include shapes/code\n' >"$T/conf/profiles.d/legacy.profile"
fails include-retired "mux-migrate-profiles" legacy

# --- a named layout that does not exist fails loud -------------------------
printf 'layout  ghost\n' >"$T/conf/profiles.d/ghost.profile"
fails missing-layout "no layout: ghost" ghost

# --- the context's agent and layout are DEFAULTS, not decoration -----------
# Both were documented context keys that did nothing until they were wired:
# `agent` fell through to a hardcoded claude and `layout` to a hardcoded
# default, so a context could say either and be silently ignored.
mkdir -p "$T/conf/partitions"
printf 'agent gemini\nlayout logs\n' >"$T/conf/partitions/global.partition"
printf 'theme cyan\n' >"$T/conf/profiles.d/ctxdefault.profile"
go ctxdefault >/dev/null || fail "a context-defaulted session should build"
has ctx-layout 'new-window -a -t ctxdefault: -n logs'
has ctx-agent 'gemini'
# ... and a profile still overrides the context.
printf 'theme cyan\nagent claude\nlayout default\n' \
  >"$T/conf/profiles.d/ctxdefault.profile"
go ctxdefault >/dev/null || fail "a profile override should build"
grep -q 'new-window .* -n logs' "$TMUXLOG" \
  && fail "the profile's layout did not override the context's"
rm -f "$T/conf/partitions/global.partition"

# --- a pre-rename .profile-less <name>.layout is still READ, with a warning -
# Transitional: deploying a new mux and converting a config are separate acts.
printf 'theme   green\n' >"$T/conf/old.layout"
_o=$(go old) || fail "a pre-rename .layout should still build"
case $_o in
  *"pre-rename"*) ;;
  *) fail "a pre-rename .layout must warn, got [$_o]" ;;
esac
has legacy-builds '@mux-theme green'

# --- A BUILD MUST NOT EAT THE PROFILE IT READ ---------------------------
# The go path writes a temp copy of a profile ROW and must clean it up: one
# anonymous /tmp file per `mux go` leaked for as long as rows have existed,
# 883 of them on the author's box, and nothing can prune an anonymous one.
#
# THE DANGEROUS HALF IS THE OTHER CASE, which is why this is asserted rather
# than left to the leak count: with no row, the same variable holds the
# USER'S OWN breakout file, so a cleanup written one line wider deletes a
# config file on every build. A leak costs disk; this costs work.
printf 'theme   cyan\n' >"$T/conf/profiles.d/survivor.profile"
go survivor >/dev/null || fail "the survivor profile should build"
[ -f "$T/conf/profiles.d/survivor.profile" ] \
  || fail "mux go DELETED the profile it was given, which is a user's
config file and not mux's to remove"
[ -s "$T/conf/profiles.d/survivor.profile" ] \
  || fail "mux go emptied the profile it was given"

# AND THE ROW TEMP IS GONE, which is the leak itself. Counted in a TMPDIR of
# our own, because /tmp holds every other program's scratch and an anonymous
# name is exactly what makes a leak unattributable.
mkdir -p "$T/leak"
printf 'rowprof root=%s\n' "$T/proj" >"$T/conf/profiles"
( cd "$T" && env -u TMUX -u TMUX_PANE -u MUX_SHARE PATH="$T/bin:$PATH" \
  HOME="$T/home" TMPDIR="$T/leak" MUX_DIR="$T/conf" MUX_CACHE="$T/cache" \
  MUX_STATE="$T/state" TMUXLOG="$T/log" "$HERE/bin/mux" go rowprof ) \
  >/dev/null 2>&1 || :
_lk=$(find "$T/leak" -maxdepth 1 -name 'tmp.*' 2>/dev/null | wc -l)
[ "$_lk" -eq 0 ] || fail "a build left $_lk scratch file(s) in TMPDIR; an
anonymous /tmp file is indistinguishable from every other program's and so
can never be pruned"

# AND A MALFORMED ROW IS THE CASE THAT ACTUALLY LEAKED, which is why it has
# its own assertion: the row temp exists before the row is PARSED, so a
# refusal between those two points leaves it behind. The first version of
# the fix armed its trap after the second temp was made and missed exactly
# this, on the input a user is likeliest to have.
rm -f "$T/leak"/tmp.*
printf 'badrow notapair\n' >"$T/conf/profiles"
( cd "$T" && env -u TMUX -u TMUX_PANE -u MUX_SHARE PATH="$T/bin:$PATH" \
  HOME="$T/home" TMPDIR="$T/leak" MUX_DIR="$T/conf" MUX_CACHE="$T/cache" \
  MUX_STATE="$T/state" TMUXLOG="$T/log" "$HERE/bin/mux" go badrow ) \
  >"$T/badout" 2>&1 && fail "a malformed profiles row should not build"
case $(cat "$T/badout") in
  (*'bad pair'*) ;;
  (*) fail "a malformed row did not say so: [$(cat "$T/badout")]" ;;
esac
_lk=$(find "$T/leak" -maxdepth 1 -name 'tmp.*' 2>/dev/null | wc -l)
[ "$_lk" -eq 0 ] || fail "a REFUSED build left $_lk scratch file(s): the row
temp is created before the row is parsed, so the cleanup has to be armed
before the parse rather than after the next temp"

pass
