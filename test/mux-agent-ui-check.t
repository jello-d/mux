#!/bin/sh
# test/mux-agent-ui-check.t - `mux agent-ui-check`: the check an integrator
# runs when an agent is upgraded passes an agent mux reads right, fails
# loudly (naming what moved) on one it would misread, and skips only a
# version that already passed.
#
# The fake agent and its recipe are test/mux-agent-ui-fixture_lib; the
# delivery stage, against the fake with hooks, is mux-agent-ui-delivery.t.
set -eu
_name=mux-agent-ui-check
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/mux-agent-ui-fixture_lib"

# A FAITHFUL AGENT: every question answered as mux expects, and the
# version remembered as passed.
run fake
eq pass-rc "$RC" 0
eq pass-oks "$(oks)" 10
grep -q 'no hooks declared: the delivery stage does not apply (skipped)' \
  "$T/out" || fail "pass-says-stage-skipped: $OUT"
case $OUT in *'every check passed'*) ;; *) fail "pass-verdict: $OUT" ;; esac
eq pass-stamp "$(cat "$MUX_CACHE/agent-ui/fake.version")" 1.0

# THE SAME VERSION AGAIN, --if-changed: passes at once, nothing started.
: >"$T/calls"
run fake --if-changed
eq skip-rc "$RC" 0
case $OUT in *'1.0 already passed'*) ;; *) fail "skip-says: $OUT" ;; esac
eq skip-ran-nothing "$(cat "$T/calls")" version

# AN UPGRADE THAT MOVED THE MARKER AND BROKE THE STASH: a new version is
# checked even with --if-changed, each broken question fails by name, and
# the stamp keeps the version that last passed.
export FAKE_VERSION=2.0 FAKE_BUSY='press escape to stop' FAKE_MERGE=1
run fake --if-changed
unset FAKE_VERSION FAKE_BUSY FAKE_MERGE
eq moved-rc "$RC" 1
grep -q '^  \[FAIL\] no busy marker' "$T/out" \
  || fail "moved-names-marker: $OUT"
grep -q '^  \[FAIL\] the draft was sent WITH' "$T/out" \
  || fail "moved-merged: $OUT"
case $OUT in *'2.0: 4 check(s) FAILED'*) ;; *) fail "moved-count: $OUT" ;; esac
eq moved-stamp-kept "$(cat "$MUX_CACHE/agent-ui/fake.version")" 1.0

# NO STASH KEY (codex, agy): `send` queues over a draft rather than set it
# aside, so the check says so, clears the draft, delivers into an empty
# box, and does not ask for a draft back.
grep -v '^key stash' "$MUX_DIR/agents/fake.agent" \
  >"$MUX_DIR/agents/nostash.agent"
cp "$MUX_DIR/agents/probe/fake" "$MUX_DIR/agents/probe/nostash"
run nostash
eq nostash-rc "$RC" 0
eq nostash-oks "$(oks)" 10
grep -q '^  \[OK\]   no stash key declared' "$T/out" \
  || fail "nostash-says: $OUT"
grep -q 'the agent sent the message alone' "$T/out" \
  || fail "nostash-delivered: $OUT"
grep -q 'draft came back' "$T/out" && fail "nostash-asked-for-draft: $OUT"

# WHAT A RECIPE REFUSED TO LET OFF THE BOX is reported, counted.
export FAKE_OFFBOX=1; run nostash; unset FAKE_OFFBOX
_want='refused 3 request(s) bound off the box: a.example b.example'
grep -qF "[OK]   $_want" "$T/out" || fail "offbox-reported: $OUT"

# NOT INSTALLED, NO RECIPE, NO AGENT FILE: failures that say so, never a
# quiet pass.
export FAKE_GONE=1; run fake; unset FAKE_GONE
eq gone-rc "$RC" 1
case $OUT in *'not installed'*) ;; *) fail "gone-says: $OUT" ;; esac
mkdir -p "$MUX_DIR/agents"
cp "$MUX_DIR/agents/fake.agent" "$MUX_DIR/agents/norecipe.agent"
run norecipe
eq norecipe-rc "$RC" 1
case $OUT in *'no recipe'*) ;; *) fail "norecipe-says: $OUT" ;; esac
run nosuch
eq nosuch-rc "$RC" 1
case $OUT in *'no agent file'*) ;; *) fail "nosuch-says: $OUT" ;; esac
run
eq usage-rc "$RC" 2
run fake --bogus
eq usage-flag-rc "$RC" 2

# NOTHING LEFT BEHIND: the scratch directories and servers are gone.
_left=$(ls -d "${TMPDIR:-/tmp}"/mux-ui-check.* 2>/dev/null || :)
eq no-scratch-left "$_left" ""
_srv=
for _s in "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)"/muxuicheck*; do
  [ ! -e "$_s" ] || _srv="$_srv ${_s##*/}"
done
eq no-server-left "$_srv" ""

pass
