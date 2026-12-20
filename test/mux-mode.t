#!/bin/sh
# test/mux-mode.t - a SESSION's mode (human or hybrid): where a new session's
# comes from, `mux mode` setting and listing it, and the record a rebuild
# reads. Against a REAL tmux, because the facts under test are tmux's: a
# session option seen through a pane's format, and `=NAME` targets.
set -eu
_name=mux-mode
. "$(dirname "$0")/harness_lib"

command -v tmux >/dev/null 2>&1 || {
  printf 'skip %s (no tmux)\n' "$_name"; exit 0; }

# THE DEFAULT SOCKET IS SAFE HERE because the harness pins TMUX_TMPDIR into
# the scratch tree, so `global` (no -L) is a server of this test's own.
mkdir -p "$T/conf" "$T/proj" "$T/other"
CONF=$T/conf/config
eq() { [ "$2" = "$3" ] || fail "$1: got [$2] want [$3]
stdout: $OUT
stderr: $(cat "$T/err" 2>/dev/null)"; }
t_trap 'tmux -L global kill-server 2>/dev/null || true'

mx() {   # <dir> <args...> -> stdout in $OUT, exit in $RC
  RC=0
  _d=$1; shift
  OUT=$(cd "$_d" && env -u TMUX -u TMUX_PANE -u MUX_SHARE \
    MUX_DIR="$T/conf" MUX_LOG="$T/log" "$HERE/bin/mux" "$@" 2>"$T/err") \
    || RC=$?
}
live() {
  tmux -L global show-options -qv -t "=$1:" @mux-mode 2>/dev/null || true
}
rec() { awk -F'\t' -v n="$1" '$1==n{print $2}' \
  "$MUX_STATE/modes.global" 2>/dev/null || true; }

# --- OUT OF THE BOX A NEW SESSION IS human --------------------------------
: >"$CONF"
mx "$T/proj" go --no-agent --no-attach
eq build-rc "$RC" 0
eq default-human "$(live proj)" human
# AND NOTHING IS RECORDED: the record holds choices, so a later config
# change still reaches a session nobody set.
eq default-unrecorded "$(rec proj)" ''

# --- THE CONFIG DECIDES A NEW SESSION'S MODE ------------------------------
printf 'session-mode hybrid\n' >"$CONF"
mx "$T/other" go --no-agent --no-attach
eq config-hybrid "$(live other)" hybrid
# A PANE SEES IT, which is what the send gate reads.
eq pane-sees-mode \
  "$(tmux -L global display-message -p -t '=other:' '#{@mux-mode}')" hybrid

# AN INVALID VALUE IS human, never passed on.
printf 'session-mode open\n' >"$CONF"
tmux -L global kill-session -t =other
mx "$T/other" go --no-agent --no-attach
eq config-invalid-human "$(live other)" human

# --- `mux mode` READS --------------------------------------------------------
mx "$T" mode proj
eq read-rc "$RC" 0
eq read-out "$OUT" 'proj human'
mx "$T" mode nosuch
eq unknown-rc "$RC" 3

# --- TOWARD hybrid NEEDS A HUMAN ------------------------------------------
mx "$T" mode proj hybrid
eq relax-rc "$RC" 1
eq relax-unchanged "$(live proj)" human
mx "$T" mode proj hybrid --yes
eq relax-yes-notty-rc "$RC" 1
eq relax-yes-notty-unchanged "$(live proj)" human
if [ -z "$T_PTY" ]; then
  printf 'note %s: no script(1), the relax-allowed path is unchecked\n' \
    "$_name"
else
  t_pty "$T/pty.log" "cd '$T' && env -u TMUX -u TMUX_PANE -u MUX_SHARE \
MUX_DIR='$T/conf' MUX_LOG='$T/log' '$HERE/bin/mux' mode proj hybrid --yes" \
    >/dev/null 2>&1 || true
  eq relax-tty-live "$(live proj)" hybrid
  eq relax-tty-recorded "$(rec proj)" hybrid
fi

# --- TOWARD human IS FREE, and remembered ---------------------------------
tmux -L global set-option -t =proj: @mux-mode hybrid
mx "$T" mode proj human
eq tighten-rc "$RC" 0
eq tighten-live "$(live proj)" human
eq tighten-recorded "$(rec proj)" human
grep -q 'proj (global) -> human' "$T/log" \
  || fail "the mode change was not logged: $(cat "$T/log" 2>/dev/null)"

# --- THE RECORD WINS OVER THE CONFIG on a rebuild --------------------------
printf 'session-mode hybrid\n' >"$CONF"
tmux -L global kill-session -t =proj
mx "$T/proj" go --no-agent --no-attach
eq record-beats-config "$(live proj)" human
# ... and a session with no record takes the config.
tmux -L global kill-session -t =other
mx "$T/other" go --no-agent --no-attach
eq norecord-takes-config "$(live other)" hybrid

# --- sync RECORDS WHAT THE LIVE OPTION SAYS (the toggle key's half) --------
tmux -L global set-option -t =proj: @mux-mode hybrid
mx "$T" mode proj sync
eq sync-rc "$RC" 0
eq sync-recorded "$(rec proj)" hybrid
mx "$T" mode gone sync
eq sync-notlive-rc "$RC" 3

# --- --all REACHES EVERY SESSION, live or only recorded -------------------
mx "$T" mode --all human
eq all-rc "$RC" 0
eq all-proj "$(live proj)" human
eq all-other "$(live other)" human
eq all-other-recorded "$(rec other)" human
mx "$T" mode --all
eq all-list "$(printf '%s\n' "$OUT" | sort | tr '\n' ' ')" \
  'other human proj human '
mx "$T" mode --all hybrid
eq all-relax-rc "$RC" 1
eq all-relax-unchanged "$(live other)" human

# --- A RENAME CARRIES THE RECORD ------------------------------------------
mx "$T" rename proj proj2
eq rename-rc "$RC" 0
eq rename-recorded "$(rec proj2)" human
eq rename-old-gone "$(rec proj)" ''

pass
