#!/bin/sh
# test/mux-focus-hooks.t - every shipped ACTIVATE hook under
# share/desktop-notifier/focus/, which raises the window showing a host's
# latch after the tray has already switched that host's session.
#
# WRITTEN BECAUSE THE FIRST TWO HAD NEVER EXECUTED. The only test naming them
# read `desktop-notifier-activate focus-kitty` out of a config file and
# asserted the STRING came back, which is a test of the config reader.
# Shipping a hook and running it are different acts, and this was the FOURTH
# time this package found a shipped hook completely dark: both latch hooks,
# then all four envhooks, then the notifier's own config key, then these.
#
# AND FOUR OF THE SIX CANNOT BE RUN AGAINST THEIR COMPOSITOR HERE, which is
# the honest limit and decides what this file asserts. sway, Hyprland, niri
# and X11 are not available on this fleet, so what is testable is everything
# EXCEPT whether each compositor accepts the syntax: the guards, the exit
# contract, and the ARGV composed. Each hook's own header says which half is
# verified, because a hook whose mechanism was read rather than run is a
# different thing and 0.81's ET support is what this package paid to learn it.
#
# THE CONTRACT IS 78, NEVER 1, the same three-answer contract latch's hooks
# use. 78 is "cannot answer": not finding the window, not having the tool,
# and the compositor not being the live one are all different facts from the
# raise having failed, and the notifier REPORTS a non-zero exit rather than
# swallowing it, so a misconfigured hook says so instead of doing nothing.
#
# THE ASSERTIONS ARE ON THE ARGV wherever the rule is about WHAT was asked.
# Every hook anchors on a PROCESS: MUX_FOCUS_PIDS, a pid and its ancestors,
# nearest first, which the notifier derives from the client it switched.
# Never on a title, which repeats (one session name inside and outside a
# partition, two terminals on one host). Each fixture below carries a TITLE
# DECOY, a window whose title a `[host]` matcher would pick, and the case
# fails if it is the one raised. A hook that raised the wrong window still
# exits 0, so only the recorded argv can tell them apart.
set -eu
_name=mux-focus-hooks
. "$(dirname "$0")/harness_lib"

HOOKS=$HERE/share/desktop-notifier/focus
mkdir -p "$T/bin"
ARGV=$T/argv
export ARGV

# EVERY SHIPPED HOOK IS SWEPT, not a list written here, so a new one cannot
# arrive untested: the generic cases below run over whatever is in the
# directory, and the per-hook argv cases name each explicitly.
ALL=$(find "$HOOKS" -type f | sed 's|.*/||' | sort)
_n=$(printf '%s\n' "$ALL" | wc -l)
[ "$_n" -ge 6 ] || fail "only $_n focus hooks found, which is fewer than the
tree has shipped since the focus/toast split: [$(printf '%s\n' "$ALL" \
| tr '\n' ' ')]"

# focus/wayfire's TOOL IS python3, so its absence is a skip rather than a
# failure, the same call test/lab makes about a missing compositor.
PY3=$(command -v python3 2>/dev/null || true)
[ -n "$PY3" ] || skip "no python3, which focus/wayfire needs"

# A tool that records what it was asked and answers as told.
mk() {   # <name> <exit-code> [stdout]
  # REMOVED FIRST: mk_jq links the real jq here, and writing through that
  # link would overwrite the system's jq.
  rm -f "$T/bin/$1"
  cat >"$T/bin/$1" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$ARGV"
${3:+printf '%s\\n' '$3'}
exit $2
EOF
  chmod +x "$T/bin/$1"
}
# A kitten stub that models ONE kitty window: its child process is
# $KWIN, reachable only at $KSOCK when that is set. `ls --match pid:N`
# answers whether N is that window (the hook's search); `focus-window`,
# `ls ... and state:focused` (the VERIFY) and `kitten` answer as told.
# The verify is the point: measured against a live kitty, `focus-window`
# exits 0 having moved NOTHING whenever the target is in another OS window.
mk_kitten() {   # <focus-window rc> <verify rc> [kitten rc]
  rm -f "$T/bin/kitten"
  cat >"$T/bin/kitten" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$ARGV"
[ "\$1" = @ ] && [ "\$2" = --to ] || exit 9
_a=\$3; shift 3
[ -z "\${KSOCK:-}" ] || [ "\$_a" = "\$KSOCK" ] || exit 1
_w=pid:\${KWIN:-200}
case \$1 in
  (focus-window) exit $1 ;;
  (kitten)       exit ${3:-0} ;;
  (ls)
    case \$3 in
      ("\$_w") exit 0 ;;
      ("\$_w and state:focused") exit $2 ;;
    esac
    exit 1 ;;
esac
exit 0
EOF
  chmod +x "$T/bin/kitten"
}

# Every tool any hook reaches for, all succeeding, so a generic case fails
# only for the reason it is testing.
mkall() {
  mk_kitten 0 0; mk swaymsg 0; mk hyprctl 0 ok
  mk wmctrl 0; mk niri 0 '[]'; mk jq 0 '7'
  # NIRI'S CHOICE IS MADE IN jq, so its happy-path cases need the real one
  # (linked over the stub by mk_jq); the generic cases keep the stub.
  # A REAL python3, by name, because focus/wayfire's tool IS python3: there
  # is no wayfire IPC client to stub, so the hook speaks the protocol itself
  # and a recording stub would replace the logic under test. This is the
  # same move CI makes for `timeout`, with the difference stated: there a
  # harness dependency is linked in, here it is the hook's own.
  ln -sf "$PY3" "$T/bin/python3"
  # awk likewise: focus/wmctrl reads `wmctrl -lp` with it.
  # INTO the directory, keeping awk's own name.
  _awk=$(command -v awk); ln -sf "$_awk" "$T/bin"
}
# EVERY COMPOSITOR'S ENV AT ONCE, so the generic cases get past each hook's
# liveness guard whichever hook they are running. A real box never looks like
# this; the point is to reach the code under test.
LIVE="WAYFIRE_SOCKET=/run/wf.sock SWAYSOCK=/run/sway.sock
HYPRLAND_INSTANCE_SIGNATURE=sig NIRI_SOCKET=/run/niri.sock DISPLAY=:0
KITTY_LISTEN_ON=unix:/run/kitty.sock"

# THE CHAIN EVERY CASE USES unless it sets its own: 300 is the switched
# client, 200 the shell a terminal window runs, 100 the terminal process.
PIDS="300 200 100"
run() {   # <hook> [args...] -> exit code, with stderr in $T/err
  : >"$ARGV"
  _h=$1; shift
  _r=0
  # A CURATED PATH, holding NOTHING but the stubs. Every hook reaches for
  # `command -v`, `echo` and `printf`, which are builtins, so the only thing
  # any of them can find is what this test put there. With /usr/bin on the
  # end, `kitten`, `swaymsg` and `jq` are REAL on this box and the
  # missing-tool case silently becomes the tool-fails case: green here, and a
  # false pass on a developer's machine, which is the direction that wastes
  # the most time.
  # shellcheck disable=SC2086
  # THE STUBS' OWN KNOBS pass through `env -i` by name; nothing else does.
  env -i PATH="$T/bin" MUX_FOCUS_PIDS="$PIDS" KWIN="${KWIN:-200}" \
    KSOCK="${KSOCK:-}" WM_ROWS="${WM_ROWS:-}" NIRI_WINS="${NIRI_WINS:-}" \
    $ENVSET \
    "$HOOKS/$_h" "$@" >"$T/out" 2>"$T/err" || _r=$?
  echo "$_r"
}
eq() { [ "$2" = "$3" ] || fail "$1: got [$2] want [$3]"; }
errhas() { case "$(cat "$T/err")" in (*"$1"*) ;;
  (*) fail "$2: want [$1] in [$(cat "$T/err")]" ;; esac; }

# --- NO LABEL IS A USAGE ERROR, AND IT IS 78 LIKE EVERYTHING ELSE --------
# Not 2: this is a hook answering mux, so it speaks the hook contract rather
# than mux's own exit codes, and a caller must not have to know which.
#
# SWEPT OVER EVERY HOOK, which is what makes a new one arrive tested: the
# message names the hook by its path, so `focus/sway` rather than the bare
# `sway` a reader could confuse with the compositor.
ENVSET=$LIVE
for _h in $ALL; do
  mkall
  eq "no-label-$_h" "$(run "$_h")" 78
  errhas "usage: focus/$_h" "no-label-$_h-says-so"
  [ ! -s "$ARGV" ] || fail "focus/$_h ran its tool with no label to match"
done

# --- NO PROCESS TO ANCHOR ON IS 78, BEFORE ANY TOOL --------------------
# The contract that replaced titles: without MUX_FOCUS_PIDS a hook could
# only guess a window, so it refuses, and a value that is not a pid list
# (it crosses a process boundary) is refused the same way.
for _bad in "" "12;rm" "abc" "300 2x 100"; do
  PIDS=$_bad
  for _h in $ALL; do
    mkall
    eq "no-pids-$_h-[$_bad]" "$(run "$_h" box)" 78
    errhas "MUX_FOCUS_PIDS" "no-pids-$_h-names-it"
    [ ! -s "$ARGV" ] || fail "focus/$_h ran its tool with no pid chain"
  done
done
PIDS="300 200 100"

# --- A MISSING TOOL IS 78, AND NAMES THE TOOL ---------------------------
# The likeliest real failure: the hook is wired and the tool for it is not
# installed. Saying WHICH command is absent is the difference between a
# one-line fix and a hunt.
#
# ONE ROW PER HOOK because the tool differs, and the table is the point: it
# is also the only place the tool each hook depends on is written down in one
# view.
for _row in "kitty kitten" "wayfire python3" "sway swaymsg" \
            "hyprland hyprctl" "wmctrl wmctrl" "niri niri"; do
  # shellcheck disable=SC2086   # a two-word table row, split on purpose
  set -- $_row
  mkall; rm -f "$T/bin/$2"
  eq "missing-$2" "$(run "$1" box)" 78
  errhas "$2 is not on PATH" "missing-$2-names-it"
done

# --- A HOOK WHOSE COMPOSITOR IS NOT LIVE IS 78, BEFORE THE TOOL ---------
# Checked in that order deliberately: the tool being installed tells you
# nothing about the compositor running right now, and that is the usual
# missing half. swaymsg in particular is installed on this very box, which
# runs wayfire.
for _row in "wayfire WAYFIRE_SOCKET" "sway SWAYSOCK" \
            "hyprland HYPRLAND_INSTANCE_SIGNATURE" "niri NIRI_SOCKET" \
            "wmctrl DISPLAY"; do
  # shellcheck disable=SC2086   # a two-word table row, split on purpose
  set -- $_row
  mkall
  # THE WHOLE ENV MINUS ONE NAME, so the hook meets exactly the state being
  # described rather than an empty environment that several guards would
  # refuse for their own reasons.
  # shellcheck disable=SC2086   # LIVE is a list of assignments, split
  ENVSET=$(printf '%s\n' $LIVE | grep -v "^$2=" | tr '\n' ' ')
  eq "unset-$2" "$(run "$1" box)" 78
  errhas "$2" "unset-$2-names-the-variable"
  [ ! -s "$ARGV" ] || fail "focus/$1 ran its tool with $2 unset"
  ENVSET=$LIVE
done
# AND WAYFIRE NAMES THE REMEDY, not just the variable: the socket comes from
# a plugin you have to enable, so "unset" alone sends you looking for a bug.
mkall
# ON ITS OWN LINE, because a directive attaches to the next COMMAND: above
# `mkall; ENVSET=...` it covered the `mkall` and the assignment stayed
# flagged, which is a trap this tree has already paid for once.
# shellcheck disable=SC2086   # LIVE is a list of assignments, split
ENVSET=$(printf '%s\n' $LIVE | grep -v '^WAYFIRE_SOCKET=' | tr '\n' ' ')
run wayfire box >/dev/null
errhas "ipc plugin" wayfire-names-the-remedy
ENVSET=$LIVE

# --- THE HAPPY PATH: EACH HOOK'S OWN PID MATCHER -----------------------
# kitty: the window is the one whose CHILD is in the chain, found by
# walking (child, parent) pairs. 300 is no window, 200 is; then the act and
# the VERIFY name that window by pid, never by title.
mkall
eq kitty-ok "$(run kitty northwood)" 0
eq kitty-argv "$(cat "$ARGV")" "\
@ --to unix:/run/kitty.sock ls --match pid:300
@ --to unix:/run/kitty.sock ls --match pid:200
@ --to unix:/run/kitty.sock focus-window --match pid:200
@ --to unix:/run/kitty.sock ls --match pid:200 and state:focused"

# `{kitty_pid}` IN --to IS FILLED FROM THE CHAIN: the parent of the window's
# child is the kitty process, whose own socket is the one asked. With one
# kitty per window this is what makes a single config line reach them all.
mkall
eq kitty-template-rc "$(KSOCK=unix:@mux-100 \
  run kitty --to 'unix:@mux-{kitty_pid}' northwood)" 0
eq kitty-template-argv "$(cat "$ARGV")" "\
@ --to unix:@mux-200 ls --match pid:300
@ --to unix:@mux-100 ls --match pid:200
@ --to unix:@mux-100 focus-window --match pid:200
@ --to unix:@mux-100 ls --match pid:200 and state:focused"

# NO WINDOW HOLDS ANY PID: 78, and nothing is focused.
mkall
eq kitty-no-window "$(KWIN=999 run kitty northwood)" 78
errhas "no kitty window" kitty-no-window-says-so
case $(cat "$ARGV") in
  (*focus-window*) fail "kitty-no-window: it focused something anyway" ;;
esac

# WAYFIRE IS ASSERTED ON ITS REQUESTS, not an argv, because it has no tool
# to record: `wf_serve` stands a fake socket up and logs what arrived. What
# this pins is the pair that matters, and the SECOND half is the hook's
# whole reason for being two steps: the anchor matched the window carrying
# it, and the id handed to wayfire is THAT window's.
#
# THE PREVIOUS VERSION OF THIS CASE PINNED A DEFECT. It asserted
# `focus-window title:\[northwood\]` against a stubbed `wf-msg`, and
# `wf-msg` does not exist: no apt package, no source tree, and not among
# wayfire's eight binaries. Measured against a live compositor, of 79 IPC
# methods none matches by title, so neither the tool nor the verb nor the
# argument form was real. A stub cannot refuse a call the tool would never
# have understood, which is the limit this whole file states in its header.
wf_serve() {   # <views-json> [focus-error]
  rm -f "$T/wf.log" "$T/wf.sock" "$T/wf.sock.ready"
  printf '%s' "$1" >"$T/wf.views"
  "$PY3" "$HERE/test/wffake.py" "$T/wf.sock" "$T/wf.log" "$T/wf.views" \
    "${2:-}" >"$T/wf.err" 2>&1 &
  WF_PID=$!
  _i=0
  while [ "$_i" -lt 100 ]; do
    [ -f "$T/wf.sock.ready" ] && return 0
    _i=$((_i + 1)); sleep 0.05
  done
  fail "the fake wayfire socket never came up: $(cat "$T/wf.err" 2>/dev/null)"
}
# `wait` IS GUARDED, because a server the test killed answers 128+SIGTERM and
# `set -e` would turn that into a no-verdict exit with no output. This suite
# has paid for exactly that once.
wf_stop() { kill "$WF_PID" 2>/dev/null || :; wait "$WF_PID" 2>/dev/null || :; }

# THREE DECOYS BEFORE THE TARGET, and the ordering IS the assertion: 3 has
# the title a `[host]` matcher picks, 4 belongs to a FARTHER process in the
# chain (50, outside the terminal), and only 5, the terminal's pid (100),
# is right. First-match or farthest-match would land on a decoy.
PIDS="300 200 100 50"
WF_VIEWS='[{"id": 3, "mapped": true, "role": "toplevel", "pid": 999,
  "title": "mux api [northwood]"},
 {"id": 4, "mapped": true, "role": "toplevel", "pid": 50,
  "title": "other"},
 {"id": 5, "mapped": true, "role": "toplevel", "pid": 100,
  "title": "mux:main"}]'

mkall
ENVSET="WAYFIRE_SOCKET=$T/wf.sock"
wf_serve "$WF_VIEWS"
eq wayfire-ok "$(run wayfire northwood)" 0
wf_stop
eq wayfire-methods "$(sed -n 's/.*"method": "\([^"]*\)".*/\1/p' "$T/wf.log")" \
  "window-rules/list-views
window-rules/focus-view"
# THE ID IS THE LOAD-BEARING FIELD: 5 is the terminal's view.
case "$(cat "$T/wf.log")" in
  (*'"id": 5'*) ;;
  (*) fail "wayfire-id: focused the wrong view: $(cat "$T/wf.log")" ;;
esac

# NO MATCH IS 78, and the hook never asks wayfire to focus anything: an id
# it guessed would be a wrong window raised with every appearance of
# success.
PIDS="300 200"
wf_serve "$WF_VIEWS"
eq wayfire-no-match "$(run wayfire northwood)" 78
wf_stop
errhas "no wayfire window belongs" wayfire-no-match-says-so
case "$(cat "$T/wf.log")" in
  (*focus-view*) fail "wayfire-no-match: it focused something anyway" ;;
esac
PIDS="300 200 100 50"

# ONE PROCESS, TWO WINDOWS (a single kitty instance) cannot be told apart
# by pid, so it is refused, naming the hook that can, never guessed.
wf_serve '[{"id": 5, "mapped": true, "role": "toplevel", "pid": 100,
  "title": "a"}, {"id": 6, "mapped": true, "role": "toplevel", "pid": 100,
  "title": "b"}]'
eq wayfire-ambiguous "$(run wayfire northwood)" 78
wf_stop
errhas "draws 2 windows" wayfire-ambiguous-says-so
errhas "focus/kitty" wayfire-ambiguous-names-kitty
case "$(cat "$T/wf.log")" in
  (*focus-view*) fail "wayfire-ambiguous: it focused one anyway" ;;
esac

# AN ERROR IN THE PAYLOAD IS A FAILURE, which is the half no exit code can
# carry here: a socket has no status, so a refused focus arrives as
# `{"error": ...}` on a healthy connection. Measured against a live
# compositor, since the alternative assumption is kitty's bug, where a
# focus call reported success having moved nothing.
wf_serve "$WF_VIEWS" "No view with id=5"
eq wayfire-payload-error "$(run wayfire northwood)" 78
wf_stop
errhas "could not focus view 5" wayfire-payload-error-says-so

# AN UNMAPPED VIEW IS NOT A CANDIDATE, which is wayfire's own filter: a
# background or unmapped view carrying the anchor would otherwise be raised
# and nothing would be on screen.
wf_serve '[{"id": 9, "mapped": false, "role": "toplevel", "pid": 100,
  "title": "mux api [northwood]"}]'
eq wayfire-unmapped "$(run wayfire northwood)" 78
wf_stop
errhas "no wayfire window belongs" wayfire-unmapped-says-so
ENVSET=$LIVE
PIDS="300 200 100"

# SWAY, HYPRLAND: each pid is tried with the compositor's own criterion,
# nearest first, and the walk STOPS at the first that lands. The stubs
# accept only pid 200, so the argv shows 300 tried, 200 taken, 100 never.
rm -f "$T/bin/swaymsg"; cat >"$T/bin/swaymsg" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$ARGV"
[ "\$*" = '[pid=200] focus' ]
EOF
chmod +x "$T/bin/swaymsg"
eq sway-ok "$(run sway northwood)" 0
eq sway-argv "$(cat "$ARGV")" '[pid=300] focus
[pid=200] focus'
PIDS="300"
eq sway-no-match "$(run sway northwood)" 78
errhas "no sway window belongs" sway-no-match-says-so
PIDS="300 200 100"

rm -f "$T/bin/hyprctl"; cat >"$T/bin/hyprctl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$ARGV"
case "\$*" in (*pid:200) echo ok ;; (*) echo 'No such window found' ;; esac
EOF
chmod +x "$T/bin/hyprctl"
eq hypr-ok "$(run hyprland northwood)" 0
eq hypr-argv "$(cat "$ARGV")" 'dispatch focuswindow pid:300
dispatch focuswindow pid:200'

# WMCTRL: `-lp` lists each window's pid; the nearest owning one is raised
# BY ID. The first row is the title decoy.
rm -f "$T/bin/wmctrl"; cat >"$T/bin/wmctrl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$ARGV"
[ "\$1" = -lp ] || exit 0
if [ -n "\$WM_ROWS" ]; then printf '%s\n' "\$WM_ROWS"; exit 0; fi
printf '%s\n' '0x01 0 999 box mux api [northwood]' '0x02 0 100 box term' \
  '0x03 0 200 box shell'
EOF
chmod +x "$T/bin/wmctrl"
eq wmctrl-ok "$(run wmctrl northwood)" 0
eq wmctrl-argv "$(cat "$ARGV")" '-lp
-ia 0x03'
eq wmctrl-ambiguous "$(WM_ROWS='0x02 0 200 b x
0x03 0 200 b y' run wmctrl northwood)" 78
errhas "draws 2 windows" wmctrl-ambiguous-says-so

# NIRI CHOOSES IN jq, so these need the real one. Its window list carries
# the same decoys as wayfire's.
mk_jq() { _j=$(command -v jq 2>/dev/null) || return 1
  rm -f "$T/bin/jq"; ln -s "$_j" "$T/bin/jq"; }
mkall
if mk_jq; then
  # shellcheck disable=SC2089   # JSON: its quotes are data, not shell
  NIRI_WINS='[{"id": 3, "pid": 999, "title": "mux api [northwood]"},
    {"id": 4, "pid": 100, "title": "term"},
    {"id": 7, "pid": 200, "title": "shell"}]'
  rm -f "$T/bin/niri"; cat >"$T/bin/niri" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$ARGV"
case "\$*" in (*windows*) printf '%s' "\$NIRI_WINS" ;; esac
EOF
  chmod +x "$T/bin/niri"
  eq niri-ok "$(run niri northwood)" 0
  case $(cat "$ARGV") in
    (*'msg action focus-window --id 7'*) ;;
    (*) fail "niri-focuses-the-nearest: [$(cat "$ARGV")]" ;;
  esac
  NIRI_WINS='[{"id": 4, "pid": 200}, {"id": 5, "pid": 200}]'
  eq niri-ambiguous "$(run niri northwood)" 78
  errhas "draws 2 windows" niri-ambiguous-says-so
  NIRI_WINS='[{"id": 4, "pid": 999}]'
  eq niri-no-match "$(run niri northwood)" 78
  errhas "no niri window belongs" niri-no-match-says-so
  unset NIRI_WINS
else
  printf 'note %s: no jq, so focus/niri'"'"'s choice is unchecked\n' "$_name"
fi

# --- A TOOL THAT FAILS IS 78, NOT ITS OWN CODE --------------------------
# A raise that did not happen is "cannot answer"; passing the tool's status
# through would mean the notifier had to learn each compositor's exit codes.
# WAYFIRE IS NOT IN THIS LOOP: it calls no tool whose status could be
# passed through, so its equivalent is a refused focus, which the
# `wayfire-payload-error` case above drives through the fake socket.
for _row in "sway swaymsg" "wmctrl wmctrl"; do
  # shellcheck disable=SC2086   # a two-word table row, split on purpose
  set -- $_row
  mkall; mk "$2" 3
  eq "failed-$1" "$(run "$1" northwood)" 78
done
# THE MESSAGE CHECK SITS WITH ITS OWN RUN, not after the loop: `errhas`
# reads whatever stderr was written LAST, so a case appended below the loop
# silently re-points it. That is the positional hazard this suite already
# records for a shared `$_o`.
errhas "wmctrl would not list the windows" wmctrl-failure-says-so

# kitty separately, since its stub takes two codes. The ACT failing first.
mkall; mk_kitten 3 0
eq failed-kitty "$(run kitty northwood)" 78
errhas "kitty refused to focus pid:200" failed-kitty-says-so

# --- AND HYPRLAND'S EXIT CODE IS NOT THE ANSWER -------------------------
# The one hook where a zero exit means nothing: `hyprctl dispatch` succeeds
# as a PROCESS and reports the outcome in its output, which is the shape that
# cost latch two shipped bugs (`ssh -V` and `et`'s usage errors, both of
# which reported a session that never existed). Asserted with a stub that
# exits 0 and says it failed, which is the state a bare rc check waves
# through.
mkall; mk hyprctl 0 "Invalid dispatcher"
eq hypr-exit-0-but-failed "$(run hyprland northwood)" 78
errhas "Invalid dispatcher" hypr-quotes-what-it-was-told
# And the control, because "it always fails" would pass the line above: a
# literal `ok` is the one output that counts.
mkall
eq hypr-ok-counts "$(run hyprland northwood)" 0

# --- NIRI WITHOUT jq ----------------------------------------------------
mkall; rm -f "$T/bin/jq"
eq niri-no-jq "$(run niri northwood)" 78
errhas "jq is not on PATH" niri-no-jq-names-it

# --- AND KITTY'S ZERO EXIT IS NOT THE ANSWER ----------------------------
# THE PRODUCT BUG THIS FILE EXISTS TO HOLD DOWN, found by building a lab
# environment for the hook and measured against a live kitty 0.45.0: two
# kitty OS windows, focus on the second, `focus-window --match` the first,
# and it exits 0 having moved nothing, in kitty's own view and the
# compositor's alike. kitty remote control can focus a window WITHIN an OS
# window and has no verb to RAISE one.
#
# So the hook asks a second question whose answer is an exit code
# (`ls --match "title:... and state:focused"`), and a stub that succeeds at
# the ACT and fails the VERIFY is the state a bare rc check waves through.
mkall; mk_kitten 0 1
eq kitty-acted-but-did-not-focus "$(run kitty northwood)" 78
errhas "is not focused" kitty-says-it-did-not-focus
errhas "cannot
RAISE one" kitty-names-the-limit
# And the control, because "it always fails" would pass the line above.
mkall
eq kitty-verify-ok "$(run kitty northwood)" 0

# --- A SOCKET IS REQUIRED, AND ITS ABSENCE IS NOT THE TOOL'S FAULT ------
# `kitten @` with no `--to` reaches kitty through the CONTROLLING TERMINAL
# of the window it runs inside, and a notification daemon has none: the real
# error is `open /dev/tty: no such device or address`, reported as the hook
# failing while `allow_remote_control yes` sits correctly in kitty.conf. So
# the hook refuses FIRST and says what to set, rather than letting kitten
# produce that.
mkall
# shellcheck disable=SC2086   # LIVE is a list of assignments, split
ENVSET=$(printf '%s\n' $LIVE | grep -v '^KITTY_LISTEN_ON=' | tr '\n' ' ')
eq kitty-no-socket "$(run kitty northwood)" 78
errhas "no kitty socket" kitty-no-socket-says-so
errhas "--listen-on" kitty-names-the-flag
[ ! -s "$ARGV" ] || fail "focus/kitty called kitten with no socket to talk
to, so the error a user sees is kitten's /dev/tty one rather than mux's"
ENVSET=$LIVE

# --- AND `--to` BEATS THE INHERITED VALUE -------------------------------
# The config case, which is the only one that matters in anger: the daemon
# has no KITTY_LISTEN_ON, so the address comes from the hook's own argument.
# Asserted on the ARGV, because both forms exit 0 and only what was ASKED
# tells them apart.
mkall
# CAPTURED, not called bare: `run` ANSWERS on stdout, so an uncaptured call
# leaks a lone `0` into the suite's output, which is where a real message
# goes to hide.
eq kitty-to-wins-rc "$(run kitty --to unix:/tmp/other.sock northwood)" 0
case $(sed -n 1p "$ARGV") in
  (*'--to unix:/tmp/other.sock'*) ;;
  (*) fail "kitty-to-wins: the flag did not reach kitten:
[$(sed -n 1p "$ARGV")]" ;;
esac

# --- A CLICK'S ACTIVATION TOKEN: SPENT BY KITTY, THROUGH THE KITTEN ------
# A token activates only a surface of the client that presents it, and
# `focus-window` cannot pass one: measured from the compositor side, a
# sandboxed kitty on another workspace is NOT raised by `focus-window` and IS
# raised by a kitten handed the token. So with a token the hook must not call
# `focus-window` at all, and must hand the kitten an ABSOLUTE path, since
# kitty imports it from its own process and cwd.
mkall
_kp=$(cd "$HERE/share/kittens" && pwd -P)/raise_window.py
ENVSET="$LIVE XDG_ACTIVATION_TOKEN=tok-1"
eq kitty-token-ok "$(run kitty northwood)" 0
eq kitty-token-argv "$(cat "$ARGV")" "\
@ --to unix:/run/kitty.sock ls --match pid:300
@ --to unix:/run/kitty.sock ls --match pid:200
@ --to unix:/run/kitty.sock kitten --match pid:200 $_kp tok-1
@ --to unix:/run/kitty.sock ls --match pid:200 and state:focused"

# KITTY REFUSING THE KITTEN (remote control not allowing it, or no such
# window) is a 78 that says so, never a silent success.
mkall; mk_kitten 0 0 1
eq kitty-token-refused "$(run kitty northwood)" 78
errhas "refused the raise kitten" kitty-token-refused-says-so

# A TOKEN THE COMPOSITOR DID NOT HONOUR gets no reply, so focus is polled
# and, when it never arrives, said, naming where the reason is.
mkall; mk_kitten 0 1 0
eq kitty-token-unfocused "$(run kitty northwood)" 78
errhas "presented the activation token" kitty-token-unfocused-says-so
[ "$(grep -c 'state:focused' "$ARGV")" -gt 1 ] \
  || fail "kitty-token-unfocused: focus was read once, not polled, so a
compositor that answers a moment later reads as a refusal"

# NO KITTEN ON DISK: refused before kitty is asked anything, because a
# token handed to `focus-window` instead would be dropped silently.
mkall
ENVSET="$LIVE XDG_ACTIVATION_TOKEN=tok-1 MUX_SHARE=$T/nowhere"
eq kitty-token-no-kitten "$(run kitty northwood)" 78
errhas "raise kitten is not at" kitty-token-no-kitten-says-so
[ ! -s "$ARGV" ] || fail "kitty-token-no-kitten: kitten was called anyway:
$(cat "$ARGV")"
ENVSET=$LIVE

pass
