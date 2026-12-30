#!/bin/sh
# test/mux-views.t - VIEW TENSION: two clients of different sizes on one server.
#
# tmux sizes a window to ONE client, so with two attached at different
# dimensions there is no size that suits both. By default the window follows
# whichever client used it last, which means every window resizes as you cycle
# sessions and every mux layout is re-pinned each time: the "why did that
# redraw" that turned out to be a forgotten ssh window still attached at a
# different height.
#
# The two facts are independent and the whole design turns on not conflating
# them: is there tension and WHICH SIDE is this view on, versus what MODE is
# resolving it. So they are tested independently.
#
# tmux is stubbed; the sizes it reports are the input to every case, so no
# server, no clients and no real geometry are involved.
set -eu
_name=mux-views
. "$(dirname "$0")/harness_lib"

mkdir -p "$T/bin"
CLIENTS=$T/clients            # what list-clients reports
WINSZ=$T/winsz                # "CWxCH WWxWH" for display-message -c
OPT=$T/windowsize             # the window-size option's value
LOG=$T/log
SESS=$T/sess               # the session the probe client is on
export CLIENTS WINSZ OPT LOG SESS
cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
printf '%s\n' "$*" >>"$LOG"
case "$*" in
*set-option*window-size*) _j=$*; printf '%s\n' "${_j##* }" >"$OPT" ;;
*list-clients*)                   cat "$CLIENTS" ;;
# The probe: client size, window size and the mode in one round trip. The
# mode comes from $OPT so a set-option above is visible to the next read.
*client_width*window_width*window-size*status*)
        printf '%s %s on %s\n' "$(cat "$WINSZ")" "$(cat "$OPT")" \
                "$(cat "$SESS" 2>/dev/null || echo alpha)" ;;
*"display-message -p"*)           printf '/dev/pts/0\n' ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux"
printf 'latest\n' >"$OPT"
printf 'alpha\n' >"$SESS"
printf '161x64 161x63' >"$WINSZ"
: >"$LOG"

# One client per line: NAME WxH SESSION ACTIVITY(epoch)
# calm: nothing else is on THIS client's session (alpha). The second client
# differs in size but sits on bravo, so it contends over nothing: tmux sizes
# a window from the clients attached to ITS session, not from every client.
calm() { printf '/dev/pts/0 161x64 alpha 100\n/dev/pts/1 161x56 bravo 100\n' \
  >"$CLIENTS"; }
# tense: two DIFFERENT sizes on the SAME session, which is the only shape in
# which window-size decides anything.
tense() { printf '/dev/pts/0 161x64 alpha 100\n/dev/pts/1 161x56 alpha 100\n' \
  >"$CLIENTS"; }
# agree: THREE clients on one session, all the SAME size. The case this file's
# own heading claimed and the fixtures never built: both of the two above hold
# differently-sized clients, so "tension is the set of SIZES, not the number of
# clients" was an intent nothing implemented, and counting clients instead of
# distinct sizes passed every assertion here.
#
# THREE printfs, NOT one with a line continuation: a `\` inside the format
# puts a literal backslash and a newline into the file, which the reader takes
# as a fourth, malformed client. Cost one confusing run.
agree() {
  { printf '/dev/pts/0 161x64 alpha 100\n'
    printf '/dev/pts/1 161x64 alpha 100\n'
    printf '/dev/pts/2 161x64 alpha 100\n'; } >"$CLIENTS"
}

views() {
  env -u TMUX -u MUX_SHARE PATH="$T/bin:$PATH" MUX_DIR="$T/conf" \
    MUX_CACHE="$T/cache" "$HERE/libexec/mux-views" "$@" 2>&1
}
has() { case "$1" in *"$2"*) ;; *) fail "$3: want [$2] in [$1]" ;; esac; }
no_has() { case "$1" in *"$2"*) fail "$3: unwanted [$2] in [$1]" ;; esac; }

# --- tension is about the set of SIZES, not the number of clients ----------
# Three clients that agree are not tension; two that disagree are.
calm
_o=$(views); has "$_o" "2 sizes attached" "server-wide sizes not reported"
tense
_o=$(views); has "$_o" "2 sizes attached" "server-wide sizes not reported"
# THREE CLIENTS THAT AGREE ARE ONE SIZE, so the report says so and the chip is
# calm: nothing contends, and window-size has no second opinion to reconcile.
# Asserted on BOTH, because counting clients makes the report read `3` while
# the chip independently reads tense, and either alone is the bug.
agree
_o=$(views); has "$_o" "no tension: every client is 161x64" \
  "three agreeing clients read as tension, so the set is being counted by \
CLIENT rather than by distinct SIZE"
[ "$(views --chip /dev/pts/0 \
  | sed -n 's/.*v:mode\]#\[\([^]]*\)\].*/\1/p')" = dim ] \
  || fail "three clients of the SAME size read as tension; there is nothing \
for window-size to decide between them"

# --- the chip is ALWAYS drawn ----------------------------------------------
# Fixed furniture at the right edge: the bar must not change width as tension
# comes and goes, and the MODE stays legible when nothing is contending: a
# floor pinned last week and forgotten is otherwise invisible until it
# surprises you.
calm
_o=$(views --chip /dev/pts/0)
[ -n "$_o" ] || fail "the chip vanished when calm; it is fixed furniture"
has "$_o" "range=user|v:" "chip: not clickable (no range tag)"
_v=$(printf '%s' "$_o" | sed 's/#\[[^]]*\]//g' | tr -d '\n')
[ "$(printf '%s' "$_v" | wc -m)" -eq 1 ] \
  || fail "the chip must be exactly ONE column: [$_v]"

# --- SHAPE carries control: the mode you chose ----------------------------
# The glyphs are the mathematical floor and ceiling symbols, so the picture is
# the name; auto is the one that moves.
glyph() { views --chip /dev/pts/0 | sed 's/#\[[^]]*\]//g' | tr -d '\n'; }
for _pair in 'latest ✱' 'smallest ┻' 'largest ┳'; do
  printf '%s\n' "${_pair%% *}" >"$OPT"
  [ "$(glyph)" = "${_pair##* }" ] || fail \
    "window-size ${_pair%% *} wants ${_pair##* }, drew $(glyph)"
done
# An unknown window-size (tmux's `manual`, or a future one) must still draw
# something legible rather than an empty cell.
printf 'manual\n' >"$OPT"
[ "$(glyph)" = "✱" ] || fail "an unknown window-size broke the glyph"
printf 'latest\n' >"$OPT"

# --- COLOUR carries render: what is happening to THIS view ----------------
# Four states, four colours, and the shape must not move between them: that
# separation is the whole design.
# The chip's own style: the bracket after its range tag.
style() { views --chip /dev/pts/0 \
  | sed -n 's/.*v:mode\]#\[\([^]]*\)\].*/\1/p'; }
# calm is NOT "no other client": it is "nothing contends for THIS window".
# The second client here is a different size, and irrelevant, because it sits
# on another session: tmux sizes a window from the clients attached to ITS
# session. Testing server-wide while colouring per-window made the chip report
# contention that changed nothing here, and stood the mode glyph next to a
# state the mode could not move.
calm
[ "$(style)" = dim ] \
  || fail "a differently-sized client on ANOTHER session read as \
tension ($(style))"
[ "$(glyph)" = "✱" ] || fail "calm changed the SHAPE; only colour may move"

tense
printf '161x64 161x63' >"$WINSZ"          # window == client minus status: fit
[ "$(style)" = "fg=colour255,bg=colour235,bold" ] \
  || fail "fit: wrong colour ($(style))"

printf '161x64 161x50' >"$WINSZ"          # window SMALLER: dead rows
[ "$(style)" = "fg=colour214,bg=colour235" ] \
  || fail "slack: wrong colour ($(style))"
no_has "$(views --chip /dev/pts/0)" "bg=colour202" \
  "slack is harmless; it must not wear the alarm"

printf '161x56 161x63' >"$WINSZ"          # window BIGGER: content off screen
_c=$(views --chip /dev/pts/0)
has "$_c" "bg=colour202" \
  "clipped must wear the caution colour: it is the one that costs you"
# The FOREGROUND is the half that makes it read as an alarm rather than a
# label, and it is deliberately not the near-black the blocked chip uses on
# this same orange: the two must not be confusable at a glance.
has "$_c" "fg=colour226" "clipped lost its hazard-yellow glyph"
[ "$(glyph)" = "✱" ] || fail "clipped changed the SHAPE; only colour may move"
printf '161x64 161x63' >"$WINSZ"
# THE CHIP STARTS FROM THE BAR'S DEFAULT: the strip before it may leave dim
# set, and a coloured glyph would inherit it.
case $(views --chip /dev/pts/0) in
  '#[default]#[range=user|v:mode]'*) ;;
  *) fail "the view chip does not reset the style it inherits" ;;
esac

# A client's HEIGHT includes its status line(s), and the window gets what is
# left. Comparing against the RAW height made every view read as one row of
# slack (including the client actually setting the size), which is invisible
# until two differently-sized clients are put side by side and both come back
# the same.
tense
printf '161x64 161x63' >"$WINSZ"
[ "$(style)" = "fg=colour255,bg=colour235,bold" ] \
  || fail "client 64 showing a 63-row window is FIT, not $(style)"

# --- an explicit MUX_VIEW_SOCKET WINS over the resolved partition ----------
# Overwriting it made the variable look honoured while being ignored, so a
# caller aiming at one server was silently answered about another.
: >"$LOG"
env -u TMUX -u MUX_SHARE PATH="$T/bin:$PATH" MUX_DIR="$T/conf" \
  MUX_VIEW_SOCKET=probe "$HERE/libexec/mux-views" --chip /dev/pts/0 \
  >/dev/null 2>&1 || true
has "$(cat "$LOG")" "-L probe" "an explicit MUX_VIEW_SOCKET was ignored"

# ... AND WITH NOTHING SET, THE PARTITION IS RESOLVED AND ADDRESSED. The other
# half, and it had never run: every case above either sets the variable or is
# inside tmux, so the block that exists for a HEADLESS caller (the tray, a
# remote verb) was asserted only by what it must NOT do. Without it such a
# caller reaches tmux's DEFAULT socket and is answered about another server
# entirely, which looks like a working answer.
mkdir -p "$T/conf"
printf '#!/bin/sh\nprintf %%s work\n' >"$T/conf/ctxcmd"
chmod +x "$T/conf/ctxcmd"
printf 'context-command ctxcmd\n' >"$T/conf/config"
: >"$LOG"
env -u TMUX -u MUX_SHARE -u MUX_VIEW_SOCKET PATH="$T/bin:$PATH" \
  MUX_DIR="$T/conf" "$HERE/libexec/mux-views" --chip /dev/pts/0 \
  >/dev/null 2>&1 || true
has "$(cat "$LOG")" "-L work" "a headless caller with no MUX_VIEW_SOCKET did \
not address its own partition's socket"
rm -f "$T/conf/config" "$T/conf/ctxcmd"

# --- setting the mode writes the tmux name, not mux's ----------------------
for _pair in 'auto latest' 'floor smallest' 'ceil largest'; do
  printf 'latest\n' >"$OPT"; : >"$LOG"
  views "${_pair%% *}" >/dev/null
  has "$(cat "$LOG")" "window-size ${_pair##* }" \
    "mux views ${_pair%% *} did not set ${_pair##* }"
done

# --- `next` cycles, which is what clicking the chip does ------------------
printf 'latest\n' >"$OPT"
views next >/dev/null; [ "$(cat "$OPT")" = smallest ] \
  || fail "next from auto should reach floor, got $(cat "$OPT")"
views next >/dev/null; [ "$(cat "$OPT")" = largest ] \
  || fail "next from floor should reach ceil, got $(cat "$OPT")"
views next >/dev/null; [ "$(cat "$OPT")" = latest ] \
  || fail "next from ceil should wrap to auto, got $(cat "$OPT")"

# --- refusals --------------------------------------------------------------
_o=$(views nosuchmode) && fail "an unknown mode should exit non-zero"
has "$_o" "usage" "an unknown mode gave no usage"
_o=$(views --detach /dev/pts/99) && fail "detaching an unknown client succeeded"
has "$_o" "no such client" "detaching an unknown client gave no reason"
# ... and a real one is passed through to tmux.
: >"$LOG"
views --detach /dev/pts/1 >/dev/null || fail "detaching a real client failed"
has "$(cat "$LOG")" "detach-client -t /dev/pts/1" "detach did not reach tmux"

pass
