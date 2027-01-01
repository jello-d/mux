#!/bin/sh
# test/mux-agent-deliver.t - putting a message into an agent's input box
# (mux-deliver_lib), the queue that holds one for a turn's end, and the
# cause a turn start records.
#
# THE STUB IS AN INPUT BOX, not a recorder: it holds a draft and a one-slot
# stash and behaves as MEASURED on Claude Code, including the trap the lib
# exists to avoid (the stash key on an EMPTY box pops the old draft). A
# recorder would pass a lib that pressed the stash key blind.
set -eu
_name=mux-agent-deliver
. "$(dirname "$0")/harness_lib"

MUX_SHARE=$HERE/share MUX_DIR=$T/conf
export MUX_SHARE MUX_DIR
TX=$T/tx; mkdir -p "$TX" "$T/bin" "$MUX_DIR"
export TX
: >"$TX/box"; : >"$TX/stash"; : >"$TX/submitted"; : >"$TX/keys"

cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
# An input box. $TX/box is the draft, $TX/stash the one stashed draft.
_j=$*
case $_j in
*capture-pane*)
  # The box as Claude Code draws it: a rule, the prompt line (a no-break
  # space and the cursor when empty), continuation lines, a rule, a footer.
  # A PAST prompt above it opens with the same marker, which is why the lib
  # reads the LAST one.
  printf '\342\235\257 an old prompt from the transcript\n\n'
  printf '%s\n' '────────'
  # WITH ATTRIBUTES, as `capture-pane -e` gives them. MEASURED: an empty box
  # shows a DIM placeholder with the cursor a REVERSE cell over its first
  # letter; a draft is plain text with the cursor a reverse space after it.
  if [ -s "$TX/box" ]; then
    # The marker built by printf: sed reads no octal escapes.
    _m=$(printf '\033[39m\342\235\257\302\240')
    _c=$(printf '\033[7m \033[0m')
    sed "1s/^/$_m/; 1s/\$/$_c/; 2,\$s/^/  /" "$TX/box"
  else
    printf '\033[39m\342\235\257\302\240\033[7mO\033[0;2m'
    printf 'nce fixed, send a message\033[0m\n'
  fi
  printf '%s\n' '────────' '  footer text'
  ;;
*send-keys*)
  _k=${_j#*-t }; _k=${_k#* }
  for _key in $_k; do
    printf '%s\n' "$_key" >>"$TX/keys"
    case $_key in
    C-s)
      if [ -s "$TX/box" ]; then mv "$TX/box" "$TX/stash"; : >"$TX/box"
      elif [ -s "$TX/stash" ]; then mv "$TX/stash" "$TX/box"; : >"$TX/stash"
      fi ;;
    Enter)
      if [ -s "$TX/box" ]; then
        { cat "$TX/box"; echo; echo '--'; } >>"$TX/submitted"; : >"$TX/box"
        if [ -s "$TX/stash" ]; then
          mv "$TX/stash" "$TX/box"; : >"$TX/stash"
        fi
      fi ;;
    esac
  done ;;
*load-buffer*) cat >"$TX/buf" ;;
*paste-buffer*) cat "$TX/buf" >>"$TX/box" ;;
*delete-buffer*) ;;
*'#{pane_pid}'*) printf '%s\n' "${PANEPID:-}" ;;
*'#{@mux-control}'*) printf '\t%s\n' "${MODE:-hybrid}" ;;
*'#{window_index} #{session_name}'*) printf '0 sess\n' ;;
*run-shell*)
  printf '%s\n' "$_j" >>"$TX/runshell"
  _c=${_j#*-b }
  sh -c "$_c" ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux"
PATH=$T/bin:$PATH
export PATH

# A process the scan names `claude`, under this shell.
t_fake_agent claude
( exec "$T/bin/claude" 120 ) &
_AP=$!
t_trap "kill $_AP 2>/dev/null || true"
PANEPID=$$
export PANEPID

for _l in mux-exit_lib mux-conf_lib mux-data_lib mux-agentfile_lib \
    mux-agent-state_lib mux-deliver_lib mux-log_lib; do
  . "$HERE/lib/$_l"
done
MUX_LOG=$T/log
export MUX_LOG

eq() { [ "$2" = "$3" ] || fail "$1: got [$2] want [$3]"; }
box() { cat "$TX/box"; }
setbox() { printf '%s' "$1" >"$TX/box"; }

# THE AGENT SET IS NEVER EMPTY: with no definitions found (a helper run
# without MUX_SHARE), claude is still known, or no agent is ever found.
eq agentset-shipped "$(mux_agent_set)" " claude gemini "
eq agentset-none "$(MUX_SHARE=$T/none MUX_DIR=$T/none mux_agent_set)" \
  " claude "

# --- the definition is DATA ----------------------------------------------
eq def-stash "$(mux_agent_def claude key stash)" C-s
eq def-submit "$(mux_agent_def claude key submit)" Enter
eq def-input "$(mux_agent_def claude input)" '❯'
eq def-none "$(mux_agent_def claude key nonesuch)" ''
eq def-noagent "$(mux_agent_def nonesuch key stash)" ''
eq agent-found "$(mux_dlv_agent s %1)" claude
# The agent may BE the pane's process: tmux execs a plain command directly.
eq agent-is-the-pane "$(PANEPID=$_AP; export PANEPID; mux_dlv_agent s %1)" \
  claude

# --- the box is READ -----------------------------------------------------
setbox ''
eq box-empty "$(mux_dlv_box s %1 claude)" empty
setbox 'half a thought'
eq box-text "$(mux_dlv_box s %1 claude)" text
# TEXT ON A CONTINUATION LINE ONLY is still a draft.
printf '\nsecond line\n' >"$TX/box"
eq box-continuation "$(mux_dlv_box s %1 claude)" text
# An agent that declares no input marker cannot be read.
eq box-undeclared "$(mux_dlv_box s %1 gemini)" unknown
eq box-noagent "$(mux_dlv_box s %1 '')" unknown

# --- an empty box: pasted and submitted, nothing stashed ------------------
: >"$TX/keys"; : >"$TX/submitted"; : >"$TX/stash"
setbox ''
printf 'an old stash\n' >"$TX/stash"
mux_dlv_send s %1 claude 'the message' || fail "send failed: $MUX_DLV_WHY"
eq empty-stashed "$MUX_DLV_STASHED" 0
grep -qx 'C-s' "$TX/keys" \
  && fail "the stash key was pressed on an EMPTY box, which pops a stash"
eq empty-submitted "$(sed -n 1p "$TX/submitted")" 'the message'
# The older stash was never touched, so the agent restored it on submit.
eq empty-old-stash "$(box)" 'an old stash'

# --- a DRAFT is set aside, the message goes alone, the draft comes back ---
: >"$TX/keys"; : >"$TX/submitted"; : >"$TX/stash"
setbox 'my half-typed'
mux_dlv_send s %1 claude 'from a peer' || fail "send failed: $MUX_DLV_WHY"
eq draft-stashed "$MUX_DLV_STASHED" 1
eq draft-box-seen "$MUX_DLV_BOX" text
eq draft-submitted "$(sed -n 1p "$TX/submitted")" 'from a peer'
eq draft-restored "$(box)" 'my half-typed'

# --- no stash key: REFUSED rather than merged ------------------------------
mkdir -p "$MUX_DIR/agents"
printf 'go claude\ninput ❯\ninput-end ─\n' >"$MUX_DIR/agents/plain.agent"
: >"$TX/submitted"
setbox 'my draft'
if mux_dlv_send s %1 plain 'from a peer'; then
  fail "a box holding a draft took a paste with no way to set it aside"
fi
eq nostash-why "$(case $MUX_DLV_WHY in (*'no stash key'*) echo y ;; esac)" y
eq nostash-box "$(box)" 'my draft'
eq nostash-nothing "$(cat "$TX/submitted")" ''

# --- the QUEUE: enqueue, then the turn's end delivers it ------------------
# A pane mid-turn, a queued message, then the idle that ends the turn. The
# flush runs through tmux run-shell, as it does live.
# A message is NUMBERED before it is queued (mux_dlv_reserve), so a send can
# sign the text with its own id: enq does both, and answers the id.
enq() {   # <pane> <from> <text>
  _es=$(mux_dlv_reserve global "$1") || return 1
  mux_dlv_enqueue global "$1" "$_es" "$2" "$3" || return 1
  printf '%s-%s' "${1#%}" "$_es"
}
REC=$XDG_RUNTIME_DIR/mux/agent-state/global/4
agent_rec "$REC" working %4 100 sess
_id=$(enq %4 'global::peer @2' 'queued one')
eq q-id "$_id" 4-1
_id2=$(enq %4 - 'queued two')
eq q-id2 "$_id2" 4-2
QD=$XDG_RUNTIME_DIR/mux/send-queue/global/4
eq q-oldest "$(mux_dlv_oldest "$QD")" 1
: >"$TX/submitted"; setbox 'typing at the bell'; : >"$TX/stash"
TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
  "$HERE/libexec/mux-agent-state-emit" idle --source Stop \
  </dev/null >/dev/null 2>"$T/emit.err" || fail "emit: $(cat "$T/emit.err")"
[ -s "$TX/runshell" ] || fail "the idle started no flush"
# The flush runs in the server, so it is handed what locates mux: every
# name on mux-hookenv_lib's list that is set here (MUX_STATE, MUX_AUDIT,
# HOME are, by the harness).
. "$HERE/lib/mux-hookenv_lib"
for _fv in $(mux_hookenv_forward); do
  eval "_fs=\${$_fv+x}"
  [ -z "$_fs" ] || grep -q " $_fv='" "$TX/runshell" \
    || fail "the flush was not handed $_fv: $(cat "$TX/runshell")"
done
grep -q " MUX_STATE='$T/state' " "$TX/runshell" \
  || fail "the flush was handed the wrong MUX_STATE"
# ONE message per turn end: the second waits for the next.
eq q-delivered "$(sed -n 1p "$TX/submitted")" 'queued one'
eq q-only-one "$(grep -c -- '^--$' "$TX/submitted" || true)" 1
eq q-draft-back "$(box)" 'typing at the bell'
[ ! -e "$QD/1" ] || fail "the delivered message is still queued"
[ -e "$QD/2" ] || fail "the second message was lost"
# Each has a FATE a sender can ask for (mux agent queue --id).
case $(mux_dlv_fate "$QD" 1) in
  'delivered '[0-9]*) ;;
  *) fail "the delivered message's fate: [$(mux_dlv_fate "$QD" 1)]" ;;
esac
eq q-fate-waiting "$(mux_dlv_fate "$QD" 2)" queued
eq q-fate-never "$(mux_dlv_fate "$QD" 9)" ''
# In flight (renamed to .sending) is still queued, but an id past the
# counter was never issued, in flight or not.
mv "$QD/2" "$QD/.sending"
eq q-fate-flight "$(mux_dlv_fate "$QD" 2)" queued
eq q-fate-unissued "$(mux_dlv_fate "$QD" 9)" ''
mv "$QD/.sending" "$QD/2"
# The record is capped: the oldest fates go, the newest stay.
cp "$QD/.done" "$T/done.keep"
_i=0
while [ "$_i" -lt "$MUX_DLV_DONE_KEEP" ]; do
  _i=$((_i + 1)); printf '%s dropped 5\n' "$((_i + 100))"
done >>"$QD/.done"
mux_dlv_done "$QD" 999 dropped
eq q-fate-capped "$(wc -l <"$QD/.done" | tr -d ' ')" "$MUX_DLV_DONE_KEEP"
eq q-fate-aged-out "$(mux_dlv_fate "$QD" 1)" ''
case $(mux_dlv_fate "$QD" 999) in
  'dropped '[0-9]*) ;; *) fail "the newest fate was not kept" ;;
esac
cp "$T/done.keep" "$QD/.done"
# The reader's half, made deterministic: the writer settles and lets go
# just after the reader's first look at .done (about 1 read in 600 lands
# there), so only a second look can find the message.
_RQ=$T/race; mkdir -p "$_RQ"
printf '7\n' >"$_RQ/.seq"; printf 'x\n' >"$_RQ/.sending"
# A FILE marks the first look: the lib calls this inside $( ), so a
# counter in a variable would reset on every call.
_rlate=$(
  # shellcheck disable=SC2329   # called by mux_dlv_fate, the lib under test
  mux_dlv_settled() {
    if [ ! -e "$_RQ/.looked" ]; then
      : >"$_RQ/.looked"
      printf '7 delivered 9\n' >>"$_RQ/.done"; rm -f "$_RQ/.sending"
      return 0
    fi
    awk -v s="$2" '$1 == s { l = $2 " " $3 }
      END { if (l != "") print l }' "$1/.done"
  }
  mux_dlv_fate "$_RQ" 7
)
eq q-settle-late "$_rlate" 'delivered 9'
# A MESSAGE BEING SETTLED IS NEVER NOWHERE. A reader asks the fate while
# the writer settles, the order mux-agent-flush uses; released before its
# fate was written, 45% of such reads (measured) found it in neither.
_RQ=$T/race2; mkdir -p "$_RQ"; _rn=0; _rmiss=0; _rreads=0
while [ "$_rn" -lt 150 ]; do
  _rn=$((_rn + 1)); printf '%s\n' "$_rn" >"$_RQ/.seq"
  printf 'x\n' >"$_RQ/.sending"
  ( mux_dlv_finish "$_RQ" "$_rn" ) &
  _rw=$!
  while kill -0 "$_rw" 2>/dev/null; do
    _rreads=$((_rreads + 1))
    [ -n "$(mux_dlv_fate "$_RQ" "$_rn")" ] || _rmiss=$((_rmiss + 1))
  done
  wait "$_rw"
done
[ "$_rreads" -gt 0 ] || fail "q-settle-race: no read overlapped a settle"
eq q-settle-race "$_rmiss of $_rreads" "0 of $_rreads"
# The send left its mark, and the turn it started claims it.
[ -f "$REC.sent" ] || fail "no .sent mark after a delivery"
TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
  "$HERE/libexec/mux-agent-state-emit" working --source UserPromptSubmit \
  </dev/null >/dev/null 2>&1
eq why-line1 "$(sed -n 1p "$REC.why")" 'UserPromptSubmit send'
eq why-from "$(sed -n 2p "$REC.why")" 'global::peer @2'
[ ! -e "$REC.sent" ] || fail "the turn start did not claim the mark"
# AND NAMES THE MESSAGE whose turn this is (mux agent wait --id reads it).
eq turn-claimed "$(cat "$REC.turn" 2>/dev/null)" 1
eq why-id "$(sed -n 3p "$REC.why")" 4-1
# THE TURN KEEPS ITS CAUSE TO ITS END: the announcement that matters reads
# `.why` at the transition OUT of working, so only the event is new there.
TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
  "$HERE/libexec/mux-agent-state-emit" idle --source Stop \
  </dev/null >/dev/null 2>&1
eq why-end-carried "$(sed -n 1p "$REC.why")" 'Stop send'
eq why-end-from "$(sed -n 2p "$REC.why")" 'global::peer @2'
eq why-end-id "$(sed -n 3p "$REC.why")" 4-1
# A turn nobody sent says so: a new turn starts with no cause. (The idle
# above flushed message 2 and left its mark: that is a sent turn.)
rm -f "$QD/2" "$REC.sent"; : >"$TX/runshell"
TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
  "$HERE/libexec/mux-agent-state-emit" working --source UserPromptSubmit \
  </dev/null >/dev/null 2>&1
TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
  "$HERE/libexec/mux-agent-state-emit" idle --source Stop \
  </dev/null >/dev/null 2>&1
eq why-idle "$(sed -n 1p "$REC.why")" 'Stop -'
eq why-idle-id "$(sed -n 3p "$REC.why")" -
# A SEND CLAIMED INSIDE A TURN (pasted into a prompt, the turn resumes)
# names itself, not the cause carried from before.
agent_rec "$REC" blocked %4 100 sess
printf 'PermissionRequest send\nglobal::old @1\n4-2\n' >"$REC.why"
printf '%s\nglobal::new @3\n9\n' "$(date +%s)" >"$REC.sent"
TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
  "$HERE/libexec/mux-agent-state-emit" working --source UserPromptSubmit \
  </dev/null >/dev/null 2>&1
eq why-claim-wins "$(sed -n 2p "$REC.why"):$(sed -n 3p "$REC.why")" \
  'global::new @3:4-9'

# A mark is claimed by a turn START only: an idle does not consume it. The
# queue is emptied first, or this idle's flush would leave a fresh mark.
rm -f "$QD/2"
: >"$TX/runshell"
printf '%s\nglobal::peer @2\n' "$(date +%s)" >"$REC.sent"
agent_rec "$REC" blocked %4 100 sess
printf 'PermissionRequest -\n-\n-\n' >"$REC.why"   # a turn nobody sent
TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
  "$HERE/libexec/mux-agent-state-emit" idle --source Stop \
  </dev/null >/dev/null 2>&1
[ ! -s "$TX/runshell" ] || fail "an empty queue still started a flush"
[ -f "$REC.sent" ] || fail "a turn END claimed the send mark"
eq why-end-unclaimed "$(sed -n 1p "$REC.why")" 'Stop -'
rm -f "$REC.sent"

# A STALE mark is not this turn's.
: >"$TX/submitted"
printf '100\nglobal::old @1\n' >"$REC.sent"
TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
  "$HERE/libexec/mux-agent-state-emit" working --source UserPromptSubmit \
  </dev/null >/dev/null 2>&1
eq why-stale "$(sed -n 1p "$REC.why")" 'UserPromptSubmit -'
eq why-stale-from "$(sed -n 2p "$REC.why")" '-'
# A stale mark names no turn: `.turn` keeps the last real claim.
printf '100\nglobal::old @1\n7\n' >"$REC.sent"
agent_rec "$REC" idle %4 100 sess
_tb=$(cat "$REC.turn" 2>/dev/null)
TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
  "$HERE/libexec/mux-agent-state-emit" working --source UserPromptSubmit \
  </dev/null >/dev/null 2>&1
eq turn-stale "$(cat "$REC.turn" 2>/dev/null)" "$_tb"

# MUX ENDING A TURN NO HOOK ENDED (an interrupt, a stale record) is a
# compare-and-swap on the epoch it read, and keeps the turn's cause.
rm -f "$QD"/[0-9]* "$REC.sent"; : >"$TX/runshell"
agent_rec "$REC" working %4 500 sess
printf 'UserPromptSubmit send\nglobal::peer @2\n4-7\n' >"$REC.why"
cas() {   # EPOCH -> the emit's exit status
  TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
    "$HERE/libexec/mux-agent-state-emit" idle --source Interrupt \
    --if-working-since "$1" </dev/null >/dev/null 2>&1 && echo 0 || echo $?
}
eq cas-moved-rc "$(cas 499)" 0
eq cas-moved "$(cut -d' ' -f1,4 "$REC")" 'working 500'
eq cas-ends "$(cas 500)" 0
eq cas-ended "$(cut -d' ' -f1 "$REC")" idle
eq cas-cause "$(sed -n 1p "$REC.why"):$(sed -n 3p "$REC.why")" \
  'Interrupt send:4-7'
agent_rec "$REC" blocked %4 500 sess
cas 500 >/dev/null
eq cas-not-working "$(cut -d' ' -f1,4 "$REC")" 'blocked 500'
eq cas-bad-epoch "$(cas soon)" 2

# A HUMAN session holds the message: the gate is asked again at delivery.
agent_rec "$REC" idle %4 100 sess
_id=$(enq %4 - 'not now')
: >"$TX/submitted"; setbox ''
MODE=human "$HERE/libexec/mux-agent-flush" global %4
eq human-held "$(cat "$TX/submitted")" ''
[ -n "$(mux_dlv_oldest "$QD")" ] || fail "a human session dropped the message"
# ... and a pane mid-turn again holds it too.
agent_rec "$REC" working %4 100 sess
"$HERE/libexec/mux-agent-flush" global %4
eq working-held "$(cat "$TX/submitted")" ''

# A BLOCKED pane holds it, through any number of blocks and turns: the
# queue never gives up, it waits for an idle (contract 23). A block and a
# turn start no flush; the flush itself holds it while not idle.
for _bs in blocked working blocked; do
  : >"$TX/runshell"
  agent_rec "$REC" working %4 100 sess
  _ba=; [ "$_bs" != blocked ] || _ba=--asked
  TMUX=/tmp/fake/global,1,0 TMUX_PANE=%4 \
    "$HERE/libexec/mux-agent-state-emit" "$_bs" $_ba --source Test \
    </dev/null >/dev/null 2>&1
  [ ! -s "$TX/runshell" ] || fail "a $_bs pane started a flush"
  agent_rec "$REC" "$_bs" %4 100 sess
  "$HERE/libexec/mux-agent-flush" global %4
  eq "$_bs-held" "$(cat "$TX/submitted")" ''
  [ -n "$(mux_dlv_oldest "$QD")" ] || fail "a $_bs pane dropped the message"
done
# ... and the idle that finally comes delivers it.
agent_rec "$REC" idle %4 100 sess
"$HERE/libexec/mux-agent-flush" global %4
eq blocked-then-idle "$(sed -n 1p "$TX/submitted")" 'not now'

pass
