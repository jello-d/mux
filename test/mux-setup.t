#!/bin/sh
# test/mux-setup.t - `mux setup claude`, the one verb that writes somebody
# else's configuration file.
#
# THE FAILURE THAT MATTERS HERE IS NOT "mux did not get wired". It is "mux ate
# somebody's settings", so most of this file is about what must SURVIVE: other
# hooks on the same event, unrelated keys, and a file that does not parse. Every
# other part of mux refuses to write another program's config (`mux skill`
# prints, deliberately); this verb is the exception the first-run experience
# needs, and the assertions are the price of it.
#
# CLAUDE_CONFIG_DIR points everything at a scratch tree, so nothing here can
# reach the real one.
set -eu
_name=mux-setup
. "$(dirname "$0")/harness_lib"

dep_skip cmd python3 'mux setup edits with it'

CDIR=$T/claude; mkdir -p "$CDIR"
SET=$CDIR/settings.json
mux() { env -u MUX_SHARE CLAUDE_CONFIG_DIR="$CDIR" "$HERE/bin/mux" "$@"; }
# jq is not a dependency of this project, so questions are asked of python.
j() { python3 -c "
import json,sys
d=json.load(open('$SET'))
sys.stdout.write(str($1))"; }

# --- refusals, before anything is written ---------------------------------
_rc=0; _o=$(mux setup 2>&1) || _rc=$?
[ "$_rc" = 2 ] || fail "no agent named should be a usage error, got $_rc"
_rc=0; _o=$(mux setup nosuchagent 2>&1) || _rc=$?
[ "$_rc" = 1 ] || fail "an unknown agent should exit 1, got $_rc"
case $_o in
  *"have: claude"*) ;;
  *) fail "the refusal did not name what mux ships, so a typo looks like a
missing feature: [$_o]" ;;
esac
# A NAME BECOMES A PATH, the same rule `mux skill` follows.
for _bad in ../../etc/passwd UPPER 'a b'; do
  _rc=0; mux setup "$_bad" >/dev/null 2>&1 || _rc=$?
  [ "$_rc" = 2 ] || fail "[$_bad] should be a usage error, got $_rc"
done
[ -e "$SET" ] && fail "a refusal created $SET"

# --- the EVENTS come from mux, not from a list typed here -----------------
# Which events an agent fires is its descriptor's `hooks` lines; what each
# MEANS is `mux agent-hook`'s table. Both are mux's, so every wired event
# must be in the table (one it does not know exits 2 and logs), and every
# table row must be wired by some agent, or it is a dead arm.
_hookf=$HERE/libexec/mux-agent-hook
# Shape, not column: an arm's indentation is not part of the contract.
_table=$(sed -n 's/^[[:space:]]*\([A-Za-z]*\))  *set -- .*/\1/p' "$_hookf")
[ -n "$_table" ] || fail "no events scraped; this file proves nothing"
hooks_of() {   # AGENT -> its wired events, one per line
  sed -n 's/^hooks[[:space:]][[:space:]]*//p' "$HERE/share/agents/$1.agent" \
    | tr ' ' '\n' | sed '/^$/d'
}
_events=$(hooks_of claude)
[ -n "$_events" ] || fail "claude.agent wires no events"
_wired=
for _a in claude codex agy gemini; do
  for _e in $(hooks_of "$_a"); do
    printf '%s\n' "$_table" | grep -qxF "$_e" \
      || fail "$_a.agent wires $_e, which the hook table does not know"
    _wired="$_wired $_e "
  done
done
for _e in $_table; do
  case $_wired in *" $_e "*) ;;
    *) fail "the hook table maps $_e, which no agent wires" ;;
  esac
done

# --- a dry run changes nothing -------------------------------------------
_o=$(mux setup claude --dry-run 2>&1) || fail "dry-run failed: $_o"
for _e in $_events; do
  case $_o in
    *"$_e"*) ;;
    *) fail "the plan does not mention $_e: [$_o]" ;;
  esac
done
[ -e "$SET" ] && fail "--dry-run wrote $SET"

# --- it refuses to act unasked -------------------------------------------
# With no tty and no --yes there is no consent to infer, and a verb that edits
# a config file must not guess. The suite runs with stdin on a pipe, which IS
# the no-tty case.
_rc=0; _o=$(mux setup claude </dev/null 2>&1) || _rc=$?
[ "$_rc" != 0 ] || fail "it edited $SET without --yes and without a terminal"
[ -e "$SET" ] && fail "a refused run still wrote $SET"

# --- AND AT A TERMINAL IT ASKS, AND TAKES NO FOR AN ANSWER ---------------
# THE PROMPT HAD NEVER RUN. Every case here is on a pipe, which is the no-tty
# refusal above, so the interactive branch of the one verb that writes
# somebody else's config was reachable by no test at all. A pty is the only
# way in, the same device `mux help palette`, `mux sane` and latch's wait
# spinner need.
#
# ANSWERING `n` IS THE HALF THAT MATTERS. A prompt that asks and then applies
# regardless is worse than no prompt: the human has been told they had a
# choice. So this asserts the file is UNTOUCHED, not merely that something was
# printed, because a message proves only that a message was printed.
if [ -n "$T_PTY_IN" ]; then
  _ask=$T/ask.log
  # THE ANSWER GOES THROUGH THE PTY, not through a redirect: `< file` replaces
  # stdin, so `[ -t 0 ]` is false and the verb takes the no-tty REFUSAL
  # instead of ever prompting. Cost one confusing run, and it is the whole
  # reason this case needs a pty rather than a pipe.
  #
  # AND `t_pty_in` RATHER THAN `printf y | t_pty`, which is what this used to
  # be and what failed on macOS for three commits. Forwarding the harness's
  # own stdin into the pty is nowhere in script(1)'s contract and the two
  # userlands disagree; t_pty_in owns the pty, so both platforms answer the
  # same way. It also returns the child's status directly, where `script`
  # propagates none without GNU's `-e`.
  t_pty_in "$_ask" 'n
' "env -u MUX_SHARE CLAUDE_CONFIG_DIR=$CDIR \
$HERE/bin/mux setup claude" >/dev/null 2>&1 && _rc=0 || _rc=$?
  case $(cat "$_ask") in *'[y/N]'*) ;;
    *) fail "at a terminal, setup must ASK before editing somebody else's
config: [$(cat "$_ask")]" ;;
  esac
  [ ! -e "$SET" ] || fail "answering 'n' at the prompt WROTE $SET anyway,
which is worse than never asking: the human was told they had a choice"
  # NON-ZERO TOO, and asserted separately because they are different bugs: a
  # declined run that exits 0 tells a caller the wiring is in place.
  [ "$_rc" != 0 ] \
    || fail "answering 'n' exited 0, so anything scripting this verb reads a
decline as a successful wiring"
  # ... and `y` applies, or the prompt would be a refusal wearing a question.
  t_pty_in "$T/ask2.log" 'y
' "env -u MUX_SHARE \
CLAUDE_CONFIG_DIR=$CDIR $HERE/bin/mux setup claude" >/dev/null 2>&1 \
    && _yrc=0 || _yrc=$?
  # THE ASSERTION CARRIES ITS EVIDENCE. This failed on the macOS runner for
  # three commits saying only that the file was absent, which cannot separate
  # "the answer never arrived" from "it arrived and the apply failed". The
  # typescript holds both the prompt and whatever the verb said next.
  [ -e "$SET" ] || fail "answering 'y' at the prompt did not apply, so the
question has only one answer and the verb is unusable interactively.
rc was $_yrc; the pty saw:
$(sed 's/^/  /' "$T/ask2.log" 2>/dev/null)"
  rm -f "$SET"
else
  printf 'note %s: no python3, so the consent PROMPT is unchecked\n' \
    "$_name"
fi

# --- applying, into a file that already has content ----------------------
# The pre-existing hook and the unrelated key are the point of this fixture.
cat >"$SET" <<'EOF'
{
  "theme": "dark",
  "hooks": {
    "Stop": [{"hooks": [{"type": "command", "command": "someone-elses"}]}]
  }
}
EOF
_o=$(mux setup claude --yes 2>&1) || fail "apply failed: $_o"
case $_o in
  *"backed up"*) ;;
  *) fail "no backup was reported, so the change is not reversible by copy:
[$_o]" ;;
esac
[ "$(ls "$CDIR"/settings.json.mux-* 2>/dev/null | wc -l)" -eq 1 ] \
  || fail "expected exactly one backup file"

# EVERY EVENT IS WIRED, to `mux agent-hook <Event>` and NOT to a state: the
# event-to-state mapping is mux's (0.52), and wiring that named states would
# put mux's vocabulary back in somebody else's file, where changing it needs a
# coordinated release.
for _e in $_events; do
  [ "$(j "any('mux agent-hook $_e' in h['command']
    for g in d['hooks']['$_e'] for h in g['hooks'])")" = True ] \
    || fail "$_e is not wired to 'mux agent-hook $_e'"
done
[ "$(j "any('agent-emit' in h['command']
  for v in d['hooks'].values() for g in v for h in g['hooks'])")" = False ] \
  || fail "it wired agent-emit, which names a STATE: that is the pre-0.52
contract and puts mux's own vocabulary back in the integrator's file"

# WHAT MUST SURVIVE. This is the assertion the verb exists to earn.
[ "$(j "d.get('theme')")" = dark ] || fail "an unrelated key was lost"
[ "$(j "any('someone-elses' in h['command']
  for g in d['hooks']['Stop'] for h in g['hooks'])")" = True ] \
  || fail "somebody else's hook on the same event was DESTROYED, which is
the only outcome here that cannot be undone by --remove"

# --- idempotent ----------------------------------------------------------
# A hook appended twice FIRES twice, and a second `working` after a turn ends is
# exactly the straggler this project spent two releases learning to discard.
_o=$(mux setup claude --yes 2>&1) || fail "second run failed: $_o"
case $_o in
  *"nothing to change"*) ;;
  *) fail "a second run was not a no-op: [$_o]" ;;
esac
[ "$(ls "$CDIR"/settings.json.mux-* 2>/dev/null | wc -l)" -eq 1 ] \
  || fail "a no-op run took another backup"
for _e in $_events; do
  [ "$(j "len([h for g in d['hooks']['$_e'] for h in g['hooks']
    if 'mux agent-hook' in h['command']])")" = 1 ] \
    || fail "$_e has more than one mux hook: it would fire twice"
done

# --- the skill is placed, which nothing else does ------------------------
_sk=$CDIR/skills/mux-agent/SKILL.md
[ -f "$_sk" ] || fail "the skill was not installed; mux ships the agent
instructions and until this verb nothing put them anywhere"
head -1 "$_sk" | grep -q '^---$' \
  || fail "the installed skill has no frontmatter, so it never triggers"

# --- --remove takes back only what mux added -----------------------------
_o=$(mux setup claude --remove --yes 2>&1) || fail "remove failed: $_o"
[ "$(j "any('mux agent-hook' in h['command']
  for v in d.get('hooks',{}).values() for g in v for h in g['hooks'])")" \
  = False ] || fail "--remove left mux's wiring behind"
[ "$(j "any('someone-elses' in h['command']
  for g in d['hooks']['Stop'] for h in g['hooks'])")" = True ] \
  || fail "--remove ate somebody else's hook"
[ "$(j "d.get('theme')")" = dark ] || fail "--remove lost an unrelated key"
[ -e "$_sk" ] && fail "--remove left the skill installed"
_o=$(mux setup claude --remove --yes 2>&1) || fail "second remove failed"
case $_o in
  *"nothing to change"*) ;;
  *) fail "removing twice was not a no-op: [$_o]" ;;
esac

# --- A FILE THAT DOES NOT PARSE IS LEFT ALONE ---------------------------
# Rewriting it from scratch would be the worst possible reading of
# "idempotent": the user has hand-edited JSON and broken it, and the one thing
# they need is for it to still be there when they look.
printf '{ this is not json' >"$SET"
_rc=0; _o=$(mux setup claude --yes 2>&1) || _rc=$?
[ "$_rc" != 0 ] || fail "an unparseable settings file was accepted"
[ "$(cat "$SET")" = '{ this is not json' ] \
  || fail "an unparseable settings file was MODIFIED: [$(cat "$SET")]"
case $_o in
  *"does not parse"*) ;;
  *) fail "the refusal did not say the file does not parse: [$_o]" ;;
esac

# --- codex: mux's own tables in config.toml, and nothing else of the file
XDIR=$T/codex; mkdir -p "$XDIR"; XSET=$XDIR/config.toml
xmux() { env -u MUX_SHARE CODEX_HOME="$XDIR" "$HERE/bin/mux" "$@"; }
cat >"$XSET" <<'EOF'
# the user's own comment
model = "m"

[[hooks.Stop]]
[[hooks.Stop.hooks]]
type = "command"
command = "someone-elses"
EOF
cp "$XSET" "$T/codex.orig"
_o=$(xmux setup codex --yes 2>&1) || fail "codex apply failed: $_o"
case $_o in *"need review"*) ;;
  *) fail "codex setup did not say its hooks need trusting: [$_o]" ;;
esac
for _e in $(hooks_of codex); do
  grep -qxF "command = \"mux agent-hook $_e >/dev/null 2>&1 || true\"" \
    "$XSET" || fail "codex: $_e is not wired"
done
grep -q '^# the user.s own comment$' "$XSET" \
  || fail "codex: the user's comment was lost"
grep -q 'someone-elses' "$XSET" || fail "codex: somebody else's hook was lost"
if python3 -c 'import tomllib' 2>/dev/null; then
  python3 -c "import tomllib,sys; tomllib.load(open(sys.argv[1],'rb'))" \
    "$XSET" || fail "codex: the result does not parse as TOML"
fi
_o=$(xmux setup codex --yes 2>&1) || fail "codex rerun failed: $_o"
case $_o in *"nothing to change"*) ;;
  *) fail "codex: a second run was not a no-op: [$_o]" ;;
esac
[ "$(grep -c 'mux agent-hook Stop' "$XSET")" = 1 ] \
  || fail "codex: Stop is wired more than once"
# Codex records its trust in this file; --remove leaves that alone.
printf '\n[hooks.state."x:stop:0:0"]\ntrusted_hash = "h"\n' >>"$XSET"
_o=$(xmux setup codex --remove --yes 2>&1) || fail "codex remove failed: $_o"
grep -q 'mux agent-hook' "$XSET" && fail "codex: --remove left mux's hooks"
grep -q 'trusted_hash = "h"' "$XSET" || fail "codex: --remove ate the trust"
sed '/^$/N;/^\n\[hooks.state/,$d' "$XSET" >"$T/codex.left"
cmp -s "$T/codex.left" "$T/codex.orig" || fail "codex: --remove did not give
back the file as it was: $(diff "$T/codex.orig" "$T/codex.left")"
# A file that does not parse is left alone.
if python3 -c 'import tomllib' 2>/dev/null; then
  printf 'model = \n' >"$XSET"
  _rc=0; xmux setup codex --yes >/dev/null 2>&1 || _rc=$?
  [ "$_rc" != 0 ] || fail "codex: an unparseable config.toml was accepted"
  [ "$(cat "$XSET")" = 'model = ' ] || fail "codex: an unparseable file
was MODIFIED"
fi
# A block that would break the file (the user spells hooks.Stop inline) is
# refused, and the file left as it was.
if python3 -c 'import tomllib' 2>/dev/null; then
  printf '[hooks]\nStop = []\n' >"$XSET"
  _rc=0; xmux setup codex --yes >/dev/null 2>&1 || _rc=$?
  [ "$_rc" != 0 ] && [ "$(cat "$XSET")" = '[hooks]
Stop = []' ] || fail "codex: the unparseable result was written (rc $_rc):
$(cat "$XSET")"
fi
# WHAT CODEX WRITES WHEN A HUMAN TRUSTS THE HOOKS, as measured (0.179): it
# adds its tables BEFORE a trailing comment, so the end marker an earlier
# build wrote lands at the END of the file, past Codex's trust and settings.
# Removing a span between the markers took both with it.
_mk() { sed -n "s/^$1 = \"\\(.*\\)\"\$/\\1/p" "$HERE/libexec/mux-setup-codex"; }
{ _mk BEGIN
  for _e in $(hooks_of codex); do
    printf '[[hooks.%s]]\n[[hooks.%s.hooks]]\ntype = "command"\n' "$_e" "$_e"
    printf 'command = "mux agent-hook %s >/dev/null 2>&1 || true"\n\n' "$_e"
  done
  printf '[hooks.state]\n\n[hooks.state."p:stop:0:0"]\ntrusted_hash = "h"\n\n'
  printf '[tui]\nscreen_reader_detection_done = true\n'
  _mk END; } >"$XSET"
grep -q '^# <<< mux agent hooks$' "$XSET" || fail "codex: no end marker read"
_o=$(xmux setup codex --yes 2>&1) || fail "codex: the trusted file: $_o"
case $_o in *"nothing to change"*) ;;
  *) fail "codex: a trusted file was not current: [$_o]" ;;
esac
_o=$(xmux setup codex --remove --yes 2>&1) || fail "codex: remove: $_o"
printf '[hooks.state]\n\n[hooks.state."p:stop:0:0"]\ntrusted_hash = "h"\n\n[tui]
screen_reader_detection_done = true\n' >"$T/codex.kept"
cmp -s "$XSET" "$T/codex.kept" || fail "codex: --remove of a trusted file did
not leave exactly Codex's own tables: $(diff "$T/codex.kept" "$XSET")"
# A table RIGHT UNDER THE LABEL owns no blank line: the one after it parts
# the user's next table from mux's and stays.
{ printf 'model = "m"\n\n'; _mk BEGIN
  printf '[[hooks.Stop]]\n[[hooks.Stop.hooks]]\ntype = "command"\n'
  printf 'command = "mux agent-hook Stop >/dev/null 2>&1 || true"\n\n'
  printf '[tui]\nx = 1\n'; } >"$XSET"
xmux setup codex --remove --yes >/dev/null 2>&1 || fail "codex: label remove"
printf 'model = "m"\n\n[tui]\nx = 1\n' >"$T/codex.kept"
cmp -s "$XSET" "$T/codex.kept" || fail "codex: a table under the label took
the user's blank line: $(diff "$T/codex.kept" "$XSET")"
# A mux hook in a shape mux did not write is not guessed at.
printf '[[hooks.Stop]]\n[[hooks.Stop.hooks]]\ncommand = "mux agent-hook Stop"
type = "command"\n' >"$XSET"
cp "$XSET" "$T/codex.odd"
_rc=0; _o=$(xmux setup codex --remove --yes 2>&1) || _rc=$?
[ "$_rc" = 1 ] || fail "codex: a reshaped mux hook exited $_rc"
case $_o in *"shape mux did not write"*) ;;
  *) fail "codex: a reshaped mux hook was not refused as such: [$_o]" ;;
esac
cmp -s "$XSET" "$T/codex.odd" || fail "codex: a refused file was modified"
# A table for an event mux no longer wires goes; the rest stay IN PLACE
# (Codex keys trust on a hook's position).
{ _mk BEGIN
  printf '[[hooks.Gone]]\n[[hooks.Gone.hooks]]\ntype = "command"\n'
  printf 'command = "mux agent-hook Gone >/dev/null 2>&1 || true"\n'; } >"$XSET"
_o=$(xmux setup codex --yes 2>&1) || fail "codex: stale table: $_o"
grep -q 'hooks.Gone' "$XSET" && fail "codex: a stale table was kept"
[ "$(grep -c '^# >>> mux agent hooks' "$XSET")" = 1 ] \
  || fail "codex: the begin label was written twice"

# An agent file wiring an event the table does not know is refused, not
# written: that hook would exit 2 on every call.
mkdir -p "$T/ov/agents"
printf 'hooks   Stop NoSuchEvent\n' >"$T/ov/agents/codex.agent"
: >"$XSET"
_rc=0; _o=$(MUX_DIR=$T/ov xmux setup codex --dry-run 2>&1) || _rc=$?
[ "$_rc" = 1 ] || fail "codex: an unknown wired event exited $_rc"
case $_o in *"NoSuchEvent, which mux agent-hook does not know"*) ;;
  *) fail "codex: an unknown wired event was not named: [$_o]" ;;
esac
rm -f "$T/ov/agents/codex.agent"

# --- agy: a named hook `mux` in hooks.json, every other hook kept -------
AH=$T/agyhome; ASET=$AH/.gemini/config/hooks.json
amux() { env -u MUX_SHARE HOME="$AH" "$HERE/bin/mux" "$@"; }
mkdir -p "${ASET%/*}"
printf '{"theirs": {"Stop": [{"type": "command", "command": "x"}]}}\n' \
  >"$ASET"
_o=$(amux setup agy --yes 2>&1) || fail "agy apply failed: $_o"
ja() { python3 -c "
import json,sys
d=json.load(open('$ASET'))
sys.stdout.write(str($1))"; }
[ "$(ja "d['theirs']['Stop'][0]['command']")" = x ] \
  || fail "agy: somebody else's named hook was lost"
for _e in $(hooks_of agy); do
  case $_e in
    *ToolUse)
      [ "$(ja "d['mux']['$_e'][0].get('matcher')")" = '*' ] \
        || fail "agy: $_e is not grouped under a matcher"
      _c=$(ja "d['mux']['$_e'][0]['hooks'][0]['command']") ;;
    *) _c=$(ja "d['mux']['$_e'][0]['command']") ;;
  esac
  # agy wants a JSON object back whatever mux did.
  [ "$_c" = "mux agent-hook $_e >/dev/null 2>&1; echo '{}'" ] \
    || fail "agy: $_e is wired as [$_c]"
done
[ "$(ja "'hooks' in d")" = False ] || fail "agy: a top-level hooks key
loads as a hook NAMED hooks"
_o=$(amux setup agy --yes 2>&1) || fail "agy rerun failed: $_o"
case $_o in *"nothing to change"*) ;;
  *) fail "agy: a second run was not a no-op: [$_o]" ;;
esac
_o=$(amux setup agy --remove --yes 2>&1) || fail "agy remove failed: $_o"
[ "$(ja "sorted(d)")" = "['theirs']" ] || fail "agy: --remove left [$(ja d)]"

# --- --check, --print, --stdin: for a caller that is not the account ------
# A provisioner keys on the STATUS: 0 current, 1 a change is due, 4 cannot
# tell. And it may not run anything as the account that owns the file, so it
# pipes the file in and places what comes out: nothing read or written here.
rm -f "$XSET"
_rc=0; xmux setup codex --check >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "check: an unwired codex exited $_rc, not 1"
[ -e "$XSET" ] && fail "check: --check wrote $XSET"
xmux setup codex --print >"$T/printed" 2>"$T/printed.err" \
  || fail "print: failed: $(cat "$T/printed.err")"
[ -e "$XSET" ] && fail "print: --print wrote $XSET"
grep -q '^command = "mux agent-hook Stop ' "$T/printed" \
  || fail "print: stdout is not the wired file: [$(cat "$T/printed")]"
_rc=0; xmux setup codex --check --stdin <"$T/printed" >/dev/null 2>&1 \
  || _rc=$?
[ "$_rc" = 0 ] || fail "check: the printed file was not current ($_rc)"
xmux setup codex --print --stdin <"$T/printed" >"$T/reprinted" \
  || fail "print: a current file failed"
cmp -s "$T/printed" "$T/reprinted" || fail "print: a current file came back
as [$(cat "$T/reprinted")]"
# A NOTE IS NOT THE FILE: stdout is placed as-is, so notes go to stderr.
printf 'x = "mux agent-emit"\n' | xmux setup codex --print --stdin \
  2>"$T/noted.err" >"$T/noted" || fail "print: the noted file failed"
grep -q 'note:' "$T/noted" && fail "print: a note reached stdout"
grep -q 'note:' "$T/noted.err" || fail "print: the note was not said at all"
# Empty input is no file (a caller's `cat` of an absent one).
: | mux setup claude --print --stdin >"$T/fromnothing" \
  || fail "print: empty input was refused"
grep -q 'mux agent-hook' "$T/fromnothing" || fail "print: empty input gave
[$(cat "$T/fromnothing")]"
_rc=0; xmux setup codex --remove --check --stdin <"$T/printed" \
  >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "check: a removal due exited $_rc, not 1"
xmux setup codex --remove --print --stdin <"$T/printed" >"$T/unprinted" \
  || fail "print: --remove --print failed"
grep -q 'agent-hook' "$T/unprinted" && fail "print: the removal kept mux's"
# CANNOT TELL is 4, never the 1 of a change due: a file that does not parse,
# and a broken install.
_rc=0; printf 'model = \n' | xmux setup codex --check --stdin \
  >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 4 ] || fail "check: an unparseable file exited $_rc, not 4"
_rc=0; xmux setup nosuchagent --check >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 4 ] || fail "check: an unknown agent exited $_rc, not 4"
# --print of a refusal prints NOTHING to stdout, so no caller places it.
_rc=0; printf 'model = \n' | xmux setup codex --print --stdin \
  2>/dev/null >"$T/printed" || _rc=$?
[ "$_rc" = 1 ] && [ ! -s "$T/printed" ] || fail "print: a refusal exited \
$_rc and printed [$(cat "$T/printed")]"
# The JSON agents through the same door.
printf '{"theirs": {"Stop": []}}' | amux setup agy --print --stdin \
  >"$T/agy.printed" || fail "print: agy failed"
ja2() { python3 -c "import json,sys; d=json.load(open(sys.argv[1]))
sys.stdout.write(str($1))" "$T/agy.printed"; }
[ "$(ja2 'sorted(d)')" = "['mux', 'theirs']" ] \
  || fail "print: agy printed [$(cat "$T/agy.printed")]"
_rc=0; printf '{}' | mux setup claude --check --stdin >/dev/null 2>&1 \
  || _rc=$?
[ "$_rc" = 1 ] || fail "check: an unwired claude exited $_rc, not 1"
# --dry-run --remove PREVIEWS THE REMOVAL (it used to preview an apply).
cp "$T/codex.orig" "$XSET"; xmux setup codex --yes >/dev/null 2>&1
_o=$(xmux setup codex --remove --dry-run 2>&1) || fail "dry remove: $_o"
case $_o in *"would remove"*) ;;
  *) fail "dry-run --remove did not preview a removal: [$_o]" ;;
esac
# One way to answer; --stdin names no file to write.
for _bad in '--check --print' '--dry-run --check' '--stdin' '--stdin --yes'
do
  _rc=0
  # shellcheck disable=SC2086 # the flags are split on purpose
  xmux setup codex $_bad </dev/null >/dev/null 2>&1 || _rc=$?
  [ "$_rc" = 2 ] || fail "[$_bad] should be a usage error, got $_rc"
done

# --- gemini: Claude-shaped hooks in settings.json, nothing else touched --
GH=$T/geminihome; GSET=$GH/.gemini/settings.json; mkdir -p "${GSET%/*}"
gmux() { env -u MUX_SHARE GEMINI_CLI_HOME="$GH" "$HERE/bin/mux" "$@"; }
# A foreign hook, an integrator's older agent-emit wiring (not mux's to
# delete), a key of the user's, and a mux entry for an event mux no longer
# wires (left, it would fire for ever).
cat >"$GSET" <<'EOF'
{"security": {"auth": {"selectedType": "gemini-api-key"}},
 "hooks": {
  "AfterAgent": [{"hooks": [{"type": "command", "command": "theirs"}]}],
  "BeforeAgent": [{"hooks": [{"type": "command",
    "command": "mux agent-emit working >/dev/null 2>&1 || true"}]}],
  "OldEvent": [{"hooks": [{"type": "command",
    "command": "mux agent-hook OldEvent >/dev/null 2>&1 || true"}]}]}}
EOF
_o=$(gmux setup gemini --yes 2>&1) || fail "gemini apply failed: $_o"
grep -q 'mux agent-hook SessionStart' "$GSET" \
  || fail "gemini: nothing was wired in \$GEMINI_CLI_HOME/.gemini"
jg() { python3 -c "import json,sys; d=json.load(open(sys.argv[1]))
sys.stdout.write(str($1))" "$GSET"; }
for _e in $(hooks_of gemini); do
  _c=$(jg "[h['command'] for x in d['hooks']['$_e'] for h in x['hooks']
    if 'agent-hook' in h['command']]")
  [ "$_c" = "['mux agent-hook $_e >/dev/null 2>&1 || true']" ] \
    || fail "gemini: $_e is wired as $_c"
done
[ "$(jg "d['security']['auth']['selectedType']")" = gemini-api-key ] \
  || fail "gemini: the user's key was lost"
jg "d['hooks']['AfterAgent']" | grep -q theirs \
  || fail "gemini: somebody else's hook was lost"
jg "d['hooks']['BeforeAgent']" | grep -q 'agent-emit working' \
  || fail "gemini: an integrator's agent-emit entry was deleted"
[ "$(jg "'OldEvent' in d['hooks']")" = False ] \
  || fail "gemini: a mux entry for an event no longer wired was kept"
_o=$(gmux setup gemini --yes 2>&1) || fail "gemini rerun failed: $_o"
case $_o in *"nothing to change"*) ;;
  *) fail "gemini: a second run was not a no-op: [$_o]" ;;
esac
_rc=0; gmux setup gemini --check >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 0 ] || fail "gemini: --check of a wired file exited $_rc"
_o=$(gmux setup gemini --remove --yes 2>&1) || fail "gemini remove: $_o"
grep -q 'mux agent-hook' "$GSET" && fail "gemini: --remove left mux's hooks"
grep -q theirs "$GSET" || fail "gemini: --remove took somebody else's hook"
grep -q agent-emit "$GSET" || fail "gemini: --remove took agent-emit"

# --- an agent mux cannot wire says so --------------------------------------
# A descriptor with no `hooks` lines: mux reads its screen, wires nothing.
mkdir -p "$T/shx"; cp -R "$HERE/share/." "$T/shx/"
grep -v '^hooks' "$HERE/share/agents/gemini.agent" \
  >"$T/shx/agents/nohooks.agent"
t_share_prefix "$T/shx"
_rc=0; _o=$(env -u MUX_SHARE HOME="$AH" "$T_SPREFIX/bin/mux" setup nohooks \
  --yes 2>&1) || _rc=$?
[ "$_rc" = 1 ] || fail "nohooks: wiring it should be refused, got $_rc"
case $_o in *"not how to wire"*) ;;
  *) fail "nohooks: the refusal did not say why: [$_o]" ;;
esac

# --- NOTHING IS WRITTEN INTO THE PAYLOAD ----------------------------------
# The writers import lib/mux_setup_lib.py; Python would cache its bytecode
# beside it, inside the install (root-owned, or a shared prefix). Run from a
# scratch COPY with the cache allowed: the suite's tree may be read-only.
mkdir -p "$T/pkg/lib" "$T/pkg/libexec"
cp "$HERE/lib/mux_setup_lib.py" "$T/pkg/lib/"
for _w in claude codex agy gemini; do
  cp "$HERE/libexec/mux-setup-$_w" "$T/pkg/libexec/"
  env -u PYTHONDONTWRITEBYTECODE MUX_SETUP_EVENTS=Stop \
    "$T/pkg/libexec/mux-setup-$_w" plan "$T/pkg/none" apply >/dev/null \
    || fail "the $_w writer failed from a copy"
done
[ ! -e "$T/pkg/lib/__pycache__" ] || fail "a setup writer cached bytecode
into lib/, which is the install's payload"

pass
