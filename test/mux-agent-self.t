#!/bin/sh
# test/mux-agent-self.t - `mux agent`: self, presence and ensure.
# The shared stub and helpers are test/mux-agent-fixture_lib.
set -eu
_name=mux-agent-self
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/mux-agent-fixture_lib"
agent_roster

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


pass
