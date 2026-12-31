#!/bin/sh
# test/mux-orch.t - an ORCHESTRATED session (made by `mux agent ensure`)
# never starts an agent of its own, on any later build, until a human at a
# terminal says otherwise. See lib/mux-orch_lib.
#
# WHY: the layout's agent pane runs `claude --continue || claude` in the
# project root as the human, off the orchestrator's record, and `--continue`
# resumes the newest conversation there, which may be a worker's.
#
# tmux is stubbed, so no server starts.
set -eu
_name=mux-orch
. "$(dirname "$0")/harness_lib"

mkdir -p "$T/bin" "$T/conf/layouts" "$T/conf/profiles.d" "$T/proj"
cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
printf '%s\n' "$*" >>"$TMUXLOG"
case "$*" in
*list-sessions*|*has-session*) exit 1 ;;
*window_index*) printf '0\n' ;;
*pane_id*) printf '%%1\n' ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux"
TMUXLOG=$T/log; export TMUXLOG
PATH=$T/bin:$PATH; export PATH
printf 'window main\npane agent\n' >"$T/conf/layouts/t.layout"
printf 'layout  t\n' >"$T/conf/profiles.d/proj.profile"
ORCH=$MUX_STATE/orchestrated.global

go() {   # [args] -> stdout+stderr in $OUT, exit in $RC; stdin not a tty
  RC=0; : >"$TMUXLOG"
  OUT=$( cd "$T/proj" && env -u MUX_SHARE -u TMUX -u TMUX_PANE \
    MUX_DIR="$T/conf" MUX_CACHE="$T/cache" MUX_LOG="$T/mux.log" \
    "$HERE/bin/mux" go --no-attach "$@" 2>&1 </dev/null) || RC=$?
}

# --- the control: an unmarked session starts its agent --------------------
go
[ "$RC" = 0 ] || fail "the control build failed: $OUT"
grep -q 'claude --continue' "$TMUXLOG" || fail "the control build started
no agent, so nothing below could tell orchestrated from not: $(cat \
"$TMUXLOG")"
grep -q '@mux-orch' "$TMUXLOG" && fail "an unmarked session got the mark"

# --- marked: no agent, said once, and the bar's mark is set ---------------
mkdir -p "$MUX_STATE"
printf 'proj\n' >"$ORCH"
go
[ "$RC" = 0 ] || fail "an orchestrated build failed: $OUT"
grep -q 'claude' "$TMUXLOG" && fail "an orchestrated session started the
human's agent: $(grep claude "$TMUXLOG")"
case $OUT in
  *'proj is orchestrated'*'mux go --agent proj'*) ;;
  *) fail "skipping the agent was not said, with the way back: [$OUT]" ;;
esac
grep -q 'set-option -t =proj: @mux-orch 1' "$TMUXLOG" \
  || fail "the bar's orchestrated mark was not set: $(grep -n 'mux-orch' \
"$TMUXLOG" || echo '(no call)')"

# --- --agent is a human act: refused off a terminal, mark kept ------------
go --agent
[ "$RC" = 1 ] || fail "--agent off a terminal must refuse (1), got $RC: $OUT"
case $OUT in *terminal*) ;; *) fail "the refusal did not say why: $OUT" ;;
esac
grep -qxF proj "$ORCH" || fail "a refused --agent cleared the mark"
grep -q 'claude' "$TMUXLOG" && fail "a refused --agent started the agent"

# --- at a terminal it clears the mark and starts the agent ----------------
if [ -z "$T_PTY" ]; then
  printf 'note %s: no script(1), the --agent clear is unchecked\n' "$_name"
else
  : >"$TMUXLOG"
  t_pty "$T/pty.log" "cd '$T/proj' && env -u MUX_SHARE -u TMUX -u TMUX_PANE \
MUX_DIR='$T/conf' MUX_CACHE='$T/cache' MUX_LOG='$T/mux.log' \
'$HERE/bin/mux' go --no-attach --agent" >/dev/null 2>&1 || true
  grep -qxF proj "$ORCH" && fail "--agent at a terminal kept the mark"
  grep -q 'claude --continue' "$TMUXLOG" \
    || fail "--agent at a terminal did not start the agent"
fi

# --- --agent and --no-agent contradict -------------------------------------
go --agent --no-agent
[ "$RC" = 2 ] || fail "--agent --no-agent must be a usage error, got $RC"

# --- the lib: one line per name, idempotent, rename follows ---------------
# shellcheck source=/dev/null
. "$HERE/lib/mux-paths_lib"
# shellcheck source=/dev/null
. "$HERE/lib/mux-orch_lib"
: >"$ORCH"
mux_orch_mark a global; mux_orch_mark a global; mux_orch_mark b global
[ "$(grep -cxF a "$ORCH")" = 1 ] || fail "marking twice wrote two lines"
mux_orch_rename a c global
mux_orch_has a global && fail "a rename left the old name marked"
mux_orch_has c global || fail "a rename did not carry the mark"
mux_orch_clear b global
mux_orch_has b global && fail "clear left the name marked"
mux_orch_has c global || fail "clearing one name cleared another"
mux_orch_mark cab global
mux_orch_has ab global && fail "a name matched as a substring"
mux_orch_has c work && fail "a mark crossed into another partition"

# --- `mux why` shows it -----------------------------------------------------
printf 'proj\n' >"$ORCH"
_w=$( cd "$T/proj" && env -u MUX_SHARE -u TMUX -u TMUX_PANE \
  MUX_DIR="$T/conf" MUX_CACHE="$T/cache" "$HERE/bin/mux" why 2>&1 || true)
case $_w in
  *launch*'no agent'*orchestrated*) ;;
  *) fail "mux why did not show the orchestrated mark: [$_w]" ;;
esac

# --- the bar's mark: one fixed cell, measured by a REAL tmux ----------------
# Its width is held by the strip as MUX_BAR_MODE_W, so every branch must draw
# exactly that many columns or the bar's reserve is wrong in some sessions.
_cell=$(sed -n "s/^set -ga status-left '\(#{?@mux-orch,.*\)'\$/\1/p" \
  "$HERE/share/mux.tmux")
[ -n "$_cell" ] || fail "no session-mark cell found in share/mux.tmux"
_mw=$(sed -n 's/^MUX_BAR_MODE_W=\([0-9]*\)$/\1/p' \
  "$HERE/libexec/mux-agent-state-render")
[ -n "$_mw" ] || fail "no MUX_BAR_MODE_W in the render"
_so=$(tmux_fresh_socket muxorch)
_rt() { "$_realtmux" -u -L "$_so" -f /dev/null "$@"; }
_realtmux=$(PATH=$(printf '%s' "$PATH" | sed "s|$T/bin:||") command -v tmux)
_rt new-session -d -s m 'sleep 60'
_draw() { _rt display -p -t m: "|$_cell|"; }
_h=$(_draw)
_rt set -t m @mux-mode hybrid; _y=$(_draw)
_rt set -t m @mux-orch 1; _o=$(_draw)
# Killed through the REAL tmux: tmux_drop_socket asks PATH's, the stub.
_rt kill-server 2>/dev/null || :
tmux_drop_socket "$_so"
for _v in "human:$_h:  " "hybrid:$_y:◇ " "orchestrated:$_o:◆ "; do
  _k=${_v%%:*}; _r=${_v#*:}; _g=${_r#*:}; _r=${_r%%:*}
  case $_r in *"|$_g|") ;;
    *) fail "the $_k mark drew [$_r], want [$_g]" ;; esac
done
_cols=$(printf '%s\n%s\n%s\n' "${_h#*|}" "${_y#*|}" "${_o#*|}" \
  | python3 -c 'import sys,unicodedata as u
for l in sys.stdin.read().splitlines():
    t = l.rstrip("|")
    print(sum(2 if u.east_asian_width(c) in "WF" else 1 for c in t))' \
  | sort -u)
[ "$_cols" = "$_mw" ] || fail "the mark is not $_mw columns in every branch
(MUX_BAR_MODE_W): [$_cols]"

# --- the LEFT NAME, as shipped: full when unset, cut and padded when set,
# and NOTHING at a pad of 0 (the render gave the name up for the strip).
# The format is split over several -ga lines; tmux joins them as text.
_nm=$(awk "/^set -ga status-left '#\\{\\?#\\{==:#\\{@mux-sname-pad/{on=1}
  on && /^set -ga status-left '/ { sub(/^set -ga status-left '/, \"\")
    sub(/'\$/, \"\"); printf \"%s\", \$0
    if (\$0 ~ /session_name/) exit }" "$HERE/share/mux.tmux")
case $_nm in *session_name*) ;; *)
  fail "no left-name format found in share/mux.tmux: [$_nm]" ;; esac
_so=$(tmux_fresh_socket muxname)
_rt new-session -d -s a-session-name 'sleep 60'
_nd() { _rt display -p -t a-session-name: "|$_nm|"; }
_full=$(_nd)
_rt set -g @mux-sname-w 7 \; set -g @mux-sname-pad 9; _cut=$(_nd)
_rt set -g @mux-sname-w 0 \; set -g @mux-sname-pad 0; _none=$(_nd)
_rt kill-server 2>/dev/null || :
tmux_drop_socket "$_so"
[ "$_full" = '|a-session-name|' ] || fail "unset, the name drew [$_full]"
[ "$_cut" = '|a-sessi… |' ] || fail "cut, the name drew [$_cut]"
[ "$_none" = '||' ] || fail "at pad 0 the name still drew [$_none]"

pass
