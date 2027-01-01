#!/bin/sh
# test/mux-portability.t - the BSD/macOS userland differences, tested on Linux.
#
# YOU CAN TEST A MACOS FAILURE WITHOUT A MAC, for the class that matters most
# here: mux's only real portability exposure is GNU-vs-BSD flags, and a tool
# stubbed to behave like the BSD one reproduces that exactly. The same technique
# the rest of this suite uses on `tmux`, `python` and `systemctl`.
#
# IT FOUND A REAL BUG THE FIRST TIME IT WAS RUN. `bin/mux` resolved its own
# location with `readlink -f ... || echo "$_self"`, and macOS had no
# `readlink -f` until 12.3, so on any older Mac the fallback was silently
# WRONG rather than merely unresolved. Through the install symlink
# (~/.local/bin/mux -> the clone) an unresolved $0 puts the prefix at ~/.local,
# so LIBEXEC became ~/.local/libexec while setup.sh installs the NAMESPACED
# ~/.local/libexec/mux. mux could not find its own libraries and reported
# "missing (incomplete install)", blaming the install rather than the missing
# tool.
#
# WHAT IS DELIBERATELY NOT HERE: anything needing a real Darwin kernel. That
# belongs on the macOS CI runner, which is what .github/workflows/test.yml is
# for. This file covers what a stub can honestly reach.
#
# AND ONE CLAIM THAT USED TO BE HERE WAS FALSE, corrected 2026-09-30 rather
# than deleted, because the reasoning is the instructive part. It said
# bash-3.2 differences "cannot matter, mux is POSIX sh under dash". Being
# POSIX sh is exactly what does not save you: bash 3.2 FAILS TO PARSE valid
# POSIX sh, because it ends a `$( )` by counting parentheses and an
# unparenthesised `case` pattern closes it early. `libexec/mux-agent` did not
# parse on any Mac for that reason, so the entire `mux agent` contract was
# dead there while every check on both Linux boxes read green.
#
# macOS `/bin/sh` IS bash 3.2.57 and always will be (Apple froze it at
# GPLv2), so the version it ships is not an academic question: it is the
# interpreter every `#!/bin/sh` file in this package runs under on that
# platform. `test/lint.t` parses every file with `/bin/sh` for that reason,
# which needs no new tool on any box, since the check is "does the shell you
# actually have accept this".
#
# A stub CANNOT reach that class, which is why it is not here: a parse failure
# is a property of the interpreter, and no amount of faking a tool changes
# which shell reads the file. Building bash 3.2 locally does reach it (about
# three minutes; the recipe is in these notes), but that is a diagnostic on
# the developer's box and deliberately not a dependency of this suite.
set -eu
_name=mux-portability
. "$(dirname "$0")/harness_lib"

mkdir -p "$T/stub"

# A pre-Monterey readlink: everything except -f. Written to REJECT the flag the
# way BSD does rather than to ignore it, because ignoring it would silently
# return the wrong thing and the stub would be lying in mux's favour.
cat >"$T/stub/readlink" <<'EOF'
#!/bin/sh
case ${1:-} in
-f|-f*) echo "readlink: illegal option -- f" >&2; exit 1 ;;
esac
exec /usr/bin/readlink "$@"
EOF
chmod +x "$T/stub/readlink"

# The stub has to be WRONG in the way BSD is wrong, or this file proves nothing.
env PATH="$T/stub:$PATH" readlink -f / >/dev/null 2>&1 \
  && fail "the stub still accepts -f, so every assertion below would pass on a
tool that is not the one being modelled"

# A REAL INSTALL, because the bug only appears THROUGH the install's symlink.
# Running ./bin/mux from the checkout cannot see it: there $0 is already the
# real path, which is exactly why this went unnoticed for so long.
PREFIX=$T/prefix; export PREFIX
sh "$HERE/setup.sh" install >/dev/null 2>&1 || fail "setup.sh install failed"
[ -L "$PREFIX/bin/mux" ] || fail "the install is not a symlink, so this file is
no longer testing what it claims"
# THE PRECONDITION MOVED WITH THE LAYOUT, and the bug did not. mux's libraries
# used to be at $PREFIX/libexec/mux and now live inside the payload, so what
# makes an unresolved $0 fail is that the PREFIX ROOT has no libexec of its
# own: resolve $0 and you get <payload>/bin, so ../libexec is the payload's;
# fail to resolve it and you get $PREFIX/libexec, which does not exist.
[ -d "$PREFIX/share/mux/libexec" ] || fail "the payload has no libexec, so
this file is not testing the install it claims to"
[ ! -d "$PREFIX/libexec" ] || fail "the PREFIX root has a libexec of its own,
which would make an unresolved \$0 succeed by accident and this whole file
pass on a resolver that does not work"
# AND IT IS SHARPER THAN BEFORE, which is worth stating: $PREFIX/share DOES
# exist (it holds the payload and the man pages), so an unresolved $0 gives a
# MUX_SHARE that passes the real-directory guard while pointing at the wrong
# directory. The old layout failed that guard outright.
[ -d "$PREFIX/share" ] || fail "no $PREFIX/share, so the wrong-but-existing
MUX_SHARE case this now also covers is unreachable"

bsd() { env PATH="$T/stub:$PREFIX/bin:$PATH" "$@"; }

# --- it finds its own libraries with no `readlink -f` ---------------------
_o=$(bsd "$PREFIX/bin/mux" -V 2>&1) || fail "mux -V failed under a BSD
readlink: [$_o]"
case $_o in
  mux\ *) ;;
  *) fail "mux -V did not print a version under a BSD readlink: [$_o]" ;;
esac
case $_o in
  *"incomplete install"*|*missing*) fail "mux could not find its own libexec
under a BSD readlink, which is the macOS bug this exists to catch: [$_o]" ;;
esac

# A VERB THAT SOURCES LIBRARIES, because -V might answer before any lookup.
_o=$(bsd "$PREFIX/bin/mux" skill --agents-md 2>&1) \
  || fail "a lib-sourcing verb failed under a BSD readlink: [$_o]"
case $_o in
  '# Working with peer agents through mux'*) ;;
  *) fail "mux skill printed something else under a BSD readlink: [$_o]" ;;
esac

# --- a CHAIN of symlinks, and a RELATIVE target --------------------------
# `readlink -f` follows a chain to the end and resolves relative targets against
# the link's own directory. A one-step fallback would pass the simple case above
# and break on either of these, which is how a hand-rolled resolver usually
# fails.
ln -sf "$PREFIX/bin/mux" "$T/l1"
ln -sf "$T/l1" "$T/l2"
_o=$(bsd "$T/l2" -V 2>&1) || fail "a symlink CHAIN broke it: [$_o]"
case $_o in mux\ *) ;; *) fail "chain: [$_o]" ;; esac

mkdir -p "$T/rel"
(cd "$T/rel" && ln -sf ../prefix/bin/mux m)
_o=$(bsd "$T/rel/m" -V 2>&1) || fail "a RELATIVE symlink target broke it: [$_o]"
case $_o in mux\ *) ;; *) fail "relative: [$_o]" ;; esac

# --- A SYMLINK LOOP IS NOT TESTABLE HERE, and saying so beats pretending ---
# The fallback bounds its walk at 40 links, because an unbounded loop in code
# that runs on every status-bar tick would spin forever. That bound is NOT
# asserted, and the first version of this file asserted it VACUOUSLY: a symlink
# loop cannot be EXECUTED (the kernel refuses with ELOOP before mux starts)
# so `$0` can never be one, and the test timed a command that never reached
# the resolver. Mutation said so: removing the bound changed nothing.
#
# The bound stays: it is one comparison, and the cost of being wrong about
# reachability is a hung status bar. But no record claims it is covered, because
# a vacuous assertion is worse than an absent one: it reads as coverage.

# --- the theme hash works with no `sha256sum` --------------------------
# macOS ships `shasum` and NO `sha256sum`, and themes load on every new tmux
# server, so a hasher that errors there makes the palette stamp meaningless at
# every start. End to end against a real server, because the stamp FILE is the
# observable and the bug was invisible to anything that only read the function.
#
# A CURATED PATH, NOT A STUB, and that distinction cost a wrong conclusion on
# the way here: a stub that EXISTS and exits 127 is "present but broken", which
# is not what macOS is. `command -v sha256sum` finds such a stub, picks it, and
# the fix looks broken when it is fine. Absence has to be modelled by absence.
if command -v tmux >/dev/null 2>&1 && command -v shasum >/dev/null 2>&1; then
  mkdir -p "$T/curated" "$T/tconf"
  for _c in sh dash sed awk sort cut tr cat xargs grep mkdir rm ls dirname \
      basename mktemp readlink tmux id wc head tail shasum; do
    _p=$(command -v "$_c" 2>/dev/null) && ln -sf "$_p" "$T/curated/$_c"
  done
  [ -e "$T/curated/sha256sum" ] && fail "the curated PATH still has sha256sum,
so this case models nothing"

  _sock=$(tmux_fresh_socket muxport)
  tmux -L "$_sock" new-session -d -x 80 -y 24 2>/dev/null \
    || fail "could not start a tmux server for the theme-hash case"
  _sp=$(tmux -L "$_sock" display-message -p '#{socket_path}')
  env PATH="$T/curated" MUX_CACHE="$T/thcache" MUX_SHARE="$HERE/share" \
    MUX_DIR="$T/tconf" TMUX="$_sp,0,0" \
    "$HERE/libexec/mux-themes" load >"$T/thout" 2>&1 || true
  _stamp=$(cat "$T/thcache"/* 2>/dev/null | head -1)
  tmux_drop_socket "$_sock"
  case ${_stamp:-} in
    ?*) ;;
    *) fail "the palette stamp is EMPTY with no sha256sum on PATH, so every tmux
server start on macOS would re-push the palette and compare against nothing.
themes load said: [$(head -2 "$T/thout")]" ;;
  esac
  case $(cat "$T/thout") in
    *'not found'*|*'illegal option'*) fail "themes load hit a missing or
BSD-incompatible tool: [$(cat "$T/thout")]" ;;
  esac
fi

# --- the rest of the userland: nothing GNU-only ships -------------------
# An audit rather than an execution, and it is the cheap half of this file: each
# of these is a flag BSD does not have, so one appearing in a shipped file is a
# macOS break waiting for its first user. Kept as a list because the tree is
# clean today and the point is that it stays that way.
# COMMENTS ARE EXCLUDED, or this check fails on the prose explaining it, and
# a note saying "BSD has no `xargs -r`" is the opposite of a violation.
_gnuisms='grep[^|]*-[a-zA-Z]*P |sed -i|stat -c|date -r |date -d '
# `ps --` IS ANCHORED ON A NON-LETTER, or it matches the tail of any word
# ending in `ps`: `caps --all` in test/mux-capabilities.t reads as a GNU `ps`
# otherwise. Same class as the `/bin/env` pattern matching every shebang.
_gnuisms=$_gnuisms'|(^|[^a-z])ps --'
_gnuisms=$_gnuisms'|pgrep |xargs -r|realpath |nproc'
# SHELL FILES ONLY, by shebang, the same way test/lint.t picks its corpus.
# Documentation is not shipped code: share/skills/mux-agent/AGENTS.md documents
# `timed-out` and a `-t` flag, and a word in prose is not a call.
_shipped=$T/shipped
: >"$_shipped"
# `lib` IS IN THIS LIST BECAUSE THE FHS SWEEP CREATED IT. Twenty sourced files
# moved out of libexec and this directory list was not swept with them, so every
# shared lib went unaudited while the floor below still passed comfortably on
# bin+libexec+share. A floor is a vacuity guard and not a completeness one: it
# catches a scrape going EMPTY, never a directory that never arrived.
find "$HERE/bin" "$HERE/lib" "$HERE/libexec" "$HERE/share" -type f 2>/dev/null \
  | while IFS= read -r _f; do
    case $_f in
      *.md|*.py|*.theme|*.layout|*.partition|*.agent|*.yaml)
        continue ;;
    esac
    case "$(head -1 -- "$_f" 2>/dev/null)" in
      '#!'*/sh|'#!'*/dash|'#!'*/bash|'#!'*env\ sh) printf '%s\n' "$_f" ;;
    esac
  done >>"$_shipped"
printf '%s\n' "$HERE/setup.sh" >>"$_shipped"
[ "$(grep -c . "$_shipped")" -ge 70 ] || fail "only $(grep -c . "$_shipped")
shipped shell files found; the discovery is broken and the audit below would
pass vacuously"

# shellcheck disable=SC2046,SC2013   # one path per line, no spaces in any of
# them (they are this repo's own files), so word splitting is what is wanted and
# a `while read` loop would need a subshell to accumulate the hits.
_hits=$(grep -nE "$_gnuisms" $(cat "$_shipped") 2>/dev/null \
  | grep -vE '^[^:]*:[0-9]*: *#' || true)
[ -z "$_hits" ] || fail "GNU-only construct(s) in shipped code, which a BSD
userland does not have:
$_hits"

# --- AND THE SUITE ITSELF, because the macOS runner executes it -----------
# THE AUDIT ABOVE ASKS ABOUT SHIPPED CODE, which is the right question for a
# USER and the wrong one for CI: the runner runs test/ too, so a GNU-only call
# in a fixture turns the whole job red while every box here stays green. That
# is not hypothetical. `sed -i 's/x/y/' f` went into
# test/mux-migrate-profiles.t and broke macOS for three commits, because BSD
# sed takes a MANDATORY extension argument there, reads the EXPRESSION as the
# suffix and the FILE as the script. Unguarded under `set -e`, so the file
# exited with NO VERDICT, which is the hardest failure to read from a log.
#
# A LINE CARRYING `||` IS EXEMPT, and that is the whole policy: a fallback is
# how a test legitimately reaches for a GNU tool (`nproc || getconf` in
# test/run, `grep -nP || grep` in test/mux-config-sample.t). What is refused
# is the UNGUARDED call, which is the shape that cannot degrade.
_tsuite=$T/tsuite
: >"$_tsuite"
# VENDORED FILES (vendored.list: an unindented line's first field) are
# another repo's, edited only at their canonical, so a finding there is not
# this repo's to fix; derived, never restated. This file's own pattern
# strings are data.
_vend=$(awk '/^[^ \t#]/ { printf " %s ", $1 }' "$HERE/vendored.list")
case $_vend in *' test/'*) ;; *) fail "read no test/ paths out of
vendored.list: [$_vend]" ;; esac
for _f in "$HERE"/test/*; do
  case $_vend in *" ${_f#"$HERE"/} "*) continue ;; esac
  case $_f in
    */mux-portability.t) continue ;;
    *.exempt|*.rec) continue ;;
  esac
  [ -f "$_f" ] || continue
  printf '%s\n' "$_f" >>"$_tsuite"
done
[ "$(grep -c . "$_tsuite")" -ge 60 ] || fail "only $(grep -c . "$_tsuite") test
files found; the discovery is broken and the audit below would pass vacuously"

# shellcheck disable=SC2046,SC2013   # one path per line, this repo's own files
_thits=$(grep -nE "$_gnuisms" $(cat "$_tsuite") 2>/dev/null \
  | grep -vE '^[^:]*:[0-9]*: *#' | grep -v '||' || true)
[ -z "$_thits" ] || fail "GNU-only construct(s) in the SUITE, unguarded, so
the macOS runner fails where this box passes. Add a \`||\` fallback or use a
portable form (for in-place edits: write to \$T and \`mv\`):
$_thits"

# AND THE DETECTOR IS PROVEN, not trusted, because a pattern that stopped
# matching would report a clean suite for ever. The planted violation is the
# exact shape that shipped.
printf 'sed -i %ss/a/b/%s f\n' "'" "'" >"$T/planted.t"
grep -qE "$_gnuisms" "$T/planted.t" \
  || fail "the GNU-ism pattern no longer matches a bare \`sed -i\`, so the
audit above proves nothing"
printf 'nproc 2>/dev/null || getconf _NPROCESSORS_ONLN\n' >"$T/guarded.t"
if grep -nE "$_gnuisms" "$T/guarded.t" | grep -qv '||'; then
  fail "a GUARDED fallback is being refused, so the audit would force every
test off a GNU tool it already degrades from correctly"
fi

# `timeout` IS GNU AND IS ALLOWED, guarded. It has no BSD equivalent and mux
# uses it only as a backstop, so the rule is that any shipped file reaching for
# it must also ASK for it first, which share/latch/ssh-probe already does.
# TWO TOOLS ARE ALLOWED IF ASKED FOR FIRST. `timeout` has no BSD equivalent and
# mux uses it only as a backstop; `sha256sum` has one under another name. Either
# way the rule is the same: a shipped file may reach for it only if that same
# file also ASKS whether it is there. That is what share/latch/ssh-probe and
# libexec/mux-themes already do, and it is the pattern to copy.
for _t in timeout sha256sum; do
  # shellcheck disable=SC2046,SC2013   # as above: this repo's own paths
  for _f in $(grep -l -- "$_t" $(cat "$_shipped") 2>/dev/null); do
    # A use, not a mention: a non-comment line that is not the guard itself.
    #
    # ANCHORED ON A NON-WORD CHARACTER, or the name matches the TAIL of a
    # longer identifier: python's `s.settimeout(5)` in
    # share/desktop-notifier/focus/wayfire was reported as a use of the
    # `timeout` command, because the character before it is a letter rather
    # than the `-` this used to exclude. Same false positive the `ps --`
    # rule above already carries a fix for, met from the other end.
    grep -E "(^|[^-_[:alnum:]])$_t" "$_f" | grep -v '^[[:space:]]*#' \
      | grep -qv 'command -v' || continue
    grep -q "command -v $_t" "$_f" || fail "$_f uses \`$_t\` without asking
whether it exists. A BSD userland does not have it under that name, so it fails
there rather than degrading."
  done
done

# --- THE HARNESS'S OWN PTY HELPER, on a BSD `script` -----------------------
# Not a product assertion, and here on purpose: this is the one place in the
# suite that can reach it. `script -qc CMD FILE` is GNU util-linux, BSD script
# has no `-c` and takes `script -q FILE command args...`, and SEVEN call sites
# across three test files used the GNU form. On macOS they all reported a false
# product failure ("nothing was captured from the pty run", "the palette is
# missing the system 0-15 band"). t_pty picks the form; without this case its
# bsd arm is DARK on every box that has GNU script, which is every box here.
mkdir -p "$T/bsd"
cat >"$T/bsd/script" <<'EOS'
#!/bin/sh
# BSD script(1): `script [-q] [file [command ...]]`. There is NO -c, and the
# command is EXEC'd rather than handed to a shell, which is why t_pty has to
# supply one. Refusing -c the way getopt does is what makes the detection real.
#
# THE WHOLE ARGV IS LOGGED, before any of it is consumed, so the assertion can
# see the FILE'S POSITION rather than just the command that came after it.
printf '%s\n' "$*" >>"$ARGV"
while [ $# -gt 0 ]; do
  case $1 in
  -q) shift ;;
  # conventions: allow -- BSD script(1)'s own getopt error, verbatim.
  -*) echo "script: illegal option -- ${1#-}" >&2; exit 1 ;;
  *)  break ;;
  esac
done
_f=${1:-typescript}; shift || true
[ "$_f" = /dev/null ] || printf 'typescript\n' >"$_f"
[ $# -gt 0 ] || exit 0
"$@"
EOS
chmod +x "$T/bsd/script"

ARGV=$T/bsd.argv; export ARGV; : >"$ARGV"
(
  PATH=$T/bsd:$PATH; export PATH
  t_pty_detect
  # THE DETECTION ITSELF INVOKES script, so the log is cleared between the two
  # or the argv assertion below reads the probe's line. Caught by that
  # assertion on its first run, which is the argument for making it exact.
  : >"$ARGV"
  [ "$T_PTY" = bsd ] || { printf 'detection picked [%s] against a script(1)
with no -c, so every pty test would run the GNU form and fail\n' "$T_PTY" >&2
    exit 1; }
  _o=$(t_pty /dev/null 'printf hello' 2>/dev/null || true)
  case $_o in
    *hello*) ;;
    *) printf 'the bsd form did not pass the child output through: [%s]\n' \
         "$_o" >&2; exit 1 ;;
  esac
) || fail "the bsd arm of t_pty is broken, so the pty tests would all fail on
macOS while looking like product failures"

# THE ARGV IS THE ASSERTION, not just the output: a helper that happened to work
# by running the command some other way would pass an output check. The file
# comes FIRST and the command is wrapped in a shell.
_argv=$(cat "$ARGV")
case $_argv in
  "-q /dev/null /bin/sh -c printf hello") ;;
  *) fail "t_pty composed the wrong BSD argv: [$_argv]
wanted the typescript FIRST, then a shell to run the command string" ;;
esac

pass
