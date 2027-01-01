#!/bin/sh
# test/mux-agent.t - `mux agent <verb>`, the MACHINE CONTRACT.
#
# What is asserted here is the contract itself, not the data: that every
# answer is a JSON document on STDOUT, that it carries a symbolic status, and
# that the status agrees with the exit code. The data is
# mux-agent-state-summary's
# and has its own file.
#
# THE OUTPUT IS PARSED, NEVER GREPPED. A contract checked with `grep status`
# passes on a document no parser accepts, which is precisely the failure the
# JSON emitter exists to prevent, so a test that could not see it would be
# asserting the wrong thing. python3 is the parser; without it this skips
# rather than pretending.
set -eu
_name=mux-agent
. "$(dirname "$0")/harness_lib"

dep_skip cmd python3 'JSON is parsed with it'

XDG_RUNTIME_DIR=$T/run
MUX_DIR=$T/conf
MUX_CACHE=$T/cache
export XDG_RUNTIME_DIR MUX_DIR MUX_CACHE
mkdir -p "$XDG_RUNTIME_DIR/mux/agent-state/global" \
  "$XDG_RUNTIME_DIR/mux/agent-state/work" "$MUX_DIR/partitions" "$T/bin"

agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/p1" blocked %1 100 alpha x
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/global/p2" working %2 200 bravo x
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/work/p1"   idle    %3 300 wsess x

# THE LIVE WINDOW TOPOLOGY, one row per pane: session, window id, window
# name, pane, partition. The resolver reads membership from HERE (via the
# stub) rather than from the records above, which is the R9 fix: a record's
# window field is an INDEX, and an index is a recyclable slot.
#
# THE PARTITION COLUMN IS LOAD-BEARING, not bookkeeping. tmux's `list-panes
# -a` is per SERVER, so a stub answering every socket the same thing would
# have put `global`'s pane %7 into `work`'s listing and quietly contradicted
# the stale-pane fixture below, which needs a pane that is in no window.
PANESFILE=$T/panes; export PANESFILE
printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
  alpha @1 main   %1 global 0 \
  bravo @2 main   %2 global 0 \
  odd   @7 odd    %7 global 1 \
  ahead @8 ahead  %8 global 2 \
  fresh @5 fresh  %5 global 3 \
  alpha @9 worker %9 global 4 \
  wsess @3 main   %3 work   0 \
  spacey @6 'two words' %6 global 5 \
  hum @12 main %12 global 0 >"$PANESFILE"

# A RECORD WHOSE PANE IS GONE, which is a separate fixture now rather than an
# accident of the stub being thin. It used to be `wsess`, which the old stub
# simply did not list; the stub answers the live topology honestly now, so the
# case needs a pane that genuinely is not there. The two facts it proves are
# different: a live pane with no class is `human` (the default), a pane that
# does not exist is `null` (unknowable).
agent_rec "$XDG_RUNTIME_DIR/mux/agent-state/work/p7" idle %7 300 dead x

# The same one-question tmux as mux-agent-summary.t: does partition X have a
# client attached? $WATCHED is the set that does.
cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
# ONE STUB, DEFINED ONCE. There were two definitions of this file for a while,
# the fuller one written further down, so every assertion ABOVE it silently
# ran against a weaker tmux, and `peers` read a null class for a pane the test
# had just classified. A second definition of a fixture is a second tool, and
# which one a case gets depends on where it happens to sit.
#
# ONE ARM PER QUESTION. The client check used to run for EVERY call, and with
# $WATCHED empty its pattern `*" "*` matched `"  "`, so a capture-pane call
# got `/dev/pts/1` prepended to the pane text. A stub looser than the tool
# fails in the direction that wastes most time: the text was right and one
# line off, which reads as a bug in the verb.
_sock=
[ "${1:-}" = -L ] && _sock=$2
# THE SESSION MODE (@mux-mode) defaults to hybrid HERE, the fleet's setting,
# so a case about something else is not refused as a human's; MODE=none is a
# session with no mode, which is what human-by-default means.
_mode=${MODE:-hybrid}
[ "$_mode" = none ] && _mode=
case "$*" in
*list-clients*client_activity*)
  # presence's five fields, from a fixture declaring each client's activity
  # as an OFFSET in seconds rather than an absolute stamp: the test cannot
  # know what `date` will say when the verb runs, so the stub subtracts from
  # its own clock and the assertion is about the MAGNITUDE of the answer.
  awk -F'\t' -v k="$_sock" -v now="$(date +%s)" \
    '$5 == k { print $1 "\t" $2 "\t" $3 "\t" $4 "\t" (now - $6) }' \
    "${CLIENTSFILE:-/dev/null}" ;;
*list-clients*)
  case " ${WATCHED:-} " in
  *" $_sock "*) printf '/dev/pts/1\n' ;;
  esac ;;
# `self` RESOLVES ITS OWN PANE, so the stub answers the four fields for a pane
# it has and NOTHING for one it does not. It must EXIT 0 either way, because
# that is what the real tool does: `display-message -t %999` succeeds and
# answers every field empty, which is why the verb tests the session field
# rather than the row.
# --from SIGNS with the sender's session and window id. FROMID answers it;
# BEFORE the self arm, which this format would also match.
# The agent in a pane is found by its PROCESS under the pane's pid.
*display-message*'#{pane_pid}'*) printf '%s\n' "${PANEPID:-}" ;;
# THE QUEUE'S SERVER STAMP (mux-deliver_lib, `#{pid}.#{start_time}`) is
# 1.1 here, and every question opening with it is the queue's: a pane's
# target (session, index 0, window name, or empty fields for a pane it
# lacks), the flush's gate, the server alone.
*display-message*'#{pid}.#{start_time}'*'#{pane_index}'*)
  _j=$*; _dp=${_j##*-t }; _dp=${_dp%% *}
  awk -F'\t' -v pane="$_dp" -v k="$_sock" \
    '$4 == pane && $5 == k { print "1.1\t" $1 "\t0\t" $3; n++ }
     END { if (!n) print "1.1\t\t\t" }' "${PANESFILE:-/dev/null}" ;;
*'#{pid}.#{start_time}'*'@mux-control'*)
  printf '1.1\t%s\t%s\n' "${CLASS:-}" "$_mode" ;;
*display-message*'#{pid}.#{start_time}'*) printf '1.1\n' ;;
*display-message*'#{session_name}'?'#{window_id}')
  printf '%s\n' "${FROMID:-}" ;;
# emit's own question (mux ending a turn through it): EMITSESS answers;
# BEFORE the session_name arm, which this format would also match.
*display-message*'#{window_index} #{session_name}'*)
  printf '0 %s\n' "${EMITSESS:-?}" ;;
*display-message*session_name*)
  _j=$*; _dp=${_j##*-t }; _dp=${_dp%% *}
  awk -F'\t' -v pane="$_dp" -v k="$_sock" \
    '$4 == pane && $5 == k { print $1 "\t" $6 "\t" $2 "\t" $3; n++ }
     END { if (!n) print "\t\t\t" }' \
    "${PANESFILE:-/dev/null}" ;;
*capture-pane*)
  printf 'CAPTURED %s\n' "$*" >>"$CAPLOG"
  printf 'line one\nhe said "hi" \\ there\n'
  # BUSYSCREEN: the agent's declared busy marker, so a turn reads running;
  # BUSYONCE, a file: the marker on the first capture only (it is removed).
  [ -z "${BUSYSCREEN:-}" ] || printf '  esc to interrupt\n'
  # ASKSCREEN: agy's footer at a permission prompt.
  [ -z "${ASKSCREEN:-}" ] || printf 'esc to cancel  1 needs you\n'
  if [ -n "${BUSYONCE:-}" ] && [ -e "$BUSYONCE" ]; then
    rm -f "$BUSYONCE"; printf '  esc to interrupt\n'
  fi
  # BOXSCREEN: the agent's input box, empty or holding that draft.
  if [ -n "${BOXSCREEN+x}" ]; then
    printf '\342\224\200\342\224\200\n\342\235\257 %s\n' "$BOXSCREEN"
    printf '\342\224\200\342\224\200\n'
  fi ;;
*display-message*'#{socket_path}'*) printf '/tmp/fake/%s\n' "$_sock" ;;
# TWO list-panes QUESTIONS NOW, SO TWO ARMS, which is this stub's own rule.
# `-a` is SERVER-WIDE (peers asks the class of every pane); `-s` is
# SESSION-SCOPED, and that is how the window resolver gets membership from
# the live server instead of from a record's window field, which is a
# recyclable INDEX. The -s arm comes first, since both match *list-panes*.
# A window's panes, and their input flags (state --readonly).
*'list-panes -t @'*' -F #{pane_id}')
  _j=$*; _sw=${_j##*-t }; _sw=${_sw%% *}
  awk -F'\t' -v w="$_sw" -v k="$_sock" '$2 == w && $5 == k { print $4 }' \
    "${PANESFILE:-/dev/null}" ;;
*'list-panes -t @'*' -F #{pane_input_off}')
  _j=$*; _sw=${_j##*-t }; _sw=${_sw%% *}
  for _sp in $(awk -F'\t' -v w="$_sw" -v k="$_sock" \
      '$2 == w && $5 == k { print $4 }' "${PANESFILE:-/dev/null}"); do
    cat "$CAPLOG.wopt/$_sp.inoff" 2>/dev/null || echo 0
  done ;;
# The window matcher (pin, state) asks id, EFFECTIVE attention, name;
# PASSIVE lists the window ids whose pane is passive; COWIN is a coordinator
# window, making every OTHER window of the session read passive@COWIN.
*list-panes*-s*'@mux-attention'*)
  _j=$*; _ss=${_j##*-t =}; _ss=${_ss%% *}
  awk -F'\t' -v s="$_ss" -v k="$_sock" -v pa=" ${PASSIVE:-} " \
    -v co="${COWIN:-}" '$1 == s && $5 == k {
       a = index(pa, " " $2 " ") ? "passive" : ""
       if (co != "" && $2 != co) a = "passive@" co
       print $2 "\t" a "\t" $3 }' "${PANESFILE:-/dev/null}" ;;
*list-panes*-s*)
  [ -z "${NOSERVER:-}" ] || exit 1
  # `_j=$*` FIRST. POSIX applies pattern removal on `$*` to EACH parameter,
  # so `${*##pat}` answers the whole argv under macOS /bin/sh (bash 3.2) and
  # the stripped first word under dash. test/lint.t refuses the shape.
  _j=$*; _ss=${_j##*-t =}; _ss=${_ss%% *}
  awk -F'\t' -v s="$_ss" -v k="$_sock" \
    '$1 == s && $5 == k { print $2 "\t" $3 "\t" $4 }' \
    "${PANESFILE:-/dev/null}" ;;
*list-panes*)
  # One line per pane: id TAB class TAB window-id TAB window-name.
  # $NOSERVER makes the query FAIL, which is a different answer from an
  # empty one and the whole reason peers reports null rather than a
  # default.
  #
  # DERIVED FROM THE SAME FIXTURE as the -s arm, so the two answers cannot
  # disagree about the topology. This file has already paid once for two
  # definitions of one fixture being two tools.
  [ -z "${NOSERVER:-}" ] || exit 1
  awk -F'\t' -v c1="${CLASS1:-}" -v c2="${CLASS2:-}" -v k="$_sock" \
    -v m="$_mode" '$5 != k { next }
     { c = ""; if ($4 == "%1") c = c1; if ($4 == "%2") c = c2;
       print $4 "\t" c "\t" $2 "\t" $3 "\t" m }' \
    "${PANESFILE:-/dev/null}" ;;
*window_name*)   printf '%s\n' "${WINNAME:-main}" ;;
# BEFORE the `@mux-control` arm, and that ordering is the point: a
# `set-option ... @mux-control agent` MENTIONS the option name, so the query
# arm below would answer it and swallow the write. Most specific arm first,
# which is this stub's own header rule, met again.
# $SETFAIL makes the write fail, as a vanished window would.
*set-option*)    printf 'TMUX %s\n' "$*" >>"$CAPLOG"
  [ -z "${SETFAIL:-}" ] || exit 1
  # A WINDOW'S OPTIONS ARE KEPT (beside CAPLOG), so `state` can read back
  # what it wrote: `-w[u] -t @ID @mux-NAME [VALUE]`, one command per call
  # or several joined by `;`.
  _wo=$CAPLOG.wopt; mkdir -p "$_wo" 2>/dev/null || exit 0
  _u= _t= _n=
  for _a in "$@"; do
    if [ "$_t" = next ]; then _t=$_a; continue; fi
    case $_a in
      -wu) _u=1 ;;  -w) _u= ;;  -t) _t=next ;;
      ';') _t= _n= _u= ;;
      @mux-*) [ -n "$_t" ] || continue
              _n=${_a#@mux-}
              [ -z "$_u" ] || rm -f "$_wo/$_t.$_n" ;;
      *) [ -n "$_n" ] && [ -z "$_u" ] && printf '%s' "$_a" >"$_wo/$_t.$_n"
         _n= ;;
    esac
  done ;;
*select-pane*)   printf 'TMUX %s\n' "$*" >>"$CAPLOG"
  _wo=$CAPLOG.wopt; mkdir -p "$_wo" 2>/dev/null || exit 0
  _j=$*; _sp=${_j##*-t }; _sp=${_sp%% *}
  case $_j in *' -d '*) echo 1 ;; *) echo 0 ;; esac >"$_wo/$_sp.inoff" ;;
*'display-message -p -t @'*'#{@mux-wstate}'*)
  _j=$*; _sw=${_j##*-t }; _sw=${_sw%% *}
  printf '%s\t%s\n' "$(cat "$CAPLOG.wopt/$_sw.wstate" 2>/dev/null)" \
    "$(cat "$CAPLOG.wopt/$_sw.wtext" 2>/dev/null)" ;;
*'display-message -p -t @'*'#{@mux-wtext}')
  _j=$*; _sw=${_j##*-t }; _sw=${_sw%% *}
  cat "$CAPLOG.wopt/$_sw.wtext" 2>/dev/null; echo ;;
# ATTENTION NEEDS ITS OWN ARM, and its absence made a whole case vacuous:
# `class` reads the pane's CURRENT class to decide the direction, an
# unanswered query falls back to `human`, so "escalate to human" was a
# no-op and passed whichever way the comparison ran. The corpus said so.
*@mux-attention*) printf '%s\n' "${ATTN:-}" ;;
# send asks control and mode in ONE query, tab separated; class and self
# ask the mode alone. Both before the bare control arm, which matches the
# first.
*@mux-control*@mux-mode*) printf '%s\t%s\n' "${CLASS:-}" "$_mode" ;;
*@mux-mode*)     printf '%s\n' "$_mode" ;;
*@mux-control*)  printf '%s\n' "${CLASS:-}" ;;
# THE PASTED TEXT is load-buffer's stdin, kept so --from can be asserted.
*load-buffer*)
  printf 'TMUX %s\n' "$*" >>"$CAPLOG"
  cat >>"$CAPLOG.buf" ;;
*paste-buffer*|*paste-buffer*|*send-keys*|*delete-buffer*)
  printf 'TMUX %s\n' "$*" >>"$CAPLOG" ;;
# $NOSESSION makes the existence check fail, which is a DIFFERENT answer
# from "it exists and is empty" and the whole reason open exits 3.
*has-session*)
  # TWO QUESTIONS THROUGH ONE ARM, and $SESSFILE is the opt-in that keeps
  # them apart: $NOSESSION is the blanket "nothing exists" every other case
  # uses, while `ensure` needs a PER-NAME answer, its whole job being the
  # difference between a session that is there and one that is not.
  [ -z "${NOSESSION:-}" ] || exit 1
  if [ -n "${SESSFILE:-}" ]; then
    _j=$*; _hs=${_j##*-t =}; _hs=${_hs%% *}
    grep -qxF -- "$_hs" "$SESSFILE" || exit 1
  fi ;;
# new-window answers with the index it made, because `open` asks the CREATE
# for it (`-P -F`) rather than querying afterwards: a follow-up query would
# be about "the current window", which `-d` has just declined to change.
# TWO FIELDS, because the create is asked for both (`-P -F '#{window_index}
# #{window_id}'`): an index is a recyclable slot, so a caller handed only one
# has nothing stable to pass back to `--window`.
*new-window*)
  printf 'TMUX %s\n' "$*" >>"$CAPLOG"
  # `NEWWID=none` answers the INDEX ALONE, which is the one-field answer the
  # create refuses: there is no fallback target, so accepting it would write
  # the class against an empty one.
  case ${NEWWID:-@3} in
  none) printf '%s\n' "${NEWIDX:-3}" ;;
  *)    printf '%s %s\n' "${NEWIDX:-3}" "${NEWWID:-@3}" ;;
  esac ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux"
CAPLOG=$T/caplog; export CAPLOG
: >"$CAPLOG"

RC=0
run() {   # <args...> -> stdout in $OUT, exit in $RC
  RC=0
  OUT=$(env -u TMUX -u MUX_SHARE MUX_DIR="$MUX_DIR" \
    MUX_CACHE="$MUX_CACHE" XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
    PATH="$T/bin:$PATH" WATCHED="${WATCHED:-}" \
    CAPLOG="${CAPLOG:-/dev/null}" CLASS="${CLASS:-}" \
    WINNAME="${WINNAME:-main}" MUX_LOG="$T/log" \
    CLASS1="${CLASS1:-}" CLASS2="${CLASS2:-}" \
    NOSERVER="${NOSERVER:-}" NOSESSION="${NOSESSION:-}" ATTN="${ATTN:-}" \
    PASSIVE="${PASSIVE:-}" COWIN="${COWIN:-}" \
    NEWIDX="${NEWIDX:-3}" PANESFILE="${PANESFILE:-/dev/null}" \
    NEWWID="${NEWWID:-@3}" CLIENTSFILE="${CLIENTSFILE:-/dev/null}" \
    SESSFILE="${SESSFILE:-}" MODE="${MODE:-}" FROMID="${FROMID:-}" \
    TMUX_PANE="${TMUX_PANE:-}" MUX_SEND_POLICY_FILE="$T/etc/send-policy" \
    PANEPID="${PANEPID:-}" SETFAIL="${SETFAIL:-}" \
    ${CALLER_TMUX:+TMUX="$CALLER_TMUX"} \
    "$HERE/bin/mux" agent "$@" 2>"$T/err") || RC=$?
}

# jq EXPR: evaluate a python expression over the parsed document in $OUT.
# `d` is the document. Prints the result, or fails loudly if it did not parse.
jq() {
  printf '%s' "$OUT" >"$T/doc"
  MUX_T_DOC=$T/doc MUX_T_EXPR=$1 python3 - 2>"$T/jerr" <<'PY' \
    || fail "the answer did not parse: $(cat "$T/jerr")
  got: $OUT"
import json, os, sys
raw = open(os.environ["MUX_T_DOC"]).read()
try:
    d = json.loads(raw)
except Exception as e:
    sys.stderr.write("%s: %r" % (e, raw)); sys.exit(1)
sys.stdout.write(str(eval(os.environ["MUX_T_EXPR"])))
PY
}
# $OUT IS INCLUDED, because `run` captured it and the whole point of this
# surface is that a refusal is a DOCUMENT: `{"status":"usage",...}` names the
# cause outright, so printing the exit code alone throws the answer away. macOS
# CI reported `status-rc: got [2] want [0]` for days with it sitting in hand.
# BOTH STREAMS, because they answer different questions here and `run` already
# captures each: stdout is the CONTRACT (JSON, even on failure) and stderr is
# where a failure BEFORE the JSON machinery lands. macOS reported `got [2]` with
# an empty stdout, which says only "it never reached the document", and the
# reason was sitting in $T/err unread.
eq() { [ "$2" = "$3" ] || fail "$1: got [$2] want [$3]
mux stdout: ${OUT:-<nothing>}
mux stderr: $(cat "$T/err" 2>/dev/null || true)"; }

# `read` is a mux VERB here, not the shell builtin, but shellcheck sees the
# word after a wrapper function and assumes the builtin, at every call site.
# One helper carries the suppression so a real `read` anywhere else in this
# file still fails, which is this project's rule for an intentional-but-rare
# exception.
# shellcheck disable=SC2162
_read() { run read "$@"; }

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

# --- send: the hook a higher layer needs ----------------------------------
# mux already knows which pane is the agent's, which partition it is in, and
# (the part only mux knows) whether it is BLOCKED. Without this verb an
# orchestrator reaches around mux to `tmux send-keys`, re-derives pane
# resolution, and inherits none of the guards below.
mkdir -p "$T/etc"
seal_pol() { chmod 0444 "$T/etc/send-policy"; chmod 0555 "$T/etc"; }
# pol LINE: replace the policy and seal it, which four cases below do.
pol() { unseal_pol; printf '%s\n' "$1" >"$T/etc/send-policy"; seal_pol; }
unseal_pol() { chmod 0755 "$T/etc" 2>/dev/null || true
  chmod 0644 "$T/etc/send-policy" 2>/dev/null || true; }
t_trap 'chmod 0755 "$T/etc" 2>/dev/null || true'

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

# --- self: which pane am I ----------------------------------------------
#
# A SEPARATE RUNNER, because `run` strips $TMUX on purpose (every other verb
# on this surface must answer HEADLESS, and leaving it set would let one leak
# in from the developer's own pane). This verb's whole premise is the
# opposite: it answers only from inside a pane, so the two values are its
# INPUT and are passed explicitly.
selfrun() {   # <tmux> <pane> [args...]
  RC=0
  _st=$1; _sp=$2; shift 2
  OUT=$(env -u MUX_SHARE MUX_DIR="$MUX_DIR" MUX_CACHE="$MUX_CACHE" \
    XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" PATH="$T/bin:$PATH" \
    CAPLOG="${CAPLOG:-/dev/null}" PANESFILE="${PANESFILE:-/dev/null}" \
    CLASS="${CLASS:-}" ATTN="${ATTN:-}" MUX_LOG="$T/log" MODE="${MODE:-}" \
    TMUX="$_st" TMUX_PANE="$_sp" \
    "$HERE/bin/mux" agent self "$@" 2>"$T/err") || RC=$?
}

CLASS=agent ATTN=hybrid selfrun /run/u/tmux-1000/global,9,0 %1; unset CLASS ATTN
eq self-rc "$RC" 0
eq self-status "$(jq 'd["status"]')" ok
eq self-part "$(jq 'd["partition"]')" global
eq self-sess "$(jq 'd["session"]')" alpha
eq self-pane "$(jq 'd["pane"]')" %1
eq self-control "$(jq 'd["control"]')" agent
eq self-attention "$(jq 'd["attention"]')" hybrid
# BOTH WINDOW FIELDS, because they answer different questions: the INDEX is
# what a human types at `tmux select-window` and the ID is what survives a
# kill, which is why `--window` takes either.
eq self-window "$(jq 'd["window"]')" 0
eq self-wid "$(jq 'd["window_id"]')" @1
eq self-wname "$(jq 'd["window_name"]')" main
# A NUMBER AND NOT A STRING, asserted because `mux_json_num` is what makes it
# one and a quoted index would make every caller parse it.
eq self-window-typed "$(jq 'type(d["window"]).__name__')" int
eq self-no-coordinator "$(jq 'd["coordinator"]')" None
# PASSIVE is reported as such (it once read `human`), and a coordinator
# session's worker reads its EFFECTIVE attention: passive, naming the
# coordinator window.
ATTN=passive selfrun /run/u/tmux-1000/global,9,0 %1; unset ATTN
eq self-passive "$(jq 'd["attention"]')" passive
ATTN=passive@@4 selfrun /run/u/tmux-1000/global,9,0 %1; unset ATTN
eq self-co-attention "$(jq 'd["attention"]')" passive
eq self-co-coordinator "$(jq 'd["coordinator"]')" @4
ATTN=bogus selfrun /run/u/tmux-1000/global,9,0 %1; unset ATTN
eq self-bogus-attention "$(jq 'd["attention"]')" human

# THE TAB SEPARATION IS LOAD-BEARING, and this is the case that says so: a
# window name holding a space comes back whole. tmux does not expand `\t` in
# a format (measured: the fields arrive joined by a literal backslash-t,
# which no IFS can split), so the query builds a real tab.
MODE=none selfrun /run/u/tmux-1000/global,9,0 %6; unset MODE CLASS ATTN
eq self-space-wname "$(jq 'd["window_name"]')" 'two words'

# THE CLASSES DEFAULT TO human, never to null: an unset marker means human to
# every other reader of these options, and null would read as "unknown" and
# invite a caller to guess.
eq self-control-default "$(jq 'd["control"]')" human
eq self-attention-default "$(jq 'd["attention"]')" human
eq self-mode-default "$(jq 'd["mode"]')" human

# THE SESSION MODE, and the control it implies for an unmarked pane; a
# pane's own marker still wins (self-control above, agent in hybrid).
MODE=hybrid selfrun /run/u/tmux-1000/global,9,0 %6; unset MODE CLASS ATTN
eq self-mode "$(jq 'd["mode"]')" hybrid
eq self-control-from-mode "$(jq 'd["control"]')" hybrid

# THE PARTITION IS MY SOCKET'S, NOT THE CONTEXT COMMAND'S, which is the one
# real decision in this verb. The hook here answers `global` while $TMUX
# names `work`, so a verb asking the hook would query the wrong server and
# answer about a pane it does not have. That bug has shipped three times.
printf '#!/bin/sh\nprintf "partition=global\\n"\n' >"$T/ctx"
chmod +x "$T/ctx"
printf 'context-command %s\n' "$T/ctx" >"$MUX_DIR/config"
CLASS= ATTN= selfrun /run/u/tmux-1000/work,9,0 %3; unset CLASS ATTN
eq self-socket-wins-part "$(jq 'd["partition"]')" work
eq self-socket-wins-sess "$(jq 'd["session"]')" wsess
rm -f "$MUX_DIR/config"

# A PANE THIS SERVER DOES NOT HAVE IS REFUSED, and it is the load-bearing
# refusal: `display-message -t %999` EXITS 0 and answers every field EMPTY,
# so the row is bare separators and a test on the ROW passes. The session
# field is what says the pane resolved.
CLASS= ATTN= selfrun /run/u/tmux-1000/global,9,0 %999; unset CLASS ATTN
eq self-ghost-rc "$RC" 1
eq self-ghost-status "$(jq 'd["status"]')" refused
# A PANE ON ANOTHER PARTITION IS THE SAME REFUSAL, because the query goes to
# MY socket: %3 is on `work`, so from `global` it does not exist. Asserted
# because an answer here would mean the verb had asked the wrong server.
CLASS= ATTN= selfrun /run/u/tmux-1000/global,9,0 %3; unset CLASS ATTN
eq self-foreign-pane-rc "$RC" 1

# NO PANE AND NO SERVER ARE DIFFERENT REFUSALS, each naming what is missing,
# because the remedies differ: one means "run this inside a pane" and the
# other "this is not a tmux process at all".
RC=0
OUT=$(env -u TMUX -u TMUX_PANE -u MUX_SHARE MUX_DIR="$MUX_DIR" \
  MUX_CACHE="$MUX_CACHE" XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
  PATH="$T/bin:$PATH" PANESFILE="${PANESFILE:-/dev/null}" \
  "$HERE/bin/mux" agent self 2>"$T/err") || RC=$?
eq self-no-pane-rc "$RC" 1
case $(jq 'd["message"]') in
(*TMUX_PANE*) ;;
(*) fail "self-no-pane: the refusal did not name TMUX_PANE: $OUT" ;;
esac
RC=0
OUT=$(env -u TMUX -u MUX_SHARE MUX_DIR="$MUX_DIR" MUX_CACHE="$MUX_CACHE" \
  XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" PATH="$T/bin:$PATH" \
  PANESFILE="${PANESFILE:-/dev/null}" TMUX_PANE=%1 \
  "$HERE/bin/mux" agent self 2>"$T/err") || RC=$?
eq self-no-server-rc "$RC" 1
case $(jq 'd["message"]') in
(*"no TMUX:"*) ;;
(*) fail "self-no-server: the refusal did not name TMUX: $OUT" ;;
esac

# A SOCKET WHOSE BASENAME IS NOT A PARTITION NAME is refused rather than
# queried. A partition is a DNS label, and the name becomes a socket AND a
# state directory, so an unvalidated one is the traversal guard gone.
CLASS= ATTN= selfrun '/run/u/tmux-1000/Bad Name,9,0' %1; unset CLASS ATTN
eq self-bad-part-rc "$RC" 1
eq self-bad-part-status "$(jq 'd["status"]')" refused
case $(jq 'd["message"]') in
(*"not a usable partition name"*) ;;
(*) fail "self-bad-part: it refused for the wrong reason: $OUT" ;;
esac

# AND IT TAKES NO OPTIONS, so a typo is a usage error rather than being
# ignored: this surface has already shipped a flag that parsed and did
# nothing, and the caller believed it had asked for something.
CLASS= ATTN= selfrun /run/u/tmux-1000/global,9,0 %1 --all; unset CLASS ATTN
eq self-no-options-rc "$RC" 2
eq self-no-options-status "$(jq 'd["status"]')" usage

# --- presence: who is watching ------------------------------------------
#
# Activity is declared as an OFFSET in seconds and the stub subtracts from
# its own clock, because the test cannot know what `date` will say when the
# verb runs.
CLIENTSFILE=$T/clients; export CLIENTSFILE
printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
  /dev/pts/4 alpha @1 main   global 300 \
  /dev/pts/7 bravo @2 main   global 5 \
  /dev/pts/9 wsess @3 main   work   10 >"$CLIENTSFILE"

run presence
eq pres-rc "$RC" 0
eq pres-status "$(jq 'd["status"]')" ok
eq pres-part "$(jq 'd["partition"]')" global
eq pres-n "$(jq 'len(d["clients"])')" 2
eq pres-client "$(jq 'd["clients"][0]["client"]')" /dev/pts/4
eq pres-sess "$(jq 'd["clients"][0]["session"]')" alpha
eq pres-wid "$(jq 'd["clients"][0]["window_id"]')" @1
eq pres-wname "$(jq 'd["clients"][0]["window_name"]')" main

# AN AGE, NEVER AN EPOCH, and this is the invariant the whole cross-machine
# design rests on: a reader on another box must never subtract a remote
# clock's timestamp from its own now. Asserted as a MAGNITUDE rather than a
# value, which is both race-free and decisive: a leaked `client_activity` is
# upwards of 1.7e9, so any plausible age kills it.
eq pres-is-an-age "$(jq '0 <= d["clients"][0]["idle"] < 100000')" True
eq pres-age-typed "$(jq 'type(d["clients"][0]["idle"]).__name__')" int
# AND THE TWO CLIENTS DIFFER IN IT, so the field is read per row rather than
# computed once: 300 against 5.
eq pres-age-per-row \
  "$(jq 'd["clients"][0]["idle"] > d["clients"][1]["idle"]')" True

# A CLOCK IN THE FUTURE IS CLAMPED AT 0 rather than reported negative, which
# would read as nonsense to a caller doing arithmetic on it.
printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
  /dev/pts/4 alpha @1 main global -600 >"$CLIENTSFILE"
run presence
eq pres-future-clamped "$(jq 'd["clients"][0]["idle"]')" 0

# THE PARTITION IS SELECTABLE, because the caller may be asking about a box
# it reached over a transport and the login shell's own answer is not the
# question.
printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
  /dev/pts/4 alpha @1 main   global 300 \
  /dev/pts/9 wsess @3 main   work   10 >"$CLIENTSFILE"
run presence --partition work
eq pres-scoped-part "$(jq 'd["partition"]')" work
eq pres-scoped-n "$(jq 'len(d["clients"])')" 1
eq pres-scoped-client "$(jq 'd["clients"][0]["client"]')" /dev/pts/9

# EMPTY IS EXIT 0, the other half of the same contract: "nobody is attached"
# and "I could not ask" must be different answers, so a partition with no
# clients succeeds with an empty array rather than failing. A presenter can
# then draw a quiet box as quiet and an unreachable one as unknown.
: >"$CLIENTSFILE"
run presence
eq pres-empty-rc "$RC" 0
eq pres-empty-status "$(jq 'd["status"]')" ok
eq pres-empty-n "$(jq 'len(d["clients"])')" 0
# A DOCUMENT, NOT A SENTENCE, even when there is nothing to report: the array
# is `[]` and not absent, so a reader never has to decide whether a missing
# key means none or means failure.
eq pres-empty-is-a-list "$(jq 'type(d["clients"]).__name__')" list

run presence --partition 'Bad Name'
eq pres-bad-part-rc "$RC" 2
eq pres-bad-part-status "$(jq 'd["status"]')" usage
run presence --partition
eq pres-part-needs-a-name "$RC" 2


# --- ensure: make sure a session exists ----------------------------------
#
# A RELOCATED HELPER, because this verb DELEGATES the build to mux's own
# front end and the point of these cases is the ASK rather than the build.
# `_libexec=$(dirname "$0")` means a copy under $T/tree resolves its libs and
# its front end there too, so a recording fake stands in for `mux go`. That
# is this suite's existing pattern (mux-click.t does the same to put a fake
# beside a helper), and it needs the WHOLE lib tree: a helper that resolves
# siblings relative to itself must be moved with them.
mkdir -p "$T/tree/libexec" "$T/tree/bin"
cp "$HERE/libexec/mux-agent" "$T/tree/libexec/"
cp -R "$HERE/lib" "$T/tree/lib"
GOLOG=$T/golog; export GOLOG
SESSFILE=$T/sessfile; export SESSFILE
: >"$GOLOG"; printf 'alpha\nbravo\n' >"$SESSFILE"

# THE FAKE PRINTS PROSE ON STDOUT, deliberately: the front end writes for a
# human and this surface promises JSON, so every `jq` below is also an
# assertion that the delegate's stdout was discarded rather than leaked into
# the document.
cat >"$T/tree/bin/mux" <<'GOEOF'
#!/bin/sh
printf '%s\n' "$*" >>"$GOLOG"
printf 'mux: prose a human would read\n'
[ -z "${GOMADE:-}" ] || printf '%s\n' "$GOMADE" >>"$SESSFILE"
[ -z "${GOERR:-}" ] || printf '%s\n' "$GOERR" >&2
exit "${GORC:-0}"
GOEOF
chmod +x "$T/tree/bin/mux"

enrun() {   # <args...> -> stdout in $OUT, exit in $RC
  RC=0
  OUT=$(env -u TMUX -u MUX_SHARE MUX_DIR="$MUX_DIR" MUX_CACHE="$MUX_CACHE" \
    XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" PATH="$T/bin:$PATH" \
    MUX_LOG="$T/enlog" GOLOG="$GOLOG" SESSFILE="$SESSFILE" \
    GORC="${GORC:-0}" GOMADE="${GOMADE:-}" GOERR="${GOERR:-}" \
    PANESFILE="${PANESFILE:-/dev/null}" \
    "$T/tree/libexec/mux-agent" ensure "$@" 2>"$T/err") || RC=$?
}

# A SESSION THAT IS ALREADY THERE IS NOT REBUILT, which is the load-bearing
# half of idempotence: the document could say `created:false` while having
# built anyway, so the ABSENCE of a delegation is what the case asserts.
: >"$GOLOG"
enrun alpha
eq ens-have-rc "$RC" 0
eq ens-have-status "$(jq 'd["status"]')" ok
eq ens-have-no-build "$(cat "$GOLOG")" ""
eq ens-have-created "$(jq 'd["created"]')" False
eq ens-have-session "$(jq 'd["session"]')" alpha

# A MISSING ONE IS BUILT, DETACHED, through the front end's own path.
: >"$GOLOG"
GOMADE=newsess enrun newsess; unset GOMADE
eq ens-make-rc "$RC" 0
eq ens-make-created "$(jq 'd["created"]')" True
eq ens-make-session "$(jq 'd["session"]')" newsess
# THE EXACT ASK, not merely that something was invoked: `--no-attach` is what
# makes this usable at all on a surface with no terminal, and `mux go` would
# otherwise try to attach. The option comes BEFORE the positional because the
# front end stops parsing options at the first one, which is documented and
# which this verb would otherwise hit (measured: `go worker --no-attach`
# reads the flag as a PROFILE and refuses).
#
# AND `--no-agent`: the layout's agent pane would run the human's agent in
# the project root, off the caller's record, and `--continue` there resumes
# the newest conversation, which may be a worker's.
eq ens-make-argv "$(cat "$GOLOG")" "go --no-agent --no-attach newsess"
# ORCHESTRATED FROM HERE ON: the record every later build honours.
grep -qxF newsess "$MUX_STATE/orchestrated.global" 2>/dev/null \
  || fail "ens-make-orch: a session ensure created was not recorded as
orchestrated, so a later \`mux go newsess\` would start the human's agent
in it: $(cat "$MUX_STATE/orchestrated.global" 2>/dev/null)"

# A PROFILE REACHES THE BUILD as the second positional, which is the shape
# `mux go [NAME] [PROFILE]` takes.
: >"$GOLOG"
GOMADE=profsess enrun profsess --profile code; unset GOMADE
eq ens-prof-rc "$RC" 0
eq ens-prof-argv "$(cat "$GOLOG")" \
  "go --no-agent --no-attach profsess code"

# A NAME MUX CANNOT RESOLVE IS REFUSED, NOT INVENTED, and the front end's own
# explanation is passed through rather than replaced: it names what it looked
# for, which is the thing a caller can act on.
: >"$GOLOG"
GORC=3 GOERR="mux: nothing known as 'ghost'" enrun ghost; unset GORC GOERR
eq ens-ghost-rc "$RC" 3
eq ens-ghost-status "$(jq 'd["status"]')" no-such-name
case $(jq 'd["message"]') in
(*"nothing known as 'ghost'"*) ;;
(*) fail "ens-ghost: the front end's reason was not passed through: $OUT" ;;
esac

# THE POSTCONDITION IS VERIFIED RATHER THAN INFERRED FROM THE EXIT CODE,
# which is the whole of what this verb's name promises. A build answering 0
# having made nothing is this package's signature failure, and `ensure`
# reporting ok there would hand back a session that is not there.
: >"$GOLOG"
enrun phantom
eq ens-phantom-rc "$RC" 1
eq ens-phantom-status "$(jq 'd["status"]')" refused
case $(jq 'd["message"]') in
(*"still not there"*) ;;
(*) fail "ens-phantom: it did not name the broken postcondition: $OUT" ;;
esac
# A BUILD THAT MADE NOTHING LEAVES NO MARK, or a session the human makes
# later under that name would silently start no agent.
grep -qxF -e phantom -e ghost "$MUX_STATE/orchestrated.global" 2>/dev/null \
  && fail "ens-orch-failed: a failed build was recorded as orchestrated"
# AND A SESSION THAT WAS ALREADY THERE IS NOT CLAIMED: it is the human's.
grep -qxF alpha "$MUX_STATE/orchestrated.global" 2>/dev/null \
  && fail "ens-orch-found: ensure claimed a session it did not create"

# A PATH IS REFUSED, because mux folds a directory into a session name, so
# the name answered would not be the one asked about: a handle this surface
# cannot re-derive is the trap `read` already refuses a pane id for.
enrun /srv/somewhere
eq ens-path-rc "$RC" 2
eq ens-path-status "$(jq 'd["status"]')" usage
case $(jq 'd["message"]') in
(*"mux go"*) ;;
(*) fail "ens-path: it refused without naming the human verb: $OUT" ;;
esac

# AND IT WILL NOT CROSS A PARTITION, which it must refuse HARDER than open:
# open runs a command in a server that exists, this BUILDS the server, so
# every pane it creates would hold whatever a boundary is made of.
: >"$GOLOG"
enrun alpha --partition work
eq ens-cross-rc "$RC" 1
eq ens-cross-reason "$(jq 'd["reason"]')" cross-partition
eq ens-cross-override "$(jq 'd["override"]')" none
# NOTHING WAS BUILT, which is the half a status check cannot see: a refusal
# that reports correctly after creating a server across a boundary is the
# failure this gate exists to prevent.
eq ens-cross-no-build "$(cat "$GOLOG")" ""

enrun
eq ens-usage-rc "$RC" 2
enrun alpha --bogus
eq ens-bogus-rc "$RC" 2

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
