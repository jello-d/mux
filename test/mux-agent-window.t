#!/bin/sh
# test/mux-agent-window.t - `mux agent`: pin, label, state and coordinate.
# The shared stub and helpers are test/mux-agent-fixture_lib.
set -eu
_name=mux-agent-window
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/mux-agent-fixture_lib"
agent_roster

# --- pin: R11, pin or unpin an EXISTING window -----------------------------
# Any window, an agent's or not; matched by @ID or a UNIQUE name against the
# session's live listing; written by id; nothing opened or switched.
_pinlog() { cat "$CAPLOG"; }
# A session of its own: main (no agent), feed, worker. Every session
# exists (the per-name answer is ensure's fixture).
SESSFILE=
cp "$PANESFILE" "$T/panes.keep"
printf 'pinme\t@20\tmain\t%%20\tglobal\t0\npinme\t@21\tfeed\t%%21\tglobal\t1
pinme\t@22\tworker\t%%22\tglobal\t2\n' >>"$PANESFILE"
cp "$PANESFILE" "$T/panes.pin"
: >"$CAPLOG"
run pin pinme --window feed
eq pin-rc "$RC" 0
eq pin-status "$(jq 'd["status"]')" ok
eq pin-window "$(jq 'd["window"]')" @21
eq pin-name "$(jq 'd["name"]')" feed
eq pin-pinned "$(jq 'd["pinned"]')" True
eq pin-at-default "$(jq 'd["at"]')" 1
case "$(_pinlog)" in
  *'set-option -w -t @21 @mux-pin 1'*) ;;
  *) fail "pin did not set @mux-pin on @21 by id: $(_pinlog)" ;;
esac
case "$(_pinlog)" in
  *new-window*|*select-window*|*switch-client*) fail "pin opened or \
switched something: $(_pinlog)" ;;
esac
: >"$CAPLOG"
run pin pinme --window @20 --off
eq pin-off-rc "$RC" 0
eq pin-off-name "$(jq 'd["name"]')" main
eq pin-off-pinned "$(jq 'd["pinned"]')" False
eq pin-off-at "$(jq 'd["at"]')" None
case "$(_pinlog)" in
  *'set-option -wu -t @20 @mux-pin'*) ;;
  *) fail "pin --off did not unset @mux-pin on @20: $(_pinlog)" ;;
esac
# --at N is the POSITION among pinned windows, written as the pin's value.
: >"$CAPLOG"
run pin pinme --window feed --at 2
eq pin-at-rc "$RC" 0
eq pin-at "$(jq 'd["at"]')" 2
case "$(_pinlog)" in
  *'set-option -w -t @21 @mux-pin 2'*) ;;
  *) fail "pin --at 2 did not write position 2: $(_pinlog)" ;;
esac
# Only what the bar can order: 1 to MUX_PIN_POSITIONS, one digit.
for _a in 0 9 12 x ''; do
  : >"$CAPLOG"
  run pin pinme --window feed --at "$_a"
  eq "pin-at-[$_a]-rc" "$RC" 2
  eq "pin-at-[$_a]-wrote" "$(_pinlog)" ""
done
# (No pane in pinme has an agent record: a feed is what wants pinning.)
# Two panes in one window are ONE window, not an ambiguity.
printf 'pinme\t@22\tworker\t%%23\tglobal\t2\n' >>"$PANESFILE"
run pin pinme --window worker
eq pin-twopanes-rc "$RC" 0
eq pin-twopanes-window "$(jq 'd["window"]')" @22
# Two WINDOWS by one name: refused, with the ids that resolve it.
printf 'pinme\t@24\tworker\t%%24\tglobal\t3\n' >>"$PANESFILE"
: >"$CAPLOG"
run pin pinme --window worker
eq pin-ambiguous-rc "$RC" 1
case $OUT in *@22*@24*|*@24*@22*) ;;
  *) fail "an ambiguous pin did not name both ids: $OUT" ;; esac
eq pin-ambiguous-wrote "$(_pinlog)" ""
cp "$T/panes.pin" "$PANESFILE"
# Unknown name, stale id, an id from ANOTHER session: refused, nothing
# written (a name is never handed to tmux, which would pin the current
# window).
for _w in nosuch @99 @1; do
  : >"$CAPLOG"
  run pin pinme --window "$_w"
  eq "pin-unknown-$_w-rc" "$RC" 1
  eq "pin-unknown-$_w-wrote" "$(_pinlog)" ""
done
NOSESSION=1 run pin ghost --window main; unset NOSESSION
eq pin-nosession-rc "$RC" 3
eq pin-nosession-status "$(jq 'd["status"]')" no-such-name
: >"$CAPLOG"
run pin wsess --window main --partition work
eq pin-cross-rc "$RC" 1
eq pin-cross-reason "$(jq 'd["reason"]')" cross-partition
eq pin-cross-wrote "$(_pinlog)" ""
# A write tmux refused is a refusal, never `pinned: true`.
SETFAIL=1 run pin pinme --window feed; unset SETFAIL
eq pin-writefail-rc "$RC" 1
eq pin-writefail-status "$(jq 'd["status"]')" refused
run pin pinme
eq pin-usage-rc "$RC" 2
run pin pinme --window feed --bogus
eq pin-bogus-rc "$RC" 2

# --- label: a DISPLAY LABEL drawn on the tab in place of the name --------
# The name stays the caller's handle; the label is what the human reads.
cp "$T/panes.pin" "$PANESFILE"
: >"$CAPLOG"
run label pinme --window feed 'Build feed'
eq lb-rc "$RC:$(jq 'd["status"]')" 0:ok
eq lb-window "$(jq 'd["window"]'):$(jq 'd["name"]'):$(jq 'd["label"]')" \
  '@21:feed:Build feed'
case "$(_pinlog)" in
  *'set-option -w -t @21 @mux-label Build feed'*) ;;
  *) fail "label did not set @mux-label on @21 by id: $(_pinlog)" ;;
esac
: >"$CAPLOG"
run label pinme --window @21 --off
eq lb-off "$RC:$(jq 'd["label"]')" 0:None
case "$(_pinlog)" in
  *'set-option -wu -t @21 @mux-label'*) ;;
  *) fail "label --off did not unset @mux-label on @21: $(_pinlog)" ;;
esac
# A `#` would restyle the bar, a control byte corrupts it, a long one eats
# it, an empty one is not a label: all refused with nothing written. And
# exactly one of TEXT and --off.
for _l in 'a#[fg=red]' "$(printf 'a\tb')" \
    'abcdefghijklmnopqrstuvwxyz0123456' ''; do
  : >"$CAPLOG"
  run label pinme --window feed "$_l"
  eq "lb-bad-[$_l]" "$RC:$(_pinlog)" 2:
done
: >"$CAPLOG"
run label pinme --window feed 'abcdefghijklmnopqrstuvwxyz012345'
eq lb-32-fits "$RC" 0
run label pinme --window feed x --off
eq lb-both "$RC" 2
run label pinme --window feed
eq lb-neither "$RC" 2
run label pinme x
eq lb-nowindow "$RC" 2
: >"$CAPLOG"
run label wsess --window main --partition work x
eq lb-cross "$RC:$(jq 'd["reason"]'):$(_pinlog)" 1:cross-partition:
SETFAIL=1 run label pinme --window feed x; unset SETFAIL
eq lb-writefail "$RC:$(jq 'd["status"]')" 1:refused

# --- state: a PASSIVE window says what it is doing ----------------------
# A headless worker fires no hooks, so its loop declares the state, written
# as @mux-wstate on the window, by id. Only a passive window takes one.
cp "$T/panes.pin" "$PANESFILE"
PASSIVE=@22
: >"$CAPLOG"
run state pinme --window worker working
eq st-rc "$RC" 0
eq st-status "$(jq 'd["status"]')" ok
eq st-window "$(jq 'd["window"]')" @22
eq st-name "$(jq 'd["name"]')" worker
eq st-state "$(jq 'd["state"]')" working
case "$(_pinlog)" in
  *'set-option -w -t @22 @mux-wstate working'*) ;;
  *) fail "state did not set @mux-wstate on @22 by id: $(_pinlog)" ;;
esac
for _sv in idle failed; do
  : >"$CAPLOG"
  run state pinme --window @22 "$_sv"
  eq "st-$_sv" "$(jq 'd["state"]')" "$_sv"
  case "$(_pinlog)" in
    *"@mux-wstate $_sv"*) ;; *) fail "state $_sv not written: $(_pinlog)" ;;
  esac
done
: >"$CAPLOG"
run state pinme --window worker none
eq st-none-rc "$RC" 0
eq st-none "$(jq 'd["state"]')" None
case "$(_pinlog)" in
  *'set-option -wu -t @22 @mux-wstate'*) ;;
  *) fail "state none did not unset @mux-wstate: $(_pinlog)" ;;
esac
# A window whose attention is the human's speaks through its records: a
# caller may not paint it.
: >"$CAPLOG"
run state pinme --window feed working
eq st-notpassive-rc "$RC" 1
eq st-notpassive-reason "$(jq 'd["reason"]')" not-passive
eq st-notpassive-wrote "$(_pinlog)" ""
for _sv in busy '' blocked; do
  : >"$CAPLOG"
  run state pinme --window worker "$_sv"
  eq "st-bad-[$_sv]-rc" "$RC" 2
  eq "st-bad-[$_sv]-wrote" "$(_pinlog)" ""
done
: >"$CAPLOG"
run state wsess --window main working --partition work
eq st-cross-reason "$(jq 'd["reason"]')" cross-partition
eq st-cross-wrote "$(_pinlog)" ""
run state pinme --window nosuch working
eq st-unknown-rc "$RC" 1
SETFAIL=1 run state pinme --window worker idle; unset SETFAIL
eq st-writefail-status "$(jq 'd["status"]')" refused
# --text: a short activity line, on the window's top border. The answer is
# what the window now HOLDS, so the state set above is still reported.
rm -rf "$CAPLOG.wopt"; : >"$CAPLOG"
run state pinme --window worker working
run state pinme --window worker --text 'reading the api log'
eq st-text-rc "$RC" 0
eq st-text "$(jq 'd["text"]')" 'reading the api log'
eq st-text-keeps-state "$(jq 'd["state"]')" working
eq st-text-readonly "$(jq 'd["readonly"]')" False
case "$(_pinlog)" in
  *'@mux-wtext reading the api log'*'pane-border-status top'*) ;;
  *) fail "--text did not set the text and show the border: $(_pinlog)" ;;
esac
# A `#` is DOUBLED in the option, so a loop's words cannot restyle the bar,
# and answered as written; control characters are dropped.
run state pinme --window worker --text "$(printf 'PR #12 #[reverse]x\033')"
eq st-text-hash "$(jq 'd["text"]')" 'PR #12 #[reverse]x'
eq st-text-stored "$(cat "$CAPLOG.wopt/@22.wtext")" 'PR ##12 ##[reverse]x'
run state pinme --window worker --text "$(printf '%0121d' 0)"
eq st-text-long-rc "$RC" 2
# '' clears it, and with nothing left to say the border goes too.
: >"$CAPLOG"
run state pinme --window worker --text ''
eq st-text-cleared "$(jq 'd["text"]')" None
case "$(_pinlog)" in
  *'-wu -t @22 pane-border-status'*) ;;
  *) fail "clearing the text left the border: $(_pinlog)" ;;
esac
# --readonly: EVERY pane of the window, input off, the hint on the border.
printf 'pinme\t@22\tworker\t%%25\tglobal\t2\n' >>"$PANESFILE"
: >"$CAPLOG"
run state pinme --window worker --readonly --hint 'a log: use tell'
eq st-ro-rc "$RC" 0
eq st-ro "$(jq 'd["readonly"]')" True
for _p in %22 %25; do
  case "$(_pinlog)" in
    *"select-pane -d -t $_p"*) ;;
    *) fail "--readonly left $_p writable: $(_pinlog)" ;;
  esac
done
case "$(_pinlog)" in
  *'@mux-hint a log: use tell'*'pane-border-status top'*) ;;
  *) fail "--readonly showed no hint border: $(_pinlog)" ;;
esac
: >"$CAPLOG"
run state pinme --window worker --writable
eq st-writable "$(jq 'd["readonly"]')" False
case "$(_pinlog)" in
  *'select-pane -e -t %22'*'select-pane -e -t %25'*'-wu -t @22 @mux-hint'*) ;;
  *) fail "--writable did not undo it: $(_pinlog)" ;;
esac
case "$(_pinlog)" in
  *'-wu -t @22 pane-border-status'*) ;;
  *) fail "--writable left the border: $(_pinlog)" ;;
esac
run state pinme --window worker --hint 'no readonly'
eq st-hint-alone-rc "$RC" 2
run state pinme --window worker
eq st-nothing-rc "$RC" 2
# Read-only refuses a window the human is owed, like every state write.
: >"$CAPLOG"
run state pinme --window feed --readonly
eq st-ro-notpassive-reason "$(jq 'd["reason"]')" not-passive
eq st-ro-notpassive-wrote "$(_pinlog)" ""
cp "$T/panes.pin" "$PANESFILE"
unset PASSIVE
# A COORDINATOR SESSION's workers are passive whatever their own class, so
# their loops may say what they do; the coordinator window itself may not.
COWIN=@20; export COWIN
run state pinme --window worker working
eq st-co-worker-rc "$RC" 0
run state pinme --window main working
eq st-co-main-reason "$(jq 'd["reason"]')" not-passive
unset COWIN

# --- coordinate: one window may call the human, the rest are passive -----
# Setting it moves every other window AWAY from the human, so a pipe (no
# terminal) is refused even with --yes, and nothing is written.
cp "$T/panes.pin" "$PANESFILE"
for _y in '' --yes; do
  : >"$CAPLOG"
  run coordinate pinme --window main $_y
  eq "co-notty-[$_y]-rc" "$RC" 1
  eq "co-notty-[$_y]-reason" "$(jq 'd["reason"]')" relax
  eq "co-notty-[$_y]-wrote" "$(_pinlog)" ""
done
# Clearing it moves them back toward the human: always allowed.
: >"$CAPLOG"
run coordinate pinme --off
eq co-off-rc "$RC" 0
eq co-off-coordinator "$(jq 'd["coordinator"]')" None
case "$(_pinlog)" in
  *'set-option -u -t =pinme: @mux-coordinator'*) ;;
  *) fail "coordinate --off did not clear the session option: $(_pinlog)" ;;
esac
run coordinate pinme
eq co-usage-rc "$RC" 2
run coordinate pinme --off --window main
eq co-off-window-rc "$RC" 2
run coordinate pinme --window nosuch --yes
eq co-unknown-rc "$RC" 1
NOSESSION=1 run coordinate ghost --off; unset NOSESSION
eq co-nosession-rc "$RC" 3
: >"$CAPLOG"
run coordinate wsess --window main --partition work --yes
eq co-cross-reason "$(jq 'd["reason"]')" cross-partition
eq co-cross-wrote "$(_pinlog)" ""
# WITH A TERMINAL AND --yes it goes through, written by window id on the
# session, and the answer names it.
if [ "$T_PTY" = none ]; then
  printf 'note %s: no script(1), coordinate-allowed path unchecked\n' "$_name"
else
  : >"$CAPLOG"
  t_pty "$T/pty.log" "env -u TMUX -u MUX_SHARE MUX_DIR='$MUX_DIR' \
MUX_CACHE='$MUX_CACHE' XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR' \
PATH='$T/bin:$PATH' CAPLOG='$CAPLOG' MUX_LOG='$T/log' SESSFILE= \
PANESFILE='$PANESFILE' \
'$HERE/bin/mux' agent coordinate pinme --window main --yes" >/dev/null 2>&1
  case "$(cat "$CAPLOG")" in
    *'set-option -t =pinme: @mux-coordinator @20'*) ;;
    *) fail "with a terminal AND --yes no coordinator was set: $(cat \
"$CAPLOG")" ;;
  esac
  grep -q '"coordinator":"@20","name":"main"' "$T/pty.log" \
    || fail "the coordinate answer did not name @20: $(cat "$T/pty.log")"
  # A terminal ALONE is not consent: --yes is the explicit word.
  : >"$CAPLOG"
  t_pty "$T/pty.log" "env -u TMUX -u MUX_SHARE MUX_DIR='$MUX_DIR' \
MUX_CACHE='$MUX_CACHE' XDG_RUNTIME_DIR='$XDG_RUNTIME_DIR' \
PATH='$T/bin:$PATH' CAPLOG='$CAPLOG' MUX_LOG='$T/log' SESSFILE= \
PANESFILE='$PANESFILE' \
'$HERE/bin/mux' agent coordinate pinme --window main" >/dev/null 2>&1
  case "$(cat "$CAPLOG")" in
    *@mux-coordinator*) fail "a terminal alone set a coordinator: $(cat \
"$CAPLOG")" ;;
  esac
fi
cp "$T/panes.keep" "$PANESFILE"

pass
