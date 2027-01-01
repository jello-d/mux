#!/bin/sh
# test/mux-hookenv.t - `mux agent-hook --env`, and the ONE list behind it.
#
# A launcher that rebuilds an agent's environment (an allowlist, a HOME of
# its own) asks mux what the pane must carry. A wrong answer is SILENT: the
# agent works, its state still reaches the bar through XDG_RUNTIME_DIR, and
# only its log, config and orchestrated record have quietly moved under the
# new HOME. So the paths are asserted to be the CALLER's, resolved, and the
# list is held against every name the hook path actually reads.
set -eu
_name=mux-hookenv
. "$(dirname "$0")/harness_lib"

eq() { [ "$2" = "$3" ] || fail "$1: got [$2] want [$3]"; }
. "$HERE/lib/mux-exit_lib"
H=$HERE/libexec/mux-agent-hook
mkdir -p "$T/bin"
printf '#!/bin/sh\nexit 0\n' >"$T/bin/mux"; chmod +x "$T/bin/mux"
PATH=$T/bin:$PATH; export PATH

envrun() {   # [VAR=VAL...] -> stdout in $T/out, stderr in $T/err, rc in RC
  RC=0; env "$@" "$H" --env >"$T/out" 2>"$T/err" || RC=$?
}
val() { sed -n "s/^$1=//p" "$T/out"; }

# --- in a pane: everything, resolved -------------------------------------
envrun TMUX=/tmp/fake/global,1,0 TMUX_PANE=%9
eq pane-rc "$RC" 0
eq pane-tmux "$(val TMUX)" /tmp/fake/global,1,0
eq pane-pane "$(val TMUX_PANE)" %9
eq pane-rt "$(val XDG_RUNTIME_DIR)" "$T/run"
eq pane-state "$(val MUX_STATE)" "$T/state"
eq pane-dir "$(val MUX_DIR)" "$HOME/.config/mux"
eq pane-cache "$(val MUX_CACHE)" "$HOME/.cache/mux"
eq pane-audit "$(val MUX_AUDIT)" none
# One assignment per line and nothing else, so `export "$line"` takes each.
_bad=$(grep -vc '^[A-Z_]*=' "$T/out" || true)
eq pane-shape "$_bad" 0
eq pane-err "$(cat "$T/err")" ''

# --- the CALLER's paths, not a moved HOME's ------------------------------
# What a launcher does: ask first, swap HOME after. Unset, MUX_STATE comes
# from HOME; the answer is what the worker must then be given.
envrun -u MUX_STATE -u XDG_STATE_HOME TMUX=x TMUX_PANE=%1 HOME=/h/human
eq home-state "$(val MUX_STATE)" /h/human/.local/state/mux
eq home-cache "$(val MUX_CACHE)" /h/human/.cache/mux
eq home-dir "$(val MUX_DIR)" /h/human/.config/mux
envrun TMUX=x TMUX_PANE=%1 MUX_DIR=/c/mux XDG_CACHE_HOME=/xc
eq set-dir "$(val MUX_DIR)" /c/mux
eq set-cache "$(val MUX_CACHE)" /xc/mux
envrun -u MUX_DIR TMUX=x TMUX_PANE=%1 XDG_CONFIG_HOME=/xh
eq xdg-dir "$(val MUX_DIR)" /xh/mux
envrun -u XDG_RUNTIME_DIR TMUX=x TMUX_PANE=%1
eq rt-fallback "$(val XDG_RUNTIME_DIR)" "/tmp/user-$(id -u)"

# --- knobs only when set; set-but-empty is set ---------------------------
envrun -u MUX_AUDIT TMUX=x TMUX_PANE=%1
eq knob-unset "$(grep -c '^MUX_AUDIT=' "$T/out" || true)" 0
envrun TMUX=x TMUX_PANE=%1 MUX_LOG= MUX_EMIT_LOG=/e
eq knob-empty "$(grep -c '^MUX_LOG=$' "$T/out" || true)" 1
eq knob-set "$(val MUX_EMIT_LOG)" /e

# --- refusals: loud, and still everything it could say -------------------
envrun -u TMUX -u TMUX_PANE
eq nopane-rc "$RC" "$MUX_EC_FAIL"
grep -q 'TMUX is not set' "$T/err" || fail "no TMUX gap said: $(cat "$T/err")"
grep -q 'TMUX_PANE is not set' "$T/err" || fail "the second gap was hidden"
eq nopane-still "$(val MUX_STATE)" "$T/state"
envrun TMUX=x TMUX_PANE=%1 "MUX_EMIT_LOG=/a
/b"
eq nl-rc "$RC" "$MUX_EC_FAIL"
grep -q 'MUX_EMIT_LOG holds a newline' "$T/err" \
  || fail "a newline value went unsaid: $(cat "$T/err")"
envrun TMUX=x TMUX_PANE=%1 PATH=/usr/bin:/bin
eq nomux-rc "$RC" "$MUX_EC_FAIL"
grep -q 'not on PATH' "$T/err" || fail "mux off PATH went unsaid"
RC=0; "$H" --env extra >/dev/null 2>&1 || RC=$?
eq extra-rc "$RC" "$MUX_EC_USAGE"

# --- --env is not an event: setup's scrape of the table never sees it ----
_ev=$(sed -n 's/^[[:space:]]*\([A-Za-z]*\))  *set -- .*/\1/p' "$H" \
  | tr '\n' ' ')
case " $_ev" in *' env '*|*'--env'*) fail "--env is in the table" ;; esac
# shellcheck disable=SC2086   # the event words, split on purpose
eq table-size "$(printf '%s\n' $_ev | wc -l | tr -d ' ')" 13

# --- THE LIST covers every name the hook path reads ----------------------
# The path: the hook, emit, the flush, and every lib any of them sources.
# A name ASSIGNED in those files (MUX_EC_*, MUX_DLV_WHY...) is computed,
# not read from the environment. A floor per shape: an empty scrape, or one
# that lost its libs, must fail rather than pass vacuously. Every list here
# is space-joined words, split on purpose.
# shellcheck disable=SC2086
{
. "$HERE/lib/mux-hookenv_lib"
_files="libexec/mux-agent-hook libexec/mux-agent-state-emit
  libexec/mux-agent-flush"
for _l in $(cd "$HERE" && grep -ho 'mux-[a-z-]*_lib' $_files | sort -u); do
  _files="$_files lib/$_l"
done
_nf=$(printf '%s\n' $_files | wc -l | tr -d ' ')
[ "$_nf" -ge 10 ] || fail "only $_nf files on the hook path: the scrape broke"
_read=" $(cd "$HERE" && grep -ho \
  '\$[{]\{0,1\}\(HOME\|PATH\|TMUX[A-Z_]*\|XDG_[A-Z_]*\|MUX_[A-Z_]*\)' \
  $_files | tr -d '${' | sort -u | tr '\n' ' ')"
_set=" $(cd "$HERE" && grep -ho '\(^\|[[:space:];]\)\(MUX_[A-Z_]*\)=' \
  $_files | sed 's/^[[:space:];]*//; s/=$//' | sort -u | tr '\n' ' ')"
_known=" $(printf '%s ' $MUX_HOOKENV_BASE $MUX_HOOKENV_LOC \
  $MUX_HOOKENV_KNOB $MUX_HOOKENV_PANE)"
_n=0
for _v in $_read; do
  case $_set in *" $_v "*) continue ;; esac
  _n=$((_n + 1))
  case $_known in *" $_v "*) ;; *)
    fail "the hook path reads $_v and mux-hookenv_lib does not list it" ;;
  esac
done
}
[ "$_n" -ge 12 ] || fail "only $_n environment names read: the scrape broke"
for _v in HOME XDG_RUNTIME_DIR MUX_STATE TMUX_PANE MUX_EMIT_LOG; do
  case $_read in *" $_v "*) ;; *) fail "the scrape no longer sees $_v" ;; esac
done

# --- HOME AND XDG_*_HOME ARE ONLY EVER FALLBACKS -------------------------
# A launcher exports the printed lines, moves HOME and UNSETS the four
# XDG_*_HOME (so git cannot read the human's config). That is safe only
# while every read of them on the hook path, and in `mux setup`, sits
# behind a variable the launcher has set: a MUX_* path printed absolute,
# or an agent's own home variable (CLAUDE_CONFIG_DIR, CODEX_HOME,
# GEMINI_CLI_HOME). A read standing alone would follow the worker's HOME
# silently; it belongs on the printed list instead.
# shellcheck disable=SC2086   # the file list, split on purpose
_hl=$(cd "$HERE" && grep -n 'HOME' $_files libexec/mux-setup \
  libexec/mux-skill | grep -v '^[^:]*:[0-9]*:[[:space:]]*#' \
  | grep -v '^lib/mux-hookenv_lib:[0-9]*:MUX_HOOKENV_BASE=' \
  | grep -v '^lib/mux-hookenv_lib:[0-9]*:  XDG_CACHE_HOME MUX_SHARE' \
  || true)
_hn=0
while IFS= read -r _h; do
  [ -n "$_h" ] || continue
  _hn=$((_hn + 1))
  case $_h in
    *'${MUX_DIR:'*|*'${MUX_STATE:'*|*'${MUX_CACHE:'*) ;;
    *'${CLAUDE_CONFIG_DIR:'*|*'${CODEX_HOME:'*|*'${GEMINI_CLI_HOME:'*) ;;
    # agy documents no home variable and reads HOME itself, so setup
    # following HOME writes where that agy will look.
    *'libexec/mux-setup:'*'agy)   _settings=$HOME/.gemini/'*) ;;
    *) fail "a HOME read that is no fallback: $_h" ;;
  esac
done <<EOF
$_hl
EOF
[ "$_hn" -ge 6 ] || fail "only $_hn HOME reads found: the scrape broke"

# The flush gets every group but the pane's own.
_fw=" $(mux_hookenv_forward | tr '\n' ' ')"
for _v in HOME PATH MUX_STATE MUX_CACHE MUX_LOG MUX_AUDIT; do
  case $_fw in *" $_v "*) ;; *) fail "the flush is not given $_v" ;; esac
done
case $_fw in *' TMUX_PANE '*) fail "the flush is given the hook's pane" ;;
esac

# A launcher gates on this before calling --env.
eq caps "$("$HERE/libexec/mux-capabilities" | grep '^agent-hook ')" \
  'agent-hook 3'

pass
