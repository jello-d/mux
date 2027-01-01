#!/bin/sh
# test/mux-agent-status.t - `mux agent`: status, peers, read and wait.
# The shared stub and helpers are test/mux-agent-fixture_lib.
set -eu
_name=mux-agent-status
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/mux-agent-fixture_lib"

# --- the happy answer -----------------------------------------------------
WATCHED=global run status; unset WATCHED
eq status-rc "$RC" 0
eq status-ok "$(jq 'd["status"]')" ok
eq status-parts "$(jq 'len(d["partitions"])')" 1
eq status-name "$(jq 'd["partitions"][0]["partition"]')" global
eq status-state "$(jq 'd["partitions"][0]["state"]')" blocked
# A NUMBER, not a string. That is most of the point of JSON over the
# tab-separated form: a consumer gets a type instead of an agreement.
eq status-count "$(jq 'd["partitions"][0]["count"] + 1')" 2

# --- AND THE SESSIONS THE PARTITION HOLDS ---------------------------------
# `(partition, state, count)` can say that something happened and not WHAT, so
# a presenter fed only that cannot raise the banner mux has always raised:
# "Claude finished: <session>". The notifier reads this document, so the
# document has to carry the name.
eq status-sess-n "$(jq 'len(d["partitions"][0]["sessions"])')" 2
eq status-sess-0 "$(jq 'd["partitions"][0]["sessions"][0]["session"]')" alpha
eq status-sess-0st \
  "$(jq 'd["partitions"][0]["sessions"][0]["state"]')" blocked
eq status-sess-1 "$(jq 'd["partitions"][0]["sessions"][1]["session"]')" bravo
eq status-sess-1st \
  "$(jq 'd["partitions"][0]["sessions"][1]["state"]')" working

# EACH SESSION'S OWN STATE, NOT THE PARTITION'S. The collapsed `state` is the
# WORST across the partition, so a document that copied it down into every
# session would make a single blocked agent look like a box where everything
# needs you, and the notifier would raise a banner per session for one event.
# Asserted as a DIFFERENCE, because the fixture's two sessions disagree and
# nothing else here can tell the two readings apart.
[ "$(jq 'd["partitions"][0]["sessions"][0]["state"]')" \
  != "$(jq 'd["partitions"][0]["sessions"][1]["state"]')" ] \
  || fail "both sessions report the same state, so this is the partition's
collapsed state copied down rather than each session's own"

# A NAME CONTAINING A SPACE SURVIVES, which is why the helper emits the
# session LAST: the wire format is `<partition> <state> <session>` read with
# one `read -r`, the same rule the state record itself follows and the same
# bug this package shipped once when the order was flipped.
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/p8" idle %8 400 "two words" x
WATCHED=global run status; unset WATCHED
_spaced=0
for _i in 0 1 2; do
  [ "$(jq "d[\"partitions\"][0][\"sessions\"][$_i][\"session\"]")" \
    = "two words" ] && _spaced=1
done
[ "$_spaced" = 1 ] || fail "a session name containing a space did not read
back whole, so the wire format put it anywhere but last"

# AND THE DOCUMENT CARRIES NOTHING CLOCK-DERIVED, asserted as an EQUALITY
# between two reads rather than by naming a field, because the property is
# what matters and a future field could break it under a different name.
# `mux agent stream` emits only when the document CHANGES, so one age in here
# makes every tick a change: the stream becomes a poll that also pays for a
# diff, and every consumer repaints several times a minute for nothing. This
# is also why a reader is better off timing the ARRIVAL of a line, which needs
# no agreement with a remote clock at all.
WATCHED=global run status; unset WATCHED
_doc1=$OUT
sleep 1.1
WATCHED=global run status; unset WATCHED
[ "$_doc1" = "$OUT" ] || fail "two reads a second apart differ, so the
document carries something clock-derived and the stream will emit on every
tick for ever:
  [$_doc1]
  [$OUT]"
rm -f "$XDG_RUNTIME_DIR/mux/agent-state/global/p8"

# --- SCOPED TO THE CALLER'S PARTITION BY DEFAULT --------------------------
# `_all` was PARSED AND NEVER READ until 0.73, so every caller got every
# partition and the flag was decoration. The shipped skill says the opposite,
# one sentence after calling a partition an isolation boundary, so an agent
# in `work` reading `status` was told it was seeing its own partition while
# being handed `global`'s state and counts.
#
# The old assertion here encoded the bug: it asserted `--any` returned BOTH
# partitions, which was true only because nothing was scoping. A flag that
# parses and does nothing is worse than a missing one, because the caller
# believes it asked for something.
WATCHED=global run status --any; unset WATCHED
eq scoped-default "$(jq 'len(d["partitions"])')" 1
eq scoped-is-mine "$(jq 'd["partitions"][0]["partition"]')" global

# --all WIDENS, which is the direction the tray depends on: a reader on
# another box cannot know the partition names to ask for.
WATCHED=global run status --all --any; unset WATCHED
eq all-widens "$(jq 'len(d["partitions"])')" 2

# --partition SELECTS one that is not mine, and is the flag the skill
# documents and the verb did not parse at all.
WATCHED=global run status --partition work --any; unset WATCHED
# STATUS BEFORE PAYLOAD, AND THIS IS THE FILE'S FIRST USE OF THE FLAG. The
# option loop is SHARED by status and peers, so a mutation removing the
# `--partition` arm answers `{"status":"usage"}` here, and every payload
# index below raises inside the helper: the kill then reads "the answer did
# not parse: Traceback" and names nothing. The same guard exists at peers'
# first use and was put there alone, which the full corpus caught twice,
# because that one does not run first.
eq part-status "$(jq 'd["status"]')" ok
eq part-selects "$(jq 'len(d["partitions"])')" 1
eq part-is-named "$(jq 'd["partitions"][0]["partition"]')" work
# `run` captures the status into $RC, so `$?` here reads the WRAPPER and is 0
# whatever the verb did: the same shape as the vacuous assertions this suite
# has been bitten by before.
run status --partition
eq part-needs-a-name "$RC" 2
eq part-needs-a-name-says "$(jq 'd["status"]')" usage

# --- ATTACHED BY DEFAULT, --any for everything ----------------------------
# A tray item means somebody is looking at it, and an agent asking what is
# going on wants the answer a human would see. Asserted IN SCOPE, so it cannot
# be confused with the scoping above: the caller's own partition, with and
# without a client attached to it.
WATCHED=global run status; unset WATCHED
eq default-hides-unwatched "$(jq 'len(d["partitions"])')" 1
WATCHED= run status --any; unset WATCHED
eq any-shows-unattached "$(jq 'len(d["partitions"])')" 1

# --- NOTHING WATCHED IS AN EMPTY ARRAY, NOT AN ERROR ----------------------
# The JSON form of "empty is exit 0": a box where nobody is attached answers
# the same SHAPE as one with five partitions, so a consumer never has to tell
# a quiet answer from a broken one by looking at the exit code alone.
WATCHED= run status; unset WATCHED
eq empty-rc "$RC" 0
eq empty-ok "$(jq 'd["status"]')" ok
eq empty-arr "$(jq 'len(d["partitions"])')" 0

# --- peers: every session, and what it is doing ---------------------------
# The verb an agent reaches for first. HEADLESS by construction (sessions
# come from the state FILES and roots from the session set), so it answers
# over a transport, at boot, with no tmux client and no server attached.
# $MUX_STATE, which harness_lib already pins and exports for exactly this. Two
# wrong guesses first, and both failed the same silent way (an empty root,
# no error), which is why the assertion below is on the root and not merely
# on the peer being present: XDG_STATE_HOME (which `run` does not pass
# through) and $HOME/.local/state/mux (which MUX_STATE overrides).
printf 'alpha	/srv/alpha
bravo	/srv/bravo
' >"$MUX_STATE/sessions.global"
printf 'wsess	/srv/wsess
' >"$MUX_STATE/sessions.work"

run peers
eq peers-rc "$RC" 0
eq peers-ok "$(jq 'd["status"]')" ok
eq peers-n "$(jq 'len(d["peers"])')" 2
eq peers-names "$(jq 'sorted(p["session"] for p in d["peers"])')" \
  "['alpha', 'bravo']"
eq peers-state \
  "$(jq '[p["state"] for p in d["peers"] if p["session"]=="alpha"][0]')" \
  blocked
# THE ROOT COMES FROM THE SESSION SET, which is a different source from the
# state files, and sourcing mux-sessions_lib without mux-paths_lib gave every
# peer an empty root plus six `mux_state_path: not found` lines on stderr. A
# plausible answer, silently wrong: exactly the lib-needs-a-lib trap.
eq peers-root \
  "$(jq '[p["root"] for p in d["peers"] if p["session"]=="alpha"][0]')" \
  /srv/alpha

# AGE, NOT AN EPOCH, resolved against the clock that wrote it. The obvious
# design emits the epoch and works until the reader is on another machine,
# where a box a few seconds off shows "idle 4s" as "idle 2m" and one badly off
# shows a negative.
#
# ASSERTED WITH A FRESH RECORD, because the fixtures above use epoch 100 and
# would make a leaked epoch and a genuine 55-year age indistinguishable. This
# one was written just now, so an age is single digits and an epoch is 1.7
# billion: no threshold to tune, and the two cannot be confused.
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/p9" idle %5 \
  "$(date +%s)" fresh x
printf 'fresh	/srv/fresh
' >>"$MUX_STATE/sessions.global"
run peers
eq peers-age-number "$(jq 'type(d["peers"][0]["age"]).__name__')" int
eq peers-age-sane "$(jq 'all(p["age"] >= 0 for p in d["peers"])')" True
# A record stamped in the FUTURE, which is what the clamp exists for: this
# host's clock moved, and "0" is the honest floor for "it began no earlier
# than now". Without a case for it the clamp is a guard nothing can kill.
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/p8" idle %8 \
  "$(( $(date +%s) + 3600 ))" ahead x
printf 'ahead\t/srv/ahead\n' >>"$MUX_STATE/sessions.global"
run peers
eq peers-clamped \
  "$(jq '[p["age"] for p in d["peers"] if p["session"]=="ahead"][0]')" 0
eq peers-age-is-age \
  "$(jq '[p["age"] for p in d["peers"] if p["session"]=="fresh"][0] < 60')" \
  True

# --- peers reports WHO CONTROLS each pane ---------------------------------
# So a caller can see the classification without attempting a send and reading
# the refusal. One tmux query per PARTITION rather than per peer.
MODE=none CLASS2=agent run peers; unset MODE CLASS2
eq peers-class-default \
  "$(jq '[p["control"] for p in d["peers"] if p["session"]=="alpha"][0]')" \
  human
# A SESSION WITH NO MODE IS human, reported as such rather than null: null
# is kept for "unknowable".
eq peers-mode-default \
  "$(jq '[p["mode"] for p in d["peers"] if p["session"]=="alpha"][0]')" \
  human
eq peers-class-agent \
  "$(jq '[p["control"] for p in d["peers"] if p["session"]=="bravo"][0]')" \
  agent

# THE SESSION MODE IS THE CLASS OF AN UNMARKED PANE, and a pane's own marker
# still wins over it: this is the field a sender reads to choose between a
# message and a request file.
MODE=hybrid CLASS2=agent run peers; unset MODE CLASS2
eq peers-class-from-mode \
  "$(jq '[p["control"] for p in d["peers"] if p["session"]=="alpha"][0]')" \
  hybrid
eq peers-mode-hybrid \
  "$(jq '[p["mode"] for p in d["peers"] if p["session"]=="alpha"][0]')" \
  hybrid
eq peers-marker-beats-mode \
  "$(jq '[p["control"] for p in d["peers"] if p["session"]=="bravo"][0]')" \
  agent

# NULL IS NOT `human`, and that distinction is the point. With no server
# reachable (a remote `peers` at boot, which this verb is designed for),
# every pane would otherwise report as human-controlled: plausible, and wrong.
# peers still ANSWERS, because it derives its sessions from the state files.
NOSERVER=1 run peers; unset NOSERVER
eq peers-headless-rc "$RC" 0
eq peers-headless-n "$(jq 'len(d["peers"])')" 4
eq peers-headless-null "$(jq 'all(p["control"] is None for p in d["peers"])')" \
  True
# ... and the rest of the answer is unaffected, which is what makes it a
# missing FIELD rather than a missing answer.
eq peers-headless-state \
  "$(jq '[p["state"] for p in d["peers"] if p["session"]=="alpha"][0]')" \
  blocked

# A PANE THAT IS GONE but whose record is not: the class is unknowable, which
# is null rather than the default. `dead` records pane %7, which is in no
# window of the live listing.
MODE=none CLASS2=agent run peers --partition work; unset MODE CLASS2
# STATUS BEFORE PAYLOAD, at peers' first use of the flag. This is the rule the
# contract gives a consumer, and it is what makes a failure legible: a mutation
# that removed the `--partition` arm answers `{"status":"usage"}` (valid JSON
# with no `peers` key), so every assertion below raises inside the helper and
# the kill lands on "the answer did not parse: Traceback" rather than on
# anything named. Guarding only the later use was not enough, because this one
# runs first; the full corpus said so both times.
eq peers-part-status "$(jq 'd["status"]')" ok
eq peers-stale-pane \
  "$(jq '[p["control"] for p in d["peers"] if p["session"]=="dead"][0]')" \
  None
# AND THE CONTROL BESIDE IT, or the case passes for a fixture that cannot
# fail: a live pane in the same partition must still report its class.
eq peers-live-pane-not-null \
  "$(jq '[p["control"] for p in d["peers"] if p["session"]=="wsess"][0]')" \
  human

# --- peers is scoped to ONE partition, and --all widens it ----------------
run peers
eq peers-n-after "$(jq 'len(d["peers"])')" 4
eq peers-scoped "$(jq 'set(p["partition"] for p in d["peers"])')" "{'global'}"
run peers --partition work
# STATUS FIRST, THEN THE PAYLOAD, which is the rule the contract itself gives a
# consumer and the reason this assertion exists: a mutation that removed the
# `--partition` arm answered `{"status":"usage"}` (valid JSON with no `peers`
# key), so the helper raised and the kill landed on "the answer did not parse:
# Traceback" rather than on anything named. The full corpus reported it as a
# record dying for the wrong reason, which is the driver doing its job.
eq peers-other-status "$(jq 'd["status"]')" ok
eq peers-other-n "$(jq 'len(d["peers"])')" 2
eq peers-other "$(jq 'set(p["partition"] for p in d["peers"])')" "{'work'}"
run peers --all
eq peers-all "$(jq 'sorted(set(p["partition"] for p in d["peers"]))')" \
  "['global', 'work']"

# An unknown partition is not an error here: it has no sessions, so it has no
# peers, and `[]` is an answer. Inventing a refusal would make a caller
# distinguish "empty" from "wrong" for a question with one honest answer.
run peers --partition nosuchpartition
eq peers-unknown-rc "$RC" 0
eq peers-unknown-n "$(jq 'len(d["peers"])')" 0

run peers --nosuchoption
eq peers-badopt-rc "$RC" 2
eq peers-badopt "$(jq 'd["status"]')" usage
run peers --partition
eq peers-bare-part-rc "$RC" 2
eq peers-bare-part "$(jq '"needs a name" in d["message"]')" True

# --- read: what is on that agent's screen ---------------------------------
# THE PANE IS RESOLVED NOW, from the state record, rather than taken from a
# caller. An id cached from an earlier `peers` can have died and been replaced,
# and capturing the wrong pane is the plausible-wrong-answer shape.

_read alpha
eq read-rc "$RC" 0
eq read-ok "$(jq 'd["status"]')" ok
eq read-session "$(jq 'd["session"]')" alpha
# The pane comes from the RECORD, so it is the pane the agent is actually in.
eq read-pane "$(jq 'd["pane"]')" %1
# A SECOND SESSION, WITH A DIFFERENT PANE, because the first one's pane is %1
# and a hardcoded %1 passes every assertion about it. Mutation said so: the
# resolver was replaced by a constant and nothing noticed.
_read bravo
eq read-pane-other "$(jq 'd["pane"]')" %2
# NOT WHAT THE `tm` MUTATION REACHES, and that is worth saying: the default
# socket holds no records, so `read-rc` above fails first and carries the
# record. This asserts the ASK rather than the outcome, which is the half that
# survives a wrong server giving a PLAUSIBLE answer, and no one-line mutation
# produces that. Kept unrecorded rather than deleted: the wrong-socket bug has
# shipped three times here, every time answering something believable.
grep -q 'CAPTURED -L ' "$CAPLOG" \
  || fail "read captured from the DEFAULT tmux socket, not the
partition's: $(cat "$CAPLOG")"
# AND THE TEXT SURVIVES A ROUND TRIP, quotes and backslash included. This is
# the first verb whose payload is arbitrary terminal output, which is exactly
# the input the JSON escaper exists for.
eq read-text "$(jq 'd["text"].splitlines()[1]')" 'he said "hi" \ there'

# THE VISIBLE PANE BY DEFAULT, scrollback only when asked: an agent pane's
# scrollback can be enormous, and a verb whose default answer is unbounded is
# one a caller learns to be afraid of.
grep -q 'capture-pane -p -J -t %1$' "$CAPLOG" \
  || fail "the default capture asked for scrollback: $(cat "$CAPLOG")"
: >"$CAPLOG"
_read alpha -n 50
grep -q -- '-S -50' "$CAPLOG" \
  || fail "-n did not reach capture-pane: $(cat "$CAPLOG")"

# AN OPTION IS AN OPTION WHEREVER IT SITS. The front end stops parsing at the
# first positional, which is tolerable for a human who can see the result and
# not for a caller composing argv, where order becomes a rule nobody wrote
# down. `mux agent read mux -n 5` failed exactly that way once.
: >"$CAPLOG"
_read -n 50 alpha
eq read-opt-before "$RC" 0
grep -q -- '-S -50' "$CAPLOG" || fail "an option before the session was lost"

_read nosuchsession
eq read-unknown-rc "$RC" 3
eq read-unknown "$(jq 'd["status"]')" no-such-name
_read
eq read-noargs-rc "$RC" 2
_read alpha bravo
eq read-two-rc "$RC" 2
eq read-two "$(jq '"one SESSION" in d["message"]')" True
_read alpha -n x
eq read-badn-rc "$RC" 2

# --- wait: block until it gets there --------------------------------------
# ALREADY THERE RETURNS AT ONCE, rather than after the first poll interval.
run wait alpha blocked -t 5
eq wait-rc "$RC" 0
eq wait-ok "$(jq 'd["status"]')" ok
eq wait-waited "$(jq 'd["waited"] < 3')" True

# TIMED-OUT IS ITS OWN STATUS AND NOT ITS OWN EXIT CODE, which is the whole
# argument for carrying both: "it did not happen in time" is a refusal as far
# as a shell is concerned, and a reader that wants to tell it from every other
# refusal reads the word. Widening mux's four codes would cost latch the
# attribution it gets from 126, 127 and 255 never being mux's.
# BOUNDED BY THE TEST, not just by the verb, because the guard under test IS
# the verb's bound: mutate it away and an unbounded loop hangs the suite
# instead of failing it. `timeout` turns "the guard is gone" into a verdict,
# which is the same shape mux-latch-stall.t uses for its own stalled peers.
RC=0
OUT=$(env -u TMUX -u MUX_SHARE MUX_DIR="$MUX_DIR" MUX_CACHE="$MUX_CACHE" \
  XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" PATH="$T/bin:$PATH" \
  CAPLOG="${CAPLOG:-/dev/null}" \
  timeout 20 "$HERE/bin/mux" agent wait alpha idle -t 1 2>"$T/err") \
  || RC=$?
[ "$RC" != 124 ] || fail "wait never returned: its timeout is not bounding
anything, so a caller asking about a session that never changes hangs forever"
eq wait-to-rc "$RC" 1
eq wait-to-status "$(jq 'd["status"]')" timed-out
# AND IT REPORTS THE STATE IT IS ACTUALLY IN: "not idle yet" is a different
# problem from "blocked and waiting for a human", and a caller that has just
# burned its timeout should not need a second round trip to find out which.
eq wait-to-state "$(jq 'd["state"]')" blocked
eq wait-to-wanted "$(jq 'd["wanted"]')" idle

run wait nosuchsession idle -t 1
eq wait-unknown-rc "$RC" 3
eq wait-unknown "$(jq 'd["status"]')" no-such-name
# A STATE MUX NEVER EMITS is a usage error, not a wait that can never end.
run wait alpha nosuchstate -t 1
eq wait-badstate-rc "$RC" 2
eq wait-badstate "$(jq '"not a state" in d["message"]')" True
run wait alpha
eq wait-noargs-rc "$RC" 2
run wait alpha idle -t x
eq wait-badt-rc "$RC" 2

# --- wait --id: THE TURN A MESSAGE STARTED ---------------------------------
# A session-wide `wait idle` right after a send is satisfied by the idle
# BEFORE the turn starts. `--id` asks for that message's turn: delivered (its
# fate), named by `.turn` (or a later message), and no longer working. Built
# by hand on a pane of its own, removed afterwards; -t 0 checks once.
_wsd=$XDG_RUNTIME_DIR/mux/agent-state/global
_wqr=$T/state/send-queue/global
_wqd=$_wqr/40
_wnow=$(date +%s)
mkdir -p "$_wqd"
printf '3\n' >"$_wqr/.seq"
printf '1 delivered %s 40\n2 dropped %s 40 cancelled\n' "$_wnow" "$_wnow" \
  >"$_wqr/.done"
printf '%s 1.1 40 -\nwaiter\t0\tmain\nqueued text' "$_wnow" >"$_wqd/3"
agent_rec "$_wsd/40" idle %40 "$((_wnow - 50))" waiter
run wait waiter --id 40-1 -t 0
eq wid-not-started "$RC:$(jq 'd["status"]')" 1:timed-out
printf '1\n' >"$_wsd/40.turn"
agent_rec "$_wsd/40" working %40 "$_wnow" waiter
run wait waiter --id 40-1 -t 0
eq wid-working "$RC:$(jq 'd["status"]')" 1:timed-out
agent_rec "$_wsd/40" idle %40 "$_wnow" waiter
run wait waiter --id 40-1 -t 0
eq wid-ended "$RC:$(jq 'd["status"]'):$(jq 'd["state"]')" 0:ok:idle
eq wid-echo "$(jq 'd["id"]')" 40-1
# A BLOCK BEFORE THE DELIVERY is the prompt the message answered, not one
# its turn stopped at; a block since then is.
agent_rec "$_wsd/40" blocked %40 "$((_wnow - 50))" waiter
run wait waiter --id 40-1 -t 0
eq wid-old-block "$RC:$(jq 'd["status"]')" 1:timed-out
agent_rec "$_wsd/40" blocked %40 "$_wnow" waiter
run wait waiter --id 40-1 -t 0
eq wid-blocked "$RC:$(jq 'd["state"]')" 0:blocked
# A LATER message's turn means this one's is over.
printf '5\n' >"$_wsd/40.turn"
agent_rec "$_wsd/40" idle %40 "$_wnow" waiter
run wait waiter --id 40-1 -t 0
eq wid-later "$RC" 0
# LATER IS BY THE CLAIM'S EPOCH (`.turn` line 2), not the number: a
# restart moves older messages, so a LOWER number claimed after delivery
# is a later turn, and a HIGHER one claimed before it is not.
printf '50 delivered %s 40\n51 delivered %s 40\n' "$_wnow" "$_wnow" \
  >>"$_wqr/.done"
printf '7\n%s\n' "$_wnow" >"$_wsd/40.turn"
run wait waiter --id 40-50 -t 0
eq wid-later-lower "$RC:$(jq 'd["status"]')" 0:ok
printf '60\n%s\n' "$((_wnow - 100))" >"$_wsd/40.turn"
run wait waiter --id 40-51 -t 0
eq wid-earlier-higher "$RC:$(jq 'd["status"]')" 1:timed-out
printf '5\n' >"$_wsd/40.turn"
# A MESSAGE A RESTART MOVED is waited for on the pane it went to, not the
# pane its id names (39 here, which holds nothing of waiter's).
printf '4 delivered %s 40\n' "$_wnow" >>"$_wqr/.done"
run wait waiter --id 39-4 -t 0
eq wid-moved "$RC:$(jq 'd["status"]')" 0:ok
# Still queued, dropped, never issued, someone else's pane, malformed.
run wait waiter --id 40-3 -t 0
eq wid-queued "$RC:$(jq '"queued" in d["message"]')" 1:True
run wait waiter --id 40-2 -t 0
eq wid-dropped "$RC:$(jq 'd["status"]')" 1:refused
run wait waiter --id 40-9 -t 0
eq wid-unknown "$RC:$(jq 'd["status"]'):$(jq '"no fate" in d["message"]')" \
  3:no-such-name:True
run wait alpha --id 40-1 -t 0
eq wid-other-session "$RC:$(jq 'd["status"]')" 3:no-such-name
run wait waiter idle --id 40-1
eq wid-and-state "$RC" 2
# Malformed: refused, never read as a plain `wait idle` that succeeds.
run wait waiter idle --id 40 -t 0
eq wid-bad "$RC" 2
# B IN wait: a `working` record whose turn ended unheard (the busy marker
# gone on two sightings; no /proc here, so no CPU) is ended, and the wait
# returns instead of sitting out its timeout.
t_fake_agent claude
( exec "$T/bin/claude" 120 ) &
_WAP=$!
t_trap "kill $_WAP 2>/dev/null || :"
agent_rec "$_wsd/40" working %40 "$((_wnow - 60))" waiter
printf '%s ? %s\n' "$((_wnow - 4))" "$((_wnow - 60))" >"$_wsd/40.stale"
# A DRAFT IN THE BOX hides the marker mid-turn (measured on Claude Code), so
# an absent marker over one proves nothing: left working.
BOXSCREEN=draft MUX_HUM_PROC=$T/noproc PANEPID=$$ EMITSESS=waiter \
  run wait waiter idle -t 3; unset BOXSCREEN MUX_HUM_PROC PANEPID EMITSESS
eq wait-unstale-draft "$RC:$(jq 'd["state"]')" 1:working
printf '%s ? %s\n' "$((_wnow - 4))" "$((_wnow - 60))" >"$_wsd/40.stale"
BOXSCREEN= MUX_HUM_PROC=$T/noproc PANEPID=$$ EMITSESS=waiter \
  run wait waiter idle -t 3; unset BOXSCREEN MUX_HUM_PROC PANEPID EMITSESS
kill "$_WAP" 2>/dev/null || true
eq wait-unstale "$RC:$(jq 'd["state"]')" 0:idle
eq wait-unstale-cause "$(sed -n 1p "$_wsd/40.why")" 'Stale -'
# And in `wait --id`: the message's turn, ended unheard, is over.
( exec "$T/bin/claude" 120 ) &
_WAP=$!
t_trap "kill $_WAP 2>/dev/null || :"
printf '1\n' >"$_wsd/40.turn"
agent_rec "$_wsd/40" working %40 "$((_wnow - 60))" waiter
printf '%s ? %s\n' "$((_wnow - 4))" "$((_wnow - 60))" >"$_wsd/40.stale"
BOXSCREEN= MUX_HUM_PROC=$T/noproc PANEPID=$$ EMITSESS=waiter \
  run wait waiter --id 40-1 -t 3
unset BOXSCREEN MUX_HUM_PROC PANEPID EMITSESS
kill "$_WAP" 2>/dev/null || true
t_trap :
eq wid-unstale "$RC:$(jq 'd["state"]')" 0:idle
# A PROMPT NO HOOK REPORTED (agy): `wait` reads it off the screen as
# blocked, with the agent's pid in `.ask`, and stops waiting.
t_fake_agent agy
( exec "$T/bin/agy" 120 ) &
_WAP=$!
t_trap "kill $_WAP 2>/dev/null || :"
rm -f "$_wsd/40.turn" "$_wsd/40.why" "$_wsd/40.stale"
agent_rec "$_wsd/40" working %40 "$((_wnow - 60))" waiter
ASKSCREEN=1 MUX_HUM_PROC=$T/noproc PANEPID=$$ EMITSESS=waiter \
  run wait waiter idle -t 3
unset ASKSCREEN MUX_HUM_PROC PANEPID EMITSESS
kill "$_WAP" 2>/dev/null || true
t_trap :
eq wait-ask "$(cut -d' ' -f1 "$_wsd/40"):$(sed -n 1p "$_wsd/40.why")" \
  'blocked:Screen -'
eq wait-ask-pid "$(cat "$_wsd/40.ask" 2>/dev/null)" "$_WAP"
rm -f "$_wsd/40.ask"
rm -f "$_wsd/40" "$_wsd/40.turn" "$_wsd/40.why" "$_wsd/40.stale" \
  "$_wqr/.seq" "$_wqr/.done" "$_wqd/3"
rmdir "$_wqd"


pass
