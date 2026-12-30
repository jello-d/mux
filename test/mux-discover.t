#!/bin/sh
# test/mux-discover.t - the resolution cascade for `mux go`:
#   1 a live session, 2 a table row, 3 a breakout profile, 4 the scan map,
#   5 nothing -> REFUSE.
# The premise of step 5 is that with no evidence at all, "a new session" and "a
# typo" are indistinguishable from the input, so mux refuses and hands over both
# fixes. Bare `mux go` never reaches step 5: the directory is the evidence.
#
# tmux is stubbed, so no server starts. Scratch repos, scratch MUX_DIR/CACHE.
set -eu
_name=mux-discover
. "$(dirname "$0")/harness_lib"

command -v git >/dev/null 2>&1 || { printf 'skip %s (no git)\n' "$_name"
  exit 0; }

mkdir -p "$T/bin" "$T/conf" "$T/tree/alpha" "$T/tree/nested/alpha" \
  "$T/tree/solo" "$T/elsewhere"
for _d in alpha nested/alpha solo; do git init -q "$T/tree/$_d"; done
cat >"$T/bin/tmux" <<'EOF'
#!/bin/sh
[ "${1:-}" = -u ] && shift   # mux passes -u first, always
printf '%s\n' "$*" >>"$TMUXLOG"
case "$*" in
*list-sessions*|*has-session*) exit 1 ;;
*window_index*) printf '0\n' ;;
*pane_id*)      printf '%%1\n' ;;
esac
exit 0
EOF
chmod +x "$T/bin/tmux"
TMUXLOG=$T/log; export TMUXLOG
PATH=$T/bin:$PATH; export PATH
# Scan roots live in the partition now, not $MUX_DIR/scan. Overriding the
# SHIPPED global.partition matters: without this the test would scan the
# developer's real ~/src.
mkdir -p "$T/conf/partitions"
printf 'scan %s 3\n' "$T/tree" >"$T/conf/partitions/global.partition"

# mux DIR ARGS... -> run from DIR, echoing combined output.
mux() {
  _d=$1; shift
  ( cd "$_d" && env -u MUX_SHARE -u TMUX MUX_DIR="$T/conf" \
    MUX_CACHE="$T/cache" GIT_CEILING_DIRECTORIES="$T" \
    "$HERE/bin/mux" "$@" ) 2>&1
}
# rooted / built -> the -c directory and -s name of the last new-session call.
rooted() {
  awk '/new-session /{for(i=1;i<=NF;i++) if($i=="-c") print $(i+1)}' \
    "$TMUXLOG" | head -1
}
built() {
  awk '/new-session /{for(i=1;i<=NF;i++) if($i=="-s") print $(i+1)}' \
    "$TMUXLOG" | head -1
}
fails() {  # LABEL WANT DIR ARGS...
  _l=$1 _w=$2; shift 2
  _o=$(mux "$@") && fail "$_l: expected a non-zero exit, got [$_o]"
  case $_o in *"$_w"*) ;; *) fail "$_l: want [$_w], got [$_o]" ;; esac
}

mux "$T/tree" scan >/dev/null || fail "mux scan failed"

# --- step 4: a name never configured, from a directory that is not it -------
: >"$TMUXLOG"
mux "$T/elsewhere" go solo >/dev/null || fail "go solo (via the map) failed"
[ "$(rooted)" = "$T/tree/solo" ] \
  || fail "map lookup: rooted at [$(rooted)], want $T/tree/solo"

# --- step 5: an unknown name is refused, with both fixes offered ------------
fails unknown       "nothing known as 'sola'"   "$T/elsewhere" go sola
fails unknown-fix   "mux new sola"              "$T/elsewhere" go sola
# ... and the near-miss is actually suggested, which is what makes the
# strictness bearable. A prefix test would miss this one.
fails unknown-near  "did you mean"              "$T/elsewhere" go sola
fails unknown-near2 "solo"                      "$T/elsewhere" go sola

# --- bare `mux go` NEVER reaches step 5 -------------------------------------
# No name was typed, so nothing could have been mistyped; the cwd is evidence.
: >"$TMUXLOG"
mux "$T/elsewhere" go >/dev/null || fail "bare go in an unknown dir was refused"
[ "$(rooted)" = "$T/elsewhere" ] \
  || fail "bare go: rooted at [$(rooted)], want $T/elsewhere"

# --- an ambiguous name lists the candidates rather than guessing ------------
fails ambiguous "is ambiguous" "$T/elsewhere" go alpha
fails ambiguous-lists "nested/alpha" "$T/elsewhere" go alpha

# --- mux new binds a name, and only when a row is needed --------------------
: >"$TMUXLOG"
mux "$T/tree/nested/alpha" new alpha2 >/dev/null || fail "mux new failed"
grep -q '^alpha2 ' "$T/conf/profiles" \
  || fail "new: no row written for a non-derivable name"
grep -q "root=$T/tree/nested/alpha" "$T/conf/profiles" \
  || fail "new: the row does not carry the root"
# A name this directory already derives needs NO row: config never restates
# what mux can derive.
: >"$TMUXLOG"
mux "$T/tree/solo" new solo >/dev/null || fail "mux new solo (derivable) failed"
grep -q '^solo ' "$T/conf/profiles" 2>/dev/null \
  && fail "new: wrote a row for a name the directory already derives"
# ... but binding a name that already means a DIFFERENT project is refused,
# since that would silently change what `mux go <name>` means everywhere else.
fails new-rebind "already means" "$T/tree/nested/alpha" new solo

# --- step 2: the row now answers, and owns its directory --------------------
: >"$TMUXLOG"
mux "$T/elsewhere" go alpha2 >/dev/null || fail "go alpha2 (via the row) failed"
[ "$(rooted)" = "$T/tree/nested/alpha" ] \
  || fail "row lookup: rooted at [$(rooted)]"
# Bare `mux go` in that directory must resolve to the ALIAS, not to the name
# the directory would otherwise derive: else you get two sessions on one dir.
: >"$TMUXLOG"
mux "$T/tree/nested/alpha" go >/dev/null \
  || fail "bare go in the alias dir failed"
grep -q 'new-session -d -s alpha2 ' "$TMUXLOG" \
  || fail "bare go in an aliased directory did not resolve to the alias"

# --- new refuses a name that is already known -------------------------------
fails new-dup "already has a profile" "$T/tree/solo" new alpha2

# --- a miss with no map must not read like a miss with one -----------------
# "I never looked" and "I looked and did not find it" are different failures,
# and offering a spelling correction when discovery is off is misleading.
#
# Modelled with a partition that has no file ANYWHERE: moving the user's
# global.partition aside would not do it, because the SHIPPED one overlays in.
# That is also the real case: an unconfigured non-global partition, exactly
# what a work context looks like before anyone sets it up.
printf '#!/bin/sh\necho nomap\n' >"$T/cc"; chmod +x "$T/cc"
printf 'context-command %s/cc\n' "$T" >"$T/conf/config"
fails no-roots "discovery is off" "$T/elsewhere" go whatever
fails no-roots-fix "scan <dir>" "$T/elsewhere" go whatever
_o=$(mux "$T/elsewhere" go whatever) || true
case $_o in
  *"did you mean"*) fail "suggested a spelling with no map to search" ;;
esac
# It also says the partition is unconfigured, rather than only failing later.
case $_o in
  *"no config for context 'nomap'"*) ;;
  *) fail "an unconfigured context should say so: [$_o]" ;;
esac
rm -f "$T/conf/config"

# --- a session is addressable by its ROOT, not only by its name -------------
# The public form `mux resume` replays, so resuming is a loop over a command
# anyone can type rather than a private path through the resolver.
: >"$TMUXLOG"
mux "$T/elsewhere" go "$T/tree/solo" >/dev/null || fail "go <path> failed"
[ "$(rooted)" = "$T/tree/solo" ] || fail "go <path> rooted at [$(rooted)]"
[ "$(built)" = solo ] || fail "go <path> built [$(built)], want solo"

# A path is EVIDENCE, so it never reaches the unknown-name refusal even for a
# directory nothing has ever heard of.
: >"$TMUXLOG"
mkdir -p "$T/nameless"
mux "$T/elsewhere" go "$T/nameless" >/dev/null \
  || fail "go <path> to an unknown directory was refused"
[ "$(built)" = nameless ] || fail "unknown path built [$(built)]"

# An exact-root claim wins over climbing to the git toplevel: a subdirectory
# session must resolve to ITSELF, not to its enclosing repo.
: >"$TMUXLOG"
mux "$T/elsewhere" go "$T/tree/nested/alpha" >/dev/null \
  || fail "go <path> to a claimed subdir failed"
[ "$(built)" = alpha2 ] || fail "claimed subdir built [$(built)], want alpha2"
[ "$(rooted)" = "$T/tree/nested/alpha" ] || fail "claimed subdir rooted wrongly"

# ... but an UNclaimed subdirectory still climbs, as bare `mux go` would.
: >"$TMUXLOG"
mkdir -p "$T/tree/solo/inner"
mux "$T/elsewhere" go "$T/tree/solo/inner" >/dev/null \
  || fail "go <path> to an unclaimed subdir failed"
[ "$(built)" = solo ] || fail "unclaimed subdir built [$(built)], want solo"

# A path that is not a directory fails loud rather than becoming a name.
fails path-missing "not a directory" "$T/elsewhere" go "$T/no/such/dir"

# --- ORPHANED MAPS ARE PRUNED, LIVE ONES ARE NOT ----------------------
# mux made these files and nothing ever removed one: `projects.default` sat on
# northwood for weeks after the partition it indexed stopped existing. The
# oracle is mux_ctx_partitions, which already answers which partitions mux
# knows of.
#
# The LIVE map is the assertion that matters: a prune that deleted everything
# would pass any count-based check, and it would delete the map the very call
# that triggered it is about to use.
MAPD=$T/cache
mkdir -p "$MAPD"
printf 'x\t/tmp\n' >"$MAPD/projects.global"
printf 'x\t/tmp\n' >"$MAPD/projects.gonepartition"
printf 'y\n' >"$MAPD/mux-themes.global.sha"
printf 'z\n' >"$MAPD/sessions.global"
(
  . "$HERE/lib/mux-paths_lib"
  . "$HERE/lib/mux-scan_lib"
  mux_ctx_partitions() { printf 'global\n'; }
  # The subshell is the POINT: it scopes the stubbed oracle and MUX_CACHE to
  # this one call, so the three cases here cannot leak into each other.
  # shellcheck disable=SC2030
  MUX_CACHE=$MAPD; export MUX_CACHE
  mux_scan_prune
)
[ -f "$MAPD/projects.global" ] \
  || fail "the LIVE partition's map was pruned. A prune that deletes
everything passes any count-based assertion, and this one would delete the map
the call that triggered it is about to rebuild."
[ -e "$MAPD/projects.gonepartition" ] \
  && fail "a map for a partition mux does not know of survived the prune"
# It must touch nothing else in that directory.
[ -f "$MAPD/mux-themes.global.sha" ] \
  || fail "the prune took a palette stamp; those are pruned by their own
rule (a live tmux server), not by this one"
[ -f "$MAPD/sessions.global" ] \
  || fail "the prune took a session set left in the cache by a pre-0.38
mux, before it could be adopted. That is unreconstructible."

# TWO SEPARATE REFUSALS, asserted separately. They looked like one belt-and-
# braces pair until a mutation of EITHER survived: each alone covers the case
# the other does, so neither was individually killable. They guard different
# conditions, so they get different tests.
#
# 1. NO ORACLE AT ALL. mux-scan_lib is sourced by three programs that each
# happen
#    to source mux-context_lib too, but "happens to" is not a contract.
printf 'x\t/tmp\n' >"$MAPD/projects.gonepartition"
(
  . "$HERE/lib/mux-paths_lib"
  . "$HERE/lib/mux-scan_lib"
  # The subshell is the POINT: it scopes the stubbed oracle and MUX_CACHE to
  # this one call, so the three cases here cannot leak into each other.
  # shellcheck disable=SC2030
  MUX_CACHE=$MAPD; export MUX_CACHE
  mux_scan_prune
) 2>/dev/null
[ -e "$MAPD/projects.gonepartition" ] \
  || fail "with NO way to enumerate partitions the prune deleted anyway.
The alternative to skipping is deleting files based on an empty list."

# 2. AN ORACLE THAT ANSWERS NOTHING. A different failure: the function is there
#    and returned empty. mux_ctx_partitions always includes the one we are in,
#    so this should be impossible, which is exactly why it must not be trusted
#    to be. An empty list means "no partition exists", and acting on it deletes
#    every map on the box.
(
  . "$HERE/lib/mux-paths_lib"
  . "$HERE/lib/mux-scan_lib"
  mux_ctx_partitions() { return 0; }
  # The subshell is the POINT: it scopes the stubbed oracle and MUX_CACHE to
  # this one call, so the three cases here cannot leak into each other.
  # shellcheck disable=SC2030
  MUX_CACHE=$MAPD; export MUX_CACHE
  mux_scan_prune
)
[ -e "$MAPD/projects.gonepartition" ] \
  || fail "an oracle that answered NOTHING was read as 'no partition
exists' and every map was deleted. An empty answer is not an answer."
[ -f "$MAPD/projects.global" ] \
  || fail "the live map went with it"

pass
