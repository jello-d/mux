#!/bin/sh
# test/mux-agent-send.t - `mux agent`: send, interrupt, queue, policy.
# The shared stub and helpers are test/mux-agent-fixture_lib.
set -eu
_name=mux-agent-send
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/mux-agent-fixture_lib"

# --- send: the hook a higher layer needs ----------------------------------
# mux already knows which pane is the agent's, which partition it is in, and
# (the part only mux knows) whether it is BLOCKED. Without this verb an
# orchestrator reaches around mux to `tmux send-keys`, re-derives pane
# resolution, and inherits none of the guards below.
agent_roster

# `bravo` is WORKING, which needs no override. --now types it in mid-turn,
# which is the path the paste mechanics below are about; the default for a
# working target is the queue, asserted after them.
: >"$CAPLOG"
run send bravo 'hello there' --now
eq send-rc "$RC" 0
eq send-ok "$(jq 'd["status"]')" ok
eq send-pane "$(jq 'd["pane"]')" %2
eq send-bytes "$(jq 'd["bytes"]')" 11
eq send-delivery "$(jq 'd["delivery"]')" submitted
# EVERY SUBMITTED SEND IS NUMBERED (contract 20), queued or not: pane 2's
# first message.
eq send-id "$(jq 'd["id"]')" 2-1
# A DIRECT delivery has a fate too, and --now joined the running turn, so
# `.turn` names it (no turn start is coming to claim it).
run queue --id 2-1
eq send-fate "$(jq 'd["state"]')" delivered
eq send-now-turn \
  "$(sed -n 1p "$XDG_RUNTIME_DIR/mux/agent-state/global/2.turn")" 1

# BRACKETED PASTE, so the TUI sees pasted text rather than a stream of
# keystrokes. Anything multi-line would otherwise submit its first line alone
# and leave the rest arriving as a fresh prompt.
grep -q 'paste-buffer -p ' "$CAPLOG" \
  || fail "the text was not pasted in BRACKETED mode: $(cat "$CAPLOG")"
# ... into a buffer named for this process and deleted on paste, so a human's
# own tmux buffers are not clobbered by an agent talking to a peer.
grep -q 'paste-buffer .*-d ' "$CAPLOG" \
  || fail "the staging buffer was not deleted: $(cat "$CAPLOG")"
grep -q 'send-keys .*Enter' "$CAPLOG" || fail "Enter was never sent"

# EVERY tmux CALL NAMES THE PARTITION'S SOCKET. A bare `tmux` asks the DEFAULT
# one, which is not where a partition's server lives, so `send` read an
# empty class for a pane plainly marked `agent` and refused it as a human's,
# and `read` captured nothing. Both looked like correct refusals, which is why
# only a REAL server caught it. Third time this repo has paid for it, after
# mux-even and next-blocked, so it is asserted rather than remembered.
grep -q 'TMUX -L ' "$CAPLOG" \
  || fail "send talked to the DEFAULT tmux socket instead of the
partition's: $(cat "$CAPLOG")"

: >"$CAPLOG"
run send bravo 'no newline' --no-enter
grep -q 'send-keys .*Enter' "$CAPLOG" \
  && fail "--no-enter still pressed Enter: $(cat "$CAPLOG")"

# A DRAFT AND NO STASH KEY (codex, agy): an idle target's box holds a
# human's text the agent cannot set aside, so the message is QUEUED until
# the box is empty, never refused and never typed into the draft.
mkdir -p "$MUX_DIR/agents"
printf 'input \342\235\257\ninput-end \342\224\200\n' \
  >"$MUX_DIR/agents/claude.agent"
t_fake_agent claude
( exec "$T/bin/claude" 120 ) &
_NSP=$!
t_trap "kill $_NSP 2>/dev/null || :"
_b=$XDG_RUNTIME_DIR/mux/agent-state/global/p2
cp "$_b" "$T/p2.keep"
agent_rec "$_b" idle %2 200 bravo x
: >"$CAPLOG"
BOXSCREEN=draft PANEPID=$$ run send bravo 'held for the draft'
unset BOXSCREEN PANEPID
eq nostash-held "$RC:$(jq 'd["status"]'):$(jq 'd["delivery"]')" \
  0:queued:queued
grep -q 'paste-buffer' "$CAPLOG" \
  && fail "nostash-typed: a draft with no stash key was typed into"
_nsid=$(jq 'd["id"]')
# With the stash key (the shipped claude), the same box is set aside, as
# before (this stub's box never empties, so the send then gives up).
rm -f "$MUX_DIR/agents/claude.agent"
: >"$CAPLOG"
BOXSCREEN=draft PANEPID=$$ run send bravo 'stashed then sent'
unset BOXSCREEN PANEPID
grep -q 'send-keys .*C-s' "$CAPLOG" \
  || fail "nostash-stash-key: the stash key was not pressed: $(cat "$CAPLOG")"
kill "$_NSP" 2>/dev/null || :
t_trap :
rm -f "$T/state/send-queue/global/2/${_nsid#2-}"
cp "$T/p2.keep" "$_b"

# STDIN, so a long charge is not an argv-length problem.
_o=$(printf 'from stdin' | env -u TMUX -u MUX_SHARE MUX_DIR="$MUX_DIR" \
  MUX_CACHE="$MUX_CACHE" XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
  PATH="$T/bin:$PATH" CAPLOG="$CAPLOG" \
  "$HERE/bin/mux" agent send bravo - 2>&1)
case $_o in
  *'"bytes":10'*) ;;
  *) fail "the stdin form did not read the text: [$_o]" ;;
esac

# --- BLOCKED: mux will not answer a prompt on a human's behalf ------------
# `alpha` is blocked. With no class set and no session mode the pane is a
# HUMAN's: the safe answer is the one you get by saying nothing.
MODE=none run send alpha 'y'; unset MODE
eq blk-rc "$RC" 1
eq blk-status "$(jq 'd["status"]')" refused
eq blk-reason "$(jq 'd["reason"]')" human
eq blk-class "$(jq 'd["class"]')" human
# NO OVERRIDE EXISTS FOR A HUMAN PANE, and the policy is never consulted.
eq blk-override "$(jq 'd["override"]')" none
eq blk-msg "$(jq '"human-controlled" in d["message"]')" True

# ... and the acknowledgement alone changes nothing, which is the property
# that makes a forgeable flag safe to have: it grants nothing on its own.
MODE=none run send alpha 'y' --answer-prompt; unset MODE
eq blk-ack-rc "$RC" 1
eq blk-ack-override "$(jq 'd["override"]')" none

# A HYBRID PANE THAT IS BLOCKED takes an ordinary message QUEUED (contract
# 23), as a working one does: it waits for the pane's next idle, after the
# person's answer, and nothing is typed into the prompt.
: >"$CAPLOG"
run send alpha 'y'
eq hyb-blk-rc "$RC" 0
eq hyb-blk-status "$(jq 'd["status"]')" queued
eq hyb-blk-delivery "$(jq 'd["delivery"]')" queued
eq hyb-blk-class "$(jq 'd["class"]')" hybrid
_bid=$(jq 'd["id"]')
case $_bid in 1-[0-9]*) ;; *) fail "a blocked send answered id [$_bid]" ;; esac
grep -qE 'paste-buffer|send-keys' "$CAPLOG" \
  && fail "a queued send typed into a blocked pane: $(cat "$CAPLOG")"
run queue --id "$_bid"
eq hyb-blk-held "$(jq 'd["state"]')" queued
run queue --drop "$_bid"
eq hyb-blk-drop "$RC" 0
# TYPING INTO THE PROMPT still needs the override: --now and --no-enter
# refuse, and say that a plain send would have queued.
for _bf in --now --no-enter; do
  : >"$CAPLOG"
  run send alpha 'y' "$_bf"
  eq "hyb-blk$_bf-rc" "$RC" 1
  eq "hyb-blk$_bf-reason" "$(jq 'd["reason"]')" blocked
  eq "hyb-blk$_bf-says" "$(jq '"queued for its next idle" in d["message"]')" \
    True
  grep -qE 'paste-buffer|send-keys' "$CAPLOG" \
    && fail "$_bf typed into a blocked pane: $(cat "$CAPLOG")"
done

# --- THE MARK GOES IN BEFORE THE KEYS --------------------------------------
# A turn start that fires within milliseconds of the submit key claims the
# `.sent` mark on its transition into working, once: a mark written after
# the keys was never claimed, and `wait --id` never saw the turn.
rm -f "$CAPLOG.marked"
_mrec=$XDG_RUNTIME_DIR/mux/agent-state/global/8
MARKAT=$_mrec.sent run send ahead 'marked first'; unset MARKAT
eq mark-first-rc "$RC:$(jq 'd["delivery"]')" 0:submitted
eq mark-first "$(cat "$CAPLOG.marked" 2>/dev/null)" marked

# --- HUMAN REFUSES IN EVERY STATE ----------------------------------------
# `bravo` is WORKING, which a hybrid session takes. A human one takes
# nothing from an agent: idle or working, no paste reaches it.
: >"$CAPLOG"
MODE=none run send bravo 'not for you'; unset MODE
eq human-working-rc "$RC" 1
eq human-working-reason "$(jq 'd["reason"]')" human
grep -q 'paste-buffer' "$CAPLOG" \
  && fail "a human pane in a working state was typed into: $(cat "$CAPLOG")"
MODE=none run send ahead 'not for you'; unset MODE
eq human-idle-rc "$RC" 1
eq human-idle-reason "$(jq 'd["reason"]')" human
# A PANE MARKED human IN A HYBRID SESSION is human: the marker wins.
CLASS=human run send bravo 'not for you'; unset CLASS
eq human-marker-rc "$RC" 1
eq human-marker-reason "$(jq 'd["reason"]')" human
# AN AGENT PANE IN A HUMAN SESSION takes the message: the marker wins both
# ways, which is what lets one pane of a human session take work.
MODE=none CLASS=agent run send bravo 'for the agent'; unset MODE CLASS
eq agent-in-human-rc "$RC" 0
# `agent` IS NO SESSION MODE: an unmarked pane under it is human, and never
# takes the mode for its own marker.
MODE=agent run send bravo 'not for you'; unset MODE
eq agent-mode-rc "$RC" 1
eq agent-mode-reason "$(jq 'd["reason"]')" human

# --- --from: mux signs the text with the SENDER's address -----------------
: >"$CAPLOG"; : >"$CAPLOG.buf"
_fid=$(printf 'alpha\t@9')
FROMID=$_fid TMUX_PANE=%9 run send bravo 'hi' --from --now
unset FROMID TMUX_PANE
eq from-rc "$RC" 0
eq from-text "$(cat "$CAPLOG.buf")" \
  "[from global::alpha @9 msg $(jq 'd["id"]') via mux agent send] hi"
eq from-id-shape "$(jq 'd["id"]' | sed 's/^2-[0-9][0-9]*$/ok/')" ok
# --reply THREADS IT: the answered message's id rides in the signature.
: >"$CAPLOG.buf"
FROMID=$_fid TMUX_PANE=%9 run send bravo 'yes' --from --now --reply 9-3
unset FROMID TMUX_PANE
eq reply-text "$(cat "$CAPLOG.buf")" \
  "[from global::alpha @9 msg $(jq 'd["id"]') re 9-3 via mux agent send] yes"
# Unsigned, there is nowhere to name it; and an id must look like one.
run send bravo 'yes' --now --reply 9-3
eq reply-unsigned "$RC:$(jq 'd["status"]')" 2:usage
run send bravo 'yes' --from --now --reply 9
eq reply-bad-id "$RC:$(jq 'd["status"]')" 2:usage
# NO PANE, NO SIGNATURE: refused rather than sent unsigned.
: >"$CAPLOG.buf"
run send bravo 'hi' --from
eq from-nopane-rc "$RC" 1
eq from-nopane-msg "$(jq '"TMUX_PANE" in d["message"]')" True
eq from-nopane-nopaste "$(cat "$CAPLOG.buf")" ''
# A PANE THIS SERVER DOES NOT HAVE answers every field empty: refused.
FROMID= TMUX_PANE=%999 run send bravo 'hi' --from; unset FROMID TMUX_PANE
eq from-badpane-rc "$RC" 1
eq from-badpane-msg "$(jq '"not a pane" in d["message"]')" True

# --- a WORKING target is QUEUED, not typed into -------------------------
# A message landing mid-turn redirects work already under way, so by default
# it waits for the turn's end (mux-agent-flush, started by the next idle).
: >"$CAPLOG"; : >"$CAPLOG.buf"
FROMID=$_fid TMUX_PANE=%9 run send bravo 'later please' --from
unset FROMID TMUX_PANE
eq q-rc "$RC" 0
eq q-status "$(jq 'd["status"]')" queued
eq q-delivery "$(jq 'd["delivery"]')" queued
_qid=$(jq 'd["id"]')
case $_qid in 2-[0-9]*) ;; *) fail "a queued send answered id [$_qid]" ;; esac
grep -q 'paste-buffer' "$CAPLOG" \
  && fail "a queued send typed into the pane: $(cat "$CAPLOG")"
_qf=$T/state/send-queue/global/2/${_qid#2-}
[ -f "$_qf" ] || fail "no queue entry at $_qf"
eq q-file-stamp "$(sed -n '1s/^[0-9]* //p' "$_qf")" '1.1 2 global::alpha @9'
eq q-file-target "$(sed -n 2p "$_qf")" "$(printf 'bravo\t0\tmain')"
eq q-file-text "$(sed 1,2d "$_qf")" \
  "[from global::alpha @9 msg $_qid via mux agent send] later please"
# WHO SENT IT is on the log line, for whoever asks about the id later.
grep -q "queued $_qid, sent by global::alpha @9" "$T/log" \
  || fail "q-log-sender: $(grep 'later' "$T/log" || cat "$T/log")"
run queue bravo
eq ql-rc "$RC" 0
eq ql-has "$(jq '[q["id"] for q in d["queued"]].count("'"$_qid"'")')" 1
_qsel='[q for q in d["queued"] if q["id"]=="'"$_qid"'"][0]'
eq ql-from "$(jq "$_qsel"'["from"]')" 'global::alpha @9'
eq ql-session "$(jq 'd["queued"][0]["session"]')" bravo
eq ql-pane "$(jq 'd["queued"][0]["pane"]')" %2
run queue alpha
eq ql-other "$(jq 'len(d["queued"])')" 0
# One from before a restart (another server's stamp) lists its own target,
# and a null pane until the render moves it (mux_dlv_rebind).
_qsd=$T/state/send-queue/global/41
mkdir -p "$_qsd"
printf '100 0.0 41 -\nbravo\t0\tmain\nold text' >"$_qsd/77"
run queue bravo
_qsel2='[q for q in d["queued"] if q["id"]=="41-77"][0]'
eq ql-stale-session "$(jq "$_qsel2"'["session"]')" bravo
eq ql-stale-pane "$(jq "$_qsel2"'["pane"]')" None
rm -f "$_qsd/77"
rmdir "$_qsd"
# --id: what became of one message, by the id send answered.
run queue --id "$_qid"
eq qi-rc "$RC" 0
eq qi-state "$(jq 'd["state"]')" queued
eq qi-at "$(jq 'd["at"]')" None
eq qi-id "$(jq 'd["id"]')" "$_qid"
eq qi-pane "$(jq 'd["pane"]')" %2
eq qi-reason "$(jq 'd["reason"]')" None
run queue --drop "$_qid"
eq qd-rc "$RC" 0
eq qd-dropped "$(jq 'd["dropped"]')" "$_qid"
[ ! -e "$_qf" ] || fail "--drop left the entry: $_qf"
run queue --id "$_qid"
eq qi-dropped "$(jq 'd["state"]')" dropped
eq qi-dropped-why "$(jq 'd["reason"]')" cancelled
case $(jq 'd["at"]') in
  [0-9]*) ;; *) fail "a dropped message has no settle time: $OUT" ;;
esac
run queue --id 2-999
eq qi-unknown-rc "$RC" 3
eq qi-unknown "$(jq 'd["status"]')" no-such-name
run queue --id junk
eq qi-junk-rc "$RC" 2
run queue bravo --id "$_qid"
eq qi-with-session-rc "$RC" 2
run queue --drop 2-999
eq qd-unknown-rc "$RC" 3
run queue --drop junk
eq qd-junk-rc "$RC" 2

# --- interrupt: the agent's own key, for a running turn only -------------
# No agent found under the pane: nothing declares the key, so refused.
: >"$CAPLOG"
run interrupt bravo
eq int-nokey-rc "$RC" 1
eq int-nokey-reason "$(jq 'd["reason"]')" no-key
# An idle agent has no turn to stop.
run interrupt ahead
eq int-idle-rc "$RC" 1
eq int-idle-reason "$(jq 'd["reason"]')" not-working
# A human session refuses before anything else is asked.
MODE=none run interrupt bravo; unset MODE
eq int-human-reason "$(jq 'd["reason"]')" human
run interrupt bravo 'extra'
eq int-text-rc "$RC" 2
run interrupt bravo --now
eq int-flag-rc "$RC" 2
# A process the scan names `claude` under the pane: Escape is pressed.
t_fake_agent claude
( exec "$T/bin/claude" 120 ) &
_IAP=$!
# ONE trap, so it carries the policy directory's cleanup set above too.
t_trap "chmod 0755 '$T/etc' 2>/dev/null || true; kill $_IAP 2>/dev/null || true"
: >"$CAPLOG"
PANEPID=$$ run interrupt bravo; unset PANEPID
kill "$_IAP" 2>/dev/null || true
t_trap 'chmod 0755 "$T/etc" 2>/dev/null || true'
eq int-rc "$RC" 0
eq int-agent "$(jq 'd["agent"]')" claude
eq int-keys "$(jq 'd["keys"]')" Escape
grep -q 'send-keys -t %2 Escape' "$CAPLOG" \
  || fail "interrupt did not press Escape in %2: $(cat "$CAPLOG")"
grep -q 'interrupt\[.*bravo' "$T/log" \
  || fail "the interrupt was not logged: $(cat "$T/log")"
eq int-not-seen "$(jq 'd["ended"]')" False
# A: THE TURN SEEN TO END is ended in the record, with the interrupt as its
# cause (no hook fires on an interrupt). Still running after ~3s: left.
_IREC=$XDG_RUNTIME_DIR/mux/agent-state/global/2
agent_rec "$_IREC" working %2 "$(($(date +%s) - 30))" bravo
( exec "$T/bin/claude" 120 ) &
_IAP=$!
t_trap "chmod 0755 '$T/etc' 2>/dev/null || true; kill $_IAP 2>/dev/null || :"
BUSYSCREEN=1 PANEPID=$$ run interrupt bravo; unset BUSYSCREEN PANEPID
eq int-still-running "$(jq 'd["ended"]')" False
eq int-left-working "$(cut -d' ' -f1 "$_IREC")" working
# NOT SHOWN BEFORE THE KEY (a draft hides it): its absence after proves
# nothing, so the record stays.
PANEPID=$$ run interrupt bravo; unset PANEPID
eq int-hidden-before "$(jq 'd["ended"]')" False
eq int-hidden-left "$(cut -d' ' -f1 "$_IREC")" working
# Shown, then gone, with the interrupted prompt put back in the box (as
# Claude Code does): ended.
: >"$T/busyonce"
BUSYONCE=$T/busyonce BOXSCREEN='the prompt' PANEPID=$$ run interrupt bravo
unset BUSYONCE BOXSCREEN PANEPID
kill "$_IAP" 2>/dev/null || true
t_trap 'chmod 0755 "$T/etc" 2>/dev/null || true'
eq int-ended "$(jq 'd["ended"]')" True
eq int-ended-idle "$(cut -d' ' -f1 "$_IREC")" idle
eq int-ended-cause "$(sed -n 1p "$_IREC.why")" 'Interrupt -'
rm -f "$_IREC" "$_IREC.why"

# --- an AGENT-CONTROLLED pane, with no policy -----------------------------
# The class alone is not permission either. Both halves are required.
CLASS=agent run send alpha 'y' --answer-prompt; unset CLASS
eq agent-nopol-rc "$RC" 1
eq agent-nopol-override "$(jq 'd["override"]')" none

# --- the policy grants the CLASS: now the capability is reported ----------
# A caller that does not know discovers it in one round trip and decides; one
# that does know passes the flag up front and pays nothing. That signal is why
# there is no standing always-open grant.
pol 'send-blocked control:agent'
CLASS=agent run send alpha 'y' --now; unset CLASS
eq grant-rc "$RC" 1
eq grant-override "$(jq 'd["override"]')" available
eq grant-msg "$(jq '"--answer-prompt" in d["message"]')" True

# ... and WITH the acknowledgement it goes through.
: >"$CAPLOG"
CLASS=agent run send alpha 'y' --answer-prompt; unset CLASS
eq grant-ack-rc "$RC" 0
eq grant-ack-status "$(jq 'd["status"]')" ok
grep -q 'paste-buffer' "$CAPLOG" || fail "the override did not send"

# A HUMAN PANE IS STILL NEVER GRANTED, even by a policy that is in force. The
# class gate runs BEFORE the allowlist, so a grant naming only a window cannot
# reach a human's pane by omission.
pol 'send-blocked *'
MODE=none run send alpha 'y' --answer-prompt; unset MODE
eq human-star-rc "$RC" 1
eq human-star-override "$(jq 'd["override"]')" none

# HYBRID IS ITS OWN CLASS and is NOT covered by an agent grant: folding it
# into either neighbour was the wrong answer in both directions.
pol 'send-blocked control:agent'
CLASS=hybrid run send alpha 'y' --answer-prompt; unset CLASS
eq hybrid-rc "$RC" 1
eq hybrid-override "$(jq 'd["override"]')" none
pol 'send-blocked control:hybrid'
CLASS=hybrid run send alpha 'y' --answer-prompt; unset CLASS
eq hybrid-granted-rc "$RC" 0

# --- the two acknowledgements are SEPARATE --------------------------------
# Being allowed to answer prompts must never imply being allowed to type into
# a pane mux cannot classify.
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/p7" weirdstate %7 100 odd x
printf 'odd\t/srv/odd\n' >>"$MUX_STATE/sessions.global"
pol 'send-blocked control:agent'
CLASS=agent run send odd 'x' --answer-prompt; unset CLASS
eq unk-rc "$RC" 1
eq unk-reason "$(jq 'd["reason"]')" unknown
eq unk-override "$(jq 'd["override"]')" none
# ... and with the `unknown` grant in force, the ACKNOWLEDGEMENT is still
# required. Asserted separately from the grant, or the policy check covers for
# the ack check and neither is individually killable, which is exactly what
# mutation reported here.
pol 'send-unknown control:agent'
CLASS=agent run send odd 'x'; unset CLASS
eq unk-noack-rc "$RC" 1
eq unk-noack-override "$(jq 'd["override"]')" available
eq unk-noack-msg "$(jq '"--blind" in d["message"]')" True
CLASS=agent run send odd 'x' --blind; unset CLASS
eq unk-granted-rc "$RC" 0

# --- every send that lands is LOGGED --------------------------------------
# A send is a mutation, and the one mux makes on another agent's behalf. It is
# also the audit trail the layer above would otherwise have to build.
# THE PLAIN SEND'S OWN LINE: queue drops and overrides log under `send` too,
# so a bare `send[` would be satisfied by them.
grep -q 'send\[[0-9]*\] bravo (global/main) hybrid working 11 bytes submitted' \
  "$T/log" 2>/dev/null \
  || fail "a send was not logged: [$(cat "$T/log" 2>/dev/null)]"
grep -q 'odd' "$T/log" || fail "the log did not name the session"
unseal_pol

run send bravo
eq send-noargs-rc "$RC" 2
run send bravo a b
eq send-three-rc "$RC" 2

# --- FAILURE IS STILL JSON, AND STILL ON STDOUT ---------------------------
# The promise that makes this a contract rather than a convention. Every other
# mux verb puts its reason on stderr, which is right for a human and wrong for
# a caller that parses: a reader here never has to decide whether today's
# answer is a document or a sentence.
run nosuchverb
eq badverb-rc "$RC" 2
eq badverb-status "$(jq 'd["status"]')" usage
eq badverb-msg "$(jq '"nosuchverb" in d["message"]')" True
[ ! -s "$T/err" ] || fail "the refusal went to STDERR as well as stdout, so a
caller that reads one stream gets half the answer: $(cat "$T/err")"

run status --nosuchoption
eq badopt-rc "$RC" 2
eq badopt-status "$(jq 'd["status"]')" usage

run
eq noverb-rc "$RC" 2
eq noverb-status "$(jq 'd["status"]')" usage

# --- the status word AGREES with the exit code ----------------------------
# Several statuses may share a code (that is why both exist), but a status
# must not be able to mean two different exits, or a reader that switches on
# one will disagree with a shell that switches on the other.
for _case in 'nosuchverb usage 2' 'status ok 0'; do
  # shellcheck disable=SC2086   # three words per entry, split on purpose
  set -- $_case
  WATCHED=global run "$1"; unset WATCHED
  eq "agree-$1-rc" "$RC" "$3"
  eq "agree-$1-status" "$(jq 'd["status"]')" "$2"
done

# --- mux's exit-code contract is NOT widened ------------------------------
# The whole reason richer outcomes live in the payload: mux uses exactly four
# codes and the ABSENCE of every other one is load-bearing, because latch
# attributes 126, 127 and 255 to the shell and to ssh precisely because mux
# never emits them.
for _args in 'status' 'nosuchverb' 'status --nope' ''; do
  # shellcheck disable=SC2086   # deliberate word split
  WATCHED=global run $_args; unset WATCHED
  case $RC in
    0|1|2|3) ;;
    *) fail "\`mux agent $_args\` exited $RC, outside mux's four codes.
126, 127 and 255 must stay attributable to the shell and to ssh" ;;
  esac
done

# --- A SEND MAY NOT CROSS A PARTITION BOUNDARY ---------------------------
# FOUND BY THE USER ASKING whether mux pokes a hole in the boundary a
# partition mechanism exists to keep. It did. Every token on a policy line is
# ANDed, so `send-blocked control:agent`, the one grant that makes a village
# of generated worker names workable at all, carries NO partition token and
# therefore reached agents in EVERY partition.
#
# AND THE CROSSING IS REAL. A partition is a tmux `-L` socket owned by the
# login user, so same-uid means full reach; where the boundary is a GROUP
# acquired per session, the pane on the other side HOLDS that group and
# typing into it runs commands with privileges this side was refused.
#
# `wsess` IS THE RIGHT FIXTURE PRECISELY BECAUSE IT IS `idle`: idle and
# working bypass the override machinery entirely, which is how my first
# version of the gate (inside `_refuse`) guarded the two rare states and
# missed the common one. A fixture in a blocked state would have passed
# against that broken code.
WATCHED=global run send wsess 'rm -rf /' --partition work; unset WATCHED
eq "cross-rc" "$RC" 1
eq "cross-status" "$(jq 'd["status"]')" refused
eq "cross-reason" "$(jq 'd["reason"]')" cross-partition
# NO OVERRIDE EXISTS, and that is the point of the field: there is
# deliberately no flag and no policy token that opens this, so a caller
# discovering the refusal must not be told to go and ask for a grant.
eq "cross-override" "$(jq 'd["override"]')" none
# interrupt shares the gate, so it never crosses either. AFTER send's own
# case, so removing the gate is caught by send's assertion first.
WATCHED=global run interrupt wsess --partition work; unset WATCHED
eq int-cross-reason "$(jq 'd["reason"]')" cross-partition

# THE ADDRESS A `--from` SIGNATURE PRINTS IS ONE A CALLER CAN ANSWER:
# `work::wsess` is `wsess --partition work`, so it meets the same gate. A
# send that dropped the partition would read wsess in global and say
# no-such-name instead.
WATCHED=global run send work::wsess 'rm -rf /'; unset WATCHED
eq addr-cross-reason "$(jq 'd["reason"]')" cross-partition
# Given once: the address and --partition together are refused, as is a
# window in the address (that is --window's) and a malformed one.
run send work::wsess hi --partition work
eq addr-twice "$RC:$(jq 'd["status"]')" 2:usage
run send wsess:main hi
eq addr-window "$RC:$(jq 'd["status"]')" 2:usage
# On queue, whose SESSION is optional: a dropped refusal would list ALL.
run queue ::wsess
eq addr-empty-part "$RC:$(jq 'd["status"]')" 2:usage

# AND IT IS NOT MERELY REPORTED: nothing may reach the pane. Asserted on the
# capture log rather than on the verdict, because a refusal that prints the
# right JSON after already pasting the text is the one failure that matters
# here, and no status assertion can see it.
# CAPLOG IS RESTORED, NOT UNSET, and that distinction is a real trap in the
# `VAR=x func; unset VAR` idiom this suite adopted for the macOS leak. The
# idiom is only safe for a name that is OTHERWISE UNSET: `CAPLOG` has a
# legitimate value set at the top of this file, the prefix merely shadows it
# for one call, and `unset` therefore destroyed the file's own global. It went
# unnoticed because nothing after this line read CAPLOG until a case was
# appended months later, which then died with `CAPLOG: parameter not set`
# about a variable assigned 600 lines above.
CAPLOG=$T/crosslog WATCHED=global run send wsess 'rm -rf /' \
  --partition work --answer-prompt --blind
CAPLOG=$T/caplog; unset WATCHED
[ ! -s "$T/crosslog" ] || fail "text was sent into another partition even
though the call was refused, and the override flags must not be a way
through: [$(cat "$T/crosslog")]"

# THE SAME-PARTITION CASE MUST STILL WORK, or the gate is just a break.
# Asserted in both directions because they are different bugs: crossing is a
# boundary hole, refusing your own partition is the feature deleted.
CLASS=agent run send bravo 'still fine'; unset CLASS
eq "same-partition-rc" "$RC" 0

# A FAILED CONTEXT COMMAND REFUSES rather than assuming the baseline, because
# `mux_ctx_resolve` answers 0 with `global` for a hook that EXITED NON-ZERO
# (measured), so its status alone cannot tell "no hook" from "the hook
# broke". Failing OPEN is the one answer an actuating verb must never give.
printf '#!/bin/sh\nexit 1\n' >"$MUX_DIR/ccfail"
chmod +x "$MUX_DIR/ccfail"
cp "$MUX_DIR/config" "$T/config.keep" 2>/dev/null || : >"$T/config.keep"
printf 'context-command ccfail\n' >"$MUX_DIR/config"
CLASS=agent run send bravo 'should not land'; unset CLASS
eq "ctxfail-rc" "$RC" 1
eq "ctxfail-reason" "$(jq 'd["reason"]')" cross-partition
cp "$T/config.keep" "$MUX_DIR/config"




pass
