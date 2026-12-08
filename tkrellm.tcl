#!/usr/bin/env wish
# tkrellm 3.0.1 - a GKrellM-style system monitor in Tcl/Tk (Linux), in two halves

package require Tk 8.6

namespace eval tkrellm {
    # Program version (shown in the menu's About box).
    variable version 3.0.1
