#!/usr/bin/env wish
# tkrellm 3.0.1 - a GKrellM-style system monitor in Tcl/Tk (Linux), in two halves
#
# OVERVIEW
#   The program is split into a DISPLAY (this file, run with wish) and an AGENT
#   (lib/agent.tcl, run by a plain tclsh). The agent collects the data - it is the only
#   part that reads /proc, runs df and so on - and the display draws it. They are
#   connected by a pipe:
#
#       this machine       wish --- pipe --- tclsh
#       another machine    wish --- ssh  --- tclsh       (the ssh connection is the pipe)
#
#   so the display can run anywhere Tk runs (a laptop, another desktop) while it watches a
#   headless server. The display streams the agent's code and the plugin files into the
#   tclsh's stdin, so nothing has to be installed on the monitored machine except tclsh,
#   and both halves always match. One window watches one machine.
#
#   This file is the display. It provides:
#     - the window, the right-click menu and the connection status strip
#     - persistent settings (~/.config/tkrellm/rc) and color themes
#     - UI scaling (display DPI times the Scale setting) and fonts
#     - a small drawing toolkit (text, meters, history charts), built so that redrawing is
#       cheap: canvas items are created once and updated in place
#     - the plugin registry: every panel is a plugin that has a collecting half (runs in the
#       agent) and a drawing half (runs here)
#   The connection manager is lib/conn.tcl; the agent and its protocol are described at the
#   top of lib/agent.tcl.
#
# FILES
#   lib/agent.tcl       the agent (pure ASCII; streamed to the monitored machine)
#   lib/conn.tcl        starts the agent, speaks the protocol, reconnects
#   plugins/*.tcl       built-in panels: clock cpu mem net disk fs zfs top procs sys
#   themes/builtin.tcl  built-in color themes
#   icons/              the program icon (SVG, PNG, ICO), a launcher entry, an installer
#   examples/           a minimal plugin (hello.tcl) and a documented theme (mytheme.tcl)
#   ~/.config/tkrellm/  your settings (rc), plugins/ and themes/. A plugin or theme with the
#                       same name as a built-in one replaces it.
#
# USAGE
#   wish tkrellm.tcl [options]        (--help lists the options)
#   wish tkrellm.tcl --host user@server
#
# CODE MAP - search for the banner lines
#   small utilities, metrics (px, fonts), themes, retained-mode text, meter widget, chart
#   widget, plugin registry, settings, panels, connection events, window and menu, startup
package require Tk 8.6

# All state of the program lives in this namespace. Plugins use the commands
# defined below and do not touch these variables directly.
namespace eval tkrellm {
    # Program version (shown in the menu's About box).
    variable version 3.0.1
