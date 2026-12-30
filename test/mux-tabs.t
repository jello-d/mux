#!/bin/sh
# test/mux-tabs.t - every window tab but the current one gets a tile of its
# own, compiled by mux-themes into @theme-<name>-tab.
#
# An inactive tab drawn in the bar's colour merged into the bar and into the
# session name beside it. The tile is the bar's background mixed 20% toward
# the bar's text, derived once at compile time, so every theme gets one
# without an eighth key, and a theme that sets `tab` keeps its own. Driven
# against a REAL tmux server: the values are what tmux is handed.
set -eu
_name=mux-tabs
. "$(dirname "$0")/harness_lib"

mkdir -p "$T/share/themes"
cat >"$T/share/themes/hexy.theme" <<'THEME'
bar     bg=#0a2a44 fg=#b8d8f0
window  fg=#08202e bg=#ffc020 bold
accent  fg=#ffc020
THEME
# Indexed colours, comma-separated as tmux styles may be.
cat >"$T/share/themes/idx.theme" <<'THEME'
bar     bg=colour54,fg=colour189
window  fg=colour232 bg=colour141 bold
accent  fg=colour141
THEME
cat >"$T/share/themes/own.theme" <<'THEME'
bar     bg=#0a2a44 fg=#b8d8f0
window  fg=#08202e bg=#ffc020 bold
accent  fg=#ffc020
tab     bg=#111111 fg=#eeeeee
THEME
# Named colours cannot be mixed: no tab style, rather than a guess.
cat >"$T/share/themes/named.theme" <<'THEME'
bar     bg=black fg=white
window  fg=black bg=white bold
accent  fg=white
THEME

_so=$(tmux_fresh_socket muxtabs)
_rt() { tmux -u -L "$_so" -f /dev/null "$@"; }
_rt new-session -d -s t 'sleep 60'
_sp=$(_rt display -p '#{socket_path}')
# A stale value from before must go when the theme can no longer give one.
_rt set -g @theme-named-tab 'bg=#ff0000'
_err=$(TMUX="$_sp,1,0" MUX_SHARE=$T/share MUX_DIR=$T/conf \
  "$HERE/libexec/mux-themes" load 2>&1) || {
  tmux_drop_socket "$_so"; fail "mux-themes load failed: $_err"; }
_hexy=$(_rt show -gqv @theme-hexy-tab)
_idx=$(_rt show -gqv @theme-idx-tab)
_own=$(_rt show -gqv @theme-own-tab)
_named=$(_rt show -gqv @theme-named-tab)
# THE COMPILER IS HASHED WITH THE THEMES: a mux that compiles something new
# must re-push to a server whose theme files did not change. The same
# themes, loaded by a copy whose compiler differs by one comment, must stamp
# a different hash.
mkdir -p "$T/pkg/libexec" "$T/pkg/lib" "$T/cache"
cp "$HERE/lib/"* "$T/pkg/lib/"
cp "$HERE/libexec/mux-themes" "$T/pkg/libexec/"
_ld() {   # COMPILER -> the stamp its load writes
  rm -f "$T/cache"/mux-themes.*.sha
  TMUX="$_sp,1,0" MUX_SHARE=$T/share MUX_DIR=$T/conf MUX_CACHE=$T/cache \
    "$1" load >/dev/null 2>&1 || return 1
  cat "$T/cache"/mux-themes.*.sha
}
_h1=$(_ld "$T/pkg/libexec/mux-themes") || _h1=
printf '# a compiler change\n' >>"$T/pkg/libexec/mux-themes"
_h2=$(_ld "$T/pkg/libexec/mux-themes") || _h2=
tmux_drop_socket "$_so"
[ -n "$_h1" ] && [ -n "$_h2" ] || fail "load wrote no stamp ($_h1/$_h2)"
[ "$_h1" != "$_h2" ] \
  || fail "a changed compiler left the palette hash unchanged: [$_h1]"

# #0a2a44 -> #b8d8f0 by 0.2: 0a+0.2*(b8-0a)=2d, 2a->4d, 44->66.
[ "$_hexy" = 'bg=#2d4d66 fg=#b8d8f0' ] \
  || fail "hex bar: tab [$_hexy], want the bar mixed 20% toward its text"
# colour54 = (95,0,135), colour189 = (215,215,255): (119,43,159).
[ "$_idx" = 'bg=#772b9f fg=colour189' ] \
  || fail "indexed bar: tab [$_idx], want #772b9f on the bar's text"
[ "$_own" = 'bg=#111111 fg=#eeeeee' ] \
  || fail "a theme's own tab key was not kept: [$_own]"
[ -z "$_named" ] || fail "a named-colour bar left a tab style: [$_named]"

# The shipped bootstrap mirrors the default theme's compiled tile, so a bar
# drawn before the palette loads already has it.
_boot=$(sed -n "s/^set -g window-status-style  *'\(.*\)'$/\1/p" \
  "$HERE/share/mux.tmux")
_def=$(sed -n 's/^bar  *//p' "$HERE/share/themes/purple.theme")
_want=$(sed -n '/^TAB_MIX=/,/^}/p' "$HERE/libexec/mux-themes" \
  | { cat; printf 'theme_tab "%s"\n' "$_def"; } | sh)
[ -n "$_want" ] || fail "the default theme's tab could not be derived"
[ "$_boot" = "$_want" ] \
  || fail "the bootstrap tab style [$_boot] is not purple's [$_want]"

pass
