#!/bin/sh
# test/mux-agent-open.t - `mux agent`: open, class, windows, humming.
# The shared stub and helpers are test/mux-agent-fixture_lib.
set -eu
_name=mux-agent-open
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/mux-agent-fixture_lib"
agent_roster
# `odd` carries `weirdstate`, which no mux emits (send.t asserts its refusal).
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/p7" weirdstate %7 100 odd x
printf 'odd\t/srv/odd\n' >>"$MUX_STATE/sessions.global"

# --- `open`: a WINDOW in an existing session, and what it is for ----------
# vicus's R8. Without this verb the layer above reimplements it, and did: its
# one documented exemption from "never sidestep mux to reach tmux" omitted
# `-d`, so every worker it spawned dragged the human's view into the worker.
: >"$CAPLOG"
run open alpha --name build-1 --dir "$T" --cmd 'make watch' \
  --control agent --attention agent
[ "$RC" = 0 ] || fail "open failed: rc=$RC $(cat "$T/err") $OUT"
eq "open-status" "$(jq 'd["status"]')" ok
eq "open-window" "$(jq 'd["window"]')" 3
# AND THE STABLE HANDLE. The index is for display; this is what `--window`
# takes, and without it a caller would have to go back through `peers` to
# address the window it had just created.
eq "open-window-id" "$(jq 'd["window_id"]')" @3
eq "open-session" "$(jq 'd["session"]')" alpha
eq "open-control" "$(jq 'd["control"]')" agent
eq "open-attention" "$(jq 'd["attention"]')" agent
# Not asked to pin, so nothing pinned: the bar's pinned region is the
# caller's to claim, never a side effect of opening a worker.
case "$(cat "$CAPLOG")" in
  *'@mux-pin'*) fail "open pinned a window nobody asked to pin" ;;
esac

# DETACHED, ALWAYS, on this surface. THE LOAD-BEARING ASSERTION of the verb:
# a machine call that moves the human's view mid-turn is an interrupt nobody
# asked for, and it is the exact defect the hand-rolled copy had.
case "$(cat "$CAPLOG")" in
  *'new-window'*' -d '*) ;;
  *) fail "open did not pass -d, so tmux SELECTED the new window and the
human's view followed a worker: $(cat "$CAPLOG")" ;;
esac
# The target is anchored, or `alpha` would match `alpha-2`: the bug this
# codebase has shipped four times.
case "$(cat "$CAPLOG")" in
  *'new-window -t =alpha'*) ;;
  *) fail "open did not anchor the session target: $(cat "$CAPLOG")" ;;
esac
# And both classes are declared on the window it just made, not on whatever
# pane happened to be current.
#
# BY ID, NOT BY INDEX, which is the one thing that can go wrong between the
# create and this write: an index renumbers (`renumber-windows`, or a
# concurrent kill), and the declaration then lands on somebody else's pane.
# Measured that `set-option -p -t @N` resolves that window's active pane and
# leaves the neighbouring window untouched.
case "$(cat "$CAPLOG")" in
  *'set-option -p -t @3 @mux-control agent'*) ;;
  *) fail "the control class was not set on the new window BY ID:
$(cat "$CAPLOG")" ;;
esac
case "$(cat "$CAPLOG")" in
  *'set-option -p -t @3 @mux-attention agent'*) ;;
  *) fail "attention was not set on the new window: $(cat "$CAPLOG")" ;;
esac

# A ONE-FIELD ANSWER IS REFUSED. The create asks tmux for the index AND the
# id, so a server answering one is incoherent rather than old, and there is
# deliberately no fallback to the index: that fallback could not be reached
# by any live tmux, so it would be an unkillable guard, and this package's
# rule for those is to delete the code rather than test harder.
: >"$CAPLOG"
NEWWID=none run open alpha --name w; unset NEWWID
[ "$RC" = 2 ] || fail "a create that named no window id must refuse,
got rc=$RC: $OUT"
eq "open-halfanswer" "$(jq '"did not say which" in d["message"]')" True
# AND IT DECLARED NOTHING, which is the half that matters: a class written
# against an empty target is the plausible-wrong-answer shape.
case "$(cat "$CAPLOG")" in
  *set-option*) fail "it refused the create and set a class anyway:
$(cat "$CAPLOG")" ;;
esac

# IT NEVER CREATES A SESSION, which is a different job (`mux go`). A missing
# one is `no-such-name` and exit 3, mux's existing cross-cutting code for the
# condition, so a caller that mistyped a session does not get a surprise one.
NOSESSION=1; export NOSESSION
run open nosuch --name w
[ "$RC" = 3 ] || fail "open on a missing session must exit 3, got $RC: $OUT"
eq "open-missing" "$(jq 'd["status"]')" no-such-name
unset NOSESSION

# A CLASS IS ONE OF THREE WORDS. An unknown one is refused rather than
# recorded: every reader falls through to `human`, so the call would read as a
# grant and behave as a refusal.
run open alpha --control supervisor
[ "$RC" = 2 ] || fail "a bad class must exit 2, got $RC: $OUT"
eq "open-badclass" "$(jq 'd["status"]')" usage

# A WINDOW NAME MAY NOT CONTAIN A COLON, for the same reason a session name
# may not: the address grammar spends `:` on the window separator, so such a
# window is unaddressable by the grammar that would name it.
run open alpha --name 'a:b'
[ "$RC" = 2 ] || fail "a colon in a window name must exit 2, got $RC: $OUT"

# AND IT REFUSES TO CROSS A PARTITION, which it must do HARDER than `send`:
# send types into a pane that exists, open RUNS A COMMAND, and where a
# partition's boundary is a group acquired per session the children of that
# server hold it. No flag and no policy token opens this.
printf 'label work\n' >"$MUX_DIR/partitions/work.partition"
run open wsess --partition work --name w
[ "$RC" = 1 ] || fail "a cross-partition open must exit 1, got $RC: $OUT"
eq "open-cross" "$(jq 'd["status"]')" refused
eq "open-cross-reason" "$(jq 'd["reason"]')" cross-partition
eq "open-cross-override" "$(jq 'd["override"]')" none

# PASSIVE is a word for attention only: owed to nobody (a window whose
# state shows on its own tab). Control refuses it, and nothing is opened.
: >"$CAPLOG"
run open alpha --name w1 --attention passive
eq open-passive-rc "$RC" 0
case "$(cat "$CAPLOG")" in
  *'@mux-attention passive'*) ;;
  *) fail "open --attention passive did not mark the pane: $(cat "$CAPLOG")" ;;
esac
: >"$CAPLOG"
run open alpha --name w1 --control passive
eq open-ctl-passive-rc "$RC" 2
case "$(cat "$CAPLOG")" in
  *new-window*) fail "a refused class still opened a window" ;;
esac
# `open --pin`: the window the caller wants to keep on the bar.
: >"$CAPLOG"
run open alpha --name main --pin
[ "$RC" = 0 ] || fail "open --pin failed: rc=$RC $(cat "$T/err") $OUT"
case "$(cat "$CAPLOG")" in
  *'set-option -w -t @3 @mux-pin 1'*) ;;
  *) fail "open --pin did not pin the new window by id: $(cat "$CAPLOG")" ;;
esac

# --- THE CALLER'S SIDE IS ITS OWN SOCKET, when it names a partition --------
# The context command answers for the PROCESS; a pane's $TMUX says which
# server it is actually on. They disagree for a pane on a non-default -L
# server while the hook answers `global`, and believing the hook refused
# that pane's own partition and opened the baseline to it.
# CALLER_TMUX is restored, not unset, for the CAPLOG reason above.
CALLER_TMUX=$T/sock/work,1,0
run open wsess --partition work --name w
case $(jq 'd.get("reason")') in
  cross-partition) fail "a pane on the work server was refused its own
partition: $OUT" ;;
esac
CLASS=agent run send bravo 'should not land'; unset CLASS
eq "tmux-side-cross-rc" "$RC" 1
eq "tmux-side-cross" "$(jq 'd["reason"]')" cross-partition
# A SOCKET THAT IS NOT A PARTITION says nothing (plain tmux's `default`,
# the demo's `mux.demo`): the hook decides, exactly as before.
CALLER_TMUX=$T/sock/default,1,0
CLASS=agent run send bravo 'still fine'; unset CLASS
eq "tmux-not-a-partition-rc" "$RC" 0
# AND THE SOCKET OUTRANKS A FAILED HOOK: failing closed is for when the
# caller's side cannot be told, and here it can.
cp "$MUX_DIR/config" "$T/config.keep" 2>/dev/null || : >"$T/config.keep"
printf 'context-command ccfail\n' >"$MUX_DIR/config"
CALLER_TMUX=$T/sock/global,1,0
CLASS=agent run send bravo 'fine'; unset CLASS
eq "tmux-side-beats-failed-hook-rc" "$RC" 0
CALLER_TMUX=$T/sock/default,1,0
CLASS=agent run send bravo 'should not land'; unset CLASS
eq "tmux-unknown-and-hook-failed" "$(jq 'd["reason"]')" cross-partition
cp "$T/config.keep" "$MUX_DIR/config"
CALLER_TMUX=

# --- `peers` reports per WINDOW ------------------------------------------
# vicus's R4, and the half of R8 a session-level answer cannot give: a worker
# is a WINDOW in the session it serves, so collapsing a session to its worst
# agent cannot say whether THIS worker is live.
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/p9" idle %9 400 alpha x
python3 - "$XDG_RUNTIME_DIR/mux/agent-state/global/p9" <<'PY'
import sys
# agent_rec writes window 0; this record is the SECOND window of alpha, and
# the window field is what the per-window answer is about.
p = sys.argv[1]
f = open(p).read().split()
f[1] = "7"
open(p, "w").write(" ".join(f) + "\n")
PY
run peers
[ "$RC" = 0 ] || fail "peers failed: $OUT"
_wq='sorted(str(x["window"]) for x in d["peers"]'
_wq="$_wq"' if x["session"]=="alpha")'
eq "peers-windows" "$(jq "$_wq")" "['0', '7']"
eq "peers-win-state" \
  "$(jq '[x["state"] for x in d["peers"] if x["window"]==7][0]')" idle
_sq='[x["state"] for x in d["peers"]'
_sq="$_sq"' if x["session"]=="alpha" and x["window"]==0][0]'
eq "peers-win0-state" "$(jq "$_sq")" blocked
rm -f "$XDG_RUNTIME_DIR/mux/agent-state/global/p9"


# --- `class`: R3, the transition that is ESCALATION -----------------------
# vicus's R3: "the answer can change during a session's life, and the surfaces
# follow it without the agent being restarted". A supervisor that cannot
# resolve something hands it to the human, and at that instant the worker must
# become visible on the human's surfaces, so a value fixed at creation cannot
# express it.
#
# ONE WAY FOR A MACHINE: toward the human is free, the reverse needs a human.
# The direction is what makes that safe rather than a judgement about intent:
# tightening only ever REMOVES this side's permission and ADDS the human's
# sight of the pane, while relaxing GRANTS, and granting is the laundering
# move the send gate exists to refuse.
#
# THE BARE FORM IS CORRECT HERE because the section above removed the second
# window, so `alpha` holds exactly one agent. R9's refusal and the `--window`
# form are asserted at the end of this file, against a session that holds
# two, which is a precondition that section builds for itself rather than
# inheriting from here.
: >"$CAPLOG"
ATTN=agent run class alpha --attention human; unset ATTN
[ "$RC" = 0 ] || fail "escalating to the human was refused: rc=$RC $OUT"
eq "class-status" "$(jq 'd["status"]')" ok
eq "class-attention" "$(jq 'd["attention"]')" human
eq "class-control-untouched" "$(jq 'd["control"]')" None
case "$(cat "$CAPLOG")" in
  *'@mux-attention human'*) ;;
  *) fail "the escalation set nothing on the pane: $(cat "$CAPLOG")" ;;
esac
# AND IT LEFT `control` ALONE, which is the point of their being two markers:
# the supervisor keeps the write access it needs to go on nudging while the
# human is looking.
case "$(cat "$CAPLOG")" in
  *'@mux-control'*) fail "changing attention also wrote control, so an
escalation silently revokes the supervisor's ability to type at the exact
moment it is handing over: $(cat "$CAPLOG")" ;;
esac

# AND IT IS LOGGED, which for the relax direction below IS the gate's value:
# the check is organisational, so the record of a change having happened is
# the part that survives somebody working around it.
grep -q 'alpha attention .* -> human via class' "$T/log" \
  || fail "the transition was not logged: $(cat "$T/log" 2>/dev/null)"

# --- RELAXING IS REFUSED WITHOUT A HUMAN ---------------------------------
# No tty here (the suite runs with stdin on a pipe), so this is the machine
# path, and it must refuse even though the caller asked plainly.
: >"$CAPLOG"
ATTN=human run class alpha --attention agent; unset ATTN
[ "$RC" = 1 ] || fail "relaxing must be refused with 1, got $RC: $OUT"
eq "relax-status" "$(jq 'd["status"]')" refused
eq "relax-reason" "$(jq 'd["reason"]')" relax
case "$(jq 'd["override"]')" in
  *terminal*) ;;
  *) fail "the refusal did not say what override exists, so a caller has to
guess: $OUT" ;;
esac
case "$(cat "$CAPLOG")" in
  *set-option*) fail \
    "it refused and wrote the option anyway: $(cat "$CAPLOG")" ;;
esac

# PASSIVE ranks with agent: from human it RELAXES (refused here, no tty),
# from agent it moves neither way and goes through. Control refuses it.
: >"$CAPLOG"
ATTN=human run class alpha --attention passive; unset ATTN
eq class-passive-relax "$(jq 'd.get("reason")')" relax
: >"$CAPLOG"
ATTN=agent run class alpha --attention passive; unset ATTN
eq class-passive-rc "$RC" 0
case "$(cat "$CAPLOG")" in
  *'@mux-attention passive'*) ;;
  *) fail "agent -> passive set nothing: $(cat "$CAPLOG")" ;;
esac
run class alpha --control passive
eq class-ctl-passive-rc "$RC" 2

# CONTROL IS JUDGED ON THE EFFECTIVE CLASS. An unmarked pane in a hybrid
# session IS hybrid, so marking it hybrid relaxes nothing and goes through;
# the same pane in a session with no mode is human, and the same call is a
# relax, refused.
: >"$CAPLOG"
run class alpha --control hybrid
eq "class-mode-same-rc" "$RC" 0
MODE=none run class alpha --control hybrid; unset MODE
eq "class-nomode-relax-rc" "$RC" 1
eq "class-nomode-relax-reason" "$(jq 'd["reason"]')" relax

# AND `--yes` ALONE IS NOT ENOUGH, which is the half that makes the flag mean
# anything: a flag is forgeable (the agent composes its own argv), so it
# grants nothing on its own. Same reasoning the send policy already uses.
: >"$CAPLOG"
ATTN=human run class alpha --attention agent --yes; unset ATTN
[ "$RC" = 1 ] || fail "--yes without a terminal must still refuse, got $RC"
case "$(cat "$CAPLOG")" in
  *set-option*) fail "--yes alone was accepted: $(cat "$CAPLOG")" ;;
esac

# ... AND WITH BOTH, IT GOES THROUGH. Driven under a pty, because the gate is
# `[ -t 0 ]` and no piped test can enter that branch: without this the whole
# relax path would be asserted only by its refusals, which is the vacuous
# shape this suite keeps finding.
if [ "$T_PTY" = none ]; then
  printf 'note %s: no script(1), the relax-allowed path is unchecked\n' "$_name"
else
  : >"$CAPLOG"
  t_pty "$T/pty.log" "env -u TMUX -u MUX_SHARE MUX_DIR='$MUX_DIR' \
MUX_CACHE='$MUX_CACHE' XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR' \
PATH='$T/bin:$PATH' CAPLOG='$CAPLOG' ATTN=human MUX_LOG='$T/log' \
PANESFILE='$PANESFILE' \
'$HERE/bin/mux' agent class alpha --attention agent --yes" >/dev/null 2>&1
  case "$(cat "$CAPLOG")" in
    *'@mux-attention agent'*) ;;
    *) fail "with a terminal AND --yes the relax was still refused, so the
override exists in the message and nowhere else: $(cat "$CAPLOG")" ;;
  esac
fi

# --- A SESSION WITH NO TRACKED AGENT IS no-such-name --------------------
run class nosuch --attention human
[ "$RC" = 3 ] || fail "an unknown session must exit 3, got $RC: $OUT"

# --- AND IT REFUSES TO CROSS A PARTITION -------------------------------
# Reclassifying decides who may TYPE into a pane, so doing it across a
# boundary is the laundering move with an extra step.
run class wsess --partition work --attention human
[ "$RC" = 1 ] || fail "a cross-partition class must exit 1, got $RC: $OUT"
eq "class-cross" "$(jq 'd["reason"]')" cross-partition
# The address form reaches the same gate (every SESSION verb splits it).
run class work::wsess --attention human
eq "class-addr-cross" "$(jq 'd["reason"]')" cross-partition


# --- R9: WHICH WINDOW, AND WHY AN INDEX IS NOT AN ANSWER -------------------
# `alpha` holds two agent windows by now: @1 `main` (pane %1, blocked) and @9
# `worker` (pane %9, idle). That is the shape a supervisor actually runs in,
# and every assertion in this section is about mux refusing to guess inside
# it rather than answering a different question confidently.

# THE BARE FORM REFUSES. It used to take the session's WORST agent, so
# `class alpha --attention human` escalated whichever worker happened to be
# worst, and `read alpha` captured it. Both succeed at the wrong thing, which
# is this codebase's signature failure, so the answer is a refusal.
# THE PRECONDITION IS BUILT HERE, not inherited: the class section above
# deliberately removes this record, and a fixture that depends on what three
# sections up happened to leave behind is one that breaks for reasons that
# have nothing to do with it.
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/p9" idle %9 400 alpha x
python3 - "$XDG_RUNTIME_DIR/mux/agent-state/global/p9" <<'PY'
import sys
# agent_rec writes window 0, and this pane is alpha's SECOND window. The
# field has to be set because `peers` still enumerates windows from the
# RECORDS while the resolver reads them from live tmux, so a fixture that
# left it at 0 would make the two disagree about one session. That
# disagreement is also the argument for `window_id`: a record's index names
# a SLOT, and an id does not.
p = sys.argv[1]
f = open(p).read().split()
f[1] = "7"
open(p, "w").write(" ".join(f) + "\n")
PY
_read alpha
[ "$RC" = 1 ] || fail "the bare form must refuse with two agent windows,
got rc=$RC: $OUT"
eq r9-bare-status "$(jq 'd["status"]')" refused
eq r9-bare-count "$(jq '"2 agent windows" in d["message"]')" True
# AND IT CARRIES WHAT RESOLVES IT. A refusal naming the candidate ids is
# recoverable in one step; one that merely says "ambiguous" sends the caller
# back to `peers` to work out what mux already knew.
eq r9-bare-lists-ids "$(jq 'd["message"].count("@") >= 2')" True
eq r9-bare-names-flag "$(jq '"--window" in d["message"]')" True

# A NAME RESOLVES, and so does the id, to the SAME pane. The name is the
# convenience and the id is the handle; if they disagreed, one of them would
# be a second rule for the same question.
_read alpha --window worker
[ "$RC" = 0 ] || fail "--window by name was refused: $OUT"
eq r9-name-pane "$(jq 'd["pane"]')" %9
eq r9-name-wid "$(jq 'd["window"]')" @9
_read alpha --window @9
[ "$RC" = 0 ] || fail "--window by id was refused: $OUT"
eq r9-id-pane "$(jq 'd["pane"]')" %9
_read alpha --window main
eq r9-other-pane "$(jq 'd["pane"]')" %1

# AN UNKNOWN NAME REFUSES, which is the whole reason mux matches names itself
# instead of handing them to tmux: tmux's own name resolution FAILS OPEN.
# Measured 2026-10-04, `-t sess:nosuchname` resolves to a DIFFERENT window and
# exits 0, so a typo would read somebody else's screen and report success.
_read alpha --window nosuchwindow
[ "$RC" = 1 ] || fail "an unknown window NAME must refuse, got rc=$RC: $OUT"
eq r9-badname-status "$(jq 'd["status"]')" refused
eq r9-badname-quotes "$(jq '"nosuchwindow" in d["message"]')" True
# AND IT DID NOT CAPTURE ANYTHING, asserted separately because the refusal
# message and the absence of an answer are different bugs: a verb that
# refuses and answers anyway has told the caller two things.
eq r9-badname-no-text "$(jq '"text" not in d')" True

# AN UNKNOWN ID REFUSES TOO, and the message says the thing that makes an id
# trustworthy: it is never reused, so a stale one names NOTHING rather than
# whatever took the slot.
_read alpha --window @99
[ "$RC" = 1 ] || fail "an unknown window ID must refuse, got rc=$RC: $OUT"
eq r9-badid-status "$(jq 'd["status"]')" refused

# AN ID FROM ANOTHER SESSION REFUSES. A window id is server-global, so this
# is the one way an id can be precise and still wrong, and it is the case a
# caller reaches by pasting from a `peers --all`. @2 is bravo's.
_read alpha --window @2
[ "$RC" = 1 ] || fail "a foreign window id must refuse, got rc=$RC: $OUT"
eq r9-foreign-id "$(jq 'd["status"]')" refused
# The control: that same id DOES work for the session that owns it, so the
# refusal above is about membership and not about the id being unreadable.
_read bravo --window @2
[ "$RC" = 0 ] || fail "the owning session could not use its own id: $OUT"
eq r9-owner-id-pane "$(jq 'd["pane"]')" %2

# THE SEND GATE JUDGES THE PANE IT WILL TYPE INTO, not the session's worst.
# Those differ exactly when it matters: `main` is blocked and `worker` is
# idle, so a session-wide verdict would either lock the idle worker out or,
# worse, let a charge through to the blocked one with no acknowledgement.
pol 'send-blocked control:agent'
: >"$CAPLOG"
CLASS=agent run send alpha --window worker 'queued'; unset CLASS
[ "$RC" = 0 ] || fail "an idle worker was refused because a SIBLING window is
blocked, which is the session-wide verdict leaking into a per-window ask:
rc=$RC $OUT"
# ... and typed in at once: a blocked sibling's verdict would QUEUE it.
[ "$(jq 'd["delivery"]')" = submitted ] || fail "an idle worker's message
was held as if it were its SIBLING's (blocked), which is the session-wide
verdict leaking into a per-window ask: $OUT"
: >"$CAPLOG"
CLASS=agent run send alpha --window main 'queued'; unset CLASS
[ "$RC" = 0 ] || fail "a blocked pane refused an ordinary message, which
it should hold for its next idle: rc=$RC $OUT"
eq r9-send-blocked "$(jq 'd["status"]')" queued
case "$(cat "$CAPLOG")" in
  *send-keys*|*paste-buffer*)
    fail "it queued and typed anyway: $(cat "$CAPLOG")" ;;
esac
run queue --drop "$(jq 'd["id"]')"

# `peers` CARRIES BOTH, which is the answer side: a caller that cannot read
# the id cannot use the interface above.
run peers
eq r9-peers-wid \
  "$(jq 'sorted(p["window_id"] for p in d["peers"] \
if p["session"]=="alpha")')" "['@1', '@9']"
eq r9-peers-wname \
  "$(jq 'sorted(p["window_name"] for p in d["peers"] \
if p["session"]=="alpha")')" "['main', 'worker']"

# --- AN AMBIGUOUS NAME IS REFUSED, NOT RESOLVED ---------------------------
# ONLY ACT ON UNIQUENESS, rather than enforcing it: mux does not rename a
# window to keep names unique, because a caller that chose the name has to be
# able to re-derive it, and a suffix mux invented is not something it can
# know. So a duplicate is legal and merely unaddressable BY NAME.
printf 'alpha\t@11\tworker\t%%11\tglobal\n' >>"$PANESFILE"
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/pb" idle %11 400 alpha x
_read alpha --window worker
[ "$RC" = 1 ] || fail "a name matching two windows must refuse rather than
pick one, got rc=$RC: $OUT"
eq r9-ambig-status "$(jq 'd["status"]')" refused
eq r9-ambig-says-two "$(jq '"2 windows" in d["message"]')" True
# AND THE IDS ARE IN IT, which is what keeps an ambiguous name RECOVERABLE
# rather than a dead end: this is the one refusal whose remedy the caller
# cannot work out for itself.
eq r9-ambig-lists "$(jq 'all(w in d["message"] for w in ("@9", "@11"))')" True
# ... and the id still works, which is the recovery actually happening.
_read alpha --window @11
[ "$RC" = 0 ] || fail "the id did not resolve an ambiguously named window,
so the refusal above is a dead end: $OUT"
eq r9-ambig-recover "$(jq 'd["pane"]')" %11

# --- `humming` and the one way it could have broken a caller --------------
# `wait` compares the state as an exact string, so a new state between
# `working` and `idle` would silently stop `wait idle` returning: a supervisor
# would keep waiting while its worker sat at a prompt ready for input, and
# with a long-running background job it would burn the whole timeout and
# report `timed-out` about a turn that HAD ended.
sleep 30 & _hjob=$!
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/ph" idle %12 400 hum x
printf '%s\n' "$_hjob" >"$XDG_RUNTIME_DIR/mux/agent-state/global/ph.hum"
printf 'hum\t/srv/hum\n' >>"$MUX_STATE/sessions.global"

run status --any
eq hum-status-rc "$RC" 0

# BOTH GREENS SATISFY `idle`, because both mean the turn is over.
RC=0
OUT=$(env -u TMUX -u MUX_SHARE MUX_DIR="$MUX_DIR" MUX_CACHE="$MUX_CACHE" \
  XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" PATH="$T/bin:$PATH" \
  CAPLOG="${CAPLOG:-/dev/null}" PANESFILE="${PANESFILE:-/dev/null}" \
  timeout 20 "$HERE/bin/mux" agent wait hum idle -t 3 2>"$T/err") || RC=$?
[ "$RC" != 124 ] || fail "wait never returned at all"
eq hum-wait-idle-rc "$RC" 0
eq hum-wait-idle-status "$(jq 'd["status"]')" ok
# AND IT REPORTS THE STATE REACHED, not the one asked for. Echoing the request
# back would hide the only distinction the caller needs: "ready" and "ready,
# with work still running" are different answers to the same question.
eq hum-wait-reports-reached "$(jq 'd["state"]')" humming

# `wait working` MUST STAY EXACT, which is why this is membership and not a
# rank comparison: a caller waiting for a turn to START must not be satisfied
# by a session that has already finished one.
RC=0
OUT=$(env -u TMUX -u MUX_SHARE MUX_DIR="$MUX_DIR" MUX_CACHE="$MUX_CACHE" \
  XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" PATH="$T/bin:$PATH" \
  CAPLOG="${CAPLOG:-/dev/null}" PANESFILE="${PANESFILE:-/dev/null}" \
  timeout 20 "$HERE/bin/mux" agent wait hum working -t 1 2>"$T/err") || RC=$?
eq hum-wait-working-rc "$RC" 1
eq hum-wait-working-status "$(jq 'd["status"]')" timed-out

# `humming` IS WAITABLE IN ITS OWN RIGHT, for a caller that specifically wants
# to know the background work is still going.
RC=0
OUT=$(env -u TMUX -u MUX_SHARE MUX_DIR="$MUX_DIR" MUX_CACHE="$MUX_CACHE" \
  XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" PATH="$T/bin:$PATH" \
  CAPLOG="${CAPLOG:-/dev/null}" PANESFILE="${PANESFILE:-/dev/null}" \
  timeout 20 "$HERE/bin/mux" agent wait hum humming -t 3 2>"$T/err") || RC=$?
eq hum-wait-humming-rc "$RC" 0

# AND A SEND REACHES IT WITH NO OVERRIDE AND NO GRANT, which is the defect
# the gate's `humming` arm was named for. It used to fall through to `*)`,
# the arm for a state word THIS mux cannot classify, so queueing the next
# instruction into a session whose turn had ended with a build still running
# demanded `--blind` AND a root-owned `send-unknown` line: the hardest pane
# on the box to talk to, and the one most obviously ready for input.
: >"$CAPLOG"
CLASS=agent run send hum 'the next instruction'; unset CLASS
eq hum-send-rc "$RC" 0
eq hum-send-status "$(jq 'd["status"]')" ok
# AND IT REPORTS THE SAME STATE `peers` DOES, which is the half that was
# actually broken: the resolver read the record's RAW field 1, so send
# answered `idle` for a pane peers called `humming`, and the root-readable
# audit log recorded that word too. Two verbs, one declared vocabulary, one
# pane, two answers.
eq hum-send-state "$(jq 'd["state"]')" humming
# THE TEXT ACTUALLY LANDED, rather than the verb merely answering ok: a gate
# that refused would also have to not paste, so asserting the document alone
# cannot tell a grant from a well-worded refusal.
case $(cat "$CAPLOG") in
(*paste-buffer*) ;;
(*) fail "hum-send-pasted: nothing was pasted: $(cat "$CAPLOG")" ;;
esac

# AND THE CONTROL IS THE ARM IT WAS TAKEN OUT OF: a state word mux cannot
# classify is still refused, so this widened the list rather than the gate.
# `odd` carries `weirdstate`, which no mux emits.
CLASS=agent run send odd 'should not land'; unset CLASS
eq hum-unknown-still-refused-rc "$RC" 1
eq hum-unknown-still-refused "$(jq 'd["reason"]')" unknown

kill "$_hjob" 2>/dev/null; wait "$_hjob" 2>/dev/null || true

# AND WITH THE JOB GONE IT IS PLAIN idle AGAIN, with nothing re-emitted.
RC=0
OUT=$(env -u TMUX -u MUX_SHARE MUX_DIR="$MUX_DIR" MUX_CACHE="$MUX_CACHE" \
  XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" PATH="$T/bin:$PATH" \
  CAPLOG="${CAPLOG:-/dev/null}" PANESFILE="${PANESFILE:-/dev/null}" \
  timeout 20 "$HERE/bin/mux" agent wait hum idle -t 3 2>"$T/err") || RC=$?
eq hum-wait-cleared "$(jq 'd["state"]')" idle


pass
