# tkrellm 3.0.1

A GKrellM-style system monitor in Tcl/Tk. Version 3.0.1 is split in two halves, so the window
can sit on one machine while it watches another:

```
   AGENT  (collects)                         DISPLAY  (draws)
   lib/agent.tcl, plain tclsh                tkrellm.tcl, wish
   reads /proc, runs df, zpool ...           panels, charts, themes, menu

   this machine      tclsh  <--- pipe ---  wish
   another machine   tclsh  <--- ssh  ---  wish          (the ssh connection is the pipe)
```

One window watches one machine. The display streams the agent's code (and all plugin files)
into a `tclsh` on the monitored machine, so **nothing is installed there except `tclsh`**,
and both halves always match.

## What's changed in 3.0.1

- Improved network and disk counter handling after counter resets or interface/device replacement.
- Added wide-integer validation for `/proc` counters to avoid 32-bit overflow and invalid samples.
- Filesystem meters now deduplicate by mount point instead of hiding separate bind mounts or btrfs subvolumes.
- CPU panels now clear stale core samples when data no longer includes per-core values and clamp displayed core percentages to 0–100.

## Quick start

```
wish tkrellm.tcl                          # this machine
wish tkrellm.tcl --host user@server       # another machine, over ssh
wish tkrellm.tcl --theme Nord --scale 1.5 --font 10
```

| | needs |
|---|---|
| display machine | Tcl/Tk 8.6 (`wish`); for this machine also `tclsh`; for another machine the OpenSSH client |
| monitored machine | Linux and `tclsh` (Tcl 8.6). Nothing else |

Right-click anywhere for the menu: panels, **Machine**, theme, scale, font size, update
interval, reload plugins, reset. The window frame, stacking order and moving the window are
left entirely to your window manager.

## Monitoring another machine

Use *Machine -> Another machine (ssh)...* in the menu, or `--host user@host` (a name from
`~/.ssh/config` works too). The choice is remembered in the settings file; go back with
*Machine -> This machine* or `--host ""`.

- **Login must work without a prompt.** ssh is started with `BatchMode=yes`, because a window
  cannot answer password prompts. Use a key (an ssh-agent is fine). Accept the host key once
  by hand (`ssh user@host`), since a dialog cannot ask either.
- **Extra ssh options:** `--ssh-opt -p --ssh-opt 2222` (repeatable), `--ssh-opt -J --ssh-opt
  jumphost`, or put them in `~/.ssh/config`. Dead links are noticed within about 15 s
  (`ServerAliveInterval`). `--ssh-persist` (or `sshpersist 1`) keeps one ControlMaster
  connection for 60 s, so a reconnect skips key exchange and authentication.
- **tclsh in a special place:** `--tclsh /opt/tcl/bin/tclsh` is the command run on the
  monitored machine.
- **If the connection drops** the panels keep showing the last data, and a red strip at the
  top says why and when the next attempt is (1, 2, 4, 8, 16, then every 30 s). Charts keep
  their history across reconnects. The strip shows ssh's own message, such as `Permission
  denied (publickey)` or `tclsh: command not found`.
- **Minimized window:** the agent is told to collect nothing, and hidden panels are never
  collected, so a monitored server is only asked for what you can see.
- **Bandwidth:** about 1.5 KB per second for all default panels, plus about 3 KB per two
  seconds for the process list. The display needs no more CPU than before; the agent uses a
  few ms of CPU per second and about 8 MB.
- **Diagnostics in the window:** warnings from the agent or a plugin (a failed collector,
  an unreadable plugin file, a timed-out command) appear in the status strip for a while as
  well as on stderr, so a desktop launch does not hide them.

Check a machine by hand: `echo 'puts [info patchlevel]' | ssh user@host tclsh` should print
a version number.

| Message in the strip | Usually means |
|---|---|
| `Permission denied (publickey)` | the key is not accepted, or not loaded in ssh-agent |
| `Host key verification failed` | connect once with plain `ssh` to accept the host key |
| `tclsh: command not found` / `not found` | install Tcl on that machine, or pass `--tclsh /path/to/tclsh` |
| `Connection timed out` / `no answer from the agent after 25 s` | network, firewall, or a login script that hangs |
| `no data for N s` | the link died silently; it reconnects by itself |

## Command line

```
--host user@host   monitor another machine over ssh (default: this machine)
--ssh-opt OPT      extra option for ssh (repeatable)       --tclsh PATH  tclsh on that machine
--ssh-persist      reuse one ssh connection (ControlMaster) for reconnects
--interval ms      update interval (100..60000)            --width px    panel width at scale 1
--scale f          UI scale (0.5..4)                       --font pt     font size (5..32)
--histlen n        samples kept per chart (10..20000)      --theme name  color theme
--config file      settings file (default ~/.config/tkrellm/rc)      --no-config
--plugin-dir dir   --theme-dir dir    (both repeatable; for trying things out)
```

Command-line options override the settings file for that run (and are saved if you then
change something in the menu). Use `--config file` to run several windows with their own
machine, position and look. A missing or out-of-range option value is reported and exits
instead of being silently ignored.

## Settings file

A Tcl list of key/value pairs in `~/.config/tkrellm/rc`; `#` comment lines are allowed,
unknown keys are ignored, invalid values fall back to defaults. It is written atomically.

```
interval 1000    width 190    scale 1.0    fontsize 8    histlen 1000    theme Nord
host user@server                  ;# empty = this machine
sshopts {-p 2222}    sshpersist 0    tclsh {}
show {clock 1 cpu 1 mem 1 net 1 disk 0 fs 1 sys 1}
plugins {net {exclude {^(lo|docker)}} top {rows 8 filter {}} fs {rows 8}}
```

Plugin settings are read **where the plugin half runs**, but you edit one file: the display
sends the `plugins` settings to the agent when it connects and whenever one changes.

| Setting | Used by | Effect |
|---|---|---|
| `net exclude <regex>` | agent | interfaces to ignore |
| `disk match <regex>` | agent | devices to count |
| `fs match <regex>`, `fs exclude <regex>`, `fs rows N` | agent | filesystems to show (default: `/dev/*`, no loop devices, 8 rows) |
| `sys sysfs /path` | agent | where to read sensors (default `/sys`) |
| `cpu stat /path` | agent | stat file (a container's procfs, or tests) |
| `zfs zpool /path`, `zfs arc 0\|1`, `zfs arcstats /path` | agent | ZFS panel |
| `top rows N`, `top sort cpu\|mem`, `top group 0\|1`, `top filter <regex>` | display | process table (rows/sort/group are saved when you click) |

## Panels

clock, CPU (history + per-core bars), memory/swap, network, disk I/O, filesystems, ZFS
pools, top processes, process stats, system (uptime, load, temperature, battery).

- **Clock** shows the *monitored machine's* hostname and wall clock, in its time zone.
- **History charts** (CPU, network, disk, forks) draw one bar per sample, one pixel wide, the
  newest at the right edge, so the picture scrolls one pixel per sample. A bar is stacked from
  the series' colors and its height is the total: CPU user + system + iowait, network
  receive + transmit, disk read + write. Network and disk charts scale themselves to the traffic
  (never below 8 KB/s and 64 KB/s) and show the scale at the bottom right.

![history charts: one stacked pixel bar per sample](preview-charts.png)
- **Top processes**: click **CPU** or **MEM** to sort, **grp** to merge processes with the
  same name (`chrome x14`). The agent sends a bounded set (the busiest 40 by CPU and by
  memory, plus per-name totals), so the table is instant even over a slow link. The CPU
  column is sized for the monitored machine's core count; `plugins {top {filter REGEX}}`
  narrows the table to matching program names.
- **Process stats** (off by default): fork rate chart, running tasks, threads.
- **ZFS pools** (shown by default only if the monitored machine has `zpool` or the ZFS
  module): usage per pool, health, scrub progress, data errors, and the ARC hit rate.
  Pools that are `UNAVAIL` are shown too (as an empty bar with their state), not dropped.
  `zpool` runs in the background on the monitored machine, so a suspended pool cannot
  freeze anything; stale data is marked `stale`.
- **Filesystems / System** also run their slow parts (`df`, sensor reads) in the background
  on the monitored machine, with timeouts.

## Themes

A theme is a list of `key color` pairs. `examples/mytheme.tcl` is a complete one in which
every key is explained. Try it without installing:

```
wish tkrellm.tcl --theme-dir examples --theme "My Theme"
```

Copy it to `~/.config/tkrellm/themes/` to keep it. Keys you leave out come from Midnight.
`shadow {}` turns the text shadow off. Inside the braces, lines starting with `# ` are
comments.

## Writing a plugin

A plugin is **one file with two halves**, read by both programs:

| half | runs | commands |
|---|---|---|
| collecting | on the monitored machine, in the agent (plain tclsh, no Tk) | `-facts` (optional), `-collect` |
| drawing | on the display (wish) | `-build`, `-show` |

`examples/hello.tcl` is the smallest complete plugin, written as a tutorial. Try it:

```
wish tkrellm.tcl --plugin-dir examples                       # this machine
wish tkrellm.tcl --plugin-dir examples --host user@server    # ... or another one
```

Put your own in `~/.config/tkrellm/plugins/`. Because plugin files are streamed to the agent,
a plugin installed on the display works for every machine you monitor. For richer examples
read the built-in plugins: `procs.tcl` (chart + rows), `fs.tcl` (background command),
`top.tcl` (clickable table), `cpu.tcl` (facts, custom canvas), `zfs.tcl` (everything).

```
register name ?-title t? ?-order n? ?-default 0|1|auto?          display: menu label, position, visibility
              ?-build cmd? ?-show cmd?                           display: create widgets / draw one result
              ?-facts cmd? ?-collect cmd? ?-every seconds?       agent: static facts / gather data
```

- `-collect dt` returns a dict (or `""` for "nothing new"). `dt` is the seconds since its
  previous call, `0` the first time. Send plain data only; the display does formatting and
  colors, so themes and fonts keep working.
- `-facts` returns a dict of static information, sent once per connection, and passed to
  `-build` as the second argument (the CPU panel gets the core count this way).
- `-default auto` shows the panel if the facts contain `available 1` (zfs uses this).
  The automatic choice is not written to the `show` setting, so it is decided again for
  every machine and after a reconnect; only a click in the panel menu is remembered.
- A collector whose result arrives later (a background command) calls `emit name dict`.
- The file is also sourced by a Tk-less tclsh, so **outside procs it must not call Tk
  commands**. The agent half must be ASCII-safe to stream (non-ASCII text is escaped for
  you, but write `\u2026`, not the character, in code).

On the agent (`::tkrellm`): `slurp file`, `pget plugin key default`, `async key {cmd} cb
?timeout?`, `asyncStale key secs`, `asyncCancel key`, `emit name dict`, `warn text`.
On the display: `newCanvas`, `settext`, `rows`, `newMeter`/`setMeter`, `chart::create`/
`push`/`configure`, `px`, `lineh`, `color`, `blend`, `heat`, `fmtBytes`, `fmtRate`, `niceMax`,
`pget`, `pset`. Always size things with `px` and `lineh`. A chart takes one number per series
per sample (`chart::push path {rx tx}`) and draws them as one stacked bar; options are `-title
-series -max -auto -floor -height -lines -maxfmt`.

**Slow commands.** The agent is single threaded, so a blocking `collect` would silence every
panel (it warns once if one blocks for more than 250 ms). `/proc` reads are fine; anything
else (`df`, `zpool`, sensors, network) goes through `async`. It runs one job per key. Every
job has its own timer, so a hidden panel's command is killed at the timeout too (default
60 s); hiding a panel cancels its jobs at once. A job runs in its own process group when
`setsid` exists, and its descendants are signalled too. Output is capped at 4 MB. A killed
command that will not die blocks a restart for that key, and all jobs are cleaned up when
the agent exits. Use `asyncStale` to show "stale" instead of old numbers.

**Migrating a 2.x plugin.** A 2.x `-sample` proc did both jobs. Split it:

1. the part that reads files or runs commands becomes `collect` and *returns a dict*;
2. the part that calls `chart::push`, `setMeter`, `rows`, `settext` becomes `show data`;
3. `build f` becomes `build f fa` (the second argument is the facts dict);
4. `-sample cmd` becomes `-collect cmd -show cmd`; `-default [detect]` becomes `-facts` plus
   `-default auto`.

A plugin that still uses `-sample` is rejected with an explanation on both sides.

## Protocol (for the curious)

One message per line, pure ASCII (so any locale works): a Tcl list with backslash, newline
and carriage return escaped and every non-ASCII character written as `\uXXXX`. Display to
agent: `plugin`, `config`, `hello`, `subscribe`, `interval`, `quit`. Agent to display:
`hello`, `data`, `beat`, `log`, each line starting with `@@tk3 ` so login banners and
shell noise are ignored (and shown in the status strip). Messages are never evaluated as
code; commands are matched against a fixed list. The details are at the top of
`lib/agent.tcl`.

## Trust

The display is fully trusted by the agent: it sends the code the agent runs, exactly like an
ssh login would. In the other direction the display treats the agent's data as plain data
(never evaluated, and plugin `show` procs read it with explicit `dict get`), but it is meant
for machines you administer. There is no network listener anywhere: the transport is a
local pipe or an ssh connection you start.

## Layout

```
tkrellm.tcl          display: window, menu, settings, themes, widgets, plugin registry
lib/agent.tcl        the agent (pure ASCII, streamed to the monitored machine)
lib/conn.tcl         starts the agent, speaks the protocol, reconnects
plugins/*.tcl        built-in panels (clock cpu mem net disk fs zfs top procs sys)
themes/builtin.tcl   built-in themes
examples/            hello.tcl (plugin tutorial), mytheme.tcl (documented theme)
icons/               the program icon (SVG, PNG, ICO), launcher entry, install.sh
tests/               run.sh runs everything (needs wish, tclsh, xvfb-run)
```

User files (all optional): `~/.config/tkrellm/{rc,plugins/,themes/}`.

The window icon is set automatically (a quill drawing the CPU history chart: Tcl/Tk's feather
plus green/amber/red stacked columns). To also get it in application menus and launchers run
`icons/install.sh`; see `icons/README.md`.

## Tests

`tests/run.sh` starts the display under a virtual X server against mock `ssh`, `df` and
`zpool` commands and checks: remote mode over a pipe that streams the agent through ssh's
stdin (also with a C-locale agent), login failures and recovery, a killed or frozen agent,
unicode and awkward strings on the wire, hidden and minimized panels not being collected,
the remote wall clock, multi-core bars from a fake `/proc/stat`, ZFS (including an
UNAVAIL pool) and filesystem panels, hung background commands, their timeouts, cancel on
panel hide and cleanup, switching machines, plugin reload, broken plugins, literal UTF-8
in plugin files under a C locale, settings-file compatibility (including files from older
versions), and an agent that must exit when its display is killed.
