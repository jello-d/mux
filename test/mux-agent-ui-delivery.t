#!/bin/sh
# test/mux-agent-ui-delivery.t - `mux agent-ui-check`'s delivery stage:
# against a fake agent that fires its hooks through the real `mux
# agent-hook`, asks before a tool runs and opens on a dialog, every check
# the stage makes passes, each saying what it measured. The fake has no
# stash key, so the held-draft path is the one exercised here; Claude's
# stash is the screen stage's (test/mux-agent-ui-check.t).
set -eu
_name=mux-agent-ui-delivery
. "$(dirname "$0")/harness_lib"
. "$(dirname "$0")/mux-agent-ui-fixture_lib"

# THE DELIVERY STAGE, against an agent that fires its hooks: every verb a
# peer uses, in each state, with no stash key (the held-draft path).
{ grep -v '^key stash' "$MUX_DIR/agents/fake.agent"
  echo 'hooks UserPromptSubmit PermissionRequest PostToolUse Stop SessionStart'
} >"$MUX_DIR/agents/hooked.agent"
cp "$MUX_DIR/agents/probe/fake" "$MUX_DIR/agents/probe/hooked"
run hooked
eq hooked-rc "$RC" 0
for _want in "answered the recipe's dialogs (t)" \
    'its hooks report' 'an idle agent took a send' \
    'wait --id 0-' 'a send during a working turn was queued' \
    'a draft in the box held the send' 'the held send went in' \
    'approval prompt reads blocked' 'blocked agent was queued' \
    'named its own pane' 'came back signed, after the queued one' \
    'interrupt ended the turn' 'went in after the interrupt'; do
  grep '^  \[OK\]' "$T/out" | grep -qF -- "$_want" \
    || fail "hooked: no [OK] saying [$_want]: $OUT"
done


# The stage's own scratch is gone with the rest.
_left=$(ls -d "${TMPDIR:-/tmp}"/mux-ui-check.* 2>/dev/null || :)
eq no-scratch-left "$_left" ""

pass
