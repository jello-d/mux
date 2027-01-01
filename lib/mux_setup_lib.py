"""What every `mux setup <agent>` writer shares: the plan/write protocol.

Loaded by libexec/mux-setup-<agent>, never run. Each writer supplies how its
agent's file is READ, CHANGED and WRITTEN; this module owns everything that
must be the same for all of them, so a rule paid for once (a preview computed
by the same code as the write, a backup, an atomic replace, a file that does
not parse left alone) cannot be forgotten by the next agent's writer.

    mux-setup-<agent> plan|write|check|print FILE MODE   (MODE: apply, remove)

with the events in MUX_SETUP_EVENTS (space-separated). `plan` prints what
would change and writes nothing; `write` does it; `check` exits PENDING when
a change is due and 0 when not; `print` writes the resulting file to stdout
and touches nothing. FILE `-` is stdin, for a file mux cannot read as itself
(`write` refuses it). A refusal is 1 in every action; anything else a
crash. Notes go to stderr, so `print`'s stdout is the file and nothing else.
"""
import os
import shutil
import sys
import time

# `check`'s "a change is due". Not 1: an uncaught exception exits 1, and a
# crash must never read as an answer. The front end maps it to its own 1.
PENDING = 10


class Refusal(Exception):
    """A file this writer must not touch; the message says why."""


def note(msg):
    sys.stderr.write("mux: setup: note: %s\n" % msg)


def read(path):
    """-> (text or None when absent or empty, a name for messages)."""
    if path == "-":
        text, name = sys.stdin.read(), "the file on stdin"
    elif os.path.exists(path):
        with open(path) as fh:
            text, name = fh.read(), path
    else:
        return None, path
    return (text if text.strip() else None), name


def run(argv, load, plan, dump, describe):
    """-> exit status. LOAD(text, name) -> doc (absent: text None);
    PLAN(doc, events, remove) -> (new doc, [changes]), pure;
    DUMP(new doc) -> the file's text; DESCRIBE(event) -> the hook command,
    for the plan's listing."""
    if len(argv) != 4 or argv[1] not in ("plan", "write", "check", "print") \
            or argv[3] not in ("apply", "remove") \
            or (argv[1] == "write" and argv[2] == "-"):
        sys.stderr.write("usage: %s plan|write|check|print FILE MODE\n"
                         % os.path.basename(argv[0]))
        return 2
    action, path, mode = argv[1:4]
    events = os.environ.get("MUX_SETUP_EVENTS", "").split()
    if not events:
        sys.stderr.write("no events supplied\n")
        return 1
    remove = mode == "remove"
    try:
        text, name = read(path)
        doc = load(text, name)
        new, changes = plan(doc, events, remove)
        out = dump(new) if changes else None
    except Refusal as exc:
        # LOUD AND UNCHANGED. A file that does not parse is one a human has
        # to look at; rewriting it from scratch would be the worst possible
        # reading of "idempotent".
        sys.stderr.write("%s\n" % exc)
        return 1
    except OSError as exc:
        sys.stderr.write("cannot read %s: %s\n" % (path, exc))
        return 1
    if action == "print":
        sys.stdout.write(out if changes else (text or ""))
        return 0
    if not changes:
        print("mux: setup: nothing to change in %s" % name)
        return 0
    if action in ("plan", "check"):
        print("mux: setup: would %s in %s" % (", ".join(changes), name))
        if not remove:
            for event in events:
                print("  %s -> %s" % (event, describe(event)))
        return PENDING if action == "check" else 0

    # A BACKUP, and its path is printed. That is what makes this reversible
    # even for a failure nobody predicted: `--remove` undoes the intended
    # change, and the copy undoes everything else.
    if os.path.exists(path):
        stamp = time.strftime("%Y%m%d%H%M%S")
        backup = "%s.mux-%s" % (path, stamp)
        shutil.copy2(path, backup)
        print("mux: setup: backed up %s -> %s" % (path, backup))
    else:
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)

    # ATOMIC: a temp file beside it, then a rename. `> file` truncates
    # before a byte lands, so a reader that finds the file existing can read
    # it empty.
    tmp = "%s.mux-tmp.%d" % (path, os.getpid())
    with open(tmp, "w") as fh:
        fh.write(out)
    os.replace(tmp, path)
    print("mux: setup: %s in %s" % (", ".join(changes), path))
    return 0


def load_json_object(text, name):
    """-> the JSON object in TEXT ({} when absent); Refusal otherwise."""
    import json
    if text is None:
        return {}
    try:
        doc = json.loads(text)
    except ValueError as exc:
        raise Refusal("%s does not parse as JSON (%s); refusing to touch it"
                      % (name, exc))
    if not isinstance(doc, dict):
        raise Refusal("%s is not a JSON object; refusing" % name)
    return doc


def dump_json(doc):
    import json
    return json.dumps(doc, indent=2) + "\n"

