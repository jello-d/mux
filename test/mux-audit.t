#!/bin/sh
# test/mux-audit.t - mux_audit: the line goes to mux.log AND to the system
# log, through `logger` by default. The harness turns the system-log copy off
# for every other test (MUX_AUDIT=none); this one drives the DEFAULT path, a
# stub `logger` first on PATH standing in for the journal.
set -eu
_name=mux-audit
. "$(dirname "$0")/harness_lib"
. "$HERE/lib/mux-log_lib"

mkdir -p "$T/bin"
cat >"$T/bin/logger" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$LOGGED"
STUB
chmod +x "$T/bin/logger"
LOGGED=$T/logged MUX_LOG=$T/mux.log
export LOGGED MUX_LOG
: >"$LOGGED"

# Plain assignments, never `VAR=x func`: bash 3.2 keeps those afterwards.
unset MUX_AUDIT
PATH=$T/bin:$PATH
mux_audit send "an override taken"
grep -q 'send\[[0-9]*\] an override taken' "$MUX_LOG" \
  || fail "the audit line was not in mux.log: $(cat "$MUX_LOG")"
[ "$(cat "$LOGGED")" = '-t mux -p user.notice send: an override taken' ] \
  || fail "logger was not called as \`logger -t mux -p user.notice\`:
[$(cat "$LOGGED")]"

: >"$LOGGED"
# `none` IS A WORD, not a command that happens to be missing: even with one
# of that name on PATH, nothing is called.
cp "$T/bin/logger" "$T/bin/none"
MUX_AUDIT=none
mux_audit send "kept local"
[ ! -s "$LOGGED" ] || fail "MUX_AUDIT=none still called logger"
grep -q 'kept local' "$MUX_LOG" || fail "MUX_AUDIT=none dropped mux.log too"

# A MISSING command costs the copy, never the caller.
MUX_AUDIT=$T/no-such-logger
mux_audit send "no logger" \
  || fail "a missing audit command failed the caller"
grep -q 'no logger' "$MUX_LOG" || fail "a missing logger dropped mux.log"
pass
