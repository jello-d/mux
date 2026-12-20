#!/bin/sh
# test/mux-latch.t - the latch STATE MACHINE, driven entirely through its seams.
#
# The whole design rests on one asymmetry: retrying is correct in every state
# except `blocked`, where each attempt is a credential prompt and a loop is the
# prompt storm. So the assertions that matter are about what latch REFUSES to
# do:
#
#   it must not attempt while blocked          (that is the storm)
#   it must not retry after the human quit     (resurrects what they closed)
#   it must not read "cannot tell" as usable   (the HOOK_NA rule)
#
# Every seam is a command, so all of it is stubbed: no ssh, no network and no
# sleeping. A stub transport is fed a scripted sequence of exits and stderr, and
# the status seam records the state sequence, which is what gets asserted.
set -eu
_name=mux-latch
. "$(dirname "$0")/harness_lib"

mkdir -p "$T/bin" "$T/conf"
STATES=$T/states        # the status seam's log: one state per line
TRIES=$T/tries          # one line per transport invocation
AUTHLOG=$T/authlog      # one line per auth question
SCRIPT=$T/script        # the transport's scripted answers: "<exit> <stderr>"
export STATES TRIES AUTHLOG SCRIPT

# THE PROBE SEAM IS PINNED OFF FOR THE WHOLE FILE, and it has to be: as of
# 2026-10-05 `latch-probe` DEFAULTS to the shipped ssh-probe, so any fixture
# that does not pin it reaches for the real network and answers "the target is
# not reachable" about a host called `box`. Twenty invocations here set no
# probe, and pinning once beats pinning twenty times for the usual reason: the
# twenty-first would be written without it.
#
# AN EXPORT, SO A PER-CASE `env MUX_LATCH_PROBE=...` STILL WINS, which is what
# the cases that genuinely exercise a probe already do. The one case that
# asserts the DEFAULT uses `env -u` to see past this.
MUX_LATCH_PROBE=none
export MUX_LATCH_PROBE

cat >"$T/bin/status" <<'EOF'
#!/bin/sh
printf '%s\n' "$1" >>"$STATES"
EOF
# The transport pops one line off the script per call. Running past the end is
# an error rather than a silent repeat, so a test cannot accidentally assert
# against an infinite loop it did not intend.
cat >"$T/bin/transport" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$TRIES"
_l=$(head -1 "$SCRIPT" 2>/dev/null || true)
[ -n "$_l" ] || { echo "transport: script exhausted" >&2; exit 99; }
tail -n +2 "$SCRIPT" 2>/dev/null >"$SCRIPT.t" || :
mv -f "$SCRIPT.t" "$SCRIPT"
_rc=${_l%% *}; _msg=${_l#* }
[ "$_msg" = "$_l" ] && _msg=
# %b, not %s: a scripted message may carry \n for a MULTI-LINE
# stderr. Without that, the last line is the only line and an
# assertion about quoting the whole report cannot fail.
[ -n "$_msg" ] && printf '%b\n' "$_msg" >&2
exit "$_rc"
EOF
# The auth stub answers from a file, so a run can watch a credential appear.
cat >"$T/bin/auth" <<'EOF'
#!/bin/sh
printf 'asked\n' >>"$AUTHLOG"
exit "$(cat "$T_AUTH" 2>/dev/null || echo 0)"
EOF
cat >"$T/bin/probe" <<'EOF'
#!/bin/sh
exit "$(cat "$T_PROBE" 2>/dev/null || echo 0)"
EOF
chmod +x "$T/bin/status" "$T/bin/transport" "$T/bin/auth" "$T/bin/probe"
T_AUTH=$T/authrc; T_PROBE=$T/probrc; export T_AUTH T_PROBE
printf '0\n' >"$T_AUTH"; printf '0\n' >"$T_PROBE"

# No real sleeping: the backoff is exercised, not waited for.
printf '#!/bin/sh\nexit 0\n' >"$T/bin/nosleep"; chmod +x "$T/bin/nosleep"

latch() {
  : >"$STATES"; : >"$TRIES"; : >"$AUTHLOG"
  _lr=0
  env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" \
    MUX_SHARE="$HERE/share" \
    T_AUTH="$T_AUTH" T_PROBE="$T_PROBE" \
    STATES="$STATES" TRIES="$TRIES" AUTHLOG="$AUTHLOG" \
    SCRIPT="$SCRIPT" \
    MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
    MUX_LATCH_AUTH="$T/bin/auth" \
    MUX_LATCH_PROBE="$T/bin/probe" \
    MUX_LATCH_STATUS="$T/bin/status" \
    MUX_LATCH_SLEEP="$T/bin/nosleep" \
    MUX_LATCH_BACKOFF=1 MUX_LATCH_BLOCKED_WAIT=1 \
    MUX_LATCH_UNTRUSTED_TRIES="${UT:-4}" \
    MUX_LATCH_PROGRESS="${PROG:-30}" \
    "$HERE/libexec/mux-latch" \
      --max-tries "${MAXT:-6}" "$@" >/dev/null 2>&1 || _lr=$?
  echo "$_lr"
}
seq_of()  { tr '\n' ' ' <"$STATES"; }
n_tries() { grep -c . "$TRIES" 2>/dev/null || true; }
n_auth()  { grep -c . "$AUTHLOG" 2>/dev/null || true; }
# ATTEMPTS, not transport invocations. `n_tries` counts the latter and they
# are not the same number: the terminal liveness query runs through the
# transport as well, so a 3-attempt run can show 17 invocations.
n_state() { grep -cx "$1" "$STATES" 2>/dev/null || true; }

# --- the human quits: terminal, exit 0, and NO retry --------------------
# Retrying here would resurrect a session they just closed. This is the case
# autossh gets wrong by design.
printf '0\n' >"$SCRIPT"
_rc=$(latch box proj)
[ "$_rc" = 0 ] || fail "a deliberate quit should exit 0, got $_rc"
[ "$(n_tries)" = 1 ] || fail "a quit was retried $(n_tries) times"
case "$(seq_of)" in
  *ended*) ;;
  *) fail "the quit was not reported as ended: [$(seq_of)]" ;;
esac

# --- the transport drops: that IS retried -------------------------------
_drop='255 ssh: connect to host box port 22: Connection timed out'
printf '%s\n%s\n0\n' "$_drop" "$_drop" >"$SCRIPT"
_rc=$(latch box proj)
[ "$_rc" = 0 ] || fail "a recovered drop should end 0, got $_rc"
[ "$(n_tries)" = 3 ] \
  || fail "expected 3 attempts across two drops, got $(n_tries)"
case "$(seq_of)" in
  *probing*ended*) ;;
  *) fail "a drop should report probing then ended: [$(seq_of)]" ;;
esac

# --- A REJECTED CREDENTIAL IS TERMINAL, NOT RETRIED --------------------
# The load-bearing assertion, and the one that separated `denied` from
# `blocked`. Here the credential IS live, so pre-flight passes and the attempt
# happens, and the far side refuses it. latch cannot observe a human fixing
# authorized_keys, so there is no condition on which to retry: looping would be
# the prompt storm wearing a backoff.
printf '255 jello@box: Permission denied (publickey,password).\n' >"$SCRIPT"
printf '0\n' >"$T_AUTH"                      # a credential IS live
_rc=$(MAXT=5 latch box proj)
[ "$_rc" = 1 ] || fail "a rejected credential should exit non-zero, got $_rc"
[ "$(n_tries)" = 1 ] \
  || fail "latch offered a rejected credential $(n_tries) times; that is the
storm this design exists to prevent, and a backoff does not make it not one"
case "$(seq_of)" in
  *denied*) ;;
  *) fail "a rejected credential was not reported as denied: [$(seq_of)]" ;;
esac

# --- PROGRESS RESETS THE BACKOFF --------------------------------------
# `_delay` was set once and only ever doubled, making it a RATCHET: the first
# disruption in a latch's life pinned it at BACKOFF_MAX for the rest of the
# process. Found in a live log, not here: a 35-hour-old latch opened a fresh
# outage with "retrying in 60s" where a reset would have said 2s. The harm is
# worst for a SHORT blip, where five seconds of lost wifi costs a minute of
# downtime, which on a roaming laptop is the common case.
#
# Asserted through the REPORTED DELAY, because that is the observable: the
# transport stub returns instantly, so PROGRESS is what decides whether an
# attempt counted as having had a session.
_run_drops() {   # <progress> <max tries> <rung> -> stderr of a dropping run
  : >"$SCRIPT"
  # One scripted drop per attempt, with slack: the stub reads a line per
  # attempt and running out would end the run for the wrong reason.
  _i=0; while [ "$_i" -lt $(( $2 + 4 )) ]; do _i=$((_i + 1))
    printf '%s\n' "$_drop" >>"$SCRIPT"
  done
  env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
    T_AUTH="$T_AUTH" T_PROBE="$T_PROBE" STATES="$STATES" \
    TRIES="$TRIES" AUTHLOG="$AUTHLOG" SCRIPT="$SCRIPT" \
    MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
    MUX_LATCH_AUTH="$T/bin/auth" MUX_LATCH_PROBE="$T/bin/probe" \
    MUX_LATCH_SLEEP="$T/bin/nosleep" MUX_LATCH_BACKOFF=1 \
    MUX_LATCH_BACKOFF_RUNG="$3" \
    MUX_LATCH_PROGRESS="$1" \
    "$HERE/libexec/mux-latch" \
      --max-tries "$2" box proj >/dev/null 2>"$T/bo" || true
  cat "$T/bo"
}

# With a threshold above any attempt, nothing counts as progress and the delay
# GROWS. This is the pre-existing behaviour, asserted so the reset cannot be
# mistaken for "the backoff stopped working".
_o=$(_run_drops 9999 3 1)
case $_o in
  *'retrying in 2s'*) ;;
  *) fail "with no attempt counting as progress the backoff must still double;
never seeing 2s means the growth is gone:
$_o" ;;
esac

# With a threshold of 0 every attempt counts, so the delay must RETURN to
# BACKOFF each time and never reach 2s.
_o=$(_run_drops 0 3 1)
case $_o in
  *'retrying in 2s'*) fail \
    "an attempt that counted as progress did not reset the
backoff: the delay kept growing, which is the ratchet this fixes:
$_o" ;;
esac
case $_o in
  *'retrying in 1s'*) ;;
  *) fail "no retry was reported at all, so this asserts nothing:
$_o" ;;
esac

# --- the ladder HOLDS each rung before doubling ---------------------------
# Pure doubling reached the 60s cap in six waits and 62 seconds, which is
# faster than the thing it waits for: a rebooting box answers again at about
# 90s, by which point the delay was already 60, so you waited a minute for a
# host that had been up for most of it. Holding each rung keeps the early
# retries fast, where the short blip lives.
#
# BOTH DIRECTIONS, because one of them alone is satisfied by a ladder that is
# simply broken: "it does not double by attempt 4" also describes a delay that
# never grows at all, which is the other failure and is worse.
_o=$(_run_drops 9999 4 5)
case $_o in
  *'retrying in 2s'*) fail "the delay doubled within 4 attempts at a rung of 5,
so the rung is not being held and the ladder is still the old one:
$_o" ;;
esac
case $_o in
  *'retrying in 1s'*) ;;
  *) fail "no retry at the opening delay was reported, so the case above
asserts nothing: $_o" ;;
esac

_o=$(_run_drops 9999 6 5)
case $_o in
  *'retrying in 2s'*) ;;
  *) fail "after a full rung of 5 the delay must still double; never reaching
2s means the growth is gone and a long outage would hammer for ever:
$_o" ;;
esac

# --- A HOST KEY REFUSAL IS BOUNDED, NOT IMMEDIATELY TERMINAL ----------
# It was `denied` until 0.71, on the reasoning that it is the same refusal
# pointing the other way. The original finding stands (ssh exits 255 saying
# nothing about "denied", so it classified as retryable and latch spun forever
# on a problem only a human can fix), but "the handling is identical" was
# wrong on the axis that decides terminality. MEASURED: the refusal lands
# during key exchange, before user authentication, so no credential is offered
# and nothing is spent. And latch CAN observe it being fixed: the next attempt
# answers, at no cost. So it retries a bounded number of times, which is what
# lets a roaming attachment survive something interfering with the path, and
# only then calls the change permanent.
: >"$SCRIPT"
_i=0; while [ "$_i" -lt 30 ]; do _i=$((_i + 1))
  printf '255 Host key verification failed.\n' >>"$SCRIPT"
done
_rc=$(MAXT=9 UT=2 latch box proj)
[ "$_rc" = 1 ] || fail "an unresolved identity mismatch should exit 1, got $_rc"
case "$(seq_of)" in
  *untrusted*) ;;
  *) fail "a host key refusal should report untrusted, not denied: it is not a
rejected credential and it is not terminal on the first sighting:
[$(seq_of)]" ;;
esac

# IT IS RETRIED, AND BOUNDED, IN ONE EXACT COUNT. Asserted as a number because
# "reports untrusted" was true of the terminal version too, and as an EQUALITY
# rather than two inequalities in two blocks, which is what the first draft had:
# with `= 3` here, a separate `<= 3` block cannot be killed on its own, so it
# was belt-and-braces measuring as untestable. The global cap (MAXT) is above
# the bound on purpose, so a bound that stops working ends the run and FAILS
# here instead of hanging the suite.
[ "$(n_state attaching)" = 3 ] || fail "an identity mismatch was attempted
$(n_state attaching) time(s) with UT=2, expected exactly 3: it must retry up to
the bound and no further. Too few makes a transient interception fatal, which is
the bug this change exists to fix; too many is the forever-retry the original
design correctly refused."

# THE TRANSPORT'S OWN REPORT IS HANDED OVER, not paraphrased. ssh writes the
# fingerprint, the offending file and line, and the exact remedy command, then
# ends with its least informative line, and `_errline` takes the last line,
# which is right for a tool that warns before it fails and wrong for one that
# writes a report. Without this the human is told "Host key verification
# failed." and left to find the rest themselves.
# FOUR, not two: the attach-only NEGOTIATION runs through the transport on the
# first retry, so it pops a script line of its own. That invocation is why a
# 3-attempt run shows 17 transport calls.
_rep='255 REMEDY-LINE-HERE\nHost key verification failed.'
printf '%s\n%s\n%s\n%s\n' "$_rep" "$_rep" "$_rep" "$_rep" >"$SCRIPT"
_err=$T/said2
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  T_AUTH="$T_AUTH" T_PROBE="$T_PROBE" STATES="$STATES" \
  TRIES="$TRIES" AUTHLOG="$AUTHLOG" SCRIPT="$SCRIPT" \
  MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
  MUX_LATCH_AUTH="$T/bin/auth" MUX_LATCH_PROBE="$T/bin/probe" \
  MUX_LATCH_SLEEP="$T/bin/nosleep" MUX_LATCH_BACKOFF=1 \
  MUX_LATCH_UNTRUSTED_TRIES=1 \
  "$HERE/libexec/mux-latch" --max-tries 4 box proj >/dev/null 2>"$_err" || true
grep -q 'REMEDY-LINE-HERE' "$_err" || fail "the transport's own report was
not quoted, so the fingerprint and the remedy it printed are lost. Got:
$(cat "$_err")"

# --- THE REPORT IS NOT TRUNCATED --------------------------------------
# _say's detail is wrapped across source lines to stay inside 80 columns, and
# with `"$2"` alone everything after the first fragment was dropped: it printed
# "this needs a human: latch cannot see when a" and stopped mid-sentence.
# The state was right and the explanation was unreadable, which is the half a
# human actually uses.
printf '255 jello@box: Permission denied (publickey).\n' >"$SCRIPT"
_err=$T/said
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" \
  MUX_SHARE="$HERE/share" \
  T_AUTH="$T_AUTH" T_PROBE="$T_PROBE" STATES="$STATES" \
  TRIES="$TRIES" AUTHLOG="$AUTHLOG" SCRIPT="$SCRIPT" \
  MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
  MUX_LATCH_AUTH="$T/bin/auth" MUX_LATCH_PROBE="$T/bin/probe" \
  MUX_LATCH_SLEEP="$T/bin/nosleep" \
  "$HERE/libexec/mux-latch" --max-tries 3 box proj >/dev/null 2>"$_err" || true
grep -q 'retrying a rejected credential forever' "$_err" \
  || fail "the denied explanation was cut off; a wrapped _say call must
still print whole. Got:
$(cat "$_err")"

# THE SAME BUG SHIPPED IN THE UNTRUSTED ARM and is asserted separately, because
# `_wait` takes exactly <seconds> <state> <why> and uses $3: a reason split
# across arguments is silently truncated at the first one. It printed "the far
# side's identity does" and stopped.
: >"$SCRIPT"
_i=0; while [ "$_i" -lt 4 ]; do _i=$((_i + 1))
  printf '255 Host key verification failed.\n' >>"$SCRIPT"
done
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  T_AUTH="$T_AUTH" T_PROBE="$T_PROBE" STATES="$STATES" \
  TRIES="$TRIES" AUTHLOG="$AUTHLOG" SCRIPT="$SCRIPT" \
  MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
  MUX_LATCH_AUTH="$T/bin/auth" MUX_LATCH_PROBE="$T/bin/probe" \
  MUX_LATCH_SLEEP="$T/bin/nosleep" \
  MUX_LATCH_UNTRUSTED_TRIES=1 \
  "$HERE/libexec/mux-latch" --max-tries 4 box proj >/dev/null 2>"$_err" || true
grep -q 'or its key really changed' "$_err" \
  || fail "the untrusted explanation was cut off mid-sentence; _wait uses
\$3 only, so the reason must be ONE argument. Got:
$(cat "$_err")"

# --- pre-flight blocked WAITS, and leaves by itself when a key appears.
# This is what makes blocked a waiting state rather than a dead end: no prompt
# while it waits, and no human babysitting to get it moving again.
printf '1\n' >"$T_AUTH"
cat >"$T/bin/auth" <<'EOF'
#!/bin/sh
printf 'asked\n' >>"$AUTHLOG"
# Blocked for the first two questions, then a key appears.
if [ "$(grep -c . "$AUTHLOG")" -lt 3 ]; then exit 1; fi
exit 0
EOF
chmod +x "$T/bin/auth"
printf '0\n' >"$SCRIPT"
_rc=$(MAXT=8 latch box proj)
[ "$_rc" = 0 ] || fail "latch never recovered after the credential appeared"
[ "$(n_tries)" = 1 ] || fail "it attempted before the credential was live"
case "$(seq_of)" in
  *blocked*probing*ended*) ;;
  *) fail "expected blocked then probing then ended: [$(seq_of)]" ;;
esac
# restore the file-driven auth stub
cat >"$T/bin/auth" <<'EOF'
#!/bin/sh
printf 'asked\n' >>"$AUTHLOG"
exit "$(cat "$T_AUTH" 2>/dev/null || echo 0)"
EOF
chmod +x "$T/bin/auth"
printf '0\n' >"$T_AUTH"

# --- a pre-flight block never attempts at all --------------------------
# The storm is avoided by CONSTRUCTION, not damped: with no live credential,
# latch does not make the attempt that would raise the prompt.
printf '1\n' >"$T_AUTH"
: >"$SCRIPT"
MAXT=3 latch box proj >/dev/null; unset MAXT
[ "$(n_tries)" = 0 ] \
  || fail "latch attempted $(n_tries) times without a live credential"
printf '0\n' >"$T_AUTH"

# --- "cannot tell" is never read as usable -----------------------------
# The HOOK_NA rule. A probe exiting 78 has not answered, so latch must wait
# rather than attempt, and must not report the target as reachable.
printf '78\n' >"$T_PROBE"
: >"$SCRIPT"
MAXT=3 latch box proj >/dev/null; unset MAXT
[ "$(n_tries)" = 0 ] \
  || fail "a probe that could not answer was treated as usable"
case "$(seq_of)" in
  *unknown*) ;;
  *) fail "an unanswerable probe should report unknown: [$(seq_of)]" ;;
esac
# ... and an unrecognised hook exit is also "cannot tell", not a verdict.
printf '42\n' >"$T_PROBE"
: >"$SCRIPT"
MAXT=3 latch box proj >/dev/null; unset MAXT
[ "$(n_tries)" = 0 ] || fail "an unexpected probe exit was treated as usable"
printf '0\n' >"$T_PROBE"

# --- `latch-probe none` MEANS PROCEED, not wait ------------------------
# NO PROBE AND NO OPINION ARE THE SAME THING, and `_ask ""` answers 2 for it,
# the same code a probe that RAN and could not tell returns. Those are opposite
# instructions: proceed versus wait. Conflating them made a stock `mux latch`
# sit in `unknown` and never attach once, which a smoke test caught and this
# suite did not, because every other case here configures a probe.
#
# IT IS SPELLED `none` NOW, because the probe GAINED A DEFAULT (ssh-probe) and
# a default with no opt-out is worse than no default: an empty config value
# reads as absent in `_seam`, so a bare `latch-probe` line falls through to the
# default, and a value `_hook` cannot resolve exits 2 by design. This case is
# therefore also the test that the off switch exists at all: before the word
# was added, reaching this state was impossible.
_saveprobe=$T/bin/probe
printf '0\n' >"$SCRIPT"
: >"$STATES"; : >"$TRIES"
_lr=0
# CAPTURED RATHER THAN DISCARDED. `>/dev/null 2>&1` threw away the only thing
# that can say WHY latch refused, and this case has been failing on macOS with
# nothing but an exit code to go on.
_lo=$(env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" \
  MUX_SHARE="$HERE/share" \
  STATES="$STATES" TRIES="$TRIES" SCRIPT="$SCRIPT" \
  MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
  MUX_LATCH_AUTH=true \
  MUX_LATCH_PROBE=none \
  MUX_LATCH_STATUS="$T/bin/status" \
  MUX_LATCH_SLEEP="$T/bin/nosleep" \
  MUX_LATCH_BACKOFF=1 \
  "$HERE/libexec/mux-latch" --max-tries 3 box proj 2>&1) || _lr=$?
[ "$_lr" = 0 ] || fail "with the probe turned off latch should just attempt and
report the session ending; got exit $_lr and states [$(seq_of)]
latch said: ${_lo:-<nothing>}"
[ "$(n_tries)" = 1 ] \
  || fail "with the probe turned off latch attempted $(n_tries) times;
no probe means no opinion, so the attempt itself is the probe"

# --- AND THE DEFAULT IS ssh-probe, NOT nothing -------------------------
# The evidence for changing it was deployment: both machines in this fleet
# carried `latch-probe ssh-probe` by hand, in the same direction.
#
# ASSERTED BY NAME THROUGH THE REAL RESOLUTION ORDER, with a recording
# `ssh-probe` planted in the $MUX_DIR overlay and NOTHING configured. That is
# what makes it a question about the default rather than about the text of the
# source: a stubbed transport attaches either way, so an attach assertion
# would pass with no probe wired at all. No new product flag was added for
# this, which would have been a surface existing only for a test.
mkdir -p "$T/conf/latch"
_dmark=$T/default-probe-ran
cat >"$T/conf/latch/ssh-probe" <<EOF
#!/bin/sh
: >"$_dmark"
exit 0
EOF
chmod +x "$T/conf/latch/ssh-probe"
rm -f "$_dmark"
printf '0\n' >"$SCRIPT"
: >"$STATES"; : >"$TRIES"
env -u MUX_LATCH_PROBE \
  XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  STATES="$STATES" TRIES="$TRIES" SCRIPT="$SCRIPT" \
  MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
  MUX_LATCH_AUTH=true \
  MUX_LATCH_STATUS="$T/bin/status" \
  MUX_LATCH_SLEEP="$T/bin/nosleep" \
  MUX_LATCH_BACKOFF=1 \
  "$HERE/libexec/mux-latch" --max-tries 3 box proj >/dev/null 2>&1 || true
[ -f "$_dmark" ] || fail "with NOTHING configured latch ran no ssh-probe. The
default bounds the one hang no ssh option can: a RESPONSIVE peer making no
progress, measured on this fleet at 342s with nothing on screen, where
ConnectTimeout is satisfied by the banner and every ServerAlive probe is
answered."
rm -f "$T/conf/latch/ssh-probe" "$_dmark"

# --- an unusable target is retried, not escalated ----------------------
printf '1\n' >"$T_PROBE"
: >"$SCRIPT"
MAXT=3 latch box proj >/dev/null; unset MAXT
[ "$(n_tries)" = 0 ] || fail "latch attempted against an unusable target"
case "$(seq_of)" in
  *probing*) ;;
  *) fail "an unusable target should stay probing: [$(seq_of)]" ;;
esac
printf '0\n' >"$T_PROBE"

# --- the far side lost the session: reported, never recreated ---------
# Exit 3 is mux's unknown-name code, and since 0.35 it is the only signal the
# classifier consults for this.
printf '3 mux: no such session: proj\n' >"$SCRIPT"
_rc=$(latch box proj)
[ "$_rc" = 1 ] || fail "a vanished session should exit non-zero, got $_rc"
[ "$(n_tries)" = 1 ] || fail "a vanished session was retried"
case "$(seq_of)" in
  *gone*) ;;
  *) fail "a vanished session was not reported as gone: [$(seq_of)]" ;;
esac

# --- EXIT 3 IS THE UNKNOWN-NAME CODE, AND IT BEATS THE STRING --------
# mux returns 3 for "the name is not known here", from any verb. That is what
# lets the classifier decide on a NUMBER rather than grepping stderr for "no
# such session", which made the wording of a message on one machine
# load-bearing for a decision on another, and needed a test to hold the
# sentence still.
#
# There is NO string fallback. Two mechanisms for one fact is two things to
# test and two ways to drift, so a remote older than the code reports `refused`
# with its own message: worse, but not silent, and the fix is to upgrade it.
printf '3\n' >"$SCRIPT"
_rc=$(latch box proj)
[ "$_rc" = 1 ] || fail "an unknown name should exit non-zero, got $_rc"
case "$(seq_of)" in
  *gone*) ;;
  *) fail "exit 3 from the far side is mux's unknown-name code and must be read
as gone, with no reference to the message: [$(seq_of)]" ;;
esac
[ "$(n_tries)" = 1 ] || fail "an unknown name was retried $(n_tries) times"

# ... and the phrase alone is NOT enough any more. This is the assertion that
# keeps the compatibility path from creeping back in: if someone re-adds the
# grep, this goes red.
printf '1 mux: no such session: proj\n' >"$SCRIPT"
_rc=$(latch box proj)
case "$(seq_of)" in
  *"latch: gone"*) fail "exit 1 with the old phrase must NOT be read as gone.
The code is the contract; re-adding the string match gives one fact two
mechanisms, which is two things to test and two ways to drift:
[$(seq_of)]" ;;
esac
case "$(seq_of)" in
  *refused*) ;;
  *) fail "a pre-0.35 remote should still report refused, and still print what
the far side said: [$(seq_of)]" ;;
esac

# --- THE TMUX SERVER WENT AWAY UNDER THE ATTACH ----------------------
# The one exit 1 latch cannot read. tmux writes "lost server" to the TERMINAL,
# not to stderr, so all latch sees is the transport's generic goodbye
# ("Connection to host closed."): indistinguishable from any other exit 1, and
# reported as a bare `refused` that told the operator nothing.
#
# So latch ASKS, with one read-only query, and only on this already-terminal
# path. Any answer from mux (even exit 2 from one too old to know the verb)
# proves the far side is up, which means the failure was about the SESSION.
ASKED=$T/asked; export ASKED
cat >"$T/bin/ambig" <<'EOF'
#!/bin/sh
for _a in "$@"; do :; done
case "$_a" in
*capabilities*)
  printf 'q\n' >>"$ASKED"
  [ -n "${ALIVE:-}" ] && exit "${ALIVERC:-0}"
  echo 'ssh: connect to host box port 22: No route to host' >&2
  exit 255 ;;
esac
printf '%s\n' "${MSG:-Connection to box closed.}" >&2
exit "${XRC:-1}"
EOF
chmod +x "$T/bin/ambig"

# Every caller needs `|| true`: latch exits 1 on all of these (they are terminal
# states, correctly), and under `set -e` a failing command substitution takes
# the whole test file down SILENTLY: exit 1, no message, nothing to read.
amb() {   # -> stderr of a run with the given env
  : >"$ASKED"
  # INTENTIONAL and in this order: `2>&1 >/dev/null` points stderr at the
  # capture and THEN sends stdout to /dev/null, which yields stderr alone.
  # Reversing it would capture both. latch reports on stderr, so stderr is
  # the whole subject here.
  # shellcheck disable=SC2069
  env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
    ASKED="$ASKED" ALIVE="${A_ALIVE:-}" ALIVERC="${A_ALIVERC:-0}" \
    MSG="${A_MSG:-}" XRC="${A_XRC:-1}" \
    MUX_LATCH_TRANSPORT="$T/bin/ambig %h sh -lc %c" \
    MUX_LATCH_AUTH=true MUX_LATCH_RESTORE=true \
    MUX_LATCH_SLEEP="$T/bin/nosleep" \
    "$HERE/libexec/mux-latch" --max-tries 1 box k 2>&1 >/dev/null
}

# THE FAR SIDE'S OWN MESSAGE IS NEVER REPLACED BY A GUESS.
# conventions: allow -- the line below QUOTES a message an earlier version
# printed, verbatim, across a wrapped code span. Rewording it would make the
# record false rather than fix any prose. This is the
# regression that mattered: an earlier version reported `gone -- its tmux server
# went away` whenever stderr carried no `mux:` prefix, and tmux's own messages
# carry none. A `mux resume` that could not attach said "open terminal failed:
# not a terminal" (the entire answer), and latch threw it away to make a
# confident claim about a host with five healthy sessions.
_o=$(A_ALIVE=1 A_MSG='open terminal failed: not a terminal' amb || true)
case "$_o" in
  *"open terminal failed"*) ;;
  *) fail "the far side's own message must be reported, not replaced by a guess
at the cause. Got:
$_o" ;;
esac
case "$_o" in
  *"went away"*|*"not running any more"*) fail "latch named a cause it cannot
see. 'the far side is up' is all the liveness query establishes; the session
may be fine and the attach may have failed for its own reasons. Got:
$_o" ;;
esac
# `gone` is reserved for exit 3, which is definitive. An exit 1 is a refusal.
case "$_o" in
  *"latch: gone"*) fail "an exit 1 must not report gone: nothing here shows the
session is gone. Got:
$_o" ;;
esac
# The query still earns its place, because "the far side is up" is ESTABLISHED
# rather than inferred, and it rules out the network.
case "$_o" in
  *"not the connection"*) ;;
  *) fail "when the far side answers, say so: it rules out the network, which is
the one thing latch can actually establish here. Got:
$_o" ;;
esac
[ "$(grep -c . "$ASKED")" = 1 ] \
  || fail "expected exactly one liveness query, got $(grep -c . "$ASKED")"

# An old remote answers the query with exit 2 and usage. That is still an
# ANSWER, and still proves the far side is up.
_o=$(A_ALIVE=1 A_ALIVERC=2 amb || true)
case "$_o" in
  *"not the connection"*) ;;
  *) fail \
    "exit 2 from a remote too old for 'mux capabilities' still proves it is
alive, so the verdict must be the same. Got:
$_o" ;;
esac

# Far side NOT answering: say the connection went too, and claim nothing about
# a session that cannot be seen at all.
_o=$(amb || true)
case "$_o" in
  *"latch: gone"*) fail "with the far side unreachable latch cannot know the
session is gone, and must not claim it. Got:
$_o" ;;
esac
case "$_o" in
  *"not answering"*) ;;
  *) fail "when the follow-up query also fails, the report must say the
connection went too. Got:
$_o" ;;
esac

# --- AND THE QUERY IS ONLY FOR THE AMBIGUOUS CASE --------------------
# An exit 1 that DOES carry a mux message needs no second round trip: the far
# side already said why. Asking anyway would cost a connection on every
# ordinary refusal.
_o=$(A_ALIVE=1 A_MSG='mux: it went wrong somehow' amb || true)
case "$_o" in
  *"latch: refused"*) ;;
  *) fail "an exit 1 with the far side's own explanation is a refusal, and the
explanation is what gets reported: [$_o]" ;;
esac
case "$_o" in
  *"went wrong somehow"*) ;;
  *) fail "the far side's own message must reach the operator: [$_o]" ;;
esac
[ "$(grep -c . "$ASKED")" = 0 ] \
  || fail "latch made a liveness query for an exit 1 that already carried a
mux message. The query exists for the case mux said nothing about."

# An unknown name is exit 3 now, and needs no query either: the CODE is
# conclusive, which is the whole reason it replaced the phrase.
_o=$(A_ALIVE=1 A_XRC=3 A_MSG='mux: no such session: k' amb || true)
case "$_o" in
  *"latch: gone"*) ;;
  *) fail "exit 3 is conclusive on its own: [$_o]" ;;
esac
[ "$(grep -c . "$ASKED")" = 0 ] \
  || fail "latch queried after an exit 3, which is already the answer"

# Same for a remote too old for the VERB (exit 2 + usage): it explained itself.
_o=$(A_ALIVE=1 A_XRC=2 A_MSG='mux: unknown verb: go' amb || true)
case "$_o" in
  *"latch: refused"*) ;;
  *) fail "an exit 2 from the far side is a version answer: [$_o]" ;;
esac
[ "$(grep -c . "$ASKED")" = 0 ] \
  || fail "latch queried after an exit 2, which already explained itself"

# --- the remote mux is too old for the verb ---------------------------
# exit 2 from the far side is a VERSION answer, not a transport failure, so
# retrying cannot help and latch stops.
printf '2 mux: unknown verb: go\n' >"$SCRIPT"
_rc=$(latch box proj)
[ "$_rc" = 1 ] || fail "an unknown remote verb should exit non-zero, got $_rc"
[ "$(n_tries)" = 1 ] \
  || fail "an unknown remote verb was retried $(n_tries) times"
case "$(seq_of)" in
  *refused*) ;;
  *) fail "a too-old remote should report refused: [$(seq_of)]" ;;
esac

# --- the target parses, and a missing one is a usage error -----------
printf '0\n' >"$SCRIPT"
latch box proj >/dev/null
grep -q 'box proj' "$TRIES" || fail "host and session were not substituted:
[$(cat "$TRIES")]"
printf '0\n' >"$SCRIPT"
latch box >/dev/null
grep -q 'box box' "$TRIES" \
  || fail "with no session the host should be used: [$(cat "$TRIES")]"
_rc=$(latch)
[ "$_rc" = 2 ] || fail "no target is a usage error (exit 2), got $_rc"

# --- %c ARRIVES AS ONE ARGV ELEMENT ----------------------------------
# The whole reason the transport stopped being a string. The default template is
# `ssh -t %h sh -lc %q`, and if the command splits, the inner shell gets `mux`
# as its -c string with `go` as $0, which silently runs the bare session
# PICKER instead of the session you asked for. Measured against a real ssh
# before it was believed.
#
# The stub reports $# and its last argument, so a split is visible as a COUNT
# rather than as a downstream symptom.
cat >"$T/bin/argv" <<'EOF'
#!/bin/sh
# POSIX has no ${!#}, so walk to the last argument. The COUNT is the assertion;
# the last element is what makes a split legible when it fails.
_a=
for _a in "$@"; do :; done
printf 'n=%s last=[%s]\n' "$#" "$_a" >"$TRIES.argv"
exit 0
EOF
chmod +x "$T/bin/argv"
: >"$TRIES"
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  TRIES="$TRIES" \
  MUX_LATCH_TRANSPORT="$T/bin/argv -t %h sh -lc %c" \
  MUX_LATCH_AUTH=true MUX_LATCH_SLEEP="$T/bin/nosleep" \
  "$HERE/libexec/mux-latch" --max-tries 1 box proj >/dev/null 2>&1 || true
_got=$(cat "$TRIES.argv" 2>/dev/null || true)
[ "$_got" = 'n=5 last=[mux go proj]' ] \
  || fail "%c must arrive as ONE argv element. Wanted
  n=5 last=[mux go proj]
got
  $_got
A count above 5 means the command word-split, and the far side would run a
different command from the one latch composed."

# %q is the same element, shell-quoted for the REMOTE shell, because ssh
# concatenates its arguments and the far side re-parses them.
: >"$TRIES"
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  TRIES="$TRIES" \
  MUX_LATCH_TRANSPORT="$T/bin/argv -t %h sh -lc %q" \
  MUX_LATCH_AUTH=true MUX_LATCH_SLEEP="$T/bin/nosleep" \
  "$HERE/libexec/mux-latch" --max-tries 1 box proj >/dev/null 2>&1 || true
_got=$(cat "$TRIES.argv" 2>/dev/null || true)
[ "$_got" = "n=5 last=['mux go proj']" ] \
  || fail "%q must be one element AND quoted for the remote shell. Wanted
  n=5 last=['mux go proj']
got
  $_got"

# --- A NAMED HOOK THAT DOES NOT EXIST FAILS LOUDLY -------------------
# Silently carrying on means the classifier never answers, every attempt lands
# in `unknown`, and latch retries forever against a host that is perfectly fine.
# That is what a stale MUX_SHARE produced during development, with nothing on
# screen to say why.
_err=$T/hookerr
_rc=0
# BOUNDED, because the assertion is that it exits 2 BEFORE doing anything. If
# the guard is ever removed, latch falls through into the retry loop, and with
# the defaults that is forever with real sleeps, which hangs the runner
# instead of failing it. A test whose failure mode is a hang teaches nothing.
printf '0\n' >"$SCRIPT"
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  SCRIPT="$SCRIPT" TRIES="$TRIES" \
  MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
  MUX_LATCH_CLASSIFY=no-such-hook-anywhere \
  MUX_LATCH_SLEEP="$T/bin/nosleep" \
  "$HERE/libexec/mux-latch" \
    --max-tries 2 box proj >/dev/null 2>"$_err" || _rc=$?
[ "$_rc" = 2 ] \
  || fail "a named hook that does not resolve is a config error (exit 2),
got $_rc"
grep -q 'no-such-hook-anywhere' "$_err" \
  || fail "the failure must name the hook it could not find, got:
$(cat "$_err")"
# An EMPTY seam is the opposite and must stay silent: nobody asked for a hook.
printf '0\n' >"$SCRIPT"
_rc=$(MUX_LATCH_PROBE= latch box proj)
[ "$_rc" = 0 ] \
  || fail "an unset seam is not a missing hook and must not fail, got $_rc"

# --- THE SHIPPED HOOKS ARE FOUND BY BARE NAME ------------------------
# The library only works if a name resolves, and the overlay must win over the
# shipped set the same way layouts and themes do.
mkdir -p "$T/conf/latch"
cat >"$T/conf/latch/ssh-classify" <<'EOF'
#!/bin/sh
printf 'gone'
EOF
chmod +x "$T/conf/latch/ssh-classify"
printf '255 whatever\n' >"$SCRIPT"
_rc=$(latch box proj)
case "$(seq_of)" in
  *gone*) ;;
  *) fail "an overlay hook must win over the shipped one of the same name:
[$(seq_of)]" ;;
esac
rm -rf "$T/conf/latch"

# --- THE TERMINAL IS PUT BACK FIRST, BEFORE ANYTHING IS REPORTED -----
# tmux dying with ssh never sends its teardown, so the terminal is left in
# tmux's mode: cursor hidden, mouse reporting on, alternate screen up.
#
# ORDER IS THE ASSERTION, not merely that it happens. The human is sitting in
# front of a wedged terminal right now, and latch's own messages go to that same
# terminal: printing "probing, retrying in 8s" into a hidden-cursor alternate
# screen is how a reconnect looks like a hang. Repairing after the report, or
# after the backoff, would be most of the bug still present.
ORDER=$T/order; export ORDER
cat >"$T/bin/restore" <<'EOF'
#!/bin/sh
printf 'restore\n' >>"$ORDER"
EOF
cat >"$T/bin/orderstatus" <<'EOF'
#!/bin/sh
printf 'report:%s\n' "$1" >>"$ORDER"
EOF
chmod +x "$T/bin/restore" "$T/bin/orderstatus"

_drop='255 ssh: connect to host box port 22: Connection timed out'
printf '%s\n0\n' "$_drop" >"$SCRIPT"
: >"$ORDER"; : >"$TRIES"
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  ORDER="$ORDER" SCRIPT="$SCRIPT" TRIES="$TRIES" \
  MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
  MUX_LATCH_AUTH=true \
  MUX_LATCH_RESTORE="$T/bin/restore" \
  MUX_LATCH_STATUS="$T/bin/orderstatus" \
  MUX_LATCH_SLEEP="$T/bin/nosleep" \
  MUX_LATCH_BACKOFF=1 \
  "$HERE/libexec/mux-latch" --max-tries 3 box proj >/dev/null 2>&1 || true

# The first thing after a drop must be the repair, and the report after it.
_seq=$(tr '\n' ' ' <"$ORDER")
case "$_seq" in
  "report:attaching restore "*) ;;
  *) fail "the terminal repair must come FIRST after the transport returns, and
before any report. Sequence was: [$_seq]" ;;
esac
# ... and specifically before the state report that follows the drop.
_first_state=$(grep -n 'report:probing' "$ORDER" | head -1 | cut -d: -f1)
_first_rest=$(grep -n 'restore' "$ORDER" | head -1 | cut -d: -f1)
[ -n "$_first_rest" ] || fail "the restore seam was never called"
[ -n "$_first_state" ] \
  && [ "$_first_rest" -lt "$_first_state" ] \
  || fail "the repair ran AFTER the drop was reported. The message goes to
the same wedged terminal, so this is the ordering that decides whether the
human can read it. Sequence: [$_seq]"

# It runs on a CLEAN end too. A tidy quit usually tears down properly, but
# `usually` is not a thing to depend on, and the repair is idempotent.
printf '0\n' >"$SCRIPT"
: >"$ORDER"
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  ORDER="$ORDER" SCRIPT="$SCRIPT" TRIES="$TRIES" \
  MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
  MUX_LATCH_AUTH=true \
  MUX_LATCH_RESTORE="$T/bin/restore" \
  MUX_LATCH_SLEEP="$T/bin/nosleep" \
  "$HERE/libexec/mux-latch" --max-tries 1 box proj >/dev/null 2>&1 || true
grep -q restore "$ORDER" \
  || fail "the terminal repair was skipped on a clean end. A quit through a
dying connection leaves the same wreckage, and the repair is idempotent."

# --- NO SESSION NAMED MEANS `mux resume`, NOT A GUESSED NAME ---------
# `mux latch northgate` used to send `mux go northgate`, using the HOSTNAME as
# a session name. It succeeds, hands you a session that is not yours, and on
# retry asks attach-only for a name that never existed and reports `gone`. A
# wrong answer wearing the shape of a right one, and the reason this asserts the
# exact command rather than just "it attached".
#
# resume is correct BECAUSE of how it creates: it rebuilds what that box
# actually had, which is the rebooted-host case handled properly.
cat >"$T/bin/echocmd" <<'EOF'
#!/bin/sh
for _a in "$@"; do :; done
printf '%s\n' "$_a" >>"$CMDS"
exit 0
EOF
chmod +x "$T/bin/echocmd"
CMDS=$T/cmds; export CMDS

sent() {   # <target> [session] -> the remote command latch composed
  : >"$CMDS"
  env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
    CMDS="$CMDS" \
    MUX_LATCH_TRANSPORT="$T/bin/echocmd %h sh -lc %c" \
    MUX_LATCH_AUTH=true MUX_LATCH_SLEEP="$T/bin/nosleep" \
    "$HERE/libexec/mux-latch" --max-tries 1 "$@" >/dev/null 2>&1 || true
  head -1 "$CMDS"
}

[ "$(sent box)" = 'mux resume' ] \
  || fail "with no session named, latch must send 'mux resume', got
[$(sent box)]. Sending a go at the HOSTNAME attaches a session that is not
yours and looks like it worked."
[ "$(sent box:)" = 'mux resume' ] \
  || fail "a trailing colon is a host with no port, as it always was, got
[$(sent box:)]"
[ "$(sent box proj)" = 'mux go proj' ] \
  || fail "a named session must be a plain go, got [$(sent box proj)]"

# --- THE GRAMMAR IS TWO `primary[:qualifier]` ARGUMENTS (0.84) --------------
# `HOST[:PORT] [[PARTITION:]SESSION]`. The colon in the TARGET is the port now,
# and the partition moved to a colon in the second argument. That is the second
# breaking change to this grammar in two releases, and the last one intended:
# before it a nonstandard port could only live in the transport template or in
# ssh_config, so a PER-HOST port was inexpressible, and ET's probe had to be
# told the port separately.
#
# A BARE SECOND ARGUMENT IS A SESSION, deliberately and not as a toss-up. The
# other reading would silently change what `mux latch box api` has always meant
# and would resurrect a bug this file already shipped once, where a session
# sharing a partition's name resumed the wrong set while looking like success.
#
# THE COMPOSED COMMAND IS THE ASSERTION, not "it attached". Every form attaches
# successfully against a stub, and latch has shipped a default that attached to
# the wrong thing and looked like it worked, which is exactly what a
# did-it-attach assertion cannot see.
# A DOUBLED COLON NAMES THE PARTITION, because one colon is spent on tmux's own
# `session:window` spelling. Both characters were chosen by measurement: they
# are the only two tmux refuses to store in a session name, so each is
# structural: `::` cannot arise from a name at all, since a session name may
# not hold even one colon on any tmux this fleet meets.
[ "$(sent box work::)" = 'mux resume work::' ] \
  || fail "a trailing double colon in the SECOND argument names a partition
and no session, sent as the address 'mux resume work::':
got [$(sent box work::)]"
[ "$(sent box work::api)" = 'mux resume work::api' ] \
  || fail "a partition AND a session is one ADDRESS, so it crosses the wire as
one too: got [$(sent box work::api)]"
# NOT also asserted separately is "it did not use `go`": the exact-equality
# above already excludes every other command, and a second guard for one
# condition is a pair neither of whose mutations can be killed.

# --- A COLON IN THE SECOND ARGUMENT IS REFUSED -----------------------------
# ANY colon, not merely a non-empty window, and the wider test is the whole
# point. latch attaches a SESSION so a colon can only name a window, and more
# importantly this is what stops the OLD spelling changing meaning in silence:
# `work:api` named a partition until now and parses as session `work` window
# `api`, while `work:` named a partition and parses as session `work` with an
# EMPTY window. The first version of the guard tested the window FIELD and
# waved `work:` straight through to `mux go work`, which this assertion caught
# by looking at the composed command rather than at whether it attached.
for _old in 'work:' 'work:api'; do
  _crc=0
  env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
    MUX_LATCH_TRANSPORT="$T/bin/echocmd %h sh -lc %c" MUX_LATCH_AUTH=true \
    "$HERE/libexec/mux-latch" --max-tries 1 box "$_old" \
    >"$T/colout" 2>&1 || _crc=$?
  [ "$_crc" = 2 ] || fail "[$_old] must exit 2 rather than latching somewhere
plausible, got $_crc: [$(head -2 "$T/colout")]"
  grep -q "mux latch box ${_old%%:*}::${_old#*:}" "$T/colout" \
    || fail "[$_old] was refused without PRESCRIBING the doubled form, so
someone with muscle memory gets a bare error: [$(head -4 "$T/colout")]"
done

# --- THE OLD SPELLING IS REFUSED, NOT REINTERPRETED ------------------------
# `box:work` meant partition `work` until 0.84. Under the new grammar its tail
# is not a port, and the dangerous outcome would be dialling a host called `box`
# on a port called `work`, or worse, silently dropping it. It exits 2 and says
# where the partition went, which is the only version of this that helps someone
# with muscle memory.
_orc=0
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  MUX_LATCH_TRANSPORT="$T/bin/echocmd %h sh -lc %c" MUX_LATCH_AUTH=true \
  "$HERE/libexec/mux-latch" --max-tries 1 box:work \
  >"$T/oldout" 2>&1 || _orc=$?
[ "$_orc" = 2 ] || fail "the pre-0.84 target form must exit 2, got $_orc"
grep -q 'a partition is the SECOND argument' "$T/oldout" \
  || fail "the refusal does not say where partitions went, so someone with
muscle memory gets a bare error: [$(head -2 "$T/oldout")]"
grep -q 'mux latch box work::' "$T/oldout" \
  || fail "the refusal does not PRESCRIBE the new form. A tool that reports a
gap without saying how to close it invites two different fixes:
[$(head -3 "$T/oldout")]"

# --- THE PORT REACHES THE TRANSPORT, AND ITS DEFAULT COMES FROM THE TEMPLATE -
# mux must not know that 22 is ssh's default and 2022 is ET's, or it would know
# what a transport is. So `%p:22` reads as "the port, or 22", and the knowledge
# stays in the line that already holds every other transport-specific fact.
argv() {   # <template> <target> [session] -> the argv the transport got
  : >"$CMDS"
  _tpl=$1; shift
  env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
    CMDS="$CMDS" MUX_LATCH_TRANSPORT="$_tpl" MUX_LATCH_AUTH=true \
    MUX_LATCH_SLEEP="$T/bin/nosleep" \
    "$HERE/libexec/mux-latch" --max-tries 1 "$@" >/dev/null 2>&1 || true
  head -1 "$CMDS"
}
cat >"$T/bin/echoargv" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$CMDS"
exit 0
EOF
chmod +x "$T/bin/echoargv"
# conventions: allow -- every `--` below is ssh's OWN end-of-options
# separator inside an EXPECTED argv. The message quotes the wanted value
# verbatim so it can be compared to reality; rewording it would make the
# message stop matching the string the assertion actually tests.
_got=$(argv "$T/bin/echoargv -p %p:22 %h -- %c" box api)
[ "$_got" = '-p 22 box -- mux go api' ] \
  || fail "with no port in the target, %p:22 must fall back to the template's
default. Wanted [-p 22 box -- mux go api], got [$_got]"
_got=$(argv "$T/bin/echoargv -p %p:22 %h -- %c" box:2222 api)
[ "$_got" = '-p 2222 box -- mux go api' ] \
  || fail "a port in the target must reach the transport. Wanted
[-p 2222 box -- mux go api], got [$_got]"

# AN IPv6 LITERAL IS NOT SPLIT, and this is the case a naive `${t##*:}` gets
# wrong in the direction that dials a host which does not exist while looking
# like it worked. Brackets are the one unambiguous way to write IPv6 with a
# port.
# conventions: allow -- every `--` below is ssh's OWN end-of-options
# separator inside an EXPECTED argv. The message quotes the wanted value
# verbatim so it can be compared to reality; rewording it would make the
# message stop matching the string the assertion actually tests.
_got=$(argv "$T/bin/echoargv -p %p:22 %h -- %c" 'fe80::1' api)
[ "$_got" = '-p 22 fe80::1 -- mux go api' ] \
  || fail "an IPv6 literal must be left whole. Wanted
[-p 22 fe80::1 -- mux go api], got [$_got]"
_got=$(argv "$T/bin/echoargv -p %p:22 %h -- %c" '[::1]:2222' api)
[ "$_got" = '-p 2222 ::1 -- mux go api' ] \
  || fail "a BRACKETED IPv6 target must split into host and port. Wanted
[-p 2222 ::1 -- mux go api], got [$_got]"

# A TEMPLATE WITH NO %p SIMPLY NEVER SEES ONE, so every pre-0.84 transport line
# keeps working unchanged.
_got=$(argv "$T/bin/echoargv %h -- %c" box:2222 api)
[ "$_got" = 'box -- mux go api' ] \
  || fail "a template with no %p must be unaffected by a port in the target,
got [$_got]"

# --- too many arguments is a usage error ----------------------------------
# The grammar is HOST[:PARTITION] and at most one SESSION. A third word is a
# typo, and silently ignoring it is how `mux latch box work api` would resume
# the wrong thing while looking like it understood.
_rc=0
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  MUX_LATCH_SLEEP="$T/bin/nosleep" \
  "$HERE/libexec/mux-latch" --max-tries 1 box a b >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "three arguments must be a usage error, got $_rc"

# --- ATTACH-ONLY IS NEGOTIATED, NOT ASSUMED --------------------------
# The first attempt may CREATE (you asked to latch onto something). Every
# attempt after it must ask for --attach-only, so a rebooted host is reported
# rather than silently replaced by an empty session.
#
# But only if the far side HAS it. A remote too old answers exit 2 with a usage
# block, so using the flag blind would make latch work perfectly until the first
# drop and then break: the exact discover-by-failure the capability handshake
# exists to end. Verified live against northwood on 0.30, which declares
# `attach-only no` and must therefore keep getting the creating form.
cat >"$T/bin/negotiate" <<'EOF'
#!/bin/sh
# Records every remote command, and answers `capabilities` per CAPRC/CAPOUT.
for _a in "$@"; do :; done
printf '%s
' "$_a" >>"$CMDLOG"
case "$_a" in
*capabilities*)
  [ -n "${CAPOUT:-}" ] && printf '%s
' "$CAPOUT"
  exit "${CAPRC:-0}" ;;
esac
# Drop retryably for the first $DROPS attaches (default 1), so the attempt
# AFTER a retry is the one under test.
printf 'x\n' >>"$ONCE"
if [ "$(grep -c . "$ONCE")" -le "${DROPS:-1}" ]; then
  echo 'ssh: connect to host box port 22: Connection timed out' >&2
  exit 255
fi
exit 0
EOF
chmod +x "$T/bin/negotiate"
CMDLOG=$T/cmdlog; ONCE=$T/once; export CMDLOG ONCE

neg() {   # CAPRC CAPOUT -> the command used on the SECOND attempt
  : >"$CMDLOG"; rm -f "$ONCE"
  env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
    CMDLOG="$CMDLOG" ONCE="$ONCE" CAPRC="$1" CAPOUT="$2" \
    MUX_LATCH_TRANSPORT="$T/bin/negotiate %h sh -lc %c" \
    MUX_LATCH_AUTH=true \
    MUX_LATCH_SLEEP="$T/bin/nosleep" \
    MUX_LATCH_BACKOFF=1 \
    "$HERE/libexec/mux-latch" --max-tries 3 box proj >/dev/null 2>&1 || true
  grep -v capabilities "$CMDLOG" | tail -1
}

# A remote that DECLARES it: the retry must use the flag.
_got=$(neg 0 'mux 0.31
attach-only 1')
[ "$_got" = 'mux go --attach-only proj' ] \
  || fail "a remote declaring attach-only must be asked for it on retry.
Wanted [mux go --attach-only proj], got [$_got]"

# A remote that declares it ABSENT: the flag must NOT be used.
_got=$(neg 0 'mux 0.30
attach-only no')
[ "$_got" = 'mux go proj' ] \
  || fail "a remote declaring 'attach-only no' must keep the creating form.
Wanted [mux go proj], got [$_got]"

# A remote too OLD to know the verb (exit 2 + usage): same, and no failure.
_got=$(neg 2 'mux: unknown verb: capabilities')
[ "$_got" = 'mux go proj' ] \
  || fail "a remote too old for 'mux capabilities' must degrade to the
creating form, not break. Wanted [mux go proj], got [$_got]"

# AND THE FIRST ATTEMPT IS ALWAYS THE CREATING FORM, whatever the remote can
# do. You asked to latch onto something; refusing to build it on the first try
# would make latch useless for starting work.
: >"$CMDLOG"; rm -f "$ONCE"
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  CMDLOG="$CMDLOG" ONCE="$ONCE" CAPRC=0 CAPOUT='attach-only 1' \
  MUX_LATCH_TRANSPORT="$T/bin/negotiate %h sh -lc %c" \
  MUX_LATCH_AUTH=true MUX_LATCH_SLEEP="$T/bin/nosleep" \
  MUX_LATCH_BACKOFF=1 \
  "$HERE/libexec/mux-latch" --max-tries 1 box proj >/dev/null 2>&1 || true
_first=$(grep -v capabilities "$CMDLOG" | head -1)
[ "$_first" = 'mux go proj' ] \
  || fail "the FIRST attempt must create even when the remote supports
attach-only. Wanted [mux go proj], got [$_first]"

# A TRANSPORT FAILURE IS NOT A CAPABILITY VERDICT. If the query itself cannot
# get through, the remote's version is still unknown, and caching `no` would
# record a network outage as a permanent answer for the life of the run.
: >"$CMDLOG"; rm -f "$ONCE"
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  CMDLOG="$CMDLOG" ONCE="$ONCE" CAPRC=255 CAPOUT= DROPS=3 \
  MUX_LATCH_TRANSPORT="$T/bin/negotiate %h sh -lc %c" \
  MUX_LATCH_AUTH=true MUX_LATCH_SLEEP="$T/bin/nosleep" \
  MUX_LATCH_BACKOFF=1 \
  "$HERE/libexec/mux-latch" --max-tries 4 box proj >/dev/null 2>&1 || true
[ "$(grep -c capabilities "$CMDLOG")" -ge 2 ] \
  || fail "an unreachable capability query must leave the question OPEN and
ask again, not cache 'no' from a network failure. It asked
$(grep -c capabilities "$CMDLOG") time(s)."

# ... and once it HAS an answer it is not asked again. "Negotiated once" has to
# be true, not just claimed: `_cmd=$(_remote_cmd)` ran the composer in a
# SUBSHELL, so the cache it set was discarded every retry and latch re-queried
# the remote each time while the man page said otherwise. Nothing observable
# broke, which is why only a count catches it.
: >"$CMDLOG"; rm -f "$ONCE"
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  CMDLOG="$CMDLOG" ONCE="$ONCE" CAPRC=0 CAPOUT='attach-only 1' DROPS=3 \
  MUX_LATCH_TRANSPORT="$T/bin/negotiate %h sh -lc %c" \
  MUX_LATCH_AUTH=true MUX_LATCH_SLEEP="$T/bin/nosleep" \
  MUX_LATCH_BACKOFF=1 \
  "$HERE/libexec/mux-latch" --max-tries 4 box proj >/dev/null 2>&1 || true
[ "$(grep -c capabilities "$CMDLOG")" = 1 ] \
  || fail "an ANSWERED capability query must be cached for the run, and it
was asked $(grep -c capabilities "$CMDLOG") times across $(grep -vc \
capabilities "$CMDLOG") attempts"

# --- SINGLE FLIGHT: a second latch for the same target refuses -------
# N loops against one target is N credential prompts and N reconnect races.
mkdir -p "$T/run/mux-latch"
printf '%s\n' "$$" >"$T/run/mux-latch/box_proj.lock"
printf '0\n' >"$SCRIPT"
_rc=$(latch box proj)
[ "$_rc" = 1 ] || fail "a concurrent latch should refuse, got $_rc"
[ "$(n_tries)" = 0 ] || fail "a concurrent latch still attempted"
# A STALE lock from a dead pid must not wedge it forever.
printf '999999\n' >"$T/run/mux-latch/box_proj.lock"
printf '0\n' >"$SCRIPT"
_rc=$(latch box proj)
[ "$_rc" = 0 ] || fail "a stale lock from a dead pid blocked latch, got $_rc"

# --- the lock is also the LIVE REGISTRY of what this box is latched to -----
# Second job for a file that already did it perfectly: written at start, removed
# by the trap on every exit path, and carrying a pid so a killed run is
# detectable. The tray indicator reads this directory to decide which hosts to
# watch, so the format is a contract now, not an implementation detail.
#
# THE TARGET IS IN THE FILE BECAUSE THE FILENAME CANNOT HOLD IT. The name is
# sanitised through `tr -c`, so a host and partition collapse into one name and
# reader can tell that from a host genuinely called `northwood_work`. A tray
# item polling the wrong hostname would draw `unknown` forever with nothing
# on screen to say why.
MAXT=1 _rc=$(latch hostwith 'part::')
_lk=$T/run/mux-latch/hostwith_part.lock
[ ! -e "$_lk" ] || fail "the lock outlived the run: the trap must remove it on
every exit path, or a finished latch leaves a phantom host in the tray"

# Written WHILE running, and readable. A transport that blocks lets the file be
# inspected mid-flight, which is the state the indicator actually sees.
cat >"$T/bin/slowtransport" <<EOF
#!/bin/sh
cat 2>/dev/null "$T/run/mux-latch/hostwith_part_sess.lock" \
  >"$T/seen.lock" || true
exit 0
EOF
chmod +x "$T/bin/slowtransport"
MAXT=1 env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  T_AUTH="$T_AUTH" T_PROBE="$T_PROBE" STATES="$STATES" TRIES="$TRIES" \
  AUTHLOG="$AUTHLOG" SCRIPT="$SCRIPT" \
  MUX_LATCH_TRANSPORT="$T/bin/slowtransport %h %s" \
  MUX_LATCH_AUTH="$T/bin/auth" MUX_LATCH_PROBE="$T/bin/probe" \
  MUX_LATCH_STATUS="$T/bin/status" MUX_LATCH_SLEEP="$T/bin/nosleep" \
  MUX_LATCH_BACKOFF=1 \
  "$HERE/libexec/mux-latch" \
    --max-tries 1 hostwith 'part::sess' >/dev/null 2>&1 || :
# THE PATH IT READ IS THE ASSERTION, and it carries the SESSION:
# `hostwith_part_sess`, not `hostwith_part`. The session left the target string
# in 0.56, so a lock keyed on the target alone would make two latches to one
# box collide: `box api` and `box web` were distinct targets a release ago,
# and the second would now refuse as a duplicate of the first. Checked here
# rather than after the run, because the trap removes the file on the way out.
[ -s "$T/seen.lock" ] || fail "no lock existed at hostwith_part_sess.lock while
latch was running: either no lock is written, or the key dropped the SESSION,
which makes two latches to one host:partition collide"
_pid=$(sed -n 1p "$T/seen.lock")
_tgt=$(sed -n 2p "$T/seen.lock")
case $_pid in
  ''|*[!0-9]*) fail "line 1 of the lock must be the pid, got [$_pid]" ;;
esac
# SINCE 0.84 LINE 2 IS PURELY THE ADDRESS, `host[:port]`, because that is what a
# reader needs in order to REACH the box: the partition moved to the second
# argument and the tray discovers partitions for itself with
# `mux agent-summary --all`. The filename is still sanitised
# (hostwith_part_sess), so the file remains the only place an address can be
# recovered intact.
[ "$_tgt" = 'hostwith' ] \
  || fail "line 2 must be the target VERBATIM, got [$_tgt]. The filename is
sanitised, so the file is the only place a reader can recover which host to
poll."
# THE SESSION IS LINE 3, NOT APPENDED TO LINE 2, and that is what keeps every
# existing reader correct: the indicator asks line 2 for the host and the
# partition, so folding a space-separated session into it would hand that parse
# a partition of `part sess`.
[ "$(sed -n 3p "$T/seen.lock")" = sess ] \
  || fail "line 3 must be the session, got [$(sed -n 3p "$T/seen.lock")]"
# LINE 4 IS THE PARTITION, which a tray click needs to pick the latch (and
# so the terminal) for the (host, partition) item that was clicked.
[ "$(sed -n 4p "$T/seen.lock")" = part ] \
  || fail "line 4 must be the partition, got [$(sed -n 4p "$T/seen.lock")]"

# --- single flight still holds with two lines ------------------------------
# THE TRAP THIS GUARDS: reading the pid with `$(cat)` folds both lines into one
# string, and the numeric test then rejects a perfectly live pid because a
# newline is not a digit. Single-flight would stop holding SILENTLY: a flap
# would again mean N loops and N credential prompts against one target, which is
# the storm the lock exists to prevent. `read -r` takes the first line only.
mkdir -p "$T/run/mux-latch"
_held=$T/run/mux-latch/heldhost.lock
printf '%s\n%s\n' "$$" 'heldhost' >"$_held"   # $$ is live: this test itself
_rc=$(MAXT=1 latch heldhost)
# THE LOCK FILE IS THE EVIDENCE, NOT THE EXIT CODE, and that order is the point.
# Mutating `read` back to `cat` leaves the exit code at 1 ANYWAY: the intruding
# run fails for its own unrelated reason and returns 1 by coincidence, so an
# exit-code assertion passes while single flight is completely broken. What
# actually happens is worse than "it did not refuse": the intruder runs, and its
# own EXIT trap then deletes the HOLDER's lock, so the surviving latch is left
# unprotected and its host silently vanishes from the tray registry.
[ -s "$_held" ] || fail "a second latch to a held target ran anyway, and its
trap deleted the HOLDER's lock. Single flight is not holding: a flap now means
N loops and N credential prompts against one target, and the tray loses the
host. (The pid must be read with \`read\`, not \`cat\`.)"
[ "$_rc" = 1 ] || fail "a second latch to a held target must refuse with 1,
got $_rc"
rm -f "$_held"

# --- options are OPTIONS, not hostnames -----------------------------------
# `mux latch --help` used to take `--help` as the HOSTNAME: it tried to ssh
# there, wrote a lock called `--help.lock`, and retried on a backoff. Found by
# seeing exactly that file sitting in a live runtime directory.
#
# `-V` WAS THE WORSE ONE, and shows why this is not a cosmetic fix: `ssh -V`
# SUCCEEDS, so the transport exited cleanly, which latch reads as the human
# having detached, so it reported SUCCESS and exit 0 for a session that never
# existed. Not an error; something plausible.
_rc=0
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  "$HERE/libexec/mux-latch" --help >"$T/help.out" 2>&1 || _rc=$?
[ "$_rc" = 0 ] || fail "--help must exit 0, got $_rc"
grep -q 'usage' "$T/help.out" || fail "--help printed no usage:
$(cat "$T/help.out")"
[ ! -e "$T/run/mux-latch/--help.lock" ] \
  || fail "--help was treated as a target: it took a LOCK"

for _opt in -V --version --bogus; do
  _rc=0
  env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
    "$HERE/libexec/mux-latch" "$_opt" >"$T/opt.out" 2>&1 || _rc=$?
  [ "$_rc" = 2 ] || fail "$_opt must be an unknown option (exit 2), got
$_rc. Exit 0 here is the dangerous one: it reports a session that never was."
  grep -q 'unknown option' "$T/opt.out" \
    || fail "$_opt did not say it was an unknown option"
done

# --- --max-tries is a TESTING flag, and it validates its argument ----------
# It replaced MUX_LATCH_MAX_TRIES, which is gone: latch never gives up on a
# retryable state, so a cap is a thing a test passes and not a thing a machine
# is configured with. The suite still needs it, because a test for a bound that
# stops working HANGS the runner rather than failing it.
#
# A BARE FLAG IS GUARDED rather than left to `shift 2`, which would be a shell
# error that ALSO exits 2: the right code for the wrong reason, and one no
# mutation of the real guard could be told apart from. Asserted on the message
# for exactly that reason.
_rc=0
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  "$HERE/libexec/mux-latch" --max-tries >"$T/mt.out" 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "a bare --max-tries must exit 2, got $_rc"
grep -q 'needs a count' "$T/mt.out" \
  || fail "a bare --max-tries exited 2 without saying why, which is what a
shell error from a bare \`shift 2\` would also have done:
$(cat "$T/mt.out")"

# AND A NON-NUMBER IS REFUSED HERE, not left to surface as a shell error deep
# inside the retry loop, which exits 2 from a place that says nothing about the
# argument that caused it.
_rc=0
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  "$HERE/libexec/mux-latch" --max-tries nine >"$T/mt.out" 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "--max-tries nine must exit 2, got $_rc"
grep -q 'wants a number' "$T/mt.out" \
  || fail "a non-numeric count was not refused with a reason:
$(cat "$T/mt.out")"
[ ! -e "$T/run/mux-latch/--max-tries.lock" ] \
  || fail "--max-tries was treated as a target: it took a LOCK"

# --- the rung is a CONFIG key, not just an env var ------------------------
# It is the one bound that is a POLICY rather than a mechanism: it says how
# hard this machine should try to get an attachment back, which is a per-box
# answer you set once. So it goes through the same `_seam` precedence as the
# five hook seams (environment wins, then $MUX_DIR/config, then the default)
# rather than being env-only like BACKOFF and PROGRESS.
#
# OBSERVED THROUGH THE REPORTED DELAY, which is the only thing a caller can
# see: with a rung of 1 the delay doubles every attempt, so 1s becomes 2s.
_rung_run() {           # <env rung, or empty> -> stderr of a 3-drop run
  : >"$SCRIPT"
  _i=0; while [ "$_i" -lt 6 ]; do _i=$((_i + 1))
    printf '%s\n' "$_drop" >>"$SCRIPT"
  done
  env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
    T_AUTH="$T_AUTH" T_PROBE="$T_PROBE" STATES="$STATES" \
    TRIES="$TRIES" AUTHLOG="$AUTHLOG" SCRIPT="$SCRIPT" \
    MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
    MUX_LATCH_AUTH="$T/bin/auth" MUX_LATCH_PROBE="$T/bin/probe" \
    MUX_LATCH_SLEEP="$T/bin/nosleep" MUX_LATCH_BACKOFF=1 \
    MUX_LATCH_BACKOFF_RUNG="$1" MUX_LATCH_PROGRESS=9999 \
    "$HERE/libexec/mux-latch" --max-tries 3 box >/dev/null 2>"$T/ro" || true
  cat "$T/ro"
}

cp "$T/conf/config" "$T/conf/config.keep" 2>/dev/null \
  || : >"$T/conf/config.keep"
printf 'latch-backoff-rung 1\n' >>"$T/conf/config"
_o=$(_rung_run '')
case $_o in
  *'retrying in 2s'*) ;;
  *) fail "a rung of 1 in \$MUX_DIR/config was not read, so the delay never
doubled across 3 attempts: this bound is settable once per box or it is not
a policy at all:
$_o" ;;
esac

# AND THE ENVIRONMENT WINS OVER IT, which is the precedence every other latch
# seam follows. Without this the config would be authoritative and a test (or
# a one-off run) could not override it.
_o=$(_rung_run 5)
case $_o in
  *'retrying in 2s'*) fail "the environment did not win over the config key: a
rung of 5 was asked for and the delay doubled within 3 attempts anyway:
$_o" ;;
esac
case $_o in
  *'retrying in 1s'*) ;;
  *) fail "no retry was reported at all, so the case above asserts nothing:
$_o" ;;
esac
mv -f "$T/conf/config.keep" "$T/conf/config"

# --- mux clears the litter mux makes --------------------------------------
# NOTHING reaped a stale lock before this. The trap covers every exit path the
# process controls, but a SIGKILL, a reboot mid-latch or an OOM kill leaves the
# file, and the reclaim only overwrites the lock for the target being latched
# RIGHT NOW, so a lock for a host you never latch to again simply stays. That
# is how a `--help.lock` from the bug above was still present weeks later.
#
# It matters more than tidiness: the tray indicator reads this directory to
# decide which hosts to watch, so an unreaped lock is a phantom host.
mkdir -p "$T/run/mux-latch"
printf '%s\n%s\n' 2147483646 deadhost >"$T/run/mux-latch/deadhost.lock"
printf '%s\n%s\n' "$$" livehost >"$T/run/mux-latch/livehost.lock"
printf 'garbage\n' >"$T/run/mux-latch/junk.lock"
: >"$T/run/mux-latch/notalock.txt"
MAXT=1 _rc=$(latch sweeper)

# THE LIVE ONE SURVIVING IS THE LOAD-BEARING ASSERTION: a prune that deletes
# everything passes any count-based check, and deleting a live lock would break
# single flight for the run that holds it. $$ is this test itself, so it is
# genuinely alive.
[ -f "$T/run/mux-latch/livehost.lock" ] \
  || fail "the sweep deleted a LIVE latch's lock. Single flight is now
broken for that run, and its host vanishes from the tray registry."
[ ! -e "$T/run/mux-latch/deadhost.lock" ] \
  || fail "a lock whose pid is gone was not reaped"
[ ! -e "$T/run/mux-latch/junk.lock" ] \
  || fail "an unreadable lock was not reaped (it can never be a live latch)"
# NOTHING BUT LOCKS, the same restraint the palette-stamp sweep keeps: this
# directory is not ours alone to empty.
[ -f "$T/run/mux-latch/notalock.txt" ] \
  || fail "the sweep deleted a file that is not a lock"
rm -f "$T/run/mux-latch"/*.lock "$T/run/mux-latch/notalock.txt"

# --- the transport's text cannot corrupt the line -------------------------
# `ssh -t` allocates a pty, so the far side's stderr comes back CRLF-terminated
# and the captured line carries a trailing CARRIAGE RETURN. Embedded mid-message
# it sends the cursor to column 0 and the rest of the sentence overwrites the
# start of it:
#
# conventions: allow -- mux latch's own output, quoted verbatim
#   probing -- Connection closed by 10.0.0.64 port 22^M, retrying in 60s
#
# which renders as a corrupt terminal, and is what "the text garbles and writes
# on top of itself" turned out to be. NOT hypothetical: found in a real incident
# (the far side rebooting, 2026-09-24) sitting in 17 lines of the live log,
# where it is equally wrong: a log is not a terminal and a control character
# in one is just damage.
#
# ASSERTED ON LATCH'S OWN STDERR, which is the stream that reaches the terminal,
# and ON THE BYTES, because this is invisible in rendered output: a CR does not
# print, it MOVES THE CURSOR, so anything comparing visible text sees nothing
# wrong.
saymsg() {   # <script line...> [MAXT] -> latch's stderr
  printf '%s\n' "$1" >"$SCRIPT"
  env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
    T_AUTH="$T_AUTH" T_PROBE="$T_PROBE" STATES="$STATES" \
    TRIES="$TRIES" AUTHLOG="$AUTHLOG" SCRIPT="$SCRIPT" \
    MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
    MUX_LATCH_AUTH="$T/bin/auth" MUX_LATCH_PROBE="$T/bin/probe" \
    MUX_LATCH_STATUS="$T/bin/status" MUX_LATCH_SLEEP="$T/bin/nosleep" \
    MUX_LATCH_BACKOFF=1 \
    "$HERE/libexec/mux-latch" --max-tries 1 box >/dev/null 2>"$T/say.err" || :
  cat "$T/say.err"
}

_e=$(saymsg "1 boom$(printf '\r')")   # a CRLF-terminated line
case $_e in
  *"$(printf '\r')"*) fail "a carriage return from the transport reached a
message. It moves the cursor to column 0, so whatever follows overwrites the
line, and it lands in the log as damage too." ;;
esac
case $_e in
  *boom*) ;;
  *) fail "the transport's message was lost; only CONTROL characters should be
stripped, not the text: $_e" ;;
esac

# Every non-printable, not just CR. A transport is an arbitrary command and its
# stderr is arbitrary bytes; an escape sequence reaching the terminal could do
# considerably more than move a cursor.
_e=$(saymsg "1 esc$(printf '\033')[31mRED$(printf '\007')")
case $_e in
  *"$(printf '\033')"* | *"$(printf '\007')"*)
    fail "an escape or a bell from the transport reached a message" ;;
esac

# --- the countdown is for a HUMAN, and stays off a pipe -------------------
# Everything the animation writes is cursor control. On a pipe, in a log, or in
# this test it must emit NOTHING, or every consumer that is not a terminal gets
# a screenful of escape sequences.
#
# EXIT 255, NOT 1, AND A BACKOFF WORTH ANIMATING. An earlier version of this
# used the refused case, which EXITS without ever calling _wait, so it
# asserted "no escapes" about output that never had the chance to contain any,
# and a mutation removing the tty gate sailed straight through it. A vacuous
# assertion is worse than none: it reads as coverage. 255 classifies as
# `probing`, which is the retrying path, and a delay above 1 is what the
# animation is skipped for when it is not worth drawing.
_e=$(saymsg '255 dropped' 2 4)
case $_e in
  *"$(printf '\033')"*) fail "the wait animation drew escape sequences into a
NON-tty. It is gated on [ -t 2 ] precisely so a pipe stays clean, and a log or
a pipe would otherwise fill with cursor control." ;;
esac
case $_e in
  *'retrying in'*) ;;
  *) fail "the retry path was not reached, so this proves nothing: $_e" ;;
esac

# --- the ANIMATION itself, which needs a real tty -----------------------
# `_tick` was found DARK by the 2026-09-26 coverage sweep: every assertion
# above runs with stderr on a pipe, so `_TTY` is 0 and the whole spinner is
# skipped. It had already shipped a bug for exactly that reason (`'\\'` in
# single quotes is TWO backslashes in POSIX sh, so it drew `\\`), caught by a
# live run and shellcheck rather than by this file.
#
# A pty is the only way in, the same device the `help palette` test needs, and
# the suite skips where `script` is absent rather than pretending to cover it.
if command -v script >/dev/null 2>&1; then
  cat >"$T/bin/spinrun" <<EOF
#!/bin/sh
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \\
  T_AUTH="$T_AUTH" T_PROBE="$T_PROBE" STATES="$STATES" \\
  TRIES="$TRIES" AUTHLOG="$AUTHLOG" SCRIPT="$SCRIPT" \\
  MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \\
  MUX_LATCH_AUTH="$T/bin/auth" MUX_LATCH_PROBE="$T/bin/probe" \\
  MUX_LATCH_STATUS="$T/bin/status" MUX_LATCH_SLEEP="$T/bin/nosleep" \\
  MUX_LATCH_BACKOFF=4 MUX_LATCH_BLOCKED_WAIT=1 \\
  "$HERE/libexec/mux-latch" --max-tries 2 box proj
exit 0
EOF
  chmod +x "$T/bin/spinrun"
  # A four-second wait, so the loop turns four times and every glyph in
  # the cycle is drawn at least once.
  printf '%s\n%s\n' "$_drop" "$_drop" >"$SCRIPT"
  t_pty "$T/spin.raw" "$T/bin/spinrun" >/dev/null 2>&1 || true
  _sp=$(cat "$T/spin.raw" 2>/dev/null || true)

  case $_sp in
    *'retrying in'*) ;;
    *) fail "the animated wait never ran under a pty, so nothing below
proves anything: [$_sp]" ;;
  esac

  # THE BUG THAT SHIPPED. One backslash, never two. Asserted on the raw
  # bytes: a doubled backslash is visible on a terminal and invisible to
  # anything comparing rendered words.
  #
  # The disable is the POINT of the assertion, not an escape from it:
  # SC1003 fires because '\\' in single quotes is two backslashes, which
  # is precisely the byte pair being searched for. Writing it any other
  # way would stop matching the bug.
  # shellcheck disable=SC1003
  case $_sp in
    *'\\'*) fail "the spinner drew a DOUBLED backslash, which is the
SC1003 bug 0.45 shipped: '\\\\' inside single quotes is two characters" ;;
  esac

  # And every glyph of the cycle appears, which is what makes it read as
  # motion. A _tick stuck on one character animates nothing while still
  # satisfying every assertion above.
  #
  # Same reason: '\' here is ONE literal backslash, the glyph _tick draws.
  # shellcheck disable=SC1003
  for _g in '|' '/' '-' '\'; do
    case $_sp in
      *"$_g"*) ;;
      *) fail "the spinner never drew [$_g], so it is not cycling" ;;
    esac
  done
else
  printf 'skip %s: no script(1) for a pty\n' "$_name" >&2
fi

# --- settling: the far side ANSWERED and asked to be retried --------------
# mux exits 4 when it has no server for a partition yet AND a pointer its own
# `env-ready` declaration names has not arrived, rather than rebuilding every
# session into an environment that is still starting. A pane's environment is
# fixed at exec, so that absence could never be repaired afterwards.
#
# THE SHIPPED CLASSIFIER IS THE ONE UNDER TEST HERE: no overlay hook is in
# place at this point in the file, so exit 4 goes through share/latch/
# ssh-classify for real.
: >"$SCRIPT"
# The SHAPE of mux's refusal, which is what makes the quoting assertion mean
# something: several lines, with the REMEDY last and the reason above it.
_nr='4 mux: this host has no server yet, and the session environment has not'
_nr="$_nr arrived: WAYLAND_DISPLAY\nmux: rebuilding now would bake that"
_nr="$_nr absence into every pane\nmux:   mux resume --no-wait-env"
_i=0; while [ "$_i" -lt 3 ]; do _i=$((_i + 1))
  printf '%s\n' "$_nr" >>"$SCRIPT"
done
: >"$STATES"; : >"$TRIES"; : >"$AUTHLOG"
env XDG_RUNTIME_DIR="$T/run" MUX_DIR="$T/conf" MUX_SHARE="$HERE/share" \
  T_AUTH="$T_AUTH" T_PROBE="$T_PROBE" STATES="$STATES" TRIES="$TRIES" \
  AUTHLOG="$AUTHLOG" SCRIPT="$SCRIPT" \
  MUX_LATCH_TRANSPORT="$T/bin/transport %h %s" \
  MUX_LATCH_AUTH="$T/bin/auth" MUX_LATCH_PROBE="$T/bin/probe" \
  MUX_LATCH_STATUS="$T/bin/status" MUX_LATCH_SLEEP="$T/bin/nosleep" \
  MUX_LATCH_BACKOFF=1 \
  "$HERE/libexec/mux-latch" --max-tries 3 box proj >/dev/null 2>"$T/so" || true

case "$(seq_of)" in
  *settling*) ;;
  *) fail "exit 4 must classify as its own state: probing would send a human to
look at a network that is fine, and refused would stop. [$(seq_of)]" ;;
esac

# THE LOAD-BEARING ONE. If exit 4 fell through to `refused` latch would exit
# after the FIRST attempt, and the host's whole design is that the retry is
# the mechanism: each attempt is a new remote process that re-reads the
# environment.
# ATTEMPTS, via the `attaching` events, NOT `n_tries`: the lazy attach-only
# negotiation runs through the transport too, so a 3-attempt run shows 5
# invocations and counting those reads as a bug in the retry.
[ "$(n_state attaching)" = 3 ] \
  || fail "a settling host must be RETRIED, got $(n_state attaching)
attempt(s) where 3 were scripted: exit 4 is the far side asking to be tried
again, and classifying it as terminal would stop after the first"

# THE REPORT IS QUOTED, NOT ITS LAST LINE. `_errline` takes the last non-empty
# line, which is right for a tool that warns before it fails and wrong for one
# that writes a REPORT: mux's refusal ends with the override command, so the
# last line is the remedy and the names it is waiting for sit above it.
grep -q "session environment has not" "$T/so" \
  || fail "the far side's REASON was not quoted, so the human sees the remedy
without the names it is waiting for: $(cat "$T/so")"

# ... AND ONCE, not per poll. This polls on the ladder, so repeating the whole
# report every couple of seconds trains the eye to skip it.
_nq=$(grep -c "session environment has not" "$T/so" || true)
[ "$_nq" = 1 ] || fail "the report was quoted $_nq times across 3 attempts;
it should be quoted once and then counted down quietly"

pass
