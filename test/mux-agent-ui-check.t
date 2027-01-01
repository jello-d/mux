#!/bin/sh
# test/mux-agent-ui-check.t - `mux agent-ui-check`: the check an integrator
# runs when an agent is upgraded passes an agent mux reads right, fails
# loudly (naming what moved) on one it would misread, and skips only a
# version that already passed.
#
# THE AGENT IS A FAKE TUI in a real scratch tmux server, run through a
# recipe in the overlay (agents/probe/fake), exactly as the real Claude
# recipe is run. It draws what Claude Code was measured to draw: rules
# around a `❯` input line, the busy marker in its footer only while a turn
# runs over an EMPTY box, a stash on C-s that comes back at submit, the
# interrupted prompt put back in the box on Escape. FAKE_BUSY moves the
# marker and FAKE_MERGE sends a stashed draft with the message, the ways an
# upgrade could break mux.
set -eu
_name=mux-agent-ui-check
. "$(dirname "$0")/harness_lib"
dep_skip cmd python3 'the fake agent'

MUX_SHARE=$HERE/share MUX_DIR=$T/conf MUX_CACHE=$T/cache
export MUX_SHARE MUX_DIR MUX_CACHE
mkdir -p "$MUX_DIR/agents/probe"
sed -n '/^busy/p; /^key /p; /^input/p' "$HERE/share/agents/claude.agent" \
  >"$MUX_DIR/agents/fake.agent"
grep -q '^input-end' "$MUX_DIR/agents/fake.agent" \
  || fail "the fake agent file lost claude's markers: $(cat \
"$MUX_DIR/agents/fake.agent")"

cat >"$T/fake-tui.py" <<'PY'
import os, select, sys, termios, time, tty
D = sys.argv[1]
MARK = os.environ.get("FAKE_BUSY", "esc to interrupt")
fd = 0
tty.setraw(fd)
os.write(1, b"\x1b[?2004h")
box, stash, log, end, msg = "", None, [], None, ""

def delay():
    try:
        return float(open(os.path.join(D, "delay")).read())
    except (OSError, ValueError):
        return 1.0

def draw():
    lines = log[-8:] + (["* Working..."] if end else [])
    foot = "  auto mode" + (" - " + MARK if end and not box else "")
    s = "\x1b[H\x1b[2J" + "\r\n".join(lines) + "\r\n" + "\u2500" * 30 \
        + "\r\n\u276f " + box + "\r\n" + "\u2500" * 30 + "\r\n" + foot
    os.write(1, s.encode())

def submit():
    global box, stash, end, msg
    if not box or end:
        return
    msg, box = box, ""
    if os.environ.get("FAKE_MERGE") and stash is not None:
        msg, stash = stash + " " + msg, None
    with open(os.path.join(D, "asked"), "a") as f:
        f.write(msg + "\n")
    log.append("> " + msg)
    end = time.time() + 3 * delay()
    if stash is not None:
        box, stash = stash, None

buf = b""
draw()
while True:
    r, _, _ = select.select([fd], [], [], 0.2)
    if r:
        buf += os.read(fd, 4096)
        if buf == b"\x1b":
            r, _, _ = select.select([fd], [], [], 0.1)
            if not r:
                buf = b""
                if end:
                    end = None
                    log.append("Interrupted")
                    box = box or msg
                draw()
                continue
            buf += os.read(fd, 4096)
    while buf:
        if buf.startswith(b"\x1b[200~"):
            i = buf.find(b"\x1b[201~")
            if i < 0:
                break
            box += buf[6:i].decode("utf-8", "replace")
            buf = buf[i + 6:]
        elif buf[:1] == b"\r":
            submit(); buf = buf[1:]
        elif buf[:1] == b"\x13":
            if box:
                stash, box = box, ""
            elif stash is not None:
                box, stash = stash, None
            buf = buf[1:]
        elif buf[:1] == b"\x15":
            box = ""; buf = buf[1:]
        elif buf[:1] == b"\x1b":
            buf = buf[1:]
        else:
            c = buf[:1].decode("utf-8", "replace")
            if c.isprintable():
                box += c
            buf = buf[1:]
    if end and time.time() >= end:
        end = None
        log.append("* PROBE-REPLY")
    draw()
PY

# The recipe, as the shipped one's contract reads (share/agents/probe/
# claude): `version`, `prepare DIR` writing DIR/serve and DIR/launch. Each
# call is logged, so a skipped run is seen to start nothing.
cat >"$MUX_DIR/agents/probe/fake" <<EOF
#!/bin/sh
set -eu
printf '%s\n' "\$*" >>"$T/calls"
case \$1 in
version) [ -z "\${FAKE_GONE:-}" ] || exit 1; echo "\${FAKE_VERSION:-1.0}" ;;
prepare)
  printf '#!/bin/sh\necho 1 >"%s/port"\nexec sleep 300\n' "\$2" >"\$2/serve"
  printf '#!/bin/sh\nexec python3 -I "%s" "%s"\n' "$T/fake-tui.py" "\$2" \
    >"\$2/launch"
  chmod +x "\$2/serve" "\$2/launch"
  [ -z "\${FAKE_OFFBOX:-}" ] || printf 'a.example\nb.example\na.example\n' \
    >"\$2/offbox" ;;
esac
EOF
chmod +x "$MUX_DIR/agents/probe/fake"

CHK=$HERE/libexec/mux-agent-ui-check
run() { RC=0; "$CHK" "$@" >"$T/out" 2>&1 || RC=$?; OUT=$(cat "$T/out"); }
eq() { [ "$2" = "$3" ] || fail "$1: got [$2] want [$3]
$OUT"; }
oks() { grep -c '^  \[OK\]' "$T/out" || :; }

# A FAITHFUL AGENT: every question answered as mux expects, and the
# version remembered as passed.
run fake
eq pass-rc "$RC" 0
eq pass-oks "$(oks)" 9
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
eq nostash-oks "$(oks)" 9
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
