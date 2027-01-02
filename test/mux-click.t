#!/bin/sh
# test/mux-click.t - the last two files the suite never executed at all:
# libexec/mux-click (status-bar clicks) and libexec/mux-status-banner (the
# centred prefix/zoom banner). Both were measured dark, not assumed so.
#
# mux-click is short and entirely about NOT acting. It receives a tmux range
# tag from MouseDown1Status, and everything it declines to do is a mis-click
# that would otherwise switch you somewhere you did not ask for:
#
#   a tag naming no live session  -> nothing switched, and the failure LOGGED
#   an unrecognised tag           -> nothing
#   the v: tension chip           -> cycle the view mode, NOT a session switch
#
# mux-status-banner is about IDEMPOTENCE. It rebuilds status-format[0] rather
# than appending, stashing the pristine default on first run, so re-running it
# (every `mux reload`) must not accumulate banners. Appending instead of
# rebuilding would grow the status line on every reload, forever.
set -eu
_name=mux-click
. "$(dirname "$0")/harness_lib"

mkdir -p "$T/bin"
LOG=$T/log; OPTS=$T/opts
export LOG OPTS
: >"$LOG"; : >"$OPTS"
cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
case "$*" in
*switch-client*) printf 'switch %s\n' "$*" >>"$LOG" ;;
"display-message -p -c "*) printf '%s\n' "${CLICK_SID-\$2}" ;;
refresh-client*) printf 'refresh %s\n' "$*" >>"$LOG" ;;
"show -gqv "*)
  _j=$*
  awk -F'\t' -v k="${_j##* }" '$1==k{print $2; exit}' "$OPTS" \
    2>/dev/null ;;
"set -g "*)
  shift 2; _n=$1; shift; _v=$*
  printf 'set %s\n' "$_n" >>"$LOG"
  # An exact FIELD compare, not a grep pattern: the real option name here
  # is `status-format[0]`, and [0] is a regex character class, so a
  # grep-based removal silently kept the old line and every read returned
  # the stale first match. A stub that models the tool wrongly is worse
  # than no test; this one produced a confident false failure.
  awk -F'\t' -v k="$_n" '$1 != k' "$OPTS" 2>/dev/null >"$OPTS.t" || :
  mv -f "$OPTS.t" "$OPTS"
  printf '%s\t%s\n' "$_n" "$_v" >>"$OPTS" ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux"

click() {
  : >"$LOG"
  env PATH="$T/bin:$PATH" "$HERE/libexec/mux-click" "$@" 2>&1
  cat "$LOG"
}
opt() { awk -F'\t' -v k="$1" '$1==k{print $2; exit}' "$OPTS" 2>/dev/null; }

# --- a session tag switches, with exact matching -------------------------
# `=NAME` is tmux's exact-match form; without it a click could land on a
# different session that merely shares a prefix.
_o=$(click 's:alpha' '/dev/pts/3')
case $_o in
  *"switch-client -c /dev/pts/3 -t =alpha"*) ;;
  *) fail "a session click did not switch exactly: [$_o]" ;;
esac

# Without a client, it still switches (the binding may not pass one).
_o=$(click 's:alpha')
case $_o in
  *"switch-client -t =alpha"*) ;;
  *) fail "a clientless click did not switch: [$_o]" ;;
esac

# --- an ID tag switches to that session, with no `=` ---------------------
# The strip ranges each chip by session id, because tmux truncates a range
# label at 15 bytes. `=` is the exact-NAME prefix and would make tmux look
# for a session literally named `$7`.
_o=$(click 's:$7' '/dev/pts/3')
case $_o in
  *'switch-client -c /dev/pts/3 -t $7'*) ;;
  *) fail "an id click did not switch to the id: [$_o]" ;;
esac

# --- a switch that fails is LOGGED, and still prints nothing -------------
# It runs under a foreground run-shell, so anything printed would cover the
# pane in view mode; silence alone left a dead chip with no trace at all.
mkdir -p "$T/fbin"
cat >"$T/fbin/tmux" <<'FEOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
echo "can't find session: vicus-titan-a" >&2
exit 1
FEOF
chmod +x "$T/fbin/tmux"
_rc=0
_o=$(env PATH="$T/fbin:$PATH" MUX_LOG="$T/mux.log" \
  "$HERE/libexec/mux-click" 's:vicus-titan-a' '/dev/pts/3' 2>&1) || _rc=$?
[ "$_rc" -eq 0 ] || fail "a failed switch exited $_rc"
[ -z "$_o" ] || fail "a failed switch printed into the pane: [$_o]"
grep -q "click.*=vicus-titan-a failed: can't find session" "$T/mux.log" \
  2>/dev/null || fail "a failed switch was not logged: [$(cat \
"$T/mux.log" 2>/dev/null)]"

# --- everything it must DECLINE -----------------------------------------
# Each of these is a mis-click. Landing somewhere would be worse than nothing,
# so the only acceptable outcome is an empty log and a zero exit.
for _bad in '' 's:' 'x:alpha' 'alpha' 'user|s:alpha' '-' 'S:alpha' \
    'p:' 'p:r' 'p:r7' 'p:x$3' 'P:r$3'; do
  _rc=0; _o=$(click "$_bad" '/dev/pts/3') || _rc=$?
  [ "$_rc" -eq 0 ] || fail "tag [$_bad] exited $_rc instead of no-opping"
  [ -z "$_o" ] || fail "tag [$_bad] acted on a mis-click: [$_o]"
done

# --- the v: tension chip cycles the VIEW MODE, not a session -------------
# Clicking it is how the tension is settled without looking up a verb, so it
# must not be mistaken for a session named `v:...`.
mkdir -p "$T/vbin"
cat >"$T/vbin/mux-views" <<'EOF'
#!/bin/sh
printf 'views %s\n' "$*" >>"$LOG"
EOF
chmod +x "$T/vbin/mux-views"
# RELOCATED, SO ITS LIBS COME WITH IT. The copy exists to put a fake
# mux-views next door, and a helper resolves its libs as `$(dirname $0)/../lib`,
# so a bare copy leaves mux-exit_lib unreachable and the helper refuses before
# it dispatches: the test then exits with no verdict at all.
mkdir -p "$T/lib"
cp "$HERE/lib/mux-exit_lib" "$T/lib/"
cp "$HERE/libexec/mux-click" "$T/vbin/mux-click"
: >"$LOG"
env PATH="$T/bin:$PATH" "$T/vbin/mux-click" 'v:fit' '/dev/pts/3' >/dev/null 2>&1
grep -qx 'views next' "$LOG" \
  || fail "the tension chip did not cycle the view mode: [$(cat "$LOG")]"
grep -q 'switch-client' "$LOG" \
  && fail "the tension chip was treated as a session switch"

# --- an EDGE COUNT pages the strip, and never switches -------------------
# `p:r$5`: the client's page file records the session it was clicked from,
# the side and the pivot, and the strip is redrawn now. Lands where the
# render reads it (the lib's path, from this socket's namespace).
_pf=$T/run/mux/strip-page/pg/_dev_pts_3
_o=$(env XDG_RUNTIME_DIR="$T/run" TMUX="/x/pg,1,0" CLICK_SID='$2' \
  PATH="$T/bin:$PATH" "$HERE/libexec/mux-click" 'p:r$5' '/dev/pts/3' 2>&1)
[ -z "$_o" ] || fail "a page click printed into the pane: [$_o]"
[ "$(cat "$_pf" 2>/dev/null)" = '$2 r $5' ] || fail "a page click wrote \
[$(cat "$_pf" 2>/dev/null)] to the page, want [\$2 r \$5]"
grep -q 'refresh refresh-client -S -t /dev/pts/3' "$LOG" \
  || fail "a page click did not redraw the strip: [$(cat "$LOG")]"
grep -q switch "$LOG" && fail "a page click switched session: [$(cat \
"$LOG")]"
# No client, or a client tmux cannot name a session for: no page at all.
rm -f "$_pf"
for _c in '' /dev/pts/3; do
  : >"$LOG"
  env XDG_RUNTIME_DIR="$T/run" TMUX="/x/pg,1,0" CLICK_SID='' \
    PATH="$T/bin:$PATH" "$HERE/libexec/mux-click" 'p:l$5' "$_c" >/dev/null 2>&1
  [ ! -e "$_pf" ] || fail "a page was written with client [$_c] and no \
session: [$(cat "$_pf")]"
  [ ! -s "$LOG" ] || fail "a page click with client [$_c] and no session \
acted: [$(cat "$LOG")]"
done

# --- the banner is IDEMPOTENT across re-runs ----------------------------
# It rebuilds status-format[0] from a stashed pristine default. Appending
# instead would grow the status line on every `mux reload`, forever.
: >"$OPTS"; : >"$LOG"
printf 'status-format[0]\tPRISTINE\n' >"$OPTS"
banner() { env PATH="$T/bin:$PATH" "$HERE/libexec/mux-status-banner" 2>&1; }
banner || fail "the banner script failed"
[ "$(opt @mux-sf0-default)" = PRISTINE ] \
  || fail "the pristine default was not stashed: [$(opt @mux-sf0-default)]"
_first=$(opt 'status-format[0]')
case $_first in
  PRISTINE*) ;;
  *) fail "the rebuild lost the pristine default: [$_first]" ;;
esac
case $_first in
  *PREFIX*) ;;
  *) fail "the prefix banner is missing: [$_first]" ;;
esac

# Re-run twice more: the value must be IDENTICAL, not accumulated.
banner >/dev/null; banner >/dev/null
[ "$(opt 'status-format[0]')" = "$_first" ] \
  || fail "re-running accumulated banners:
first: $_first
now:   $(opt 'status-format[0]')"
# ... and the count of banner fragments stays at one.
_n=$(printf '%s' "$(opt 'status-format[0]')" \
  | awk '{ n = gsub(/align=centre/, ""); print n }')
[ "$_n" -eq 1 ] || fail "status-format[0] carries $_n banners, want 1"

# --- the stash is read, not re-captured, once it exists -----------------
# If it re-stashed on every run, the second stash would capture the ALREADY
# BANNERED value and the pristine default would be lost for good.
[ "$(opt @mux-sf0-default)" = PRISTINE ] \
  || fail "the stash was overwritten with a bannered value:
$(opt @mux-sf0-default)"

# --- the WINDOW LIST is split: pinned first, the rest scroll --------------
# Surgery on the stashed default, located by brace depth. The fixture has the
# default's shape: a list region, its markers, and one #{W:NOTCUR,CUR} loop.
: >"$OPTS"
_def='L#[list=on align=left]#[list=left-marker]<#[list=right-marker]>'
_def="$_def"'#[list=on]#{W:A#{x,y},B list=focus #[norange list=on default]}T'
printf 'status-format[0]\t%s\n' "$_def" >"$OPTS"
banner >/dev/null
_sf=$(opt 'status-format[0]')
case $_sf in
  *'#[list=left-marker]#[bold]◀#[nobold]#[list=right-marker]'*) ;;
  *) fail "the window scroll markers are not triangles: [$_sf]" ;;
esac
case $_sf in *'#[list=right-marker]#[bold]▶#[nobold]'*) ;;
  *) fail "the right scroll marker is not a bold triangle: [$_sf]" ;;
esac
# THE BODIES ARE STORED ONCE and every pass draws them by reference (a
# format inlining them ran into tmux's command length limit): the current
# window's pinned body drops list=focus and does not re-open the list.
[ "$(opt @mux-wa)" = 'A#{x,y}' ] || fail "@mux-wa: [$(opt @mux-wa)]"
[ "$(opt @mux-wb)" = 'B list=focus #[norange list=on default]' ] \
  || fail "@mux-wb: [$(opt @mux-wb)]"
[ "$(opt @mux-wbp)" = 'B #[norange default]' ] \
  || fail "the pinned current body keeps list=focus: [$(opt @mux-wbp)]"
_pin='#{||:#{@mux-pin},#{&&:#{window_start_flag},#{==:#{W:#{@mux-pin}},}}}'
_q1='#{==:#{@mux-pin},1}'
_want="L#[nolist align=#{status-justify}]#{W:#{?$_q1,#{E:@mux-wa},},"
_want="$_want#{?$_q1,#{E:@mux-wbp},}}"
case $_sf in
  "$_want"*'}}#[list=on align=left]'*) ;;
  *) fail "the pinned region is wrong (it must sit OUTSIDE the list, in
position passes, and draw the pinned current body): [$_sf]" ;;
esac
_ix="#{W:#{?$_pin,,#{E:@mux-wa}},#{?$_pin,,#{E:@mux-wb}}}"
case $_sf in
  *"#[list=on]#{?#{==:#{@mux-window-order},recent},"*",$_ix}T"*) ;;
  *) fail "the scrolling region does not hold the unpinned windows, in
index order unless the session's order is recent: [$_sf]" ;;
esac

# --- the ORDER: `recent` draws by @mux-rank, evaluated by a REAL tmux -----
# One pass per rank, then every window ranked past them or not at all, in
# index order. Pinned windows (here the first, as nothing is pinned) stay out
# of the scrolling region whatever their rank.
_def='L#[list=on align=left]#[list=left-marker]<#[list=right-marker]>'
_def="$_def"'#[list=on]#{W:#{window_index}.,#{window_index}* list=focus '
_def="$_def"'#[norange list=on default]}T'
printf 'status-format[0]\t%s\n' "$_def" >"$OPTS"
banner >/dev/null
_sf=$(opt 'status-format[0]')
_so=$(tmux_fresh_socket muxord)
_rt() { tmux -u -L "$_so" -f /dev/null "$@"; }
_rt new-session -d -s o -x 200 -y 10 'sleep 60'
for _i in 1 2 3 4 5 6 7 8 9 10; do _rt new-window -d -t o: 'sleep 60'; done
for _o in @mux-wa @mux-wb @mux-wbp; do _rt set -g "$_o" "$(opt "$_o")"; done
# Ranks: window 4 first, 9 second, 2 at the last pass rank (8), 6 past it
# (12, so index order with the unranked), 0 ranked but pinned.
_rt set -w -t o:4 @mux-rank 1 \; set -w -t o:9 @mux-rank 2 \; \
  set -w -t o:2 @mux-rank 8 \; set -w -t o:6 @mux-rank 12 \; \
  set -w -t o:0 @mux-rank 3
_draw() {   # ORDER -> the scrolling region's window indices, as drawn
  _rt set -t o @mux-window-order "$1"
  _rt display -p -t o: "$_sf" | sed 's/#\[[^]]*\]//g; s/^.*▶//; s/[*T]//g'
}
_got=$(_draw recent)
_got_ix=$(_draw index)
# THE PINNED REGION IN POSITION ORDER: 7 at 1, 3 at 2, 5 and 9 tied at 3
# (index order), 1 pinned by a word (after every position), 0 unpinned now.
_rt set -w -t o:7 @mux-pin 1 \; set -w -t o:3 @mux-pin 2 \; \
  set -w -t o:9 @mux-pin 3 \; set -w -t o:5 @mux-pin 3 \; \
  set -w -t o:1 @mux-pin yes
_gotp=$(_rt display -p -t o: "$_sf" | sed 's/#\[[^]]*\]//g; s/◀.*//; s/^L//;
  s/[*]//g')
# AND IT FITS: the format built from tmux's OWN default must be accepted by
# a real `set` (tmux refuses a command past ~16 KB, and the bar then keeps
# the stock format with nothing pinned).
_rd=$(_rt show -gv 'status-format[0]')
printf 'status-format[0]\t%s\n' "$_rd" >"$OPTS"
banner >/dev/null
_rerr=$(_rt set -g 'status-format[0]' "$(opt 'status-format[0]')" 2>&1) \
  || fail "tmux refused the banner built from its own default: $_rerr \
($(opt 'status-format[0]' | wc -c) bytes)"
tmux_drop_socket "$_so"
[ "$_gotp" = '7.3.5.9.1.' ] || fail "the pinned region drew [$_gotp], want \
positions 1, 2, the tie at 3 in index order, then the word pin"
[ "$_got" = '4.9.2.1.3.5.6.7.8.10.' ] || fail "recent order drew [$_got],
want rank 1, 2 and 8 first, then the rest in index order, pin excluded"
[ "$_got_ix" = '1.2.3.4.5.6.7.8.9.10.' ] \
  || fail "index order drew [$_got_ix]"

# --- the global order comes from the config, a bad value is the default ---
: >"$OPTS"
printf 'status-format[0]\tX\n' >"$OPTS"
mkdir -p "$T/conf"
printf 'window-order recent\n' >"$T/conf/config"
MUX_DIR=$T/conf banner >/dev/null; unset MUX_DIR
[ "$(opt @mux-window-order)" = recent ] \
  || fail "config window-order recent did not reach the global option: \
[$(opt @mux-window-order)]"
printf 'window-order sideways\n' >"$T/conf/config"
MUX_DIR=$T/conf banner >/dev/null; unset MUX_DIR
[ "$(opt @mux-window-order)" = index ] \
  || fail "a bad window-order was passed on: [$(opt @mux-window-order)]"

# A CUSTOMISED format, with no default-shaped loop, is left exactly as it was.
: >"$OPTS"
printf 'status-format[0]\t%s\n' 'MINE #{W:x}' >"$OPTS"
banner >/dev/null
case $(opt 'status-format[0]') in
  'MINE #{W:x}#[align=centre]'*) ;;
  *) fail "a custom status-format was rewritten: [$(opt 'status-format[0]')]" ;;
esac

# --- tab names go through @mux-win-w with their glyph, and only once ------
_lc='#{=/#{@mux-win-w}/…:#{?@mux-label,#{@mux-label},#{window_name}}}'
_tab="#I:#{?@mux-wglyph,#{@mux-wglyph} ,}$_lc#F"
: >"$OPTS"
printf 'status-format[0]\tX\nwindow-status-format\t#I:#W#F\n' >"$OPTS"
banner >/dev/null; banner >/dev/null
[ "$(opt window-status-format)" = "$_tab" ] \
  || fail "the tab name is not cut through @mux-win-w exactly once: \
[$(opt window-status-format)]"
# A server an older mux already rewrote (the cut, no glyph) gains the glyph.
: >"$OPTS"
printf 'status-format[0]\tX\nwindow-status-format\t%s\n' \
  '#I:#{=/#{@mux-win-w}/…:window_name}#F' >"$OPTS"
banner >/dev/null; banner >/dev/null
[ "$(opt window-status-format)" = "$_tab" ] \
  || fail "an older rewrite did not gain the glyph once: \
[$(opt window-status-format)]"
# One with the glyph and no label (mux 0.90) gains the label once.
: >"$OPTS"
printf 'status-format[0]\tX\nwindow-status-format\t%s\n' \
  '#I:#{?@mux-wglyph,#{@mux-wglyph} ,}#{=/#{@mux-win-w}/…:window_name}#F' \
  >"$OPTS"
banner >/dev/null; banner >/dev/null
[ "$(opt window-status-format)" = "$_tab" ] \
  || fail "a 0.90 rewrite did not gain the label once: \
[$(opt window-status-format)]"

# --- the PIN POSITIONS: the class the banner matches is the range ---------
. "$HERE/lib/mux-window_lib"
_k=1 _cls=
while [ "$_k" -le "$MUX_PIN_POSITIONS" ]; do _cls="$_cls$_k"; _k=$((_k + 1))
done
[ "$MUX_PIN_CLASS" = "[$_cls]" ] || fail "MUX_PIN_CLASS [$MUX_PIN_CLASS] \
does not enumerate 1..$MUX_PIN_POSITIONS"

# --- the BINDING routes every mux range to mux-click, on real tmux --------
# The condition is read from share/mux.tmux and evaluated by tmux itself
# with each range in place of the mouse's: a chip (s:), an edge count (p:)
# and the view glyph (v:) go to mux-click; the window list (tmux's own
# `window` range) keeps the default.
_cond=$(sed -n "s/^  if -F '\\(.*\\)' {$/\\1/p" "$HERE/share/mux.tmux" \
  | head -1)
[ -n "$_cond" ] || fail "no click condition found in share/mux.tmux"
_so=$(tmux_fresh_socket muxclick)
_rt() { tmux -u -L "$_so" -f /dev/null "$@"; }
_rt new-session -d -s t 'sleep 60'
for _pair in 's:$7 1' 'p:r$7 1' 'p:l$2 1' 'v:mode 1' 'window 0' ' 0'; do
  _rg=${_pair% *}; _want=${_pair##* }
  _got=$(_rt display -p "$(printf '%s' "$_cond" \
    | sed "s/#{mouse_status_range}/$_rg/g")")
  [ "$_got" = "$_want" ] || { tmux_drop_socket "$_so"; fail "the click \
binding sends range [$_rg] to mux-click=$_got, want $_want"; }
done
# THE LABEL DRAWS IN PLACE OF THE NAME, and the tight-mode cut applies to
# it, on real tmux (the nested conditional inside `#{=...:}` is the part a
# stub cannot vouch for).
_rt rename-window -t t:0 worker-3f2a
[ "$(_rt display -p -t t:0 "$_lc")" = worker-3f2a ] || { tmux_drop_socket \
  "$_so"; fail "with no label the tab did not draw the window name"; }
_rt set -w -t t:0 @mux-label 'Build feed'
[ "$(_rt display -p -t t:0 "$_lc")" = 'Build feed' ] || { tmux_drop_socket \
  "$_so"; fail "the label did not replace the name on the tab"; }
_rt set -w -t t:0 @mux-win-w 6
[ "$(_rt display -p -t t:0 "$_lc")" = 'Build …' ] || { tmux_drop_socket \
  "$_so"; fail "tight mode did not cut the label: \
[$(_rt display -p -t t:0 "$_lc")]"; }
tmux_drop_socket "$_so"

pass
