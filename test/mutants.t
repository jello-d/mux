#!/bin/sh
# test/mutants.t - the corpus must still describe THIS code.
#
# `test/mutate` is the real check, and it copies the tree and runs tests per
# record, so it is minutes rather than seconds and stays a separate command.
# This is the cheap half that rides the suite, and it exists for one specific
# rot: A RECORD WHOSE TARGET LINE NO LONGER EXISTS LEAVES THE FILE UNTOUCHED.
# Every named test then passes, and from outside that is indistinguishable from
# "the guard does not bite".
#
# It runs no mutation and executes nothing. It only asserts that the corpus and
# the code still agree, so the moment someone edits a guarded line this fails
# and names the record to update.
set -eu
_name=mutants
. "$(dirname "$0")/harness_lib"

CORPUS=$HERE/test/mutants.rec
[ -f "$CORPUS" ] || fail "no mutation corpus at test/mutants.rec"
[ -x "$HERE/test/mutate" ] || fail "test/mutate is missing or not executable"
DRV=$HERE/test/mutate-driver
[ -x "$DRV" ] || fail "test/mutate-driver (vendored) is missing or not
executable"
command -v python3 >/dev/null 2>&1 || {
  printf 'skip %s (no python3 for the mutation driver)\n' "$_name"; exit 0; }

# EVERY PLANT, BY THE DRIVER ITSELF: --dry-run checks each record against the
# tree exactly as a run would (present, unique, an indented OLD at a line
# start) and runs nothing; --require-expect refuses a record that names no
# assertion. One matcher, so this cannot disagree with the run.
_rc=0
"$DRV" -C "$HERE" --dry-run --require-expect "$CORPUS" >"$T/dry" 2>&1 \
  || _rc=$?
[ "$_rc" -eq 0 ] || fail "the corpus no longer describes this code (rc $_rc):
$(grep -v '^mutate: [0-9]* of' "$T/dry")

A record whose target moved leaves the file UNTOUCHED, every named test
would pass, and the guard would read as covered. Update the record."
_n=$(sed -n 's/^mutate: \([0-9]*\) of [0-9]* plants apply.*/\1/p' "$T/dry")
[ -n "$_n" ] || fail "the dry run said no count: $(cat "$T/dry")"

# EACH RECORD RUNS ONE TEST, by the one shape (`sh test/NAME.t`), and that
# test exists. A record naming a deleted test can never kill anything and
# would report every run as an ERROR baseline for ever.
awk '
  /^%mutation / { if (name != "" && runs != 1) bad = bad name " "
                  name = $2; runs = 0 }
  /^%run /      { runs++; if ($0 !~ /^%run sh test\/[A-Za-z0-9_.-]+\.t$/)
                    shape = shape name " " }
  END { if (name != "" && runs != 1) bad = bad name " "
        if (bad != "") print "not one %run: " bad
        if (shape != "") print "not `%run sh test/NAME.t`: " shape }
' "$CORPUS" >"$T/runs"
[ ! -s "$T/runs" ] || fail "records with a bad %run: $(cat "$T/runs")"
sed -n 's/^%run sh test\/\(.*\)\.t$/\1/p' "$CORPUS" | sort -u >"$T/tests"
while IFS= read -r _t; do
  [ -f "$HERE/test/$_t.t" ] || fail "a record runs test/$_t.t, which does not
exist. It can never kill anything"
done <"$T/tests"

# A corpus that silently emptied would validate perfectly. Same rule the rest of
# the suite applies to itself: a run that reached no verdict is a failure.
[ "$_n" -ge 62 ] || fail "the corpus holds only $_n record(s). It covered 65
guards when written, so this has lost coverage rather than gained it"

# EVERY GUARDED FILE MUST BE ONE THE PACKAGE SHIPS. A record pointing at a
# fixture or a scratch path would validate forever and protect nothing.
sed -n 's/^%file \([^ ]*\).*/\1/p' "$CORPUS" >"$T/files"
while IFS= read -r _line; do
  case "$_line" in
    # HomebrewFormula/ IS ON THIS LIST ON PURPOSE, and the line it sits on
    # the right side of is "does a defect here reach a user", not "does
    # setup.sh copy it". The formula is the entire install path for one
    # platform: this repo is its own tap, brew reads that file, and a
    # mistake in it reaches a stranger on a Mac. That makes it product,
    # unlike the fixture this rule was written to reject (a record aimed at
    # test/lib.sh, which would have validated forever and protected
    # nothing).
    bin/*|lib/*|libexec/*|share/*|setup.sh|desktop-notifier/*) ;;
    HomebrewFormula/*) ;;
    *) fail "a record targets '$_line', which is not shipped
code. The corpus must guard what the package installs, not a test fixture" ;;
  esac
done <"$T/files"
[ "$(grep -c . "$T/files")" -eq "$_n" ] || fail "read $(grep -c . \
"$T/files") %file lines for $_n records: the target check would be partial"

# Every record names the failure it expects: --require-expect above.
pass
