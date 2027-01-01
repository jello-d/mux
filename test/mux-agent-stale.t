#!/bin/sh
# test/mux-agent-stale.t - mux-agent-stale_lib: a `working` record whose
# turn ended with no hook (an interrupt fires none) is recognised from the
# agent's own busy marker and its CPU, twice, and nothing else is.
#
# The agent is a REAL process named like one (t_fake_agent), because the
# lib finds it through `ps`; its CPU comes from a fabricated /proc
# (MUX_HUM_PROC), so the threshold is exercised on cue. tmux is a stub:
# `display-message` names that process as the pane's, `capture-pane`
# prints $T/screen and counts itself.
set -eu
_name=mux-agent-stale
. "$(dirname "$0")/harness_lib"

MUX_SHARE=$HERE/share MUX_DIR=$T/conf
export MUX_SHARE MUX_DIR
mkdir -p "$T/bin" "$MUX_DIR"
t_fake_agent claude
( exec "$T/bin/claude" 600 ) &
APID=$!
# t_trap, never a bare trap: that would replace the harness's own cleanup.
_ak=$APID; t_trap "kill $_ak 2>/dev/null || :"
export APID

cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
case $* in
*display-message*) printf '%s\n' "${PANE_PID:-$APID}" ;;
*capture-pane*) printf 'x\n' >>"$T/captures"; cat "$T/screen" ;;
esac
EOF
chmod +x "$T/bin/tmux"
PATH=$T/bin:$PATH
export T PATH

for _l in mux-exit_lib mux-conf_lib mux-data_lib mux-agentfile_lib \
    mux-deliver_lib mux-agent-stale_lib; do
  . "$HERE/lib/$_l"
done

eq() { [ "$2" = "$3" ] || fail "$1: got [$2] want [$3]"; }
P=$T/proc
MUX_HUM_PROC=$P
export MUX_HUM_PROC
cpu() {   # JIFFIES: the agent's utime, stime 0
  mkdir -p "$P/$APID"
  printf '%s (claude) S 1 1 1 0 -1 0 0 0 0 0 %s 0 0 0\n' "$APID" "$1" \
    >"$P/$APID/stat"
}
busy() {   # over an empty box, so the box never masks the marker
  printf 'thinking\n\342\224\200\n\342\235\257 \n\342\224\200\n' >"$T/screen"
  printf '  esc to interrupt\n' >>"$T/screen"
}
# The box as Claude Code draws it: rules above and below the input line.
quiet() {   # [DRAFT]
  printf '\342\224\200\n\342\235\257 %s\n\342\224\200\n' "${1:-}" >"$T/screen"
  printf '  ? for shortcuts\n' >>"$T/screen"
}
captures() {
  if [ -f "$T/captures" ]; then wc -l <"$T/captures" | tr -d ' '
  else echo 0; fi
}

D=$T/run/mux/agent-state/live
REC=$D/3
EP=1000
st() {   # NOW -> yes|no
  if mux_agent_stale "$REC" live "$1"; then echo yes; else echo no; fi
}
fresh() {
  rm -f "$REC.stale" "$T/captures"
  agent_rec "$REC" "${1:-working}" %3 "$EP" sess
  cpu 500
}

# YOUNG: a turn start may write `working` before the marker draws.
fresh; quiet
eq stale-young "$(st $((EP + 4)))" no
[ ! -e "$REC.stale" ] || fail "stale-young: a young record left a sighting"
eq stale-young-no-capture "$(captures)" 0

# SHOWN: a running turn, marked as checked so the next look waits.
fresh; busy
eq stale-shown "$(st $((EP + 10)))" no
eq stale-shown-mark "$(cat "$REC.stale")" "$((EP + 10)) - $EP"
eq stale-throttled "$(st $((EP + 11)))" no
eq stale-throttle-no-capture "$(captures)" 1

# ABSENT TWICE, CPU idle: the turn is over. Once is only a sighting.
fresh; quiet
eq stale-first "$(st $((EP + 10)))" no
eq stale-first-mark "$(cat "$REC.stale")" "$((EP + 10)) 500 $EP"
eq stale-too-soon "$(st $((EP + 12)))" no
eq stale-second "$(st $((EP + 13)))" yes
[ ! -e "$REC.stale" ] || fail "stale-second: the sighting outlived its use"

# A DRAFT IN THE BOX hides the marker for the whole turn (measured on
# Claude Code): an absent marker over one is no sighting at all.
fresh; quiet draft
eq stale-draft "$(st $((EP + 10)))" no
eq stale-draft-mark "$(cat "$REC.stale")" "$((EP + 10)) - $EP"
eq stale-draft-second "$(st $((EP + 13)))" no
# No box on screen at all (a dialog over it): cannot tell either.
fresh; printf 'some dialog\n' >"$T/screen"
st $((EP + 10)) >/dev/null
eq stale-no-box "$(st $((EP + 13)))" no

# ABSENT TWICE, CPU busy: a turn between draws, not over.
fresh; quiet
st $((EP + 10)) >/dev/null
cpu 900
eq stale-busy-cpu "$(st $((EP + 13)))" no
eq stale-busy-remarks "$(cat "$REC.stale")" "$((EP + 13)) 900 $EP"

# SHOWN BETWEEN: an absent, then a shown, then an absent is a first again.
fresh; quiet
st $((EP + 10)) >/dev/null
busy; st $((EP + 13)) >/dev/null
quiet
eq stale-reshown "$(st $((EP + 16)))" no

# A SIGHTING OF AN EARLIER SPELL: the epoch moved, so it is a first.
fresh; quiet
printf '%s 500 %s\n' "$((EP + 10))" 900 >"$REC.stale"
eq stale-other-epoch "$(st $((EP + 13)))" no

# A JUNK SIGHTING is no sighting, and no arithmetic error.
fresh; quiet
printf '%s x7 %s\n' "$((EP + 10))" "$EP" >"$REC.stale"
eq stale-junk "$(st $((EP + 13)))" no

# NOT WORKING: nothing to end, and an old sighting is dropped.
fresh idle; quiet
printf '%s 500 %s\n' "$((EP + 10))" "$EP" >"$REC.stale"
eq stale-idle "$(st $((EP + 13)))" no
[ ! -e "$REC.stale" ] || fail "stale-idle: the sighting outlived the turn"

# NO /proc: two absent sightings stand alone.
fresh; quiet
MUX_HUM_PROC=$T/noproc
eq stale-noproc-first "$(st $((EP + 10)))" no
eq stale-noproc-mark "$(cat "$REC.stale")" "$((EP + 10)) ? $EP"
eq stale-noproc-second "$(st $((EP + 13)))" yes
MUX_HUM_PROC=$P

# NO AGENT under the pane: cannot tell, so not stale. A plain process,
# never pid 1: in a pid namespace that is the jail, with claude under it.
fresh; quiet
( exec sleep 600 ) &
PANE_PID=$!; export PANE_PID
_ak="$_ak $PANE_PID"; t_trap "kill $_ak 2>/dev/null || :"
st $((EP + 10)) >/dev/null
eq stale-no-agent "$(st $((EP + 13)))" no
[ ! -e "$REC.stale" ] || fail "stale-no-agent-mark: a pane with no agent
kept a sighting: $(cat "$REC.stale")"
unset PANE_PID

# AN AGENT THAT DECLARES NO MARKER cannot be read: never at a prompt, and
# its screen is not even captured.
quiet; rm -f "$T/captures"
if mux_agent_at_prompt live %3 gemini; then
  fail "at-prompt-undeclared: an agent with no busy marker read as idle"
fi
eq at-prompt-undeclared-no-capture "$(captures)" 0
if ! mux_agent_at_prompt live %3 claude; then
  fail "at-prompt-absent: claude with no marker on screen read as busy"
fi
busy
if mux_agent_at_prompt live %3 claude; then
  fail "at-prompt-shown: claude's marker on screen read as idle"
fi
: >"$T/screen"
if mux_agent_at_prompt live %3 claude; then
  fail "at-prompt-empty: an empty capture read as idle"
fi

# AN AGENT THAT DRAWS NO BOX mux can read (no `input` line): the marker
# alone decides.
mkdir -p "$MUX_DIR/agents"
printf 'busy    esc to interrupt\n' >"$MUX_DIR/agents/plain.agent"
printf 'all done\n' >"$T/screen"
mux_agent_at_prompt live %3 plain || fail "at-prompt-no-input-box: an agent
with a marker and no box was never at its prompt"

# THE MARKER ALONE (what `interrupt` asks: the box may hold the prompt
# the interrupt put back): shown, absent whatever the box, unknown when
# undeclared or unreadable.
busy
eq marker-shown "$(mux_agent_marker live %3 claude)" shown
quiet draft
eq marker-absent-over-draft "$(mux_agent_marker live %3 claude)" absent
eq marker-undeclared "$(mux_agent_marker live %3 gemini)" unknown
: >"$T/screen"
eq marker-empty-capture "$(mux_agent_marker live %3 claude)" unknown


# --- A PROMPT NO HOOK REPORTED (agy fires none at one) --------------------
# Its `ask` marker on screen answers 2, with the agent's pid for `.ask`,
# ahead of every stale question (its busy marker shows there too).
t_fake_agent agy
( exec "$T/bin/agy" 600 ) &
GPID=$!
_ak="$_ak $GPID"; t_trap "kill $_ak 2>/dev/null || :"
PANE_PID=$GPID; export PANE_PID
asks() {
  printf 'Run this command?\n> 1. Yes, run command\n' >"$T/screen"
  printf 'esc to cancel   \342\232\221 1 needs you\n' >>"$T/screen"
}
ask_rc() {   # NOW -> mux_agent_stale's status
  _r=0; mux_agent_stale "$REC" live "$1" || _r=$?; echo "$_r"
}
fresh; asks
MUX_STALE_ASKER=
mux_agent_stale "$REC" live $((EP + 10)) && _ar=0 || _ar=$?
eq ask-rc "$_ar" 2
eq ask-pid "$MUX_STALE_ASKER" "$GPID"
[ ! -e "$REC.stale" ] || fail "ask-no-sighting: a prompt left a sighting"
# Young: not asked, as for the stale check.
fresh; asks
eq ask-young "$(ask_rc $((EP + 4)))" 1
# Its turn without a prompt: busy, not asking.
fresh; printf '\342\224\200\n> \n\342\224\200\nesc to cancel\n' >"$T/screen"
eq ask-busy "$(ask_rc $((EP + 10)))" 1
eq asking-absent "$(mux_agent_asking live %3 agy)" absent
asks
eq asking-shown "$(mux_agent_asking live %3 agy)" shown
# Claude declares no `ask`: the same words on its screen are no prompt.
eq asking-undeclared "$(mux_agent_asking live %3 claude)" unknown
PANE_PID=$APID
fresh; asks; printf '  esc to interrupt\n' >>"$T/screen"
eq ask-claude "$(ask_rc $((EP + 10)))" 1
: >"$T/screen"
eq asking-empty-capture "$(mux_agent_asking live %3 agy)" unknown
unset PANE_PID

pass
