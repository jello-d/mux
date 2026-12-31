#!/bin/sh
# mux agent open --keep-exit and mux agent exited, on a REAL tmux server:
# a dead pane and its exit status are tmux's to keep, so no stub can say
# whether mux asked for them correctly.
set -eu
_name=mux-agent-exited
. "$(dirname "$0")/harness_lib"

_so=$(tmux_fresh_socket muxexit)
t_trap 'tmux_drop_socket "$_so"'
_rt() { tmux -u -L "$_so" -f /dev/null "$@"; }
_rt new-session -d -s m -x 120 -y 20 'sleep 60'

# The caller's partition IS the scratch socket, so acting verbs do not
# cross: context-command names it.
mkdir -p "$T/conf"
printf '#!/bin/sh\nprintf "%%s\\n" %s\n' "$_so" >"$T/conf/ctx"
chmod +x "$T/conf/ctx"
printf 'context-command %s\n' "$T/conf/ctx" >"$T/conf/config"

run() {   # <args...> -> stdout in $OUT, exit in $RC
  RC=0
  OUT=$(env -u TMUX -u TMUX_PANE -u MUX_SHARE MUX_DIR="$T/conf" \
    "$HERE/bin/mux" agent "$@" 2>"$T/err") || RC=$?
}
jq() { printf '%s' "$OUT" | python3 -c "import json,sys
d = json.load(sys.stdin)
print($1)"; }
eq() { [ "$2" = "$3" ] || fail "$1: got [$2] want [$3]
mux stdout: ${OUT:-<nothing>}
mux stderr: $(cat "$T/err" 2>/dev/null || true)"; }

# --- --keep-exit: the pane stays, dead, with its status -----------------
# A command that exits AT ONCE is the race the placeholder start exists
# for: set the option after the command and nothing is left to read.
run open m --name quick --keep-exit --cmd 'exit 7'
eq open-rc "$RC:$(jq 'd["keep_exit"]')" 0:True
_w=$(jq 'd["window_id"]')
run exited m --window "$_w" -t 5
eq exited-rc "$RC:$(jq 'd["status"]')" 0:ok
eq exited-all "$(jq 'd["exited"]'):$(jq 'd["kept"]')" True:True
eq exited-status "$(jq 'd["panes"][0]["status"]')" 7
eq exited-signal "$(jq 'd["panes"][0]["signal"]')" None
eq exited-at "$(jq 'd["panes"][0]["at"] > 0')" True
# A SIGNAL is reported as one, with no status. AS TMUX SAYS IT: 3.6 gives
# the signal, 3.8a (the macOS runner) gives neither, and mux reports null
# rather than inventing one. Dead either way, and never a status.
run open m --name killed --keep-exit --cmd 'kill -TERM $$'
_wk=$(jq 'd["window_id"]')
run exited m --window "$_wk" -t 5
eq exited-sig "$(jq 'd["panes"][0]["dead"]'):$(jq \
  'd["panes"][0]["signal"] in (15, None)'):$(jq \
  'd["panes"][0]["status"]')" True:True:None

# -t WAITS for a pane that is still running when asked.
run open m --name slow --keep-exit --cmd 'sleep 2; exit 3'
_ws=$(jq 'd["window_id"]')
run exited m --window "$_ws" -t 8
eq waited "$RC:$(jq 'd["exited"]'):$(jq 'd["panes"][0]["status"]')" \
  0:True:3

# --- a LIVE pane: not exited; -t bounds the wait, timed-out is its own ---
run open m --name live --keep-exit --cmd 'sleep 60'
_wl=$(jq 'd["window_id"]')
run exited m --window "$_wl"
eq live-now "$RC:$(jq 'd["status"]'):$(jq 'd["exited"]')" 0:ok:False
eq live-dead "$(jq 'd["panes"][0]["dead"]')" False
run exited m --window "$_wl" -t 1
eq live-wait "$RC:$(jq 'd["status"]')" 1:timed-out
# --close NEVER closes a window with a live pane.
run exited m --window "$_wl" --close
eq live-close "$(jq 'd["closed"]')" False
_rt list-windows -t m -F '#{window_id}' | grep -qx "$_wl" \
  || fail "exited --close closed a window whose pane is alive"

# --- --close reaps a dead window, after answering ---------------------
run exited m --window "$_w" --close
eq close-rc "$RC:$(jq 'd["closed"]'):$(jq 'd["panes"][0]["status"]')" \
  0:True:7
_rt list-windows -t m -F '#{window_id}' | grep -qx "$_w" \
  && fail "exited --close left the dead window open"

# --- WITHOUT --keep-exit the window goes with its command ---------------
run open m --name gone --cmd 'sleep 60'
eq nokeep "$(jq 'd["keep_exit"]')" False
_wg=$(jq 'd["window_id"]')
run exited m --window "$_wg"
eq nokeep-kept "$(jq 'd["kept"]')" False

# --- usage ---------------------------------------------------------------
run exited m
eq usage-nowin "$RC" 2
run exited m --window "$_wl" -t x
eq usage-badt "$RC" 2
run exited m --window @999
eq unknown-win "$RC" 1

pass
