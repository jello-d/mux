#!/bin/sh
# test/mux-strip.t - mux-agent-state-render, the status-right session strip.
#
# The largest file in the tree and, until now, the only substantial one with no
# test at all. Its interesting behaviour is GRACEFUL REDUCTION: the strip is
# measured against status-right-length and, when the full chips overflow, it
# degrades in tiers rather than letting tmux truncate it blind:
#
#   full chips -> the K most recent ages -> fold agentless runs (ages again
#   as room allows) -> window around the current session with edge counts,
#   ages kept -> (the left name goes) -> ages one at a time -> a bare
#   "needs-you count · total". While agents run, no tier shows every
#   session with no age: the strip scrolls first.
#
# with ONE invariant across all of them: a session that needs you is never
# silently dropped. It stays a chip, becomes a caution-marked edge count, or
# survives in the summary count. Blind truncation would drop whatever fell off
# the right, which could be exactly that session, which is why the tiers
# exist.
#
# The budgets here are not hardcoded widths. The test sweeps the whole range
# and asserts the LADDER (each tier is reachable, and reduction is monotonic)
# plus the invariant AT EVERY WIDTH, so it pins the contract rather than the
# current arithmetic and survives a chip gaining a character.
set -eu
_name=mux-strip
. "$(dirname "$0")/harness_lib"
. "$HERE/lib/mux-agent-state_lib"      # the glyph constants

mkdir -p "$T/bin" "$T/run/mux/agent-state/global"
SESSIONS=$T/sessions
PANES=$T/panes
export SESSIONS PANES
cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
case "$*" in
*session_id*)    awk '{ print "$" (NR - 1) " " $0 }' "$SESSIONS" ;;
*list-sessions*) cat "$SESSIONS" ;;
*list-panes*)    cat "$PANES" ;;
*show-options*)  printf '\n' ;;
# The strip draws the view indicator at its right edge, so the probe behind
# it has to answer deterministically or the tail would vary run to run.
# One client, window matching it: calm, mode auto.
*list-clients*)  printf '/dev/pts/0 161x64 alpha 1\n' ;;
*client_width*)  printf '161x64 161x63 latest on\n' ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux"

printf 'alpha\nbravo\ncharlie\ndelta\n' >"$SESSIONS"
printf '%%1\n%%2\n%%3\n' >"$PANES"
# Record: state window pane epoch notif SESSION: the session LAST, so a
# name containing a space is read back whole. notif is `-` when absent,
# never empty: an empty field collapses in the whitespace run and shifts
# everything after it.
# epoch 1 keeps ages stable and large.
st() { printf '%s 0 %s 1 %s %s\n' "$2" "$1" "${4:--}" "$3" \
  >"$T/run/mux/agent-state/global/${1#%}"; }
st %1 blocked alpha
st %2 working delta
# bravo and charlie have no agent at all: the fold candidates.

# render CURRENT BUDGET -> the strip, tmux format escapes and all.
# A PRIVATE TMPDIR FOR EVERY RENDER, so the leak assertion below can be about
# the render and nothing else. It used to count entries in the SHARED $TMPDIR
# before and after, which is a claim about the whole machine: `test/run` is
# PARALLEL and every other test's `mktemp -d` creates a directory in there, so
# any file one of them made during the window tripped it. It passed on timing
# alone and went red on ubuntu the moment an unrelated commit made two other
# tests slower. A global-state assertion in a concurrent suite is measuring
# the scheduler.
mkdir -p "$T/tmpprobe"
render() {
  env -u TMUX -u TMUX_PANE XDG_RUNTIME_DIR="$T/run" TMPDIR="$T/tmpprobe" \
    MUX_STRIP_WIDTH="$2" PATH="$T/bin:$PATH" \
    "$HERE/libexec/mux-agent-state-render" "$1" testclient 2>/dev/null
}
# The VISIBLE text: tmux #[...] directives carry no display width.
vis() { printf '%s' "$1" | sed 's/#\[[^]]*\]//g'; }
has() { case "$1" in *"$2"*) ;; *) fail "$3: want [$2] in [$(vis "$1")]" ;;
  esac; }
no_has() { case "$1" in *"$2"*) fail "$3: unwanted [$2] in [$(vis "$1")]" ;;
  esac; }

# --- UNWIRED: mux started an agent and has never heard from it ------------
# THE FIRST-RUN FAILURE, and the reason it needs a glyph of its own: install
# mux, start a session, and every chip reads `⚫`, which is also exactly what
# a plain shell looks like, so nothing says the hooks were never wired and the
# reasonable conclusion is that mux is broken.
#
# The signal is `@mux-agent` set on a pane with NO record for that session: a
# wired agent emits on SessionStart, so the absence of any record is the tell.
# Deliberately not a process check: tmux reports a live Claude pane's
# `#{pane_current_command}` as the SHELL, and `#{pane_start_command}` keeps
# naming the agent long after it exits, so neither can tell a running agent
# from a finished one (measured).
#
# Fields: pane id, @mux-agent, @mux-attention, window index, @mux-pin, tab
# text, session: the session LAST because a name may contain a space.
{ printf '%%1\t\t\t0\t\t0:w\tw\t@9\t\talpha\n'
  printf '%%2\t\t\t0\t\t0:w\tw\t@9\t\tdelta\n'
  printf '%%3\t1\t\t0\t\t0:w\tw\t@9\t\tcharlie\n'; } >"$PANES"
_o=$(vis "$(render delta 400)")
has "$_o" "$MUX_GLYPH_UNWIRED charlie" "charlie has an agent pane and no
record, so it must draw the unwired glyph rather than reading like a plain
shell, which is the whole first-run problem"

# AND IT DOES NOT FIRE FOR EVERYONE, which is the half that makes the glyph
# mean something: bravo has no record AND no agent pane, so it is genuinely
# agentless and stays `none`. Asserted separately because one "the strip
# changed" check passes with the condition inverted.
has "$_o" "$MUX_GLYPH_NONE bravo" "bravo has no agent pane, so it is agentless
rather than unwired: marking every recordless session would make the glyph
noise"

# AND IT SURVIVES REDUCTION. The fold tier collapses runs of agentless
# sessions to a count, and an unwired session must not disappear into one: it
# is the one chip the user needs to see. It breaks the run rather than joining
# it, which follows from the fold testing for `none` exactly.
_o=$(vis "$(render delta 46)")
has "$_o" "$MUX_GLYPH_UNWIRED" "the unwired glyph was folded away under
reduction, which hides the only thing telling the user why the strip is empty"
printf '%%1\n%%2\n%%3\n' >"$PANES"

# INSERTED HERE, NOT EARLIER, because the cases above share one `_o`
# across several assertions: a new case that re-renders in the middle
# of them silently re-points every later check at its own output, which
# is the positional hazard this suite already records about a fixture
# defined twice.
# --- A WORKER IS INVISIBLE TO THE HUMAN'S STRIP ---------------------------
# vicus's R2: a human surface must not report an agent owed elsewhere. A
# worker blocked on its SUPERVISOR would otherwise paint its whole session
# blocked, so one checkpoint makes a project look stuck.
#
# TWO ASSERTIONS, because the pane is excluded from TWO things and either
# alone leaves the session visibly wrong. Its RECORD must not speak for the
# session, and `@mux-agent` on it must not count either: filtering only the
# records would leave a worker-only session drawing the UNWIRED plug forever,
# which is the loudest glyph on the strip announcing the one agent the human
# was told to ignore.
{ printf '%%1\t\t\t0\t\t0:w\tw\t@9\t\talpha\n'
  printf '%%7\t1\tagent\t0\t\t0:w\tw\t@9\t\tbravo\n'; } >"$PANES"
agent_rec "$T/run/mux/agent-state/global/p7" blocked %7 100 bravo x
_o=$(vis "$(render alpha 400)")
no_has "$_o" "$MUX_GLYPH_BLOCKED bravo" "a worker blocked on its supervisor
painted the human's chip for bravo. That is the inversion R2 exists to
prevent, on the surface it names first."
no_has "$_o" "$MUX_GLYPH_UNWIRED bravo" "filtering the record alone left the
session drawing the UNWIRED plug, which is louder than the chip it replaced:
the pane has to be invisible to BOTH questions."
has "$_o" "$MUX_GLYPH_NONE bravo" "a session whose only agent is a worker must
read as agentless, which is what it is from the human's side"

# AND THE CONTROL: the same record with no attention declared DOES paint the
# chip, so the silence above is the marker's doing and not a broken fixture.
printf '%%1\t\t\t0\t\t0:w\tw\talpha\n%%7\t1\t\t0\t\t0:w\tw\tbravo\n' >"$PANES"
_o=$(vis "$(render alpha 400)")
has "$_o" "$MUX_GLYPH_BLOCKED bravo" "control: an undeclared blocked agent
must still reach the human, or the assertions above prove only that the
fixture is broken"
rm -f "$T/run/mux/agent-state/global/p7"
printf '%%1\n%%2\n%%3\n' >"$PANES"


# --- the widest tier: every session, with its age -------------------------
_o=$(vis "$(render delta 400)")
for _s in alpha bravo charlie delta; do
  has "$_o" "$_s" "full strip: missing $_s"
done
has "$_o" "$MUX_GLYPH_BLOCKED" "full strip: no blocked glyph"
# fmt_age renders a fixed 3-col field; epoch 1 pins it at the 99h ceiling.
# NOT a bare "d": that matches the "d" in "delta" and proves nothing.
case $_o in *99h*) ;; *) fail "full strip: no age field in [$_o]" ;; esac

# --- the narrowest tier: a bare count -------------------------------------
_o=$(vis "$(render delta 6)")
no_has "$_o" alpha "summary: still naming sessions"
has "$_o" "4" "summary: lost the session total"
has "$_o" "$MUX_GLYPH_BLOCKED" "summary: dropped the needs-you count"

# --- ONE sweep: the invariant at every width, and every tier reachable ----
# Dense across the range where the tiers actually change, plus a few wide
# samples. Swept rather than spot-checked because the boundaries are
# arithmetic, and a sample would sail straight past a hole between two tiers.
#
# Tier discrimination is ORDERED and uses marks that cannot occur otherwise:
# `·2·` is the fold, `◀`/`▶` the window edges, `99h` the age field.
# Testing for a bare "d" as the age marker matched the "d" in "delta", which is
# how this first passed while proving nothing.
_saw_age=0 _saw_noage=0 _saw_fold=0 _saw_edge=0 _saw_sum=0
_check() {
  _r=$(vis "$(render delta "$1")")
  [ -n "$_r" ] || fail "width $1: empty strip"
  case $_r in
    *"$MUX_GLYPH_BLOCKED"*|*alpha*) ;;
    *) fail "width $1: the blocked session vanished: [$_r]" ;;
  esac
  case $_r in
    *"·2·"*)   _saw_fold=1 ;;
    *"◀"*|*"▶"*) _saw_edge=1 ;;
    *99h*)                 _saw_age=1 ;;
    *alpha*)               _saw_noage=1 ;;
    *)                     _saw_sum=1 ;;
  esac
}
_w=1
while [ "$_w" -le 100 ]; do _check "$_w"; _w=$((_w + 1)); done
for _w in 140 200 400; do _check "$_w"; done

[ "$_saw_age"   -eq 1 ] || fail "the full (aged) tier is never selected"
# No "every session, no age" tier while agents run: the strip scrolls and
# keeps its ages instead (asserted with distinct ages below).
[ "$_saw_fold"  -eq 1 ] || fail "the fold-agentless tier is never selected"
[ "$_saw_edge"  -eq 1 ] || fail "the window tier is never selected"
[ "$_saw_sum"   -eq 1 ] || fail "the summary tier is never selected"

# --- reduction is MONOTONIC ------------------------------------------------
# A narrower budget must never produce a WIDER strip. Compared on visible
# length, which is what the budget is denominated in.
_prev=0
_w=1
while [ "$_w" -le 400 ]; do
  _len=$(printf '%s' "$(vis "$(render delta "$_w")")" | wc -m | tr -d ' ')
  [ "$_len" -ge "$_prev" ] || fail \
    "width $_w produced a shorter strip than a narrower budget"
  _prev=$_len
  _w=$((_w + 40))
done

# --- PARTIAL AGES: the most recent changes keep theirs --------------------
# Between every age and none, the K sessions whose state changed most
# recently keep their age, K being whatever the room allows. delta (2h)
# changed after alpha (10h), and sits AFTER the agentless run, so the fold
# tier's pick also proves the line count runs through folded sessions.
# Hours, so a slow sweep cannot tick an age over. While agents run, a tier
# that shows every session never shows NO age: the strip scrolls first, and
# the scrolled strip keeps its ages, the edge carrying the hidden sessions'
# newest one.
_now=$(date +%s)
printf 'blocked 0 %%1 %s - alpha\n' $((_now - 36000)) \
  >"$T/run/mux/agent-state/global/1"
printf 'working 0 %%2 %s - delta\n' $((_now - 7300)) \
  >"$T/run/mux/agent-state/global/2"
_full=$(printf '%s' "$(vis "$(render delta 400)")" | wc -m | tr -d ' ')
_saw_k2=0 _saw_k1=0 _saw_win_age=0 _saw_fold_age=0 _prevk=9 _prevt=9
_w=100
while [ "$_w" -ge 1 ]; do
  _r=$(vis "$(render delta "$_w")")
  _len=$(printf '%s' "$_r" | wc -m | tr -d ' ')
  _a=0 _d=0
  case $_r in *'alpha 10h'*) _a=1 ;; esac
  case $_r in *'delta  2h'*) _d=1 ;; esac
  _k=$((_a + _d))
  # An age K too generous would overflow. Measured in COLUMNS: a state
  # glyph draws 2 whatever its character count, so each is widened to XX
  # first. The render keeps one column of the budget back.
  _cols=$(printf '%s' "$_r" | sed "s/$MUX_GLYPH_BLOCKED/XX/g; \
    s/$MUX_GLYPH_WORKING/XX/g; s/$MUX_GLYPH_NONE/XX/g" | wc -m | tr -d ' ')
  [ "$_w" -lt 16 ] || [ "$_cols" -lt "$_w" ] \
    || fail "width $_w: ages overflowed the budget ($_cols): [$_r]"
  # One age is always the most recent one's, in every tier.
  [ "$_k" -ne 1 ] || [ "$_d" -eq 1 ] \
    || fail "width $_w: one age kept, and not the most recent: [$_r]"
  [ "$_k" -le "$_prevk" ] || case $_r in *'·2·'*) ;; *)
    fail "width $_w: narrower, yet more ages than before: [$_r]" ;; esac
  # Tiers only step DOWN as the width narrows: an age miscount must never
  # throw a strip that fitted ageless into the window tier.
  case $_r in
    *'·2·'*) _t=2 ;; *'◀'*|*'▶'*) _t=1 ;; *alpha*) _t=3 ;; *) _t=0 ;;
  esac
  [ "$_t" -le "$_prevt" ] \
    || fail "width $_w: a wider tier than a wider budget gave: [$_r]"
  _prevt=$_t
  case $_r in
    *'·2·'*)
      [ "$_k" -ge 1 ] || fail "width $_w: the fold dropped every age: [$_r]"
      _saw_fold_age=1 ;;
    *'◀'*|*'▶'*)
      case $_r in *'◀3 10h'*) [ "$_k" -eq 0 ] || _saw_win_age=1 ;; esac
      # An age is given up only for a chip: a lone chip keeps its own.
      case $_r in *alpha*|*bravo*|*charlie*) ;; *)
        [ "$_d" -eq 1 ] \
          || fail "width $_w: a lone chip lost its age for nothing: [$_r]"
      esac ;;
    *alpha*)
      _prevk=$_k
      case $_k in
        2) [ "$_len" -ge "$_full" ] || _saw_k2=1 ;;
        1) _saw_k1=1 ;;
        0) fail "width $_w: every session drawn, and no age: [$_r]" ;;
      esac ;;
  esac
  _w=$((_w - 1))
done
# K=2 short of the full strip: both live sessions aged, the agentless ones
# padded with no blank age field.
[ "$_saw_k2" -eq 1 ] || fail "no width keeps every live age without padding"
[ "$_saw_k1" -eq 1 ] || fail "no width keeps exactly the most recent age"
[ "$_saw_win_age" -eq 1 ] \
  || fail "the scrolled strip never kept an age with the hidden one's"
[ "$_saw_fold_age" -eq 1 ] || fail "the fold tier never keeps an age"
st %1 blocked alpha
st %2 working delta

# --- THE SCROLLED STRIP KEEPS ITS AGES -----------------------------------
# Seven idle agents whose states changed 2h, 4h ... 14h ago, current in the
# middle. Scrolled, the strip keeps every visible age while three chips fit;
# then gives ages up OLDEST first, and only for a chip; each edge carries
# the newest age it hides. Ages read from the chip text: `NAME  Nh`.
printf 'ant\nbee\ncat\ndog\nemu\nfox\ngnu\n' >"$SESSIONS"
: >"$PANES"
rm -f "$T"/run/mux/agent-state/global/*
_now=$(date +%s) _i=0
for _s in ant bee cat dog emu fox gnu; do
  _i=$((_i + 1))
  printf 'idle 0 %%%s %s - %s\n' "$_i" $((_now - _i * 7200 - 60)) "$_s" \
    >"$T/run/mux/agent-state/global/$_i"
done
_hrs() { case $1 in ant) echo 2 ;; bee) echo 4 ;; cat) echo 6 ;; dog) echo 8 ;;
  emu) echo 10 ;; fox) echo 12 ;; gnu) echo 14 ;; esac; }
_saw_all3=0 _saw_traded=0 _wn=0
_w=80
while [ "$_w" -ge 20 ]; do
  _r=$(vis "$(render dog "$_w")")
  _w=$((_w - 1))
  case $_r in *'◀'*|*'▶'*) ;; *) continue ;; esac
  _wn=$((_wn + 1))
  _vis= _first= _last= _nchip=0 _naged=0 _maxa=0 _minu=99
  for _s in ant bee cat dog emu fox gnu; do
    case $_r in *" $_s "*|*" $_s]"*) ;; *) continue ;; esac
    _nchip=$((_nchip + 1)); [ -n "$_first" ] || _first=$_s; _last=$_s
    _vis="$_vis $_s"
    case $_r in
      *" $_s  $(_hrs "$_s")h"*|*" $_s $(_hrs "$_s")h"*)
        _naged=$((_naged + 1))
        [ "$(_hrs "$_s")" -le "$_maxa" ] || _maxa=$(_hrs "$_s") ;;
      *) [ "$(_hrs "$_s")" -ge "$_minu" ] || _minu=$(_hrs "$_s") ;;
    esac
  done
  [ "$_maxa" -lt "$_minu" ] || fail "width $((_w + 1)): an older age kept \
over a newer one: [$_r]"
  [ "$_nchip" -ge 3 ] && [ "$_naged" -eq "$_nchip" ] && _saw_all3=1
  [ "$_nchip" -ge 3 ] && [ "$_naged" -lt "$_nchip" ] && _saw_traded=1
  # Each edge's age is the newest it hides.
  _lh=99 _rh=99 _side=l
  for _s in ant bee cat dog emu fox gnu; do
    case " $_vis " in *" $_s "*) _side=r; continue ;; esac
    if [ "$_side" = l ]; then
      [ "$(_hrs "$_s")" -ge "$_lh" ] || _lh=$(_hrs "$_s")
    else
      [ "$(_hrs "$_s")" -ge "$_rh" ] || _rh=$(_hrs "$_s")
    fi
  done
  case $_r in *'◀'[0-9]*' '*h*'│'*)
    _le=${_r#*◀}; _le=${_le%%h*}; _le=${_le##* }
    [ "$_le" = "$_lh" ] || fail "width $((_w + 1)): the left edge shows \
${_le}h, the newest it hides is ${_lh}h: [$_r]" ;;
  esac
  case $_r in *'h '[0-9]*'▶'*)
    _re=${_r%▶*}; _re=${_re% *}; _re=${_re%h}; _re=${_re##*[!0-9]}
    [ "$_re" = "$_rh" ] || fail "width $((_w + 1)): the right edge shows \
${_re}h, the newest it hides is ${_rh}h: [$_r]" ;;
  esac
done
[ "$_wn" -ge 10 ] || fail "only $_wn widths scrolled: the fixture broke"
[ "$_saw_all3" -eq 1 ] || fail "no scrolled width kept three chips aged"
[ "$_saw_traded" -eq 1 ] \
  || fail "no scrolled width gave up an age to keep three chips"

# --- NOTHING SETS A COLOUR ON THE BAR ITSELF ------------------------------
# A fixed fg on the bar's own background is unreadable on some theme (grey
# edge counts vanished on an orange bar). So text drawn on the bar takes
# the bar's own fg (dimmed to recede); a colour is allowed only on a tile
# of its own (a bg). Walks the style brackets in order: `default` returns
# to the bar, a bg= starts a tile. Widths 80..6 cover full, scrolled with
# edges, and the summary, plus the view chip at the end.
_bar_fg() {   # RENDER -> the offending bracket, if any
  printf '%s' "$1" | awk '{ n = split($0, p, "#\\[")
    for (i = 2; i <= n; i++) {
      st = substr(p[i], 1, index(p[i], "]") - 1)
      k = split(st, t, ","); fg = 0
      for (j = 1; j <= k; j++) {
        if (t[j] == "default") tile = 0
        else if (t[j] ~ /^bg=/) tile = (t[j] != "bg=default")
        else if (t[j] ~ /^fg=/ && t[j] != "fg=default") fg = 1 }
      if (fg && !tile) { print st; exit } } }'
}
_bw=80 _bn=0
while [ "$_bw" -ge 6 ]; do
  _bo=$(_bar_fg "$(render dog "$_bw")")
  [ -z "$_bo" ] || fail "width $_bw: a fixed colour on the bar: [$_bo]"
  _bn=$((_bn + 1)); _bw=$((_bw - 1))
done
[ "$_bn" -eq 75 ] || fail "bar colour walk covered $_bn widths, want 75"
# The checker itself: a grey on the bar is caught, a tiled colour is not.
[ -n "$(_bar_fg '#[default]#[fg=colour244]x')" ] \
  || fail "the bar-colour checker missed a grey on the bar"
[ -z "$(_bar_fg '#[default]#[fg=colour1,bg=colour2]x#[fg=colour3]y')" ] \
  || fail "the bar-colour checker flagged a colour on its own tile"

# --- AN EDGE COUNT PAGES THE STRIP (mux-click writes the page) -----------
# Each edge count is a click range naming the first session it hides
# (`p:r$ID`, ids as on chips: ant is $0 .. gnu $6). A page grows from that
# session its own way, so the next chips are exactly the hidden ones; the
# edge that now hides the CURRENT session wears its chip's body; a page
# clicked from another session, or naming a side that is not one, is
# dropped; a pivot no longer on the strip is ignored.
_pgf=$T/run/mux/strip-page/global/testclient
_names() { vis "$1" | grep -o -E '(ant|bee|cat|dog|emu|fox|gnu)[] ]' \
  | tr -d '] ' | tr '\n' ' '; }
_ids='ant bee cat dog emu fox gnu'
# _nth LIST N|last -> one word of a space-separated list; _nbr NAME +1|-1
# -> its neighbour in $_ids.
_nth() { printf '%s\n' "$1" | awk -v n="$2" \
  '{ print (n == "last") ? $NF : $n }'; }
_nbr() { printf '%s\n' "$_ids" | awk -v w="$1" -v d="$2" \
  '{ for (i = 1; i <= NF; i++) if ($i == w) print $(i + d) }'; }
_id_of() { _k=0; for _n in $_ids; do
  [ "$_n" = "$1" ] && { echo "\$$_k"; return; }; _k=$((_k + 1)); done; }
_PW=50
mkdir -p "${_pgf%/*}"
# _page CUR SIDE: page from CUR's strip toward SIDE (r|l) through the
# edge's own tag, and check the page starts (r) or ends (l) at the first
# session that edge hid, and that the edge now hiding CUR wears its chip.
_page() {
  rm -f "$_pgf"
  _base=$(render "$1" "$_PW")
  _tag=$(printf '%s' "$_base" | grep -o "range=user|p:$2"'[$][0-9]*' \
    | sed "s/.*p:$2//")
  _cur=$1 _sd=$2 _bl=$(_names "$_base")
  if [ "$_sd" = r ]; then _hid=$(_nbr "$(_nth "$_bl" last)" 1)
  else _hid=$(_nbr "$(_nth "$_bl" 1)" -1); fi
  [ -n "$_tag" ] && [ "$_tag" = "$(_id_of "$_hid")" ] || fail "$_cur: the \
$_sd edge pages from [$_tag], the first session it hides is $_hid: \
[$(vis "$_base")]"
  printf '%s %s %s\n' "$(_id_of "$_cur")" "$_sd" "$_tag" >"$_pgf"
  _o=$(render "$_cur" "$_PW")
  _ol=$(_names "$_o")
  [ "$(_nth "$_ol" 2)" != '' ] || fail "$_cur: a $_sd page shows under two \
chips: [$(vis "$_o")]"
  if [ "$_sd" = r ]; then _at=$(_nth "$_ol" 1); else _at=$(_nth "$_ol" last); fi
  [ "$_at" = "$_hid" ] || fail "$_cur: a $_sd page does not begin at \
$_hid: [$(vis "$_o")]"
  case " $_ol " in *" $_cur "*) fail "$_cur: the $_sd page kept the current \
session in view: [$(vis "$_o")]" ;; esac
  _mk='◀'; [ "$_sd" = r ] || _mk=''
  has "$_o" "#[fg=colour232,bg=colour231,bold]$_mk" "$_cur: the edge \
hiding the current session does not wear its chip"
  [ -f "$_pgf" ] || fail "$_cur: a valid page was dropped"
}
_page bee r
_page fox l
# A SWITCH KEEPS THE VIEW. dog's centred strip is recorded as its view;
# switching to a session in it redraws the same chips; switching to one it
# hides moves the view just far enough to show that session at the edge it
# was behind. The view outlives a page's session: a page clicked elsewhere
# stays while the current session is in it.
rm -f "$_pgf"
_base=$(render dog "$_PW")
_bl=$(_names "$_base")
# An edge's age stays plain, outside the bold: it is the quieter fact.
printf '%s' "$_base" | grep -q -E '#\[bold\]◀[0-9]+#\[nobold\] +[0-9]+[smhd]' \
  || fail "the left edge's age is bold or missing: [$_base]"
printf '%s' "$_base" | grep -q -E '[0-9]+[smhd] #\[bold\][0-9]+▶#\[nobold\]' \
  || fail "the right edge's age is bold or missing: [$_base]"
[ "$(cat "$_pgf" 2>/dev/null)" = '$3 b $3' ] || fail "a scrolled strip \
recorded [$(cat "$_pgf" 2>/dev/null)] as its view, want [\$3 b \$3]"
_in=$(_nbr dog 1)
case " $_bl " in *" $_in "*) ;; *) fail "view fixture: $_in is not beside \
dog in [$(vis "$_base")]" ;; esac
_o=$(render "$_in" "$_PW")
[ "$(_names "$_o")" = "$_bl" ] || fail "switching to $_in, in view, moved \
the strip: [$(vis "$_o")], was [$(vis "$_base")]"
case $(vis "$_o") in *"[✅ $_in]"*) ;; *) fail "switching to $_in did not \
mark it current: [$(vis "$_o")]" ;; esac
# From one end's view to a session hidden mid-list (not at an end, where
# centring would look the same): it comes in at the edge it was behind.
for _sw in ant:emu:last gnu:bee:1; do
  _fr=${_sw%%:*}; _to=${_sw#*:}; _at=${_to#*:}; _to=${_to%:*}
  rm -f "$_pgf"; _fv=$(_names "$(render "$_fr" "$_PW")")
  case " $_fv " in *" $_to "*) fail "view fixture: $_to is in $_fr's view \
[$_fv]" ;; esac
  _o=$(render "$_to" "$_PW")
  [ "$(_nth "$(_names "$_o")" "$_at")" = "$_to" ] || fail "switching from \
$_fr to hidden $_to did not bring it in at its edge: [$(vis "$_o")]"
  # and from there it holds: a neighbour in view keeps the new view
  _nv=$(_names "$_o"); _nb=$(_nbr "$_to" 1)
  [ "$_at" = 1 ] || _nb=$(_nbr "$_to" -1)
  [ "$(_names "$(render "$_nb" "$_PW")")" = "$_nv" ] || fail "after \
revealing $_to, switching to $_nb moved the strip"
done
_rt=$(printf '%s' "$_base" | grep -o 'range=user|p:r\$[0-9]*' | sed 's/.*p:r//')
[ -n "$_rt" ] || fail "page fixture: dog's strip has no right edge tag"
# A right page clicked from ant: from dog (hidden behind its left edge) the
# view comes back just far enough: dog first.
printf '$0 r %s\n' "$_rt" >"$_pgf"
_o=$(render dog "$_PW")
[ "$(_nth "$(_names "$_o")" 1)" = dog ] || fail "a page from another \
session left dog hidden or centred it: [$(vis "$_o")]"
# The same page, from a session it shows: kept as clicked.
_pg=$(_names "$(printf '$0 r %s\n' "$_rt" >"$_pgf"; render ant "$_PW")")
_in=$(_nth "$_pg" 1)
printf '$0 r %s\n' "$_rt" >"$_pgf"
[ "$(_names "$(render "$_in" "$_PW")")" = "$_pg" ] || fail "a page clicked \
from another session moved when the switch landed in it"
# Ignored: a view with no side, a pivot gone (centred on dog again).
printf '$3 x %s\n' "$_rt" >"$_pgf"
[ "$(render dog "$_PW")" = "$_base" ] || fail "a view with no side was used"
[ "$(cat "$_pgf")" = '$3 b $3' ] || fail "a view with no side was not \
replaced: [$(cat "$_pgf")]"
printf '$3 r $99\n' >"$_pgf"
[ "$(render dog "$_PW")" = "$_base" ] \
  || fail "a page whose pivot is gone moved the strip"
rm -rf "${_pgf%/*/*}"
no_has "$_base" "bg=colour231,bold]" "control: unpaged, an edge wore \
the current chip"

# --- WITH NO AGENT TO AGE, the padding goes before anything folds ---------
# Every session agentless: the full strip pads each chip for an age it
# cannot have, and dropping that padding is the first step, not a fold.
printf 'ant\nbee\ncat\ndog\n' >"$SESSIONS"
rm -f "$T"/run/mux/agent-state/global/*
# The narrowest width that draws them unpadded must be the one they FILL
# (columns = width - 1, the render's own margin): folding any earlier
# would leave a width where they fit and were folded anyway.
_unp= _ucols=
_w=60
while [ "$_w" -ge 20 ]; do
  _r=$(vis "$(render dog "$_w")")
  case $_r in
    *'·'[0-9]*'·'*|*'◀'*|*'▶'*) ;;
    *' ant │ '*)
      case $_r in *'ant     '*) ;; *)
        _unp=$_w
        _ucols=$(printf '%s' "$_r" | sed "s/$MUX_GLYPH_NONE/XX/g" \
          | wc -m | tr -d ' ') ;;
      esac ;;
  esac
  _w=$((_w - 1))
done
[ -n "$_unp" ] \
  || fail "an agentless strip folded before it dropped its age padding"
[ "$_ucols" -eq $((_unp - 1)) ] || fail "an agentless strip folded at \
$((_unp - 1)) columns, where its unpadded chips ($_ucols) still fit"
printf 'alpha\nbravo\ncharlie\ndelta\n' >"$SESSIONS"
printf '%%1\n%%2\n%%3\n' >"$PANES"
st %1 blocked alpha
st %2 working delta

# --- the view indicator is FIXED FURNITURE at the right edge --------------
# It is drawn by this script rather than as its own status-left segment so its
# width comes out of the SAME budget the tiers spend: a second #() appended
# by tmux would be invisible to them and would silently push the strip past
# status-right-length. Two things follow, and both are contract:
#
#   it is present at EVERY width, including the summary floor, so the bar never
#   changes width as tension comes and goes; and
#   reduction never eats it, because it is not a chip that may be dropped.
#
# (Below about ten columns the summary tier is already at its own floor and
# cannot compress further, so the total exceeds a budget that small. That is
# the pre-existing floor, not something the indicator introduced.)
_w=400
while [ "$_w" -ge 10 ]; do
  _r=$(vis "$(render delta "$_w")")
  case $_r in
    *"✱"*) ;;
    *) fail "width $_w: the view indicator was dropped: [$_r]" ;;
  esac
  _w=$((_w - 1))
done
# ... and it is the LAST thing on the strip, after a separator.
_edge=$(vis "$(render delta 400)")
case $_edge in
  *"│✱") ;;
  *) fail "the indicator is not at the right edge: [$_edge]" ;;
esac

# --- the current session is the one marked ---------------------------------
_o=$(render alpha 400)
case $_o in *"underscore"*) ;; *) fail "no current-session chip drawn" ;; esac

# --- `mux hide` drops a session from THIS client's strip only --------------
mkdir -p "$T/run/mux-exclude"
printf 'charlie\n' >"$T/run/mux-exclude/testclient"
_o=$(vis "$(render delta 400)")
no_has "$_o" charlie "hidden session still on the strip"
has "$_o" bravo "hiding one session dropped another"
# ... and another client is unaffected: the set is keyed per client.
_o2=$(vis "$(env -u TMUX XDG_RUNTIME_DIR="$T/run" MUX_STRIP_WIDTH=400 \
  PATH="$T/bin:$PATH" "$HERE/libexec/mux-agent-state-render" delta other)")
has "$_o2" charlie "hiding leaked to another client"
rm -f "$T/run/mux-exclude/testclient"

# --- a FAILED pane query must never read as "every pane died" --------------
# This script uses a bare `tmux`, so it inherits its server from $TMUX. Run
# from a shell without one (over ssh, from a cron, or by hand to see what the
# strip says), it asks tmux's DEFAULT socket, which usually has no server, so
# list-panes errors and returns nothing. Treating that as truth meant every
# recorded pane looked dead and the prune deleted EVERY agent's state on the
# real server. It did exactly that on a live machine, from one diagnostic run.
#
# Destroying state on a failed READ is the worst response available, so an
# empty pane list is refused rather than believed.
cat >"$T/bin/tmux.broken" <<'EOF'
#!/bin/sh
case "$*" in
*list-panes*) echo "error connecting to /tmp/tmux-1000/default" >&2; exit 1 ;;
*session_id*)    awk '{ print "$" (NR - 1) " " $0 }' "$SESSIONS" ;;
*list-sessions*) cat "$SESSIONS" ;;
*show-options*)  printf '\n' ;;
*list-clients*)  printf '/dev/pts/0 161x64 alpha 1\n' ;;
*client_width*)  printf '161x64 161x63 latest on alpha\n' ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux.broken"
st %1 blocked alpha
st %2 working delta
_kept=$(ls "$T/run/mux/agent-state/global" | tr '\n' ' ')
cp "$T/bin/tmux.broken" "$T/bin/tmux"
render delta 400 >/dev/null 2>&1 || true
_after=$(ls "$T/run/mux/agent-state/global" 2>/dev/null | tr '\n' ' ')
[ "$_after" = "$_kept" ] \
  || fail "a failed pane query pruned state: had [$_kept] left [$_after]"
# Put the working stub back for everything below.
cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
case "$*" in
*session_id*)    awk '{ print "$" (NR - 1) " " $0 }' "$SESSIONS" ;;
*list-sessions*) cat "$SESSIONS" ;;
*list-panes*)    cat "$PANES" ;;
*show-options*)  printf '\n' ;;
*list-clients*)  printf '/dev/pts/0 161x64 alpha 1\n' ;;
*client_width*)  printf '161x64 161x63 latest on alpha\n' ;;
# The queue flush asks the server and the pane's class: an agent pane
# takes messages. The server is 5.5 (the queue's stamp, mux-deliver_lib).
*@mux-control*)  printf '5.5\tagent\t\n' ;;
*'#{pid}.#{start_time}'*) printf '5.5\n' ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux"

# --- a dead pane's state file is pruned ------------------------------------
# A killed agent never fires its Stop hook, so nothing else removes these; a
# phantom would keep reporting state for a pane that is gone.
st %9 blocked ghost
[ -f "$T/run/mux/agent-state/global/9" ] || fail "setup: no phantom to prune"
render delta 400 >/dev/null
[ -f "$T/run/mux/agent-state/global/9" ] \
  && fail "a state file for a dead pane survived the render"
# ... and a LIVE pane's file is untouched.
[ -f "$T/run/mux/agent-state/global/1" ] || fail "pruned a live pane's state"

# A QUEUE OUTLIVES ITS PANE NUMBER (mux-deliver_lib): it is in $MUX_STATE,
# and a message for a pane that closed under THIS server is settled as
# dropped, with its reason, never silently removed. An empty queue of a
# dead pane goes, with its retry mark; a live pane's stays.
_qr=$T/state/send-queue/global
mkdir -p "$_qr/9" "$_qr/1"
printf '1 5.5 9 -\nghost\t0\tmain\nfor a closed pane' >"$_qr/9/3"
: >"$_qr/9/.kick"; : >"$_qr/1/.kick"
render delta 400 >/dev/null
[ ! -e "$_qr/9/3" ] || fail "a closed pane's message was left queued"
_qdf=$(cut -d' ' -f1,2,4,5 "$_qr/.done" 2>/dev/null || true)
[ "$_qdf" = '3 dropped 9 pane-gone' ] \
  || fail "a closed pane's message has no fate: [$_qdf]"
render delta 400 >/dev/null
[ ! -e "$_qr/9" ] \
  || fail "a dead pane's queue survived: [$(ls -A "$_qr/9" | tr '\n' ' ')]"
[ -f "$_qr/1/.kick" ] || fail "pruned a live pane's queue"
rm -f "$_qr/.done"

# A QUEUED MESSAGE IS NEVER GIVEN UP: one held on a pane that then sat idle
# (its flush found the queue locked, or a draft) is retried by the render,
# not left for an idle that may never come. Not while the pane is blocked,
# not while its idle is fresh or a send just went in, and once per 30s.
rm -f "$_qr/1/.kick"
printf '1 5.5 1 -\nalpha\t0\tmain\nheld text' >"$_qr/1/5"
_rqs=$T/run/mux/agent-state/global/1
render delta 400 >/dev/null
[ ! -e "$_qr/1/.kick" ] || fail "a BLOCKED pane's queue was flushed"
printf '%s 0 %%1 %s - alpha\n' idle "$(date +%s)" >"$_rqs"
render delta 400 >/dev/null
[ ! -e "$_qr/1/.kick" ] || fail "a fresh idle's queue was retried at once"
st %1 idle alpha
date +%s >"$_rqs.sent"
render delta 400 >/dev/null
[ ! -e "$_qr/1/.kick" ] || fail "retried a queue a send had just served"
rm -f "$_rqs.sent"
_rqk=$(($(date +%s) - 5))
echo "$_rqk" >"$_qr/1/.kick"
render delta 400 >/dev/null
[ "$(cat "$_qr/1/.kick")" = "$_rqk" ] \
  || fail "a queue retried 5s ago was retried again: $(cat "$_qr/1/.kick")"
rm -f "$_qr/1/.kick"
render delta 400 >/dev/null
[ -e "$_qr/1/.kick" ] || fail "an idle pane's held queue was not retried"
# The flush it started DELIVERS (and its lock is gone when it exits).
_rqn=0
while [ "$_rqn" -lt 100 ]; do
  [ -e "$_qr/1/5" ] || [ -e "$_qr/1.lock" ] || break
  sleep 0.1; _rqn=$((_rqn + 1))
done
[ ! -e "$_qr/1/5" ] || fail "the retried flush did not deliver the message"
_rqf=$(cut -d' ' -f1,2,4 "$_qr/.done" 2>/dev/null || true)
[ "$_rqf" = '5 delivered 1' ] || fail "the retried message's fate: [$_rqf]"
rm -f "$_qr/.done" "$_qr/1/.kick" "$_rqs.sent" "$_rqs.turn" "$_rqs.why"
st %1 blocked alpha

# --- the render KEEPS NO SCRATCH, and that is a bug fix -------------------
# It has to measure the strip's WIDTH before drawing it, so the records exist
# before the output does. Two earlier shapes both failed:
#
#   mktemp         unique per render, so no render disturbed another, and an
#                  anonymous /tmp/tmp.XXXXXXXXXX is indistinguishable from
#                  every other program's scratch once leaked, so nothing could
#                  prune it. 674 were counted on one box.
#   a fixed name   prunable, and WRONG: this runs per client every
#                  status-interval AND again on every redraw a session switch
#                  forces, so two renders for one client overlap routinely and
#                  shared one pair of files.
#
# The records live in a VARIABLE now, which is private to the process by
# construction. Asserted as an ABSENCE, in both candidate locations, because
# the bug either shape would reintroduce is a FILE existing at all.
_rd=$T/run/mux/render
render delta 400 >/dev/null
[ ! -d "$_rd" ] || [ "$(ls -1 "$_rd" | wc -l)" -eq 0 ] \
  || fail "the render left scratch under the runtime dir: [$(ls "$_rd")].
It keeps its records in a variable; a file there is a shape that can be
shared between two concurrent renders of one client."
# EVERY render in this file has run by now and they all shared that TMPDIR,
# so emptiness is a stronger claim than the before/after count ever made.
[ "$(ls -1A "$T/tmpprobe" | wc -l)" -eq 0 ] \
  || fail "a render wrote into \$TMPDIR: [$(ls -1A "$T/tmpprobe")].
An anonymous scratch file is the one shape nothing can prune once it leaks."

# TWO RENDERS OF THE SAME STATE ARE IDENTICAL. Guards accumulation whatever
# holds the records: appending without resetting makes the strip CHANGE, and
# "changed" rather than "grew" is deliberate, since extra records can also
# make it SHRINK by pushing it into a narrower reduction tier.
_n1=$(render delta 400); _n2=$(render delta 400)
[ "$_n1" = "$_n2" ] || fail "the strip changed between two renders of the same
state (${#_n1} -> ${#_n2}), so the records are accumulating"

# --- CONCURRENT RENDERS OF ONE CLIENT: the regression ----------------------
# THE LIVE DEFECT, reported as the bar duplicating entries, then wiping out,
# and healing itself. With a shared fixed-name scratch, two overlapping
# renders interleaved their appends (a session drawn twice) and the first to
# finish REMOVED the files the second was still reading (short, or blank).
# Measured before the fix: 44 of 50 concurrent renders wrong, strips up to
# 2.5x too long. Self-healing, because the next render that did not overlap
# was right, which is what made it read as a drawing glitch rather than a bug.
#
# EVERY render must equal the single-run answer, not merely be non-empty: a
# count-based assertion passes on a strip that drew the wrong sessions.
_truth=$(render delta 400)
mkdir -p "$T/conc"
_i=0
while [ "$_i" -lt 6 ]; do
  _i=$((_i + 1))
  _j=0
  while [ "$_j" -lt 4 ]; do
    _j=$((_j + 1))
    render delta 400 >"$T/conc/$_i.$_j" &
  done
  wait
done
_bad=0 _tot=0
for _f in "$T/conc"/*; do
  _tot=$((_tot + 1))
  [ "$(cat "$_f")" = "$_truth" ] || _bad=$((_bad + 1))
done
[ "$_tot" -eq 24 ] || fail "precondition: $_tot of 24 concurrent renders ran,
so this proves less than it claims"
[ "$_bad" -eq 0 ] || fail "$_bad of $_tot CONCURRENT renders of one client
disagreed with the single-run strip. Two renders are sharing mutable state,
which is what made the bar duplicate entries and then blank itself."

# --- `humming` reaches the strip, and the sidecars survive the prune -------
# A GEAR, NOT THE CHECK, for a session whose turn ended with work it started
# still running. "done" is the misleading word and `✅` the misleading glyph.
st %3 idle charlie
_o=$(render charlie 400)
has "$_o" "$MUX_GLYPH_IDLE" "precondition: a plain idle session draws a check"
# The age text, read off the IDLE chip BEFORE the sidecar exists: the fixture
# pins epoch 1 so every age is the same large value, which makes this exact
# and needs no arithmetic.
_agepat="s/.*charlie *\\([0-9][0-9]*[a-z]\\).*/\\1/p"
_age=$(vis "$_o" | sed -n "$_agepat")
[ -n "$_age" ] || fail "precondition: no age on an idle chip to compare with"

sleep 30 & _sjob=$!
printf '%s\n' "$_sjob" >"$T/run/mux/agent-state/global/3.hum"
_o=$(render charlie 400)
has "$_o" "$MUX_GLYPH_HUMMING" "a session with live background work must draw
the gear: the colour says ready, the glyph says something is still running"

# AND IT CARRIES ITS AGE, like every other live state. How long a job has been
# running is the useful half ("still going after 5m" reads very differently
# from "just started"), and the age is drawn from a HARDCODED state list, so a
# new state silently loses it: measured, the first version rendered
# `⚙️ charlie` with an empty age column. Asserted by WIDTH against the same
# session drawn idle, because both carry the same name and the same age, so a
# dropped field is the only thing that can make them differ.
# PULLED OUT OF THE HUMMING CHIP ITSELF, not matched loosely across the strip.
# The first version globbed `*gear charlie*AGE*`, which any LATER chip's age
# satisfies: the fixture's other sessions carry the same age, so the mutation
# SURVIVED and the assertion read as coverage. Only spaces may sit between the
# name and its age, which is what makes the absence detectable.
_hpat="s/.*$MUX_GLYPH_HUMMING charlie *\\([0-9][0-9]*[a-z]\\).*/\\1/p"
_hage=$(vis "$_o" | sed -n "$_hpat")
[ "$_hage" = "$_age" ] || fail "the humming chip dropped its age (idle shows
[$_age], humming shows [$_hage]): the age is drawn from a HARDCODED list of
states and a new one silently loses it. Measured: the first version rendered
the gear with an empty age column."

# AND IT CARRIES A CHIP LOOK OF ITS OWN, which is the SECOND hardcoded
# per-state list behind this one chip and was missed when the first was fixed.
# `_style` maps a state to a style and an accent, and its `*)` arm is the dim
# `unknown` look: a bare fg and NO bg. So a new state does not render wrongly,
# it renders as the colour reserved for "mux cannot say", which is how this
# shipped. MEASURED LIVE on a real session: `#[fg=colour250]` with no
# background, indistinguishable from an agentless chip, while every other live
# state draws a filled one.
#
# READ OFF AN ORDINARY CHIP, NOT THE CURRENT ONE, which is the whole reason
# this needs its own render: `render CURRENT ...` makes charlie the CURRENT
# session, whose body is deliberately white on every theme so that "where am
# I" never rides on a hue, and whose state colour lives in the FRAME instead.
# Extracting a bg from that chip reads `fg=colour232` and proves nothing.
_sty() { printf '%s' "$1" | sed -n \
  "s/.*#\\[\\([^]]*\\)\\] $2 charlie.*/\\1/p"; }
_bg() { printf '%s' "$1" | sed -n 's/.*\(bg=[^],]*\).*/\1/p'; }
_hsty=$(_sty "$(render alpha 400)" "$MUX_GLYPH_HUMMING")
case ${_hsty:-} in
  *bg=*) ;;
  *) fail "the humming chip carries no background: [$_hsty]. It fell through
_style's \`*)\` arm to the dim UNKNOWN look, so a session that is ready with
work still running draws as one mux knows nothing about." ;;
esac

# AND THE CONTROL, which is what makes the gear the sidecar's doing rather
# than a fixture that cannot fail: the OTHER idle sessions still draw a check.
kill "$_sjob" 2>/dev/null; wait "$_sjob" 2>/dev/null || true
_o=$(render charlie 400)
has "$_o" "$MUX_GLYPH_IDLE" "with the job gone the strip must go back to the
check with nothing re-emitted, or the mark never clears"
no_has "$_o" "$MUX_GLYPH_HUMMING" "the gear outlived the work it stood for"

# AND IT IS NOT IDLE'S BACKGROUND, asserted separately from "it has one"
# because the two mutations are different bugs and one "they differ" check
# kills neither: a chip painted exactly like idle is a state whose only cue is
# the glyph, and a chip with no bg at all is the bug above. The brief was one
# hue at two depths, not one chip at two glyphs. Taken from the SAME session
# now that its job has gone, so nothing is added to the fixture: a case
# inserted mid-file re-points every later assertion, which this suite has
# already paid for.
_isty=$(_sty "$(render alpha 400)" "$MUX_GLYPH_IDLE")
[ -n "$(_bg "$_isty")" ] || fail "precondition: no idle bg to compare against
(idle style read as [$_isty])"
[ "$(_bg "$_hsty")" != "$(_bg "$_isty")" ] || fail "humming and idle draw the
same background [$(_bg "$_hsty")], so the only thing separating 'done' from
'still running' is the glyph."

# --- THE PRUNE WAS DELETING SIDECARS, which is a bug this change found -----
# The prune reads every file in the record directory, and a sidecar parses
# with an EMPTY pane: `*" $pane "*` then asks whether the live list contains
# two adjacent spaces, it does not, and the file was REMOVED. Measured: a
# directory holding `1`, `1.beat` and `1.hum` came back from one render
# holding `1`.
#
# THE CONSEQUENCE WAS NOT THEORETICAL. The strip renders every
# status-interval, so the 0.49 beat mark never survived two seconds and a
# second beat could never find the first. That is exactly why these notes
# record "zero beat corroborated lines in two days of logs, on two boxes"
# while the path corroborates first time when driven directly.
printf '%s\n' 1 >"$T/run/mux/agent-state/global/3.beat"
printf '%s\n' 999999 >"$T/run/mux/agent-state/global/3.hum"
printf '%s\n' 4 >"$T/run/mux/agent-state/global/3.turn"
printf '%s\n' '1 - 1' >"$T/run/mux/agent-state/global/3.stale"
render charlie 400 >/dev/null
[ -f "$T/run/mux/agent-state/global/3.beat" ] \
  || fail "a render DELETED the beat sidecar of a live pane. The strip draws
every status-interval, so the corroboration mark can never survive long
enough for a second beat to find it."
[ -f "$T/run/mux/agent-state/global/3.hum" ] \
  || fail "a render deleted the humming sidecar of a live pane"
[ -f "$T/run/mux/agent-state/global/3.turn" ] \
  || fail "a render deleted the turn sidecar of a live pane (wait --id)"
[ -f "$T/run/mux/agent-state/global/3.stale" ] \
  || fail "a render deleted the stale sighting of a live pane"

# AND A DEAD PANE'S SIDECARS GO WITH ITS RECORD, or pruning leaves orphans
# that nothing will ever collect. %9 is in no live pane list.
st %9 idle charlie
printf '%s\n' 1 >"$T/run/mux/agent-state/global/9.beat"
printf '%s\n' 2 >"$T/run/mux/agent-state/global/9.hum"
printf '%s\n' 3 >"$T/run/mux/agent-state/global/9.turn"
printf '%s\n' '1 - 1' >"$T/run/mux/agent-state/global/9.stale"
render charlie 400 >/dev/null
[ ! -e "$T/run/mux/agent-state/global/9" ] \
  || fail "precondition: the dead pane's record was not pruned, so the
sidecar assertion below proves nothing"
[ ! -e "$T/run/mux/agent-state/global/9.hum" ] \
  || fail "the record was pruned and its sidecar was left behind"
[ ! -e "$T/run/mux/agent-state/global/9.beat" ] \
  || fail "the record was pruned and its beat sidecar was left behind"
[ ! -e "$T/run/mux/agent-state/global/9.turn" ] \
  || fail "the record was pruned and its turn sidecar was left behind"
[ ! -e "$T/run/mux/agent-state/global/9.stale" ] \
  || fail "the record was pruned and its stale sighting was left behind"

# --- B: A TURN THAT ENDED WITH NO HOOK is ended on the bar's timer -------
# An interrupt fires no hook. A `working` record whose agent shows no busy
# marker on a second sighting (no /proc here, so no CPU) is ended through
# emit, with that as its cause; one still showing the marker is left. The
# stub in force, plus the pane's process and screen.
mkdir -p "$T/sbin"
sed 's|^case "\$\*" in$|&\
*"#{pane_pid}"*) printf "%s\\n" "${PANEPID:-}" ;;\
*capture-pane*) cat "${SCREEN:-/dev/null}" ;;|' "$T/bin/tmux" >"$T/sbin/tmux"
chmod +x "$T/sbin/tmux"
grep -q 'capture-pane' "$T/sbin/tmux" \
  || fail "B: the stub was not extended: $(head -5 "$T/sbin/tmux")"
t_fake_agent claude
( exec "$T/bin/claude" 120 ) &
_SAP=$!
t_trap "kill $_SAP 2>/dev/null || :"
_sd=$T/run/mux/agent-state/global
_sn=$(date +%s)
printf 'working 0 %%3 %s - charlie\n' "$((_sn - 60))" >"$_sd/3"
printf '%s ? %s\n' "$((_sn - 4))" "$((_sn - 60))" >"$_sd/3.stale"
printf '  esc to interrupt\n' >"$T/screen"
srender() {
  env TMUX=/tmp/fake/global,0,0 PANEPID="${_SPID:-$_SAP}" \
    SCREEN="$T/screen" \
    MUX_HUM_PROC="$T/noproc" MUX_SHARE="$HERE/share" MUX_DIR="$T/conf" \
    XDG_RUNTIME_DIR="$T/run" MUX_LOG="$T/log" MUX_AUDIT=none \
    PATH="$T/sbin:$T/bin:$PATH" \
    "$HERE/libexec/mux-agent-state-render" charlie testclient \
    >/dev/null 2>&1 || :
}
srender
[ "$(cut -d' ' -f1 "$_sd/3")" = working ] \
  || fail "B: a record whose agent shows its busy marker was ended"
printf '%s ? %s\n' "$((_sn - 4))" "$((_sn - 60))" >"$_sd/3.stale"
# A draft in the box: the absent marker proves nothing (left working).
printf '\342\224\200\n\342\235\257 draft\n\342\224\200\n' >"$T/screen"
srender
[ "$(cut -d' ' -f1 "$_sd/3")" = working ] \
  || fail "B: a turn with a draft in its box was ended: $(cat "$_sd/3")"
printf '%s ? %s\n' "$((_sn - 4))" "$((_sn - 60))" >"$_sd/3.stale"
printf '\342\224\200\n\342\235\257 \n\342\224\200\n' >"$T/screen"
srender
kill "$_SAP" 2>/dev/null || :
t_trap :
[ "$(cut -d' ' -f1 "$_sd/3")" = idle ] \
  || fail "B: a turn that ended unheard was left working: $(cat "$_sd/3")"
[ "$(sed -n 1p "$_sd/3.why")" = 'Stale -' ] \
  || fail "B: the ended turn does not name its cause: $(cat "$_sd/3.why")"
rm -f "$_sd/3.why" "$_sd/3.stale"

# --- B2: A PROMPT NO HOOK REPORTED is read off the screen ----------------
# agy fires no hook at a permission prompt; its `ask` marker on a working
# pane makes it blocked, with the agent's pid in `.ask`, and the marker
# leaving (approved or refused) makes it working again.
t_fake_agent agy
( exec "$T/bin/agy" 120 ) &
_SPID=$!
t_trap "kill $_SPID 2>/dev/null || :"
printf 'working 0 %%3 %s - charlie\n' "$((_sn - 60))" >"$_sd/3"
printf 'Run this command?\nesc to cancel  \342\232\221 1 needs you\n' \
  >"$T/screen"
srender
[ "$(cut -d' ' -f1 "$_sd/3")" = blocked ] \
  || fail "B2: a prompt on screen was not read as blocked: $(cat "$_sd/3")"
[ "$(sed -n 1p "$_sd/3.why")" = 'Screen -' ] \
  || fail "B2: the prompt does not name its cause: $(cat "$_sd/3.why")"
[ "$(cat "$_sd/3.ask" 2>/dev/null)" = "$_SPID" ] \
  || fail "B2: .ask does not hold the agent at the prompt: \
[$(cat "$_sd/3.ask" 2>/dev/null)]"
srender
[ "$(cut -d' ' -f1 "$_sd/3")" = blocked ] \
  || fail "B2: a prompt still on screen was cleared: $(cat "$_sd/3")"
printf '\342\224\200\n> \n\342\224\200\nesc to cancel\n' >"$T/screen"
srender
[ "$(cut -d' ' -f1 "$_sd/3")" = working ] \
  || fail "B2: a prompt gone from the screen left it blocked: $(cat "$_sd/3")"
[ ! -e "$_sd/3.ask" ] || fail "B2: the prompt's .ask outlived it"
grep -q 'blocked -> working via screen' "$T/log" \
  || fail "B2: the unblock was not logged with its cause"
kill "$_SPID" 2>/dev/null || :
t_trap :
_SPID=
rm -f "$_sd/3.why" "$_sd/3.stale"

# --- a chip's CLICK RANGE carries the session ID, never the name ---------
# tmux keeps only the first 15 bytes of a range's user string (measured on
# 3.6), so `s:vicus-titan-arch` reached mux-click as `s:vicus-titan-a` and
# the chip could never be clicked. The id is what the range must carry; the
# NAME is still what the chip draws. The stub numbers sessions in file order,
# so the long name below, third in the list, is `$2`.
printf 'alpha\ndelta\nvicus-titan-arch\n' >"$SESSIONS"
_o=$(render alpha 400)
has "$_o" 'range=user|s:$2]' "the long name's chip is not ranged by its id"
case $_o in
  *'range=user|s:vicus'*) fail "a chip range carries a NAME, which tmux \
truncates past 15 bytes: [$_o]" ;;
esac
has "$(vis "$_o")" 'vicus-titan-arch' "the chip no longer draws the full name"

# --- the strip is sized to the CLIENT, less what the bar holds ---------------
# status-right-length alone let eight sessions fill a 161-column bar and left
# the window list no room. With the client width passed ($3), the strip takes
# what is left after the left side and the pinned windows, and scrolls (the
# edge counts) when that is not enough.
SETLOG=$T/setlog; CLIENTW=$T/clientw; RANKLOG=$T/ranklog
export SETLOG CLIENTW RANKLOG
cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
case "$*" in
*set-option*@mux-rank*|*set-option*@mux-wglyph*)
  printf '%s\n' "$*" >>"$RANKLOG" ;;
*set-option*)    printf '%s\n' "$*" >>"$SETLOG" ;;
*'-F #{client_width}') cat "$CLIENTW" 2>/dev/null ;;
*session_id*)    awk '{ print "$" (NR - 1) " " $0 }' "$SESSIONS" ;;
*list-sessions*) cat "$SESSIONS" ;;
*list-panes*)    cat "$PANES" ;;
*status-right-length*) printf '%s\n' "${SRL:-}" ;;
*show-options*)  printf '\n' ;;
*list-clients*)  printf '/dev/pts/0 161x64 alpha 1\n' ;;
*client_width*)  printf '161x64 161x63 latest on alpha\n' ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux"
# rw CURRENT CLIENTWIDTH NAMECUT LEFTWIDTH: render as the status line does,
# with no MUX_STRIP_WIDTH, so the client width is what decides.
rw() {
  env -u TMUX -u TMUX_PANE -u MUX_STRIP_WIDTH XDG_RUNTIME_DIR="$T/run" \
    TMPDIR="$T/tmpprobe" PATH="$T/bin:$PATH" \
    "$HERE/libexec/mux-agent-state-render" "$1" testclient "$2" "$3" "$4" \
    2>"$T/rw.err" || fail "the render exited $? for [$*]: $(cat "$T/rw.err")"
}
# CHARACTERS IN ANY LOCALE: awk's length() counts bytes under C (the macOS
# runner) and characters under UTF-8, so continuation bytes are dropped first.
cols() { vis "$1" | LC_ALL=C awk '{ gsub(/[\200-\277]/, "")
  print length($0) }'; }
rm -f "$T"/run/mux/agent-state/global/*
printf 'alpha\nbravo\ncharlie\ndelta\necho\nfoxtrot\ngolf\nhotel\n' \
  >"$SESSIONS"
: >"$PANES"
# Each holds an idle agent, so the collapse step (which folds AGENTLESS
# sessions) cannot make room, and only scrolling can.
_n=20
for _s in alpha bravo charlie delta echo foxtrot golf hotel; do
  _n=$((_n + 1))
  printf '%%%s\t1\t\t0\t\t0:main*\tmain\t@9\t\t%s\n' "$_n" "$_s" >>"$PANES"
  st "%$_n" idle "$_s"
done
_wide=$(rw delta 400 8/8/ 0)
case $(vis "$_wide") in
  *'◀'*|*'▶'*) fail "a 400-column client scrolled the strip: [$(vis \
"$_wide")]" ;;
esac
_narrow=$(rw delta 100 8/8/ 0)
case $(vis "$_narrow") in
  *'◀'*|*'▶'*) ;;
  *) fail "a 100-column client did not scroll eight sessions: [$(vis \
"$_narrow")]" ;;
esac
[ "$(cols "$_narrow")" -le 70 ] \
  || fail "the strip took $(cols "$_narrow") of 100 columns"
# The LEFT side's width ($5) is held too: a wider banner leaves less.
_lw=$(cols "$(rw delta 140 8/8/ 0)")
_lw30=$(cols "$(rw delta 140 8/8/ 30)")
[ "$_lw30" -lt "$_lw" ] \
  || fail "a 30-column left side did not narrow the strip ($_lw30 vs $_lw)"

# --- the unpinned SLOT is held only while some window needs it -------------
# Every session above has one window, which counts as pinned: nothing can
# draw in the slot or the scroll markers, so the strip takes them (on one
# such bar, 18 columns stood empty while the strip shed its ages). A second
# window in ANY session brings them back, in every session.
cp "$PANES" "$T/panes.one"
_np=$(cols "$(rw delta 140 8/8/ 0)")
printf '%%98\t\t\t1\t\t1:worker\tworker\t@8\t\talpha\n' >>"$PANES"
_un=$(cols "$(rw delta 140 8/8/ 0)")
[ "$_un" -lt "$_np" ] || fail "an unpinned window held no slot, or a bar \
without one held it anyway ($_un vs $_np columns)"
cp "$T/panes.one" "$PANES"

# --- a PINNED window is held room for, across every session ----------------
# Widest pinned set in ANY session, so the strip is one width wherever you
# are: give one other session a long pinned window and this one narrows too.
# An unpinned window holds the slot in BOTH measures, or pinning golf's
# second window (leaving its first unpinned) would narrow it by that alone.
printf '%%98\t\t\t1\t\t1:worker\tworker\t@8\t\talpha\n' >>"$PANES"
_before=$(cols "$(rw delta 140 8/8/ 0)")
printf '%%99\t\t\t1\t1\t1:a-very-long-log-window-name\t%s\t@9\t\tgolf\n' \
  a-very-long-log-window-name >>"$PANES"
_after=$(cols "$(rw delta 140 8/8/ 0)")
[ "$_after" -lt "$_before" ] \
  || fail "a long pinned window elsewhere did not narrow the strip \
($_after vs $_before)"
# A TAB'S STATE GLYPH is held as exactly 3 columns (2 drawn and a space),
# whatever its byte or character count: the same room as `XX ` would take,
# at every client width. Both a 1-character glyph and a 2-character one.
grep -v '^%99' "$PANES" >"$T/panes.base"
for _g in "$MUX_GLYPH_WORKING" "$MUX_GLYPH_BLOCKED"; do
  _w=60
  while [ "$_w" -le 160 ]; do
    { cat "$T/panes.base"
      printf '%%99\t\t\t1\t1\t1:XX log\tlog\t@9\t\tgolf\n'; } >"$PANES"
    _plain=$(rw delta "$_w" 8/8/ 0)
    { cat "$T/panes.base"
      printf '%%99\t\t\t1\t1\t1:%s log\tlog\t@9\t/%s\tgolf\n' "$_g" "$_g"
    } >"$PANES"
    [ "$(rw delta "$_w" 8/8/ 0)" = "$_plain" ] || fail "width $_w: a tab \
glyph [$_g] was not held as 3 columns"
    _w=$((_w + 7))
  done
done
# A PASSIVE glyph is one column: held as `X ` would be, 2 with its space.
for _g in "$MUX_PGLYPH_WORKING" "$MUX_PGLYPH_FAILED"; do
  _w=60
  while [ "$_w" -le 160 ]; do
    { cat "$T/panes.base"
      printf '%%99\t\t\t1\t1\t1:X log\tlog\t@9\t\tgolf\n'; } >"$PANES"
    _plain=$(rw delta "$_w" 8/8/ 0)
    { cat "$T/panes.base"
      printf '%%99\t\t\t1\t1\t1:%s log\tlog\t@9\t/%s\tgolf\n' "$_g" "$_g"
    } >"$PANES"
    [ "$(rw delta "$_w" 8/8/ 0)" = "$_plain" ] || fail "width $_w: a \
passive glyph [$_g] was not held as 2 columns"
    _w=$((_w + 7))
  done
done
{ cat "$T/panes.base"
  printf '%%99\t\t\t1\t1\t1:a-very-long-log-window-name\t%s\t@9\t\tgolf\n' \
    a-very-long-log-window-name; } >"$PANES"

# --- the LEFT NAME is the shortest prefix that keeps names distinct --------
# Written as @mux-sname-w (characters kept) and @mux-sname-pad (columns, one
# more when any name is cut, for the ellipsis), and ONLY when it changes.
printf 'vicus-titan-arch\nvicus-titan-analysis\nmux\n' >"$SESSIONS"
: >"$SETLOG"
rw mux 400 // 0 >/dev/null
grep -q '@mux-sname-w 14' "$SETLOG" \
  || fail "the name cut is not the shortest distinct prefix: [$(cat \
"$SETLOG")]"
grep -q '@mux-sname-pad 15' "$SETLOG" \
  || fail "the name pad does not hold the ellipsis: [$(cat "$SETLOG")]"
: >"$SETLOG"
rw mux 400 14/15/ 0 >/dev/null
[ ! -s "$SETLOG" ] \
  || fail "an unchanged name cut was written again: [$(cat "$SETLOG")]"
# A lone short name is not cut below the floor, and nothing is padded for
# an ellipsis that is never drawn.
printf 'mux\nalpha\n' >"$SESSIONS"
: >"$SETLOG"
rw mux 400 // 0 >/dev/null
grep -q '@mux-sname-w 5' "$SETLOG" \
  || fail "short names were cut below their own length: [$(cat \
"$SETLOG")]"
grep -q '@mux-sname-pad 5' "$SETLOG" \
  || fail "uncut names were padded for an ellipsis: [$(cat "$SETLOG")]"

# --- TIGHT MODE: very long names on a small terminal ---------------------
# Only when even the reserve leaves the strip under its minimum: tabs are cut
# (@mux-win-w), the left name is cut below distinctness, and both are
# undone when the client is wide again. The decision is taken on FULL widths,
# so the cut it causes cannot end it: no flapping between redraws.
printf 'a-long-session-one\na-long-session-two\n' >"$SESSIONS"
_lw=a-supervisor-main-window-name
# A second, unpinned window in one session: the bar holds its slot, as
# every multi-window session does (with none, nothing is held for it).
_wk() { printf '%%33\t\t\t1\t\t1:w\tw\t@8\t\ta-long-session-one\n'; }
{ printf '%%31\t\t\t0\t\t0:%s*\t%s\t@9\t\ta-long-session-one\n' "$_lw" "$_lw"
  printf '%%32\t\t\t0\t\t0:%s*\t%s\t@9\t\ta-long-session-two\n' \
    "$_lw" "$_lw"; _wk; } \
  >"$PANES"
rm -f "$T"/run/mux/agent-state/global/*
: >"$SETLOG"
rw a-long-session-one 70 // 0 >/dev/null
grep -q '@mux-win-w 10' "$SETLOG" \
  || fail "a 70-column client with long names did not go tight: [$(cat \
"$SETLOG")]"
# The left name went BEFORE tight mode: it repeats the strip's current
# chip, so it is given up first rather than cut.
grep -q '@mux-sname-pad 0' "$SETLOG" \
  || fail "tight mode kept a cut left name: [$(cat "$SETLOG")]"
# Wide again: the tab cut is UNSET (full names), not left behind.
: >"$SETLOG"
rw a-long-session-one 400 6/7/10 0 >/dev/null
grep -q -- '-gu @mux-win-w' "$SETLOG" \
  || fail "a wide client left tight mode's tab cut in place: [$(cat \
"$SETLOG")]"
# Already tight, with tmux drawing the CUT tab text: still tight, so no write.
# 74 columns is the width that tells (the left name already gone): the FULL
# tabs leave the strip under its minimum, the CUT ones would not, so a
# decision taken on what tmux draws would leave tight mode and re-enter it
# on the next redraw.
_cut='a-supervi…'
{ printf '%%31\t\t\t0\t\t0:%s*\t%s\t@9\t\ta-long-session-one\n' "$_cut" "$_lw"
  printf '%%32\t\t\t0\t\t0:%s*\t%s\t@9\t\ta-long-session-two\n' \
    "$_cut" "$_lw"; _wk; } \
  >"$PANES"
: >"$SETLOG"
rw a-long-session-one 74 0/0/10 0 >/dev/null
[ ! -s "$SETLOG" ] \
  || fail "tight mode flapped: its own cut made it leave: [$(cat \
"$SETLOG")]"

# The NARROWEST client decides, because the cuts are tmux options every
# client draws: a wide client beside a narrow one must agree with it, or the
# two toggle the options on every redraw.
printf 'a-long-session-one\na-long-session-two\n' >"$SESSIONS"
{ printf '%%31\t\t\t0\t\t0:%s*\t%s\t@9\t\ta-long-session-one\n' "$_lw" "$_lw"
  printf '%%32\t\t\t0\t\t0:%s*\t%s\t@9\t\ta-long-session-two\n' \
    "$_lw" "$_lw"; _wk; } \
  >"$PANES"
printf '400\n70\n' >"$CLIENTW"
: >"$SETLOG"
rw a-long-session-one 400 // 0 >/dev/null
grep -q '@mux-win-w 10' "$SETLOG" \
  || fail "a 400-column client ignored the 70-column client beside it: \
[$(cat "$SETLOG")]"
rm -f "$CLIENTW"

# In tight mode the strip's own chips are cut too: a current session whose
# name is wider than the strip's minimum would otherwise leave nothing but a
# fold count. The full name must not appear, the cut one must.
printf '70\n' >"$CLIENTW"
_o=$(vis "$(rw a-long-session-one 70 // 0)")
case $_o in
  *'a-long-ses…'*) ;;
  *) fail "tight mode did not cut the strip's chip names: [$_o]" ;;
esac
case $_o in
  *a-long-session-one*) fail "tight mode drew a full chip name: [$_o]" ;;
esac
rm -f "$CLIENTW"

# --- THE LEFT NAME: given up when the scrolled strip could not keep three
# chips with their ages beside it, and not merely because it scrolls. Eight
# idle agents, so the strip scrolls well before the name has to go.
printf 'alpha\nbravo\ncharlie\ndelta\necho\nfoxtrot\ngolf\nhotel\n' \
  >"$SESSIONS"
: >"$PANES"
_n=60
for _s in alpha bravo charlie delta echo foxtrot golf hotel; do
  _n=$((_n + 1))
  printf '%%%s\t1\t\t0\t\t0:main*\tmain\t@9\t\t%s\n' "$_n" "$_s" >>"$PANES"
  st "%$_n" idle "$_s"
done
_namew() {   # WIDTH [CURRENT] -> the @mux-sname-pad this render writes
  : >"$SETLOG"
  rw "${2:-delta}" "$1" // 0 >/dev/null
  sed -n 's/.*@mux-sname-pad \([0-9]*\).*/\1/p' "$SETLOG"
}
_o=$(rw delta 112 7/7/ 0)
case $(vis "$_o") in *'◀'*|*'▶'*) ;; *)
  fail "the name fixture does not scroll at 112: [$(vis "$_o")]" ;; esac
# A PLAIN EDGE is the bar's own text with its arrow and count bold, never
# dim: it is how to reach the hidden sessions, and dim on a light bar all
# but vanished.
case $_o in *'◀'*)
  case $_o in *'#[bold]◀'[0-9]*'#[nobold]'*) ;; *)
    fail "the left edge's arrow and count are not bold: [$_o]" ;; esac ;; esac
case $_o in *'▶'*)
  case $_o in *'#[bold]'[0-9]*'▶#[nobold]'*) ;; *)
    fail "the right edge's count and arrow are not bold: [$_o]" ;; esac ;; esac
case $_o in *'#[dim]#[bold]◀'*|*'#[dim]'[0-9]*'#[bold]▶'*)
  fail "a plain edge is drawn dim: [$_o]" ;; esac
[ "$(_namew 112)" = 7 ] || fail "a scrolling strip with room took the left \
name: [$(cat "$SETLOG")]"
[ "$(_namew 60)" = 0 ] || fail "a 60-column client kept the left name: \
[$(cat "$SETLOG")]"
if grep -q '@mux-win-w [0-9]' "$SETLOG"; then
  fail "the name and tight mode went together: [$(cat "$SETLOG")]"
fi
# ON THE NAMES AND THE CLIENT ONLY: the same answer from every session, and
# whatever the agents are doing, so it never comes and goes as they work.
_edge=60
while [ "$_edge" -le 112 ] && [ "$(_namew "$_edge")" = 0 ]; do
  _edge=$((_edge + 1)); done
for _s in alpha hotel; do
  [ "$(_namew "$_edge" "$_s")" = 7 ] \
    || fail "width $_edge: the name decision changed with the session"
  [ "$(_namew $((_edge - 1)) "$_s")" = 0 ] \
    || fail "width $((_edge - 1)): the name decision changed with the session"
done
# AND THE THRESHOLD IS THE PROMISE: at the narrowest width that keeps the
# name, the strip still holds three chips with their ages, from every
# session (`NAME 99h`: an edge's age follows a digit, not a name).
for _s in alpha charlie foxtrot hotel; do
  _r=$(vis "$(rw "$_s" "$_edge" 7/7/ 0)")
  _na=$(printf '%s' "$_r" | grep -o '[a-z] 99h' | wc -l | tr -d ' ')
  [ "$_na" -ge 3 ] || fail "width $_edge kept the name, but from $_s the \
strip holds $_na aged chips: [$_r]"
done
st %61 blocked alpha; st %62 working bravo; st %63 working charlie
[ "$(_namew "$_edge")" = 7 ] && [ "$(_namew $((_edge - 1)))" = 0 ] \
  || fail "the name decision moved with agent state (edge $_edge)"
# Already dropped and still narrow: nothing written.
: >"$SETLOG"
rw delta 60 0/0/ 0 >/dev/null
[ ! -s "$SETLOG" ] || fail "a dropped name was written again: [$(cat \
"$SETLOG")]"
# Only when the CLIENT limits the strip: under a short status-right-length
# the name gains it nothing, so it stays.
SRL=40
export SRL
[ "$(_namew 300)" = 7 ] || fail "status-right-length, not the client, \
limited the strip, and the name went anyway: [$(cat "$SETLOG")]"
unset SRL

# --- THE WINDOW ORDER: `@mux-rank` from each window's last state change ----
# Window 0 is pinned by default (nothing in `rank` is pinned), so it takes no
# rank. Window 3 is BLOCKED and older than the rest: first anyway, since the
# window list cannot flag a blocked window it scrolled away. Then by epoch,
# newest first. Window 5's worker is blocked but owes its attention to its
# supervisor, so it ranks by epoch and is not promoted. Window 4 has no agent
# record and its stale rank is cleared.
_ad=$T/run/mux/agent-state/global
rm -f "${_ad:?}"/*
printf 'rank\n' >"$SESSIONS"
{ printf '%%40\t1\t\t0\t\t0:main\tmain\t@40\t\trank\n'
  printf '%%41\t1\t\t1\t\t1:a\ta\t@41\t\trank\n'
  printf '%%42\t1\t\t2\t\t2:b\tb\t@42\t\trank\n'
  printf '%%43\t1\t\t3\t\t3:c\tc\t@43\t\trank\n'
  printf '%%44\t\t\t4\t\t4:sh\tsh\t@44\t2\trank\n'
  printf '%%45\t1\tagent\t5\t\t5:w\tw\t@45\t\trank\n'; } >"$PANES"
agent_rec "$_ad/40" working %40 900 rank
agent_rec "$_ad/41" idle %41 100 rank
agent_rec "$_ad/42" working %42 300 rank
agent_rec "$_ad/43" blocked %43 50 rank
agent_rec "$_ad/45" blocked %45 200 rank
: >"$RANKLOG"
rw rank 200 8/8/ 0 >/dev/null
for _want in '@43 @mux-rank 1' '@42 @mux-rank 2' '@45 @mux-rank 3' \
    '@41 @mux-rank 4' '-wu -t @44 @mux-rank'; do
  grep -q -- "$_want" "$RANKLOG" || fail "window order: no [$_want] in
blocked-first, then newest transition first: [$(cat "$RANKLOG")]"
done
grep -q -- '@40 @mux-rank [0-9]' "$RANKLOG" \
  && fail "the pinned first window was ranked: \
[$(cat "$RANKLOG")]"
# THE TAB GLYPH, same pass: each agent window's worst state. Window 5's
# worker is blocked toward its supervisor, so its tab never says blocked
# (the strip's rule) and, having nothing else, draws nothing; window 4 has
# no agent at all.
GB=$MUX_GLYPH_BLOCKED GW=$MUX_GLYPH_WORKING GI=$MUX_GLYPH_IDLE
for _want in "@40 @mux-wglyph $GW" "@41 @mux-wglyph $GI" \
    "@42 @mux-wglyph $GW" "@43 @mux-wglyph $GB"; do
  grep -q -- "$_want" "$RANKLOG" || fail "tab glyph: no [$_want] in \
[$(cat "$RANKLOG")]"
done
grep -q -- '-w -t @4[45] @mux-wglyph' "$RANKLOG" \
  && fail "a worker's or an agentless window drew a glyph: \
[$(cat "$RANKLOG")]"
# ONE AGENT WINDOW DRAWS NO GLYPH: with a single agent in the session its
# chip in the strip already says the state, so the tab says nothing and a
# glyph left from when there were two is cleared. The shell window beside it
# does not count.
{ printf '%%50\t1\t\t0\t\t0:main\tmain\t@50\t/%s\tsolo\n' "$GW"
  printf '%%51\t\t\t1\t\t1:sh\tsh\t@51\t\tsolo\n'; } >>"$PANES"
agent_rec "$_ad/50" working %50 900 solo
: >"$RANKLOG"
rw rank 200 8/8/ 0 >/dev/null
grep -q -- '-wu -t @50 @mux-wglyph' "$RANKLOG" || fail "a lone agent \
window kept its stale glyph: [$(cat "$RANKLOG")]"
grep -q -- '-w -t @5[01] @mux-wglyph' "$RANKLOG" && fail "a session with \
one agent window drew a tab glyph: [$(cat "$RANKLOG")]"
grep -q -- "@42 @mux-wglyph $GW" "$RANKLOG" || fail "control: the session \
with four agent windows lost its glyphs: [$(cat "$RANKLOG")]"
# TWO AGENT WINDOWS are enough, and an agent with no record is one: the
# shell window starts an agent, so both tabs draw (window 0's glyph is
# already in place: it must stay, not be cleared).
sed 's/^%51\t\t/%51\t1\t/' "$PANES" >"$PANES.n"; mv -f "$PANES.n" "$PANES"
: >"$RANKLOG"
rw rank 200 8/8/ 0 >/dev/null
grep -q -- "@51 @mux-wglyph $MUX_GLYPH_UNWIRED" "$RANKLOG" || fail "two \
agent windows, one unwired: no plug in [$(cat "$RANKLOG")]"
grep -q -- '-wu -t @50 @mux-wglyph' "$RANKLOG" && fail "two agent \
windows, one unwired: window 0 lost its glyph: [$(cat "$RANKLOG")]"
grep -v '^%5[01]' "$PANES" >"$PANES.n"; mv -f "$PANES.n" "$PANES"
rm -f "$_ad/50"
# A STEADY BAR WRITES NOTHING: every rank and glyph already in place, no
# tmux call. The current values ride as RANK/GLYPH.
sed -e "s|@40\t\t|@40\t/$GW\t|" -e "s|@41\t\t|@41\t4/$GI\t|" \
  -e "s|@42\t\t|@42\t2/$GW\t|" -e "s|@43\t\t|@43\t1/$GB\t|" \
  -e 's|@45\t\t|@45\t3/\t|' -e 's|@44\t2\t|@44\t/\t|' \
  "$PANES" >"$PANES.n"
mv -f "$PANES.n" "$PANES"
: >"$RANKLOG"
rw rank 200 8/8/ 0 >/dev/null
[ ! -s "$RANKLOG" ] || fail "unchanged ranks were written again: [$(cat \
"$RANKLOG")]"
# HUMMING IS DERIVED for the tab as for the chip: idle plus a live tracked
# job. And an agent pane with no record draws the plug.
printf '%s\n' "$$" >"$_ad/41.hum"
printf '%%46\t1\t\t6\t\t6:new\tnew\t@46\t/\trank\n' >>"$PANES"
: >"$RANKLOG"
rw rank 200 8/8/ 0 >/dev/null
grep -q -- "@41 @mux-wglyph $MUX_GLYPH_HUMMING" "$RANKLOG" \
  || fail "an idle window with a live job did not hum: [$(cat "$RANKLOG")]
record 41: [$(cat "$_ad/41" 2>&1)] hum: [$(cat "$_ad/41.hum" 2>&1)]
kill -0 \$\$: $(kill -0 "$$" 2>&1 && echo alive)
dir: [$(ls "$_ad" | tr '\n' ' ')]
panes: [$(grep '@41' "$PANES")]"
grep -q -- "@46 @mux-wglyph $MUX_GLYPH_UNWIRED" "$RANKLOG" \
  || fail "an agent pane with no record drew no plug: [$(cat "$RANKLOG")]"
# A SAME-LENGTH CHANGE is rewritten too: blocked and humming are both a base
# character plus VS16, so only the bytes tell them apart (awk's `==` goes
# by collation, which on macOS calls two emoji equal).
sed "s|@41\t4/$GI\t|@41\t4/$GB\t|" "$PANES" >"$PANES.n"
mv -f "$PANES.n" "$PANES"
: >"$RANKLOG"
rw rank 200 8/8/ 0 >/dev/null
grep -q -- "@41 @mux-wglyph $MUX_GLYPH_HUMMING" "$RANKLOG" \
  || fail "a tab showing blocked was not rewritten to humming: [$(cat \
"$RANKLOG")]"
sed "s|@41\t4/$GB\t|@41\t4/$GI\t|" "$PANES" >"$PANES.n"
mv -f "$PANES.n" "$PANES"
rm -f "$_ad/41.hum"
grep -v '^%46' "$PANES" >"$PANES.n"; mv -f "$PANES.n" "$PANES"
# PASSIVE windows say their state on their OWN TAB, in the passive marks,
# and nowhere else. Window 1's loop declared `failed` (no hooks, no record);
# window 2's hooked agent is blocked, which a passive window never says
# (any live turn reads working); window 3's loop declared working over an
# idle record; window 4 started an agent that never reported, and a passive
# window draws no plug. The session's chip follows main alone: the blocked
# passive worker does not paint it.
printf 'rank\ncoord\n' >"$SESSIONS"
{ printf '%%60\t1\t\t0\t\t0:main\tmain\t@60\t\tcoord\n'
  printf '%%61\t\tpassive\t1\t\t1:w1\tw1\t@61\t//failed\tcoord\n'
  printf '%%62\t1\tpassive\t2\t\t2:w2\tw2\t@62\t\tcoord\n'
  printf '%%63\t1\tpassive\t3\t\t3:w3\tw3\t@63\t//working\tcoord\n'
  printf '%%64\t1\tpassive\t4\t\t4:w4\tw4\t@64\t\tcoord\n'
} >>"$PANES"
agent_rec "$_ad/60" working %60 900 coord
agent_rec "$_ad/62" blocked %62 950 coord
agent_rec "$_ad/63" idle %63 950 coord
: >"$RANKLOG"
_o=$(vis "$(rw coord 300 8/8/ 0)")
for _want in "@60 @mux-wglyph $GW" "@61 @mux-wglyph $MUX_PGLYPH_FAILED" \
    "@62 @mux-wglyph $MUX_PGLYPH_WORKING" \
    "@63 @mux-wglyph $MUX_PGLYPH_WORKING"; do
  grep -q -- "$_want" "$RANKLOG" || fail "passive tab: no [$_want] in \
[$(cat "$RANKLOG")]"
done
grep -q -- '-w -t @64 @mux-wglyph' "$RANKLOG" && fail "a passive window \
drew a glyph with nothing to say: [$(cat "$RANKLOG")]"
case $_o in
  *"$GB coord"*) fail "a blocked passive worker painted its session: [$_o]" ;;
  *"$GW coord"*) ;;
  *) fail "the coordinator's own state left the chip: [$_o]" ;;
esac
# An idle record alone reads idle, in the passive mark.
sed 's|@63\t//working|@63\t|' "$PANES" >"$PANES.n"; mv -f "$PANES.n" "$PANES"
: >"$RANKLOG"
rw coord 300 8/8/ 0 >/dev/null
grep -q -- "@63 @mux-wglyph $MUX_PGLYPH_IDLE" "$RANKLOG" || fail "an idle \
passive window: no [$MUX_PGLYPH_IDLE] in [$(cat "$RANKLOG")]"
grep -v '^%6[0-4]' "$PANES" >"$PANES.n"; mv -f "$PANES.n" "$PANES"
rm -f "$_ad/60" "$_ad/62" "$_ad/63"
# A COORDINATOR SESSION: its workers read `passive@ID` (MUX_ATTN_FMT names
# the coordinator), and are passive like any other: the blocked worker in
# window 1 neither paints the chip nor draws an emoji.
printf 'rank\ncoord\n' >"$SESSIONS"
{ printf '%%70\t1\t\t0\t\t0:main\tmain\t@70\t\tcoord\n'
  printf '%%71\t1\tpassive@@70\t1\t\t1:w1\tw1\t@71\t\tcoord\n'
} >>"$PANES"
agent_rec "$_ad/70" idle %70 900 coord
agent_rec "$_ad/71" blocked %71 950 coord
: >"$RANKLOG"; : >"$SETLOG"
_o=$(vis "$(rw coord 300 8/8/ 0)")
case $_o in
  *"$GI coord"*) ;;
  *) fail "a coordinator session's blocked worker painted it: [$_o]" ;;
esac
grep -q -- "@71 @mux-wglyph $MUX_PGLYPH_WORKING" "$RANKLOG" || fail "a \
coordinator's worker tab: no passive mark in [$(cat "$RANKLOG")]"
grep -q 'mux-coordinator' "$SETLOG" && fail "a live coordinator was \
cleared: [$(cat "$SETLOG")]"
# ITS WINDOW GONE (the workers name @79, which the session no longer has),
# the option is cleared, so the session is owed to the human again.
sed 's|passive@@70|passive@@79|' "$PANES" >"$PANES.n"
mv -f "$PANES.n" "$PANES"
: >"$SETLOG"
rw coord 300 8/8/ 0 >/dev/null
grep -q -- '-u -t =coord: @mux-coordinator' "$SETLOG" || fail "a dead \
coordinator was not cleared: [$(cat "$SETLOG")]"
grep -v '^%7[01]' "$PANES" >"$PANES.n"; mv -f "$PANES.n" "$PANES"
rm -f "$_ad/70" "$_ad/71"
printf 'rank\n' >"$SESSIONS"
# AN EXPLICIT PIN takes the place of the first window: window 2 pinned, so
# window 0 ranks and window 2 loses its rank.
sed 's/^\(%42\t1\t\t2\t\)\t/\11\t/' "$PANES" >"$PANES.n"
mv -f "$PANES.n" "$PANES"
: >"$RANKLOG"
rw rank 200 8/8/ 0 >/dev/null
grep -q -- '-wu -t @42 @mux-rank' "$RANKLOG" \
  && grep -q -- '@40 @mux-rank 2' "$RANKLOG" \
  || fail "an explicit pin did not free the first window to rank: [$(cat \
"$RANKLOG")]"
rm -f "${_ad:?}"/*

# --- THE ATTENTION FORMAT, on a real tmux -----------------------------------
# Every surface above is fed field values by a stub, so the FORMAT that
# produces them is held here, against the server: a coordinator window keeps
# its own class, every other window of that session reads passive@ID, and
# another session is untouched.
. "$HERE/lib/mux-agent-state_lib"
_realtmux=$(PATH=$(printf '%s' "$PATH" | sed "s|$T/bin:||") command -v tmux)
_so=$(tmux_fresh_socket muxattn)
_rt() { "$_realtmux" -u -L "$_so" -f /dev/null "$@"; }
_rt new-session -d -s co -n main 'sleep 60'
_rt new-window -d -t co: -n w1 'sleep 60'
_rt new-session -d -s plain -n main 'sleep 60'
_rt new-window -d -t plain: -n p1 'sleep 60'
_cw=$(_rt display -p -t co:main '#{window_id}')
_rt set-option -t co: @mux-coordinator "$_cw"
_rt set-option -p -t co:main @mux-attention agent
_rt set-option -p -t co:w1 @mux-attention human
_rt set-option -p -t plain:p1 @mux-attention passive
_af=$(_rt list-panes -a -F "#{session_name}:#{window_name}=$MUX_ATTN_FMT")
tmux_drop_socket "$_so"
for _want in co:main=agent "co:w1=passive@$_cw" plain:main= \
    plain:p1=passive; do
  printf '%s\n' "$_af" | grep -qx -- "$_want" || fail "attention format: \
no [$_want] in [$(printf '%s' "$_af" | tr '\n' ' ')]"
done

pass
