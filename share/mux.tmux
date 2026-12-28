# mux.tmux; the REQUIRED mux tmux integration: the status bar (context
# banner, per-host chip, agent-state strip), the feature key bindings, and the
# layout/resize hooks. `source-file` this from your tmux.conf.
#
# Every helper is reached as `mux <verb>`: the single entry point on PATH, so
# this file carries NO path to mux's internals (mux self-locates its libexec).
# It just needs `mux` on PATH when tmux starts. The mouse chip-click binding
# only fires when `mouse on` is set (mux-opinions.tmux does that, or your own
# config). Feature KEYS are bound in the prefix table, so your prefix choice is
# untouched; rebind any of them AFTER sourcing to change them.

# --- session navigation across mux's own features -------------------------
# Session cycling that SKIPS this client's hidden sessions (mux hide). tmux's
# built-in ( / ) cannot skip, so route through `mux cycle`, which computes the
# explicit next/prev VISIBLE session and switch-client -t's to it. Pass the
# client and its current session; run-shell (foreground) makes the switch
# immediate, and mux cycle stays silent so tmux never pops an output buffer.
bind ( run-shell "mux cycle prev '#{client_name}' '#{client_session}'"
bind ) run-shell "mux cycle next '#{client_name}' '#{client_session}'"

# A there-and-back session pair:
#   prefix b : jump to the session whose agent has been blocked (needs you)
#              LONGEST: the loudest chip on the strip (mux-next-blocked).
#              Repeat to walk down the urgency order.
#   prefix B : toggle back to the last session (switch-client -l), so b takes
#              you to the alert, B brings you home.
bind b run-shell "mux next-blocked '#{client_name}'"
bind B switch-client -l

# Click a session chip (status-right strip) to jump STRAIGHT to it, unlike ( / )
# which step neighbours. mux-agent-state-render tags each chip
# #[range=user|s:ID] (a session id: tmux truncates a range label at 15),
# so a click hands mux-click that tag; a hidden session has no chip, no range,
# no press. An edge count (`p:`) pages the strip without switching, and the
# view glyph (`v:`) cycles the view mode. Anything else on the bar (the window
# list on the left) keeps the default: switch to the target under the mouse.
# Needs `mouse on`.
bind -n MouseDown1Status {
  if -F '#{m:[spv]:*,#{mouse_status_range}}' {
    run-shell "mux click '#{mouse_status_range}' '#{client_name}'"
  } {
    switch-client -t =
  }
}

# prefix+r = refresh: unstick a layout that tmux's proportional resize wedged at
# the wrong size (the "half-height pane" glitch). Runs mux-refresh (perturb the
# bottom pane, then re-pin): the keyboard replacement for the old drag-the-
# border fix now that pane-resize drag is unbound, and a home for future
# refresh-style fixes as new glitches surface.
# prefix+R = the bigger hammer: REBUILD the bottom pane (break out + rejoin) to
# clear a stuck RENDER state a perturb cannot: e.g. tmux drawing a border in
# reverse video. Content preserved, focus restored.
# prefix u: UNDO the pane you just closed. Restores it at its old index, at the
# size it actually had (manual resizes included), running what it was running.
# Its scrollback is gone (tmux frees a dead pane's history), but every
# SURVIVING pane is left untouched, which is what makes this better than
# rebuilding the window by hand.
bind u run-shell "mux undo-pane"

bind r run-shell "mux refresh"
bind R run-shell "mux refresh --force"

# prefix+E = EVEN EVERYTHING OUT, across every session on the server.
#
# prefix+r and +R act on the window in front of you, which is the wrong scope
# for the drift you actually notice: a window is only ever "wrong" compared to
# ANOTHER one, and what you see is the borders jumping as you cycle sessions.
# A row that drifted to 79|81 in a session you were not looking at stayed that
# way, because nothing ever visited it.
#
# OVERRIDES a tmux default, the same way ( and ) above do: stock E is
# `select-layout -E`, which spreads the CURRENT pane's group in the CURRENT
# window. `mux even --all` is that question asked of every window, plus the
# bottom-pane height, which tmux has no way to know about.
bind E run-shell "mux even --all"

# prefix+H = FLIP THIS SESSION BETWEEN human AND hybrid, the mode that says
# whether agents may `mux agent send` into it (see `mux mode`). The flip is
# done HERE, in tmux, because a keypress is the human's own act and needs no
# terminal check; `mux mode ... sync` then records the new value so a rebuilt
# session gets it back, and the message says which mode it is now. An unset
# mode is human, so the first press makes it hybrid. H is not a tmux default.
bind H if -F '#{==:#{@mux-mode},hybrid}' 'set @mux-mode human' \
  'set @mux-mode hybrid' \; \
  run-shell -b "mux mode -- #{q:session_name} sync" \; \
  display-message "mux: #{session_name} is #{?@mux-mode,#{@mux-mode},human}"

# prefix+? = WHAT ARE THE KEYS. `b`, `B`, `(`, `)`, `u`, `r`, `R`, `E` and `H`
# are not guessable, and a key nobody can find is a feature nobody has. The
# list is `mux keys`, which reads its descriptions from share/keys and is
# checked in both directions against the binds above, so it cannot drift from
# them.
#
# `display-popup -E` needs tmux 3.2; on an older one the key reports an error
# and `mux keys` still works as a command. Not worth a version guard in a
# fragment that is sourced once at server start.
bind ? display-popup -E -w 62 -h 18 "mux keys; read -r _"

# --- colour themes ---------------------------------------------------------
# THE COLOUR IS NOT THE BOUNDARY (see mux-style). It is cosmetic: a default that
# any session may override with a `theme` directive in its layout. A theme names
# up to seven styles: the bar (status-style/message-style), the current-window
# chip (window-status-current-style), the ACTIVE pane border (pane-active-
# border-style), the INACTIVE pane borders (pane-border-style), the copy-mode
# selection (mode-style), the command prompt (message-command-style), and the
# other windows' tabs (window-status-style). Only bar/window/accent are
# required; mux-style derives border/select/prompt when a theme omits them,
# and mux-themes derives the tab from the bar.
#
# The palette itself lives as data in $MUX_DIR/themes/*.theme (single source),
# compiled into @theme-* options by mux-themes. run-shell loads it at server
# start and on every `mux reload`; mux also re-pushes on drift when a fragment
# changes, so an edit needs no manual step. mux-style reads @theme-* live, and
# themes/defaults carries the global default.
run-shell "mux themes load"

# Bootstrap the bar to the default palette so a session looks right the instant
# it is drawn, before run-shell finishes and before mux-style's create/attach
# hook re-derives it per pane. A static fallback mirroring purple; mux-style is
# authoritative within a tick.
set -g status-style                'bg=colour54 fg=colour189'
set -g window-status-current-style 'fg=colour232 bg=colour141 bold'
set -g window-status-style         'bg=#772b9f fg=colour189'
set -g message-style               'bg=colour54 fg=colour189'
set -g pane-active-border-style    'fg=colour141'
set -g pane-border-style           'fg=colour238'
set -g mode-style                  'fg=colour232 bg=colour141 bold'
set -g message-command-style       'bg=colour54 fg=colour189'

# --- the context reminder (the SIGNAL; the colour is not) ------------------
# When a pane's process is in a MARKED context (via the optional $MUX_DIR/
# context hook: e.g. a work/personal split), mux-style paints a loud banner in
# the status bar and a context prefix on the terminal title. It is TEXT, not
# colour, so the reminder does not depend on registering a hue: the bar colour
# can be anything. The banner's own loud, theme-neutral style is a property of
# the context, so the context hook defines it (`banner <style>`), not this file.
#
# A REMINDER, NOT ENFORCEMENT: mux only REFLECTS the context in the UI. Whatever
# actually enforces it, if anything, lives in the integrator, not here. Never
# read the banner or the colour as permission.

# Terminal/window title: set-titles emits an OSC title to the outer terminal;
# @mux-prefix (set by mux-style, empty in an unmarked context) carries the
# context marker, #S:#W keeps the session:window visible, and [#{host_short}]
# tags the host the session lives on. host_short is the tmux SERVER's hostname,
# so a local session and an ssh'd one that share a name and layout get DISTINCT
# titles: session-restore keys on the title and would otherwise snap the two
# windows onto each other.
#
# The gap before [host] is four U+2800 (Braille blank) chars, NOT spaces: kitty
# collapses runs of real whitespace (spaces AND non-breaking spaces) to a single
# space in the titlebar, so plain spaces cannot widen it. U+2800 renders blank
# but is not whitespace-class, so it survives. Do not replace these with spaces.
set -g set-titles on
set -g set-titles-string '#{@mux-prefix}#S:#W⠀⠀⠀⠀[#{host_short}]'

# status-left: mux-style's output FIRST, the context banner (marked contexts
# only) then a per-host colour label, then the session name. The host label
# disambiguates identically-named sessions across machines; mux-style emits it
# coloured per host (data in $MUX_DIR/hosts), so no host-specific config is
# needed. It also (re)applies the theme and title prefix as side effects every
# status-interval and on the hooks below. Length allows for banner + host + #S.
set -g status-left-length 100
# The name is CUT to the shortest prefix that keeps every session distinct and
# PADDED to one width, both computed by `mux agent-render` (it sees every
# name): the left side is the same size in every session, so nothing on the
# bar moves as you switch. Unset, both draw the full name; a pad of 0 draws
# none.
set -g status-left '#(mux style #S #{pane_pid})#[bold]'
# THE SESSION'S MARK, one fixed two-column cell before the name so the left
# side keeps its width: ◆ orchestrated (made by `mux agent ensure`, starts no
# agent of its own), ◇ hybrid (agents may send), blank human. Orchestrated
# wins; prefix H still says the mode. `mux agent-render` holds the two
# columns as MUX_BAR_MODE_W.
set -ga status-left '#{?@mux-orch,◆ ,#{?#{==:#{@mux-mode},hybrid},◇ ,  }}'
# A pad of 0 is "no name": the bar was too narrow for the strip to keep
# three chips with their ages beside it (see THE LADDER in agent-render).
# One format split over lines: -ga appends the text as it is.
set -ga status-left '#{?#{==:#{@mux-sname-pad},0},,'
set -ga status-left '#{p/#{@mux-sname-pad}:'
set -ga status-left '#{=/#{@mux-sname-w}/…:session_name}}}'
set -ga status-left '#[default] '
# A small orange marker on the left while a pane is zoomed (empty otherwise;
# commas inside the #{?...} escaped as #,). The LOUD mode banners (a bright
# centred "PREFIX ENABLED" while the prefix is held, and the zoom EXIT hint), 
# are drawn in the middle of the bar by mux-status-banner (run-shell below),
# which rebuilds status-format[0]. So prefix-held is unmissable and an
# accidental zoom is obviously recoverable.
set -ga status-left '#{?window_zoomed_flag,#[fg=16#,bg=214#] ⛶ #[default] ,}'
run-shell "mux status-banner"

# status-right: one token per session, in switch-client -n/-p order (prev left,
# next right), divider-separated and fixed-width so cycling never shifts them.
# #S (this bar's current session) is passed in so ONLY it is highlighted: on
# its own themed window-status-current-style, matching the left active-window
# chip. Each token's emoji shows agent state (see mux-agent-state-render): a
# caution
# triangle for needs-you, a brain for working, a check for finished, a black
# circle for no agent.
set -g status-interval 2
set -g status-right-length 160
# Trailing space: a one-column margin so the strip does not butt the right edge.
# The width, the name cut and the left side's width ride as arguments, so the
# strip can size itself to this client with no extra tmux call.
set -g status-right '#(mux agent-render #S #{client_name} #{client_width}'
set -ga status-right ' #{@mux-sname-w}/#{@mux-sname-pad}/#{@mux-win-w}'
set -ga status-right ' #{@mux-left-w})'

# tmux rescales panes proportionally on resize, so a mux bottom pane does not
# keep the height its layout asked for. Re-apply it whenever the geometry can
# have changed. Backgrounded so a hook never stalls the server.
#
# These two are the whole story: client-attached covers a client arriving at a
# size the session was not built for, client-resized covers the terminal being
# resized under a live client. There is no window-resized hook in tmux 3.6;
# set-hook takes the name without complaint and then never fires it.
# A hook command must produce NO stdout: tmux run-shell displays a command's
# output in a VIEW-MODE buffer over the active pane (even with -b), freezing it
# on a [0/0] snapshot until a key is pressed. mux-pin is silent already; the
# mux-style calls below use -q so their status-left banner never reaches stdout.
set-hook -g client-attached 'run-shell -b "mux pin"'
set-hook -g client-resized  'run-shell -b "mux pin"'

# ... except those two are NOT the whole story, and the gap was the reason a
# session came up with the wrong proportions until it was re-pinned by hand.
# Neither fires when an ALREADY attached client switches to a session built at
# a different size: client-attached does not (the client was attached all
# along) and client-resized does not (the CLIENT did not change size, the
# session did). That is exactly `mux go NAME` from inside a session, and every
# session but the first after `mux resume`.
#
# client-session-changed does fire there, but BEFORE the rescale: it reports
# the old height, so a pin from it computes against a window size that is about
# to change. window-layout-changed fires AFTER, with the real geometry, which
# is the one moment a pin can be right.
#
# Re-entrant by nature: mux-pin resizes a pane, which changes the layout, which
# fires this again. It terminates because mux-pin does nothing when the size is
# already what it wants, so the second pass resizes nothing and there is no
# third.
set-hook -g window-layout-changed 'run-shell -b "mux pin"'

# --- where you were: the landing spot for the next `mux resume` -----------
# The session set is insertion-ordered, so resume used to land on the OLDEST
# session that came back. Creation order is not where you were working: after
# a reboot a latch reattached onto a session untouched for days, and the next
# thing typed went to the wrong agent. So remember the current session as it
# changes, and resume lands there instead.
#
# client-session-changed IS THE COMPLETE WRITER, which is why this is a hook
# and not a line inside mux's own switch verbs. Measured: it fires on an
# ATTACH as well as on switch-client, so `prefix B` (switch-client -l, tmux's
# own), the session picker and `prefix ( )` are all covered without mux being
# involved in the switch at all.
#
# `-g`, NOT `-ag`. This fragment's idempotence is a tested property (sourcing
# it twice must leave the server identical), and appending would add a second
# copy of this hook per source, i.e. another fork per switch, for ever.
#
# Firing BEFORE the rescale, the objection that disqualified this hook for
# `mux pin` above, does not apply: the client's session is already the new one
# by the time it runs, and a name has no geometry to be stale about.
#
# `-b` is safe here for a reason specific to how the recorder works: it ASKS
# the server for the current session rather than being handed it, so a job
# that runs late still reads the session you ended on. See `mux landing`.
set-hook -g client-session-changed 'run-shell -b "mux landing --record"'

# --- undo-pane: keep a "before" picture, fork-free ------------------------
# ^D is one keystroke from detach and closes a pane instead. `mux undo-pane`
# (prefix-u) puts it back, and these lines are what make that possible.
#
# NOTHING HERE FORKS. `set -wF` is evaluated inside tmux, which matters because
# this hook fires on every step of an interactive resize; a shell per step would
# be felt. Only an actual death pays for a subprocess, below.
#
# THE HOOK CANNOT SUPPLY THE "BEFORE" PICTURE ITSELF, measured: `pane-exited`
# reports the SURVIVING pane rather than the dying one, and by the time it runs
# `#{window_layout}` has already collapsed. So the picture is kept here,
# continuously, and because `pane-exited` fires BEFORE this hook, what these
# options hold at record time is still the pre-death state.
#
# APPENDED (-ag) so the pin above keeps its place. Re-sourcing this file stays
# idempotent: the `-g` on the pin line resets the list and these re-append.
#
# THREE OPTIONS RATHER THAN ONE RECORD, for two reasons that both bite. A single
# combined format runs past 80 columns and tmux will not let a quoted hook be
# split across lines (measured: it reads the continuation as extra arguments).
# And each list is KEYED BY PANE ID rather than positional, so they cannot
# desync if a start command ever contains a newline.
#
# The LIVE layout, not the declared one, which is the point: a window you
# resized by hand comes back the way YOU had it, not the way its layout says.
set-hook -ag window-layout-changed \
  'set -wF @mux-ul "#{window_layout}"'
set-hook -ag window-layout-changed \
  'set -wF @mux-up "#{P:#{pane_id}	#{pane_start_command}\n}"'
set-hook -ag window-layout-changed \
  'set -wF @mux-uc "#{P:#{pane_id}	#{pane_current_path}\n}"'

# AND THE PANE'S OWN OPTIONS. Losing @mux-bottom when a pane is put back is
# not cosmetic: `mux pin` then skips that pane AND the width balance refuses
# too (with no marker it cannot tell the bottom pane from the row above), so
# one dropped option freezes the whole window's geometry, silently and for
# good. @mux-agent matters the same way at one remove: without it `mux save`
# reads the running command, and an agent that has exited looks like a plain
# shell, so a round trip turns `pane agent` into `pane`.
# TAB-SEPARATED, NEVER COMMA. A comma inside a format is tmux's modifier
# ARGUMENT separator, so `#{P:...,...}` truncates the loop: measured, a
# comma form returned one bogus entry for a two-pane window while the tab
# form returned both correctly.
set-hook -ag window-layout-changed \
  'set -wF @mux-uo "#{P:#{pane_id}	#{@mux-bottom}	#{@mux-agent}\n}"'

# The one subprocess, and only on a real death. `pane-exited` fires when a
# pane's program exits (^D, `exit`) and NOT on kill-pane, which is exactly the
# line we want: killing a pane is a thing you meant to do.
#
# FOREGROUND, deliberately: no -b, unlike every other hook here.
# `run-shell -b` is ASYNCHRONOUS, and the recorder then races the very removal
# it is recording: it
# queried the pane list before tmux had finished taking the pane out and saw all
# three still alive, so it concluded nothing had died and wrote nothing.
# Measured, and it failed silently, which is the worst way for it to fail. A
# death is rare and the recorder is three tmux queries, so blocking the server
# for it is the cheap half of the trade.
set-hook -g pane-exited 'run-shell "mux undo-pane --record #{window_id}"'

# status-left already re-runs mux-style every status-interval, which is what
# catches a context being entered in the pane you are already looking at. These
# two only make a new or newly attached session right immediately, rather than
# up to one interval late. -q: side effects only, no banner (see above).
set-hook -ag client-attached \
  'run-shell -b "mux style -q #S #{pane_pid}"'
set-hook -g  session-created \
  'run-shell -b "mux style -q #S #{pane_pid}"'

# --- handing a notice back to the terminal you started from ----------------
# mux sometimes has to tell you it WITHHELD something: an environment pointer
# that resolved but failed its own validator, say. Saying it on stderr before
# the attach is not enough, and the reason is not that it gets erased.
# Measured: such a line DOES survive a detach, because tmux uses the alternate
# screen and the terminal restores the primary one underneath. It is simply
# hours old by then, sitting above a prompt you stopped looking at, and it IS
# lost on any path that clears or resets the terminal rather than merely
# leaving the alternate screen.
#
# So the notice is ALSO delivered as the terminal is handed back, which puts
# it under the cursor at the moment you return to your shell.
#
# TWO HOOKS, BECAUSE ONE CANNOT WORK. `client-detached` fires, but
# `#{client_tty}` and `#{client_name}` are both EMPTY inside it: the client is
# gone by the time the body runs, so the hook cannot address the terminal it
# should write to. The tty therefore has to be captured while a client still
# exists, and read back afterwards.
#
# `-F`, WHICH IS THE WHOLE TRICK AND IS NOT OBVIOUS. `set -g @x "#{client_tty}"`
# stores the LITERAL nine characters; `-F` expands the format at set time and
# stores `/dev/pts/21`. Measured both ways. Note the limit of `-F` that bit
# elsewhere in this package: it expands a FORMAT `#{...}` and NOT a shell
# substitution `#(...)`, which is why @mux-wired has to be written from shell
# and this one does not.
#
# NO FORK ON THE ATTACH PATH: this is a pure tmux command, evaluated inside
# the server, so a client arriving pays nothing. Only the detach spends a
# process, and by then the human is leaving anyway.
#
# ORDERING WAS MEASURED, SIX RUNS OUT OF SIX: the bytes the flush writes land
# AFTER `?1049l`, so they are on the real terminal rather than on the
# alternate screen that is about to be discarded. Had they landed before, this
# would have been silently useless.
#
# ONE KNOWN LIMIT, recorded rather than papered over: one option holds one
# tty, so with two clients attached the second overwrites the first's record
# and a detach prints on whichever was recorded last. tmux offers no
# per-client storage and `client-detached` knows no client identity, so this
# cannot be fixed from here. A notice in the wrong terminal is confusing
# rather than harmful, and one client is the common case.
#
# AND THE DETACH HOOK IS FOREGROUND, which the first version of it got wrong.
# `run-shell -b` is asynchronous, so the flush RACED the teardown and the
# bytes arrived after the terminal had already been handed back: the notice
# simply vanished, with nothing failing. That is the same trap this package
# records for the undo-pane recorder, which is foreground alone among mux's
# hooks for exactly this reason. Caught by an end-to-end test rather than by
# review, because every part in isolation was correct.
set-hook -ag client-attached 'set -gF @mux-notice-tty "#{client_tty}"'
set-hook -g  client-detached \
  'run-shell "mux notice-flush #{@mux-notice-tty}"'
