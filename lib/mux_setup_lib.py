"""What every `mux setup <agent>` writer shares: the plan/write protocol.

Loaded by libexec/mux-setup-<agent>, never run. Each writer supplies how its
agent's file is READ, CHANGED and WRITTEN; this module owns everything that
must be the same for all of them, so a rule paid for once (a preview computed
by the same code as the write, a backup, an atomic replace, a file that does
not parse left alone) cannot be forgotten by the next agent's writer.

    mux-setup-<agent> plan|write FILE MODE    (MODE: apply, remove, diff)

with the events in MUX_SETUP_EVENTS (space-separated). `plan` prints what
would change and writes nothing; `write` does it.
"""
import os
import shutil
import sys
import time


class Refusal(Exception):
    """A file this writer must not touch; the message says why."""


def run(argv, load, plan, dump, describe):
    """-> exit status. LOAD(path) -> doc (path absent: LOAD(None));
    PLAN(doc, events, remove) -> (new doc, [changes]), pure;
    DUMP(new doc) -> the file's text; DESCRIBE(event) -> the hook command,
    for the plan's listing."""
    if len(argv) != 4:
        sys.stderr.write("usage: %s plan|write FILE MODE\n"
                         % os.path.basename(argv[0]))
        return 2
    action, path, mode = argv[1:4]
    events = os.environ.get("MUX_SETUP_EVENTS", "").split()
    if not events:
        sys.stderr.write("no events supplied\n")
        return 1
    remove = mode == "remove"
    try:
        doc = load(path if os.path.exists(path) else None)
        new, changes = plan(doc, events, remove)
        text = dump(new) if changes else None
    except Refusal as exc:
        # LOUD AND UNCHANGED. A file that does not parse is one a human has
        # to look at; rewriting it from scratch would be the worst possible
        # reading of "idempotent".
        sys.stderr.write("%s\n" % exc)
        return 1
    if not changes:
        print("mux: setup: nothing to change in %s" % path)
        return 0
    if action == "plan":
        print("mux: setup: would %s in %s" % (", ".join(changes), path))
        if not remove:
            for event in events:
                print("  %s -> %s" % (event, describe(event)))
        return 0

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
        fh.write(text)
    os.replace(tmp, path)
    print("mux: setup: %s in %s" % (", ".join(changes), path))
    return 0


def load_json_object(path):
    """-> the JSON object in PATH ({} when absent); Refusal otherwise."""
    import json
    if path is None:
        return {}
    try:
        with open(path) as fh:
            doc = json.load(fh)
    except (ValueError, OSError) as exc:
        raise Refusal("%s does not parse as JSON (%s); refusing to touch it"
                      % (path, exc))
    if not isinstance(doc, dict):
        raise Refusal("%s is not a JSON object; refusing" % path)
    return doc


def dump_json(doc):
    import json
    return json.dumps(doc, indent=2) + "\n"

