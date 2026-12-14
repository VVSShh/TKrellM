#!/usr/bin/env wish
# tkrellm 3.0 - a GKrellM-style system monitor in Tcl/Tk (Linux), in two halves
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
    variable version 3.0
    # Directory this file lives in (following a symlink); plugins/ and themes/ are
    # looked up next to it.
    variable script [file normalize [info script]]
    if {![catch {file readlink $script} t]} {
        set script [file normalize [file join [file dirname $script] $t]]
    }
    variable home [file dirname $script]

    # Factory settings.
    #   interval  update period in milliseconds
    #   width     panel width in design pixels (at Scale 1.0)
    #   scale     UI zoom factor; fontsize: base font size in points at scale 1.0
    #   x y       saved window position; empty means let the window manager choose
    #   histlen   number of samples kept per chart
    #   host      the machine to monitor: an ssh destination (user@host), or empty
    #             for this machine
    #   sshopts   extra options for ssh, as a list (for example {-p 2222})
    #   sshpersist 1: let ssh share one connection (ControlMaster) for reconnects
    #   tclsh     the tclsh command on the monitored machine; empty means "find it"
    #             locally and "tclsh" over ssh
    variable defaults
    array set defaults {interval 1000 width 190 scale 1.0 fontsize 8
                        theme Midnight x {} y {} histlen 1000
                        host {} sshopts {} tclsh {} sshpersist 0}
    # cfg holds the live settings: the defaults, overridden by the settings file and
    # then by the command line. col holds the colors of the active theme.
    variable cfg;   array set cfg [array get defaults]
    variable col;   array set col {}
    variable rgbCache; array set rgbCache {}
    # Valid ranges for numeric settings: {min max cast cli-flag}. Shared by loadConfig
    # and applyOverrides so file and command-line validation never drift apart.
    variable numSpec {
        interval {100 60000 int --interval}
        width    {120 3000  int --width}
        scale    {0.5 4     double --scale}
        fontsize {5   32    int --font}
        histlen  {10  20000 int --histlen}
    }
    # Registries.
    #   themes    theme name -> color dict
    #   reg       plugin name -> spec dict (title order build show facts collect every default)
    #   orderL    cached display order of the plugins
    #   show      plugin name -> 0 or 1; bound to the menu's check buttons
    #   showCfg   visibility read from the settings file before any plugin has
    #             registered (applied by register)
    #   pcfg      per-plugin settings, see pget and pset
    variable themes [dict create]
    # The original Midnight palette, kept even if a user theme replaces the name: it
    # supplies keys that any theme omits.
    variable midnightBase {}
    # The color keys the program and built-in plugins use.
    variable colKeys {bg panel border grid text dim accent ok warn crit user sys io rx tx
                      rd wr mem cache swap fs shadow}
    # Invalid colors already reported (so restyling does not repeat the same warning).
    variable themeWarned [dict create]
    variable reg    [dict create]      ;# plugin name -> spec dict
    variable orderL {}
    variable show;  array set show {}  ;# plugin name -> 0/1 (menu variables)
    variable showCfg [dict create]
    variable pcfg;  array set pcfg {}  ;# plugin name -> dict of settings
    # Runtime state.
    #   built        panels whose widgets exist (built lazily, when first shown)
    #   hist         chart history, kept outside the widgets so it survives a rebuild
    #   facts        plugin name -> static facts from the monitored machine (hello)
    #   lastData     plugin name -> latest data received, so a rebuilt panel can
    #                redraw at once
    #   ready        1 once the first hello has arrived; panels are built after that
    #   autoPending  plugins whose default visibility the monitored machine decides
    #   autoSet      visibility a -default auto plugin last got from the monitored
    #                machine, so a choice made by the user can be told apart from it
    #   pluginSrc    the plugin files in load order, as {label text}; they are
    #                streamed to the agent
    variable built; array set built {}
    variable hist;  array set hist {}
    variable facts [dict create]
    variable lastData; array set lastData {}
    variable ready 0
    variable autoPending {}
    variable autoSet; array set autoSet {}
    variable pluginSrc {}
    # Bookkeeping of the retained-mode helpers, keyed by canvas path and cleaned up
    # when the canvas is destroyed (see forget).
    #   tx      the text items          txtags  the tags used on each canvas
    #   mt      the meters              rowsN   how many rows the rows command drew
    variable tx;    array set tx {}
    variable txtags; array set txtags {}
    variable mt;    array set mt {}
    variable rowsN; array set rowsN {}
    # A plugin's show command that fails is reported once, not on every update.
    variable errSeen; array set errSeen {}
    # Scheduler and plumbing.
    #   saveId     pending debounced save     nosave  1 with --no-config
    #   cfgfile    settings file path         extraDirs / extraThemeDirs  --plugin-dir / --theme-dir
    #   pxf        real pixels per design pixel, see px
    #   rebuilding 1 while buildPanel replays lastData (prevents duplicating chart samples)
    variable saveId ""
    variable nosave 0
    variable cfgfile ""
    variable extraDirs {}
    variable extraThemeDirs {}
    variable pxf 1.0
    variable rebuilding 0
    # Last value returned by nowms, to keep it non-decreasing across clock steps.
    variable monoLast 0
    # Runtime diagnostics: the last warning shown in the status strip, its auto-hide
    # timer, and warnings that happened before the window existed.
    variable notice ""
    variable noticeId ""
    variable pendingNotices {}
    # Cached window title and status strip state to skip redundant Tk/X11 updates.
    variable lastTitle ""
    variable lastStatus {}
}

# ======================================================== small utilities

# Helpers used by the core and available to plugins.

# Report a problem: always to stderr (for the terminal, the tests and bgerror), and in
# the status strip once the window exists. Startup warnings are queued by note.
proc tkrellm::warn {msg} {
    puts stderr "tkrellm: $msg"
    catch { note $msg }
}

# note text ?seconds? - show a diagnostic in the status strip for a while. If the window
# does not exist yet, remember the last few and show them once it does.
proc tkrellm::note {text {seconds 15}} {
    variable notice; variable noticeId; variable pendingNotices
    set text [string trim $text]
    if {$text eq ""} return
    if {[string length $text] > 500} { set text "[string range $text 0 499]..." }
    if {![winfo exists .status]} {
        lappend pendingNotices $text
        if {[llength $pendingNotices] > 5} {
            set pendingNotices [lrange $pendingNotices end-4 end]
        }
        return
    }
    set notice $text
    after cancel $noticeId
    set noticeId [after [expr {$seconds * 1000}] tkrellm::clearNotice]
    if {[llength [info commands tkrellm::connChanged]]} { catch { connChanged } }
}

# Drop the transient diagnostic; the connection status (if any) stays.
proc tkrellm::clearNotice {} {
    variable notice; variable noticeId
    set notice ""
    set noticeId ""
    if {[llength [info commands tkrellm::connChanged]]} { catch { connChanged } }
}

# Show the warnings that arrived before the window (plugins are loaded before buildUI).
proc tkrellm::flushNotices {} {
    variable pendingNotices
    if {![llength $pendingNotices]} return
    set texts $pendingNotices
    set pendingNotices {}
    note [join $texts "\n"] 30
}

# Tk has no script-level bgerror by default: install one so an error in an event or
# plugin callback is reported in the window instead of disappearing. A bgerror defined
# by an embedding program or the test harness is left alone.
if {[llength [info commands bgerror]] == 0} {
    proc bgerror {msg} {
        tkrellm::warn "background error: $msg"
    }
}

# Milliseconds for timers, kept non-decreasing even if the system clock is stepped
# backwards. (Tcl 8.6 has no guaranteed monotonic clock; this is the useful part.)
proc tkrellm::nowms {} {
    variable monoLast
    set t [clock milliseconds]
    if {$t < $monoLast} { set t $monoLast } else { set monoLast $t }
    return $t
}

# Directory for user files: $XDG_CONFIG_HOME/tkrellm, or ~/.config/tkrellm.
proc tkrellm::configdir {} {
    if {[info exists ::env(XDG_CONFIG_HOME)] && $::env(XDG_CONFIG_HOME) ne ""} {
        set b $::env(XDG_CONFIG_HOME)
    } else {
        set b [file normalize ~/.config]
    }
    return [file join $b tkrellm]
}

# Return the whole content of a file as text (read as UTF-8), or an empty string if it
# cannot be read. Used for the plugin files and the agent; the display itself reads
# nothing else from disk, because the monitored machine's data comes from the agent.
proc tkrellm::readfile {path} {
    if {[catch {open $path r} fh]} { return "" }
    fconfigure $fh -encoding utf-8
    if {[catch {read $fh} data]} { set data "" }
    catch {close $fh}
    return $data
}

# Format a byte count with binary units: 1536 becomes 1.5K, 3435973836 becomes
# 3.2G. Values below 10 get one decimal place, larger ones none.
proc tkrellm::fmtBytes {b} {
    foreach u {B K M G T} {
        if {$b < 1024 || $u eq "T"} break
        set b [expr {$b / 1024.0}]
    }
    if {$u eq "B"} { return "[expr {int($b)}]B" }
    return [format [expr {$b < 10 ? "%.1f%s" : "%.0f%s"}] $b $u]
}
# fmtBytes plus /s, for transfer rates.
proc tkrellm::fmtRate {b} { return "[fmtBytes $b]/s" }

# Round a chart's largest value up to a tidy scale limit: 1, 2 or 5 times a
# power of ten, with 10% headroom, and never below floor. A tidy limit keeps the
# vertical scale from jittering as the data changes.
proc tkrellm::niceMax {v floor} {
    set v [expr {max($v * 1.1, double($floor), 1.0)}]
    set mag [expr {pow(10, floor(log10($v)))}]
    foreach m {1 2 5 10} {
        if {$m * $mag >= $v} { return [expr {$m * $mag}] }
    }
    return [expr {10.0 * $mag}]
}

# ============================================================== metrics

# px and lineh turn design-time sizes into real pixels, so the program looks the
# same on any display and at any Scale setting. Fonts are managed here too.

# Recompute pxf, the number of real pixels per design pixel: the Scale setting
# times the display's scaling, relative to 96 dpi (Tk reports 4/3 pixels per
# point there; on macOS the reference is 1.0). Call after the Scale changes.
proc tkrellm::updateMetrics {} {
    variable cfg; variable pxf
    set ref [expr {[tk windowingsystem] eq "aqua" ? 1.0 : 4.0 / 3}]
    set pxf [expr {$cfg(scale) * [tk scaling] / $ref}]
}
# px n - convert a size in design pixels (96 dpi, Scale 1.0) to real pixels. Use
# it for every hard-coded size in a plugin instead of raw pixel numbers.
proc tkrellm::px {n} {
    variable pxf
    return [expr {max(1, int($n * $pxf + 0.5))}]
}
# Height in pixels of one line of the small font. Build layouts that contain
# text from this, so they grow with the font size.
proc tkrellm::lineh {} { return [font metrics tkrellm.small -linespace] }

# Create or update the two named fonts. All canvas text uses these names, so
# changing them updates existing text items in place.
#   tkrellm.small  normal text
#   tkrellm.big    2.25 times larger, monospaced and bold, used by the clock
# Sizes are in points; Tk converts them to pixels with the display's scaling.
proc tkrellm::makeFonts {} {
    variable cfg
    set s [expr {$cfg(fontsize) * $cfg(scale)}]
    set specs [list \
        tkrellm.small [list -family [font actual TkDefaultFont -family] \
                            -size [expr {max(4, int($s + 0.5))}]] \
        tkrellm.big   [list -family [font actual TkFixedFont -family] \
                            -size [expr {max(8, int($s * 2.25 + 0.5))}] -weight bold]]
    foreach {name opts} $specs {
        if {$name in [font names]} { font configure $name {*}$opts } \
        else                       { font create $name {*}$opts }
    }
}

# =============================================================== themes

# A theme is a dict of color keys; examples/mytheme.tcl explains what each key
# is used for. The active theme lives in the col array. Plugins refer to colors
# by key and never by hex value, so every panel follows the theme.

# deftheme name colors - register (or replace) a theme. colors is a list of
# key/color pairs; lines that start with "# " are comments. Called from theme
# files.
proc tkrellm::deftheme {name colors} {
    variable themes; variable midnightBase
    regsub -all -line {^[ \t]*#(?:$|[ \t][^\n]*)$} $colors {} colors ;# "# comment" lines
    if {[llength $colors] % 2} {
        error "theme \"$name\": odd number of elements (a key without a color?)"
    }
    # The first definition of Midnight is the built-in master palette. Keep it even if a
    # user theme later defines a (possibly partial) theme with the same name.
    if {$name eq "Midnight" && $midnightBase eq ""} { set midnightBase $colors }
    dict set themes $name $colors
}

# Load the active theme into col. Midnight goes in first, so a theme that omits
# some keys still has a complete palette.
proc tkrellm::applyTheme {} {
    variable themes; variable cfg; variable col; variable colKeys
    variable midnightBase; variable themeWarned; variable rgbCache
    array unset rgbCache
    if {![dict exists $themes $cfg(theme)]} {
        warn "unknown theme '$cfg(theme)', using Midnight"
        set cfg(theme) Midnight
    }
    set base $midnightBase
    if {$base eq ""} { set base [dict get $themes Midnight] }
    array unset col
    array set col $base                             ;# base: fills missing keys
    array set col [dict get $themes $cfg(theme)]
    # A typo in a color name would otherwise fail much later, in an unrelated widget.
    # Fall back to the Midnight value and say so once.
    foreach k $colKeys {
        if {![info exists col($k)]} continue
        set v $col($k)
        set bad 0
        if {$v eq ""} {
            set bad [expr {$k ne "shadow"}]
        } else {
            set bad [expr {[catch {winfo rgb . $v}] ? 1 : 0}]
        }
        if {!$bad} continue
        set key "$cfg(theme)/$k/$v"
        if {![dict exists $themeWarned $key]} {
            dict set themeWarned $key 1
            warn "theme '$cfg(theme)': bad color for '$k' ([list $v]); using the default"
        }
        if {[dict exists $base $k]} {
            set col($k) [dict get $base $k]
        } else {
            unset -nocomplain col($k)
        }
    }
}

# color k - resolve a theme key (user, dim, crit, ...) to its color. Anything
# that is not a key (#ff8800, red) is returned unchanged, so plugins can pass
# either.
proc tkrellm::color {k} {
    variable col
    if {[info exists col($k)]} { return $col($k) }
    return $k
}

# rgb c - cached 16-bit {r g b} tuple for a theme key or Tk color. Cleared on applyTheme.
proc tkrellm::rgb {c} {
    variable rgbCache
    if {[info exists rgbCache($c)]} { return $rgbCache($c) }
    set val [winfo rgb . [color $c]]
    if {[array size rgbCache] >= 256} { array unset rgbCache }
    set rgbCache($c) $val
    return $val
}

# blend c1 c2 t - the color a fraction t (0..1) of the way from c1 to c2. Takes
# theme keys or literal colors. winfo rgb returns 16-bit channels; dividing by
# 257 gives 8-bit ones.
proc tkrellm::blend {c1 c2 t} {
    set t [expr {min(1.0, max(0.0, $t))}]
    lassign [rgb $c1] r1 g1 b1
    lassign [rgb $c2] r2 g2 b2
    return [format #%02x%02x%02x \
        [expr {int(($r1 + ($r2 - $r1) * $t) / 257)}] \
        [expr {int(($g1 + ($g2 - $g1) * $t) / 257)}] \
        [expr {int(($b1 + ($b2 - $b1) * $t) / 257)}]]
}

# heat pct - map a percentage (0..100) onto the theme's ok, warn, crit gradient.
# Used for per-core bars, per-process CPU and temperature.
proc tkrellm::heat {pct} {
    if {$pct < 50} { return [blend ok warn [expr {$pct / 50.0}]] }
    return [blend warn crit [expr {($pct - 50) / 50.0}]]
}

# ================================================== retained-mode text

# Deleting and recreating canvas text every tick is expensive. These helpers
# create each text once, remember what it shows, and call Tk only when something
# changed. Two canvas items carry each text: a shadow (tag s_<tag>) and the
# visible text (m_<tag>). Positions are stored relative to the canvas and
# recomputed when it is resized.

# settext canvas tag text ?-halign left|center|right? ?-x px? ?-y px|mid?
#         ?-anchor a? ?-font f? ?-color key?
#
# Show text on a canvas and keep it up to date cheaply.
#   tag      names this text on the canvas ("title", "val3", ...)
#   -halign  the edge that -x is measured from: left, center (offset from the
#            middle) or right
#   -x       horizontal offset in pixels (default 4 design pixels; 0 if centered)
#   -y       pixels from the top; negative counts from the bottom; "mid" centers
#   -anchor  which point of the text sits at the position (default fits -halign)
#   -font    a font name (default tkrellm.small)
#   -color   a theme key or a literal color (default text)
# The first call for a tag creates the text. Later calls can only change the text
# and the color, and do nothing at all if neither changed.
proc tkrellm::settext {c tag text args} {
    variable tx; variable txtags; variable col
    # Key into the tx array: one entry per text item.
    set k $c,$tag
    # Already created: update only what changed.
    if {[info exists tx($k)]} {
        set st $tx($k)
        set oldText [dict get $st text]
        set oldClr  [dict get $st color]
        set clr [expr {[llength $args] && [dict exists $args -color]
                       ? [dict get $args -color] : $oldClr}]
        if {$text eq $oldText && $clr eq $oldClr} return
        if {$text ne $oldText} {
            if {$col(shadow) ne ""} { $c itemconfigure s_$tag -text $text }
            if {$clr ne $oldClr} {
                $c itemconfigure m_$tag -text $text -fill [color $clr]
            } else {
                $c itemconfigure m_$tag -text $text
            }
            dict set tx($k) text $text
            dict set tx($k) color $clr
        } else {
            $c itemconfigure m_$tag -fill [color $clr]
            dict set tx($k) color $clr
        }
        return
    }
    # First use: create the items. The options are read from this call only.
    set o [dict merge [dict create -halign left -y mid -anchor "" \
                        -font tkrellm.small -color text] $args]
    set ha [dict get $o -halign]
    set x [expr {[dict exists $o -x] ? [dict get $o -x] : ($ha eq "center" ? 0 : [px 4])}]
    set anchor [dict get $o -anchor]
    if {$anchor eq ""} { set anchor [dict get {left w center center right e} $ha] }
    set font [dict get $o -font]
    set clr  [dict get $o -color]
    # The shadow is a copy of the text one pixel down and to the right, created first
    # so the visible text covers it. A theme with an empty shadow has none.
    if {$col(shadow) ne ""} {
        $c create text 0 0 -text $text -anchor $anchor -font $font \
            -fill $col(shadow) -tags [list s_$tag]
    }
    $c create text 0 0 -text $text -anchor $anchor -font $font \
        -fill [color $clr] -tags [list m_$tag]
    set tx($k) [dict create text $text color $clr halign $ha x $x y [dict get $o -y]]
    lappend txtags($c) $tag
    place $c $tag
}

# Move the two items of a text to where its stored alignment and offsets put
# them for the canvas's current size.
proc tkrellm::place {c tag} {
    variable tx
    set st $tx($c,$tag)
    set w [winfo width $c]
    set h [winfo height $c]
    switch -- [dict get $st halign] {
        left   { set x [dict get $st x] }
        center { set x [expr {$w / 2 + [dict get $st x]}] }
        right  { set x [expr {$w - [dict get $st x]}] }
    }
    set y [dict get $st y]
    if {$y eq "mid"} { set y [expr {$h / 2}] } elseif {$y < 0} { set y [expr {$h + $y}] }
    $c coords m_$tag $x $y
    $c coords s_$tag [expr {$x + 1}] [expr {$y + 1}]
}

# Re-place every text of a canvas. Bound to the canvas <Configure> event, i.e.
# runs when it is resized.
proc tkrellm::replaceAll {c} {
    variable txtags
    if {![info exists txtags($c)]} return
    foreach t $txtags($c) { place $c $t }
}

# Bring all texts of a canvas above its other items (such as the meter's LED
# stripes).
proc tkrellm::raiseText {c} {
    variable txtags
    if {![info exists txtags($c)]} return
    foreach t $txtags($c) { $c raise s_$t; $c raise m_$t }
}

# Remove a text and forget its state (a chart uses this when it has fewer labels
# than before).
proc tkrellm::deltext {c tag} {
    variable tx; variable txtags
    if {![info exists tx($c,$tag)]} return
    $c delete s_$tag m_$tag
    unset tx($c,$tag)
    if {[info exists txtags($c)]} {
        set i [lsearch -exact $txtags($c) $tag]
        if {$i >= 0} { set txtags($c) [lreplace $txtags($c) $i $i] }
    }
}

# Drop all bookkeeping for a canvas that was destroyed. Chart history is kept on
# purpose (see tkrellm::hist) so charts survive a rebuild.
proc tkrellm::forget {c} {
    variable tx; variable txtags; variable mt; variable rowsN
    array unset tx $c,*
    array unset mt $c,*
    unset -nocomplain txtags($c) rowsN($c)
    chart::forget $c
}

# newCanvas path height ?-bg key? ?-pack options?
#
# Create a themed canvas, pack it into its panel, and hook up resize handling and
# cleanup. The width comes from the Width setting; pass the height in real pixels
# (built from px or lineh). -bg is a theme key (default panel); -pack gives the
# pack options (default -fill x). Returns path.
proc tkrellm::newCanvas {path height args} {
    variable cfg
    set o [dict merge [dict create -bg panel -pack {-fill x} -wpad 0] $args]
    set w [expr {max(20, [px $cfg(width)] - [dict get $o -wpad])}]
    canvas $path -width $w -height $height -bg [color [dict get $o -bg]] \
        -highlightthickness 0 -bd 0
    pack $path {*}[dict get $o -pack]
    bind $path <Configure> {+tkrellm::replaceAll %W}
    bind $path <Destroy>   {+tkrellm::forget %W}
    return $path
}

# rows canvas list
#
# Show label/value lines, one per list element: {label value ?color?}. The label
# is on the left, the value right-aligned, and the canvas is resized to fit the
# number of rows. Used by the system and process panels.
proc tkrellm::rows {c list} {
    variable rowsN
    # Row height: one text line plus a little spacing.
    set rh [expr {[lineh] + [px 3]}]
    set n  [llength $list]
    set hgt [expr {$n * $rh + [px 6]}]
    if {[$c cget -height] != $hgt} { $c configure -height $hgt }
    set i 0
    foreach r $list {
        lassign $r label value clr
        if {$clr eq ""} { set clr text }
        set y [expr {[px 3] + $i * $rh + $rh / 2}]
        settext $c lab$i $label -x [px 5] -y $y -color dim
        settext $c val$i $value -halign right -x [px 5] -y $y -color $clr
        incr i
    }
    # Remove rows left over from a longer previous list.
    set old [expr {[info exists rowsN($c)] ? $rowsN($c) : 0}]
    for {set j $n} {$j < $old} {incr j} { deltext $c lab$j; deltext $c val$j }
    set rowsN($c) $n
}

# ======================================================= meter widget

# A meter is a horizontal bar made of up to four colored segments with a text
# label on top, like the memory and filesystem bars. All items are created once;
# setMeter only moves and recolors them.

# newMeter path - create a meter canvas one text line high. Four hidden
# rectangles are created for the segments, so later updates never create items.
proc tkrellm::newMeter {path} {
    variable mt
    set h [expr {max([px 16], [lineh] + [px 6])}]
    set p2 [px 2]
    set c [newCanvas $path $h -bg bg -wpad [expr {2 * $p2}] -pack [list -fill x -padx $p2 -pady 1]]
    set mt($c,segs) {}
    set mt($c,dirty) 1
    set mt($c,w) 0
    set mt($c,h) 0
    for {set i 0} {$i < 4} {incr i} {
        set mt($c,seg$i) [$c create rectangle 0 0 0 0 -outline "" -state hidden]
        set mt($c,fill$i) ""
        set mt($c,vis$i) 0
    }
    settext $c t "" -x [px 4] -y mid -anchor w -color text
    bind $c <Configure> {+tkrellm::drawMeter %W}
    bind $c <Map>       {+tkrellm::drawMeter %W}
    return $c
}

# setMeter canvas segs text
#
# segs is a list of {fraction color} pairs drawn left to right; a fraction is a
# part of the full width (0..1). text is the label.
proc tkrellm::setMeter {c segs text} {
    variable mt
    settext $c t $text
    if {$segs ne $mt($c,segs)} {
        set mt($c,segs) $segs
        set mt($c,dirty) 1
        drawMeter $c
    }
}

# Position the segments for the current width and draw the LED stripes. Skipped
# while the canvas is not on screen (hidden panel); it is redrawn when it becomes
# visible (<Map>) or is resized (<Configure>).
proc tkrellm::drawMeter {c} {
    variable mt
    if {![info exists mt($c,segs)] || ![winfo exists $c] || ![winfo viewable $c]} return
    set w [winfo width $c]
    set h [winfo height $c]
    if {$w < 20} return
    set resized [expr {$mt($c,w) != $w || $mt($c,h) != $h}]
    if {!$resized && !$mt($c,dirty)} return
    # Only when the size changed: rebuild the vertical stripes that give the bar its
    # segmented look.
    if {$resized} {
        set mt($c,w) $w
        set mt($c,h) $h
        $c delete led                                   ;# LED-style segmentation
        set step [expr {max(2, [px 4])}]
        for {set x $step} {$x < $w} {incr x $step} {
            $c create line $x 0 $x $h -fill [color bg] -tags led
        }
        raiseText $c
    }
    # Lay the segments end to end; unused segment rectangles stay hidden.
    set x 0.0
    set i 0
    foreach s $mt($c,segs) {
        if {$i > 3} break
        lassign $s frac clr
        set x2 [expr {$x + $w * $frac}]
        set item $mt($c,seg$i)
        if {$x2 > $x} {
            $c coords $item $x 1 $x2 [expr {$h - 1}]
            if {$mt($c,fill$i) ne $clr} {
                $c itemconfigure $item -fill [color $clr]
                set mt($c,fill$i) $clr
            }
            if {!$mt($c,vis$i)} {
                $c itemconfigure $item -state normal
                set mt($c,vis$i) 1
            }
        } elseif {$mt($c,vis$i)} {
            $c itemconfigure $item -state hidden
            set mt($c,vis$i) 0
        }
        set x $x2
        incr i
    }
    for {} {$i < 4} {incr i} {
        if {$mt($c,vis$i)} {
            $c itemconfigure $mt($c,seg$i) -state hidden
            set mt($c,vis$i) 0
        }
    }
    set mt($c,dirty) 0
}

# ======================================================== chart widget

# A history chart in the style of a classic system monitor. Every sample is a bar one pixel
# wide (one design pixel, scaled with px); the newest is at the right edge and older bars
# scroll left, one pixel per sample. A bar is stacked from the series' colors, the first series
# at the bottom, and its height is the total: CPU is user + system + iowait, network is receive
# + transmit, disk is read + write.
#
# The chart is a photo image inside a canvas. Drawing a new sample copies the image one column
# to the left and paints only the new column: a fast block copy plus one column of pixels,
# instead of rebuilding every shape of the chart. The whole image is repainted only when it has
# to be: the first time, after a resize, when an automatic scale changes, or when samples were
# skipped because the chart was hidden. The history is stored in tkrellm::hist, keyed by canvas path, outside the widget, so it
# survives a rebuild.

namespace eval tkrellm::chart {
    # State of all charts, keyed by canvas path:
    #   opts     the options given to create        colors  the series colors (hex)
    #   img      the photo image                    bg, grid  background and grid colors
    #   w h      size the image was painted for     bgcol   one column of background pixels
    #   count    samples pushed so far              shown   the count the image shows
    #   curmax   the scale the image was painted with
    #   labels foot nlab   the overlay texts
    variable ch; array set ch {}
    variable counter 0
}

# The color a series is drawn with: its theme color, mixed a little (20%) with the panel color.
# Bars are solid pixels, and the overlay texts (title, rates, totals) are drawn on top of them,
# so full-strength colors would make the text hard to read.
proc tkrellm::chart::barColor {key} {
    if {[catch {tkrellm::blend $key panel 0.2} c]} {
        error "chart: unknown color \"$key\" in -series (use a theme color key such as rx or ok, or a Tk color)"
    }
    return [string tolower $c]
}

# chart::create path ?-title t? ?-series {colorkey ...}? ?-max N | -auto 1 -floor N?
#               ?-height px? ?-lines N? ?-maxfmt cmd?
#
# Create a history chart and return its path.
#   -title    small text at the top left
#   -series   one theme color key per data series, bottom segment first; {rx tx} makes bars
#             with a receive part below a transmit part
#   -max      the value that fills the whole height (default 100)
#   -auto     1: scale to the data instead (the largest bar in view, rounded up to a tidy
#             number, never below -floor)
#   -height   height in design pixels
#   -lines    how many text lines the overlay needs; the chart is made at least that tall
#   -maxfmt   command prefix that turns the scale maximum into text, shown at the bottom
#             right (only with -auto), e.g. ::tkrellm::fmtRate
# The option -stacked of earlier versions is still accepted and ignored: bars are always stacked.
# Sum of numeric values in one sample row, cached per sample for fast -auto scaling.
proc tkrellm::chart::rowTotal {row} {
    set v 0.0
    foreach x $row {
        if {[string is double -strict $x]} { set v [expr {$v + $x}] }
    }
    return $v
}

proc tkrellm::chart::create {c args} {
    variable ch; variable counter
    set o [dict merge [dict create -title "" -series {user} -stacked 1 -auto 0 \
        -floor 100 -max 100 -height 56 -lines 2 -maxfmt ""] $args]
    set h [expr {max([tkrellm::px [dict get $o -height]],
                     [dict get $o -lines] * [tkrellm::lineh] + [tkrellm::px 10])}]
    # Resolve the colors first, so that a bad -series entry is reported here and leaves no
    # half-built canvas behind.
    set colors [lmap k [dict get $o -series] { barColor $k }]
    tkrellm::newCanvas $c $h
    set ch($c,opts) $o
    set ch($c,auto)   [dict get $o -auto]
    set ch($c,title)  [dict get $o -title]
    set ch($c,max)    [dict get $o -max]
    set ch($c,floor)  [dict get $o -floor]
    set ch($c,maxfmt) [dict get $o -maxfmt]
    set ch($c,step)   [tkrellm::px 1]
    set ch($c,p3)     [tkrellm::px 3]
    set ch($c,p4)     [tkrellm::px 4]
    set ch($c,lh)     [tkrellm::lineh]
    set ch($c,colors) $colors
    set ch($c,bg) [tkrellm::color panel]
    set ch($c,grid) [tkrellm::color grid]
    set ch($c,labels) {}
    set ch($c,nlab) 0
    set ch($c,foot) ""
    set ch($c,w) 0
    set ch($c,h) 0
    set ch($c,bgcol) {}
    set ch($c,curmax) 0
    if {![info exists ::tkrellm::hist($c)]} { set ::tkrellm::hist($c) {} }
    set ch($c,tots) [expr {$ch($c,auto) ? [lmap r $::tkrellm::hist($c) { rowTotal $r }] : {}}]
    set ch($c,count) [llength $::tkrellm::hist($c)]
    set ch($c,shown) -1                         ;# nothing painted yet: the first draw is a full one
    set ch($c,img) tkrellm.chart[incr counter]
    image create photo $ch($c,img) -width 1 -height 1
    $c create image 0 0 -anchor nw -image $ch($c,img) -tags chartimg
    bind $c <Configure> {+tkrellm::chart::draw %W}
    bind $c <Map>       {+tkrellm::chart::draw %W}
    return $c
}

# chart::configure path ?-labels list? ?-foot text?
#
# Set the overlay texts used by the next redraw. labels is a list of {text color}, shown at the
# top right, one per line; foot is shown at the bottom left.
proc tkrellm::chart::configure {c args} {
    variable ch
    foreach {k v} $args {
        switch -- $k {
            -labels { set ch($c,labels) $v }
            -foot   { set ch($c,foot) $v }
            default { error "chart::configure: unknown option $k" }
        }
    }
}

# chart::push path values - append one sample (one number per series), trim the history to
# histlen samples, and redraw. During a panel rebuild (replaying lastData), skip appending
# so existing history is not duplicated.
proc tkrellm::chart::push {c values} {
    variable ch
    if {!$::tkrellm::rebuilding} {
        lappend ::tkrellm::hist($c) $values
        set max $::tkrellm::cfg(histlen)
        set trim [expr {[llength $::tkrellm::hist($c)] > $max}]
        if {$trim} {
            set ::tkrellm::hist($c) [lrange $::tkrellm::hist($c) end-[expr {$max - 1}] end]
        }
        if {[info exists ch($c,auto)] && $ch($c,auto)} {
            lappend ch($c,tots) [rowTotal $values]
            if {$trim} { set ch($c,tots) [lrange $ch($c,tots) end-[expr {$max - 1}] end] }
        }
        if {[info exists ch($c,count)]} { incr ch($c,count) }
    }
    draw $c
}

# Drop the chart state of a destroyed canvas, and its image; the history is kept.
proc tkrellm::chart::forget {c} {
    variable ch
    if {[info exists ch($c,img)]} { catch { image delete $ch($c,img) } }
    array unset ch $c,*
}

# chart::redraw path - repaint the whole chart from its history (the next draw is a full one).
proc tkrellm::chart::redraw {c} {
    variable ch
    if {![info exists ch($c,shown)]} return
    set ch($c,shown) -1
    draw $c
}

# One column of background pixels: the panel color with the three horizontal grid lines. The
# image is tiled with it, so the grid shows wherever there is no bar.
proc tkrellm::chart::bgColumn {c h} {
    variable ch
    set col [lrepeat $h [list $ch($c,bg)]]
    for {set k 1} {$k < 4} {incr k} {
        set y [expr {$h * $k / 4}]
        for {set r 0} {$r < [tkrellm::px 1] && $y + $r < $h} {incr r} {
            lset col [expr {$y + $r}] [list $ch($c,grid)]
        }
    }
    return $col
}

# The pixels of one bar, top row first, each row a one-pixel list ready for the image's put
# command. The series are stacked bottom to top; every segment is as tall as its share of the
# scale (rounded, so the total is right), and a value that is not zero is never invisible: it
# gets at least one pixel.
proc tkrellm::chart::barData {values colors h max} {
    if {![string is double -strict $max] || $max <= 0} { set max 1 }
    set cum 0.0
    set prev 0
    set segs {}
    set first ""
    foreach v $values color $colors {
        if {$color eq ""} break
        if {$v eq "" || ![string is double -strict $v]} { set v 0 }
        if {$first eq "" && $v > 0} { set first $color }
        set cum [expr {$cum + $v}]
        set px [expr {min($h, int($cum / $max * $h + 0.5))}]
        if {$px > $prev} {
            lappend segs [list [expr {$px - $prev}] $color]
            set prev $px
        }
    }
    if {$prev == 0 && $first ne ""} { lappend segs [list 1 $first] }
    set out {}
    foreach s [lreverse $segs] {
        lassign $s n color
        lappend out {*}[lrepeat $n [list $color]]
    }
    return $out
}

# Paint one bar into the image at column x (step pixels wide).
proc tkrellm::chart::paintBar {c values x h step max} {
    variable ch
    set bar [barData $values $ch($c,colors) $h $max]
    set bh [llength $bar]
    if {$bh} { $ch($c,img) put $bar -to $x [expr {$h - $bh}] [expr {$x + $step}] $h }
}

# Redraw a chart from its history. Skipped while the canvas is not visible; the <Map> binding
# redraws it when it appears. Normally a draw is incremental (shift one column, paint the new
# one); it is a full repaint when the size or the scale changed or samples were missed.
proc tkrellm::chart::draw {c} {
    variable ch
    if {![info exists ch($c,opts)] || ![winfo exists $c] || ![winfo viewable $c]} return
    set w [winfo width $c]
    set h [winfo height $c]
    if {$w < 20 || $h < 8} return
    set img  $ch($c,img)
    set step $ch($c,step)

    # The samples that fit: one bar per step pixels, the newest at the right edge.
    set n [expr {$w / $step}]
    set hlen [llength $::tkrellm::hist($c)]
    set len [expr {$hlen > $n ? $n : $hlen}]

    # Vertical scale: fixed (-max), or with -auto the largest bar in view rounded up to a
    # tidy number. Cached row totals let tcl::mathfunc::max scan visible samples in C.
    set max $ch($c,max)
    if {$ch($c,auto)} {
        if {[llength $ch($c,tots)] != $hlen} {
            set ch($c,tots) [lmap r $::tkrellm::hist($c) { rowTotal $r }]
        }
        if {$len > 0} {
            if {$hlen > $n} {
                set mx [::tcl::mathfunc::max 0.0 {*}[lrange $ch($c,tots) end-[expr {$n - 1}] end]]
            } else {
                set mx [::tcl::mathfunc::max 0.0 {*}$ch($c,tots)]
            }
        } else {
            set mx 0.0
        }
        set max [tkrellm::niceMax $mx $ch($c,floor)]
    }
    if {![string is double -strict $max] || $max <= 0} { set max 1 }

    set resized [expr {$w != $ch($c,w) || $h != $ch($c,h)}]
    if {$resized} {
        $img configure -width $w -height $h
        set ch($c,w) $w
        set ch($c,h) $h
        set ch($c,bgcol) [bgColumn $c $h]
    }
    set prevMax $ch($c,curmax)
    if {$resized || $max != $prevMax || $ch($c,count) - $ch($c,shown) != 1 || $len < 1} {
        # Full repaint: background, then every visible bar.
        $img put $ch($c,bgcol) -to 0 0 $w $h
        set data [expr {$hlen > $n ? [lrange $::tkrellm::hist($c) end-[expr {$n - 1}] end]
                                   : $::tkrellm::hist($c)}]
        set x [expr {$w - $len * $step}]
        foreach row $data {
            paintBar $c $row $x $h $step $max
            incr x $step
        }
    } else {
        # Incremental: everything moves one bar to the left, and the new bar is painted over a
        # fresh background column.
        set x [expr {$w - $step}]
        $img copy $img -from $step 0 $w $h -to 0 0
        $img put $ch($c,bgcol) -to $x 0 $w $h
        paintBar $c [lindex $::tkrellm::hist($c) end] $x $h $step $max
    }
    set ch($c,shown) $ch($c,count)
    set ch($c,curmax) $max

    # Text overlays (only touched when they change).
    set p4 $ch($c,p4)
    set p3 $ch($c,p3)
    set lh $ch($c,lh)
    if {![info exists ::tkrellm::tx($c,title)]} {
        tkrellm::settext $c title $ch($c,title) -anchor nw -x $p4 -y $p3 -color dim
    }
    set i 0
    foreach l $ch($c,labels) {
        lassign $l txt clr
        tkrellm::settext $c lab$i $txt -halign right -x $p4 -y [expr {$p3 + $i * $lh}] \
            -anchor ne -color $clr
        incr i
    }
    for {set j $i} {$j < $ch($c,nlab)} {incr j} { tkrellm::deltext $c lab$j }
    set ch($c,nlab) $i
    if {$ch($c,foot) ne ""} {
        tkrellm::settext $c foot $ch($c,foot) -x $p4 -y -$p3 -anchor sw -color dim
    } else {
        tkrellm::deltext $c foot
    }
    set fmt $ch($c,maxfmt)
    if {$ch($c,auto) && $fmt ne ""} {
        if {$max != $prevMax || ![info exists ::tkrellm::tx($c,max)]} {
            tkrellm::settext $c max [{*}$fmt $max] -halign right -x $p4 -y -$p3 -anchor se \
                -color dim
        }
    } else {
        tkrellm::deltext $c max
    }
}

# ====================================================== plugin registry

# Every panel is a plugin. A plugin file is read by BOTH halves of the program: the
# display (which uses -build and -show to draw the panel) and the agent on the monitored
# machine (which uses -facts and -collect to gather the data). The file calls register at
# its end, and each half takes the options that concern it.

# register name ?-title t? ?-order n? ?-build cmd? ?-show cmd? ?-facts cmd?
#               ?-collect cmd? ?-every seconds? ?-default 0|1|auto?
#
# Make a plugin known; called at the end of a plugin file, which both the display and
# the agent read.
#
# Used on the display:
#   name      a-z, 0-9 and _. Also the key for saved settings and the panel's frame
#             name (.f_<name>).
#   -title    label in the menu (default: the name, capitalized)
#   -order    position in the window, lowest first (default 100; the built-in
#             panels use 10 to 70)
#   -build    required. Command prefix called with the panel's frame path and the
#             plugin's facts (a dict) to create the widgets. It can run again after a
#             theme, scale or font change.
#   -show     command prefix called with each collect result (a dict) to update the
#             widgets
#   -default  1 (default): shown the first time; 0: hidden until the user enables it;
#             auto: shown if the monitored machine reports available 1 in its facts
# Used by the agent on the monitored machine:
#   -facts    command that returns a dict of static facts, asked once per connection
#   -collect  command called on every tick (with the seconds since its previous call)
#             that returns a dict of data, or an empty string for "nothing new". A
#             collector that finishes later calls tkrellm::emit instead.
#   -every    call -collect at most this often, in seconds (default 0: every tick)
# Registering a name that already exists replaces that plugin.
proc tkrellm::register {name args} {
    variable reg; variable show; variable showCfg; variable orderL; variable autoPending
    if {![regexp {^[a-z][a-z0-9_]*$} $name]} {
        error "bad plugin name \"$name\" (use a-z, 0-9, _)"
    }
    if {[llength $args] % 2} { error "register $name: option without value" }
    set s [dict create title [string totitle $name] order 100 build "" show "" \
                       facts "" collect "" every 0 default 1]
    foreach {k v} $args {
        switch -- $k {
            -title   { dict set s title $v }
            -order   {
                if {![string is integer -strict $v]} {
                    error "register $name: -order must be an integer"
                }
                dict set s order $v
            }
            -build   { dict set s build $v }
            -show    { dict set s show $v }
            -facts   { dict set s facts $v }
            -collect { dict set s collect $v }
            -every   {
                if {![string is double -strict $v] || $v < 0} {
                    error "register $name: -every must be a non-negative number"
                }
                dict set s every $v
            }
            -default {
                if {$v ne "auto" && ![string is boolean -strict $v]} {
                    error "register $name: -default must be 0, 1 or auto"
                }
                dict set s default [expr {$v eq "auto" ? "auto" : ($v ? 1 : 0)}]
            }
            -sample  {
                error "plugin $name uses -sample, which was removed in tkrellm 3.0: split it\
                       into -collect (runs on the monitored machine) and -show (draws); see\
                       the README"
            }
            default  { error "register $name: unknown option $k" }
        }
    }
    if {[dict get $s build] eq ""} { error "register $name: -build is required" }
    dict set reg $name $s
    # Invalidate the cached panel order.
    set orderL {}
    # Initial visibility: the settings file wins, otherwise the plugin's -default. With
    # -default auto the monitored machine decides, once it has said hello.
    set idx [lsearch -exact $autoPending $name]
    if {[info exists show($name)]} {
        if {[dict get $s default] ne "auto" && $idx >= 0} {
            set autoPending [lreplace $autoPending $idx $idx]
        }
    } else {
        if {[dict exists $showCfg $name]} {
            set show($name) [dict get $showCfg $name]
        } elseif {[dict get $s default] eq "auto"} {
            set show($name) 0
            lappend autoPending $name
        } else {
            set show($name) [dict get $s default]
        }
    }
}

# Compare two {order name} entries for panelOrder.
proc tkrellm::panelCompare {a b} {
    set oa [lindex $a 0]
    set ob [lindex $b 0]
    if {$oa < $ob} { return -1 }
    if {$oa > $ob} { return 1 }
    return [string compare [lindex $a 1] [lindex $b 1]]
}

# Names of the registered plugins in display order: by -order, then by name. The
# result is cached until the next registration. One comparator is used instead of two
# sorts because lsort is not stable (and has no -stable in Tcl 8.6).
proc tkrellm::panelOrder {} {
    variable reg; variable orderL
    if {[llength $orderL]} { return $orderL }
    set l {}
    dict for {n s} $reg { lappend l [list [dict get $s order] $n] }
    set l [lsort -command tkrellm::panelCompare $l]
    set orderL [lmap x $l { lindex $x 1 }]
    return $orderL
}

# Source every *.tcl file in dir (plugins and themes use the same loader). A file
# that fails is reported and skipped; it cannot stop the others.
proc tkrellm::loadDir {dir} {
    foreach f [lsort [glob -nocomplain -directory $dir *.tcl]] {
        # Always UTF-8: otherwise the display (system encoding) and the agent (the
        # UTF-8 text sent over the wire) could read non-ASCII differently in a C locale.
        if {[catch {source -encoding utf-8 $f} err]} { warn "$f: $err" }
    }
}
# Themes: the built-in ones, then the user's, then any --theme-dir. A later
# definition of the same name wins.
proc tkrellm::loadThemes {} {
    variable home; variable extraThemeDirs
    loadDir [file join $home themes]
    loadDir [file join [configdir] themes]
    foreach d $extraThemeDirs { loadDir $d }
}
# Plugins: the built-in ones, then the user's, then any --plugin-dir. A later plugin with
# the same name replaces the earlier one. Every file is sourced here (for the display half)
# and its text is kept in pluginSrc, in the same order, to be streamed to the agent (for
# the collecting half).
proc tkrellm::loadPlugins {} {
    variable home; variable extraDirs; variable pluginSrc
    foreach dir [list [file join $home plugins] [file join [configdir] plugins] {*}$extraDirs] {
        foreach f [lsort [glob -nocomplain -directory $dir *.tcl]] {
            set text [readfile $f]
            if {![file readable $f]} {
                warn "plugin $f: cannot be read"
                set text ""
            }
            lappend pluginSrc [list $f $text]
            # Same UTF-8 decoding as the agent gets, and info script / error lines
            # still point at the real file.
            if {[catch {source -encoding utf-8 $f} err]} { warn "$f: $err" }
        }
    }
}

# pget plugin key default - read a saved per-plugin setting, or default if it is
# not set. Settings live in the rc file under "plugins" and are edited by hand.
proc tkrellm::pget {plugin key default} {
    variable pcfg
    if {[info exists pcfg($plugin)] && [dict exists $pcfg($plugin) $key]} {
        return [dict get $pcfg($plugin) $key]
    }
    return $default
}
# pset plugin key value - store a per-plugin setting; it is written to the rc file shortly
# afterwards and sent to the agent, whose collectors read the same settings with pget.
proc tkrellm::pset {plugin key value} {
    variable pcfg
    dict set pcfg($plugin) $key $value
    saveSoon
    conn::sendConfig
}

# ============================================================ settings

# Settings are stored as a Tcl list of key/value pairs in ~/.config/tkrellm/rc.
# Reading is forgiving (unknown keys and bad values are ignored); writing is
# atomic.

# True if v is a number between lo and hi, inclusive.
proc tkrellm::isnum {v lo hi} {
    return [expr {[string is double -strict $v] && $v >= $lo && $v <= $hi}]
}

# Read the settings file into cfg, showCfg and pcfg. Every value is validated and
# anything invalid keeps its default. This runs before the plugins register, so
# saved visibility is first kept in showCfg and applied by register.
proc tkrellm::loadConfig {file} {
    variable cfg; variable showCfg; variable pcfg; variable numSpec
    if {![file readable $file]} return
    if {[catch {
        set fh [open $file r]
        fconfigure $fh -encoding utf-8
        set d [read $fh]
        close $fh
        # Drop comment lines, then check that what is left is a valid key/value list
        # (dict size raises an error if it is not).
        regsub -all -line {^\s*#.*$} $d {} d
        dict size $d
    } err]} {
        warn "ignoring unreadable settings file $file ($err)"
        return
    }
    dict for {k v} $d {
        if {[dict exists $numSpec $k]} {
            lassign [dict get $numSpec $k] lo hi cast
            if {[isnum $v $lo $hi]} {
                set cfg($k) [expr {$cast eq "double" ? double($v) : int($v)}]
            } else {
                warn "settings: ignoring $k '$v' ($lo..$hi)"
            }
            continue
        }
        switch -- $k {
            theme     { set cfg(theme) $v }
            host      { if {$v eq "" || [regexp {^[^\s-]\S*$} $v]} { set cfg(host) $v } \
                        else { warn "settings: ignoring invalid host '[list $v]'" } }
            sshopts   { if {![catch {llength $v}]} { set cfg(sshopts) $v } \
                        else { warn "settings: ignoring malformed sshopts" } }
            tclsh     { set cfg(tclsh) $v }
            sshpersist {
                if {[string is boolean -strict $v]} {
                    set cfg(sshpersist) [expr {$v ? 1 : 0}]
                } else {
                    warn "settings: ignoring non-boolean sshpersist '$v'"
                }
            }
            x - y     { if {$v eq "" || [string is integer -strict $v]} { set cfg($k) $v } \
                        else { warn "settings: ignoring non-integer $k '$v'" } }
            show      {
                # Keep only real booleans: a damaged value such as "auto" would make
                # every later if {$show(name)} fail.
                if {![catch {dict size $v}]} {
                    set showCfg [dict create]
                    dict for {n b} $v {
                        if {[string is boolean -strict $b]} {
                            dict set showCfg $n [expr {$b ? 1 : 0}]
                        } else {
                            warn "settings: ignoring non-boolean show entry for '$n'"
                        }
                    }
                } else {
                    warn "settings: ignoring malformed show setting"
                }
            }
            plugins   {
                if {![catch {dict size $v}]} {
                    dict for {n kv} $v {
                        if {![catch {dict size $kv}]} { set pcfg($n) $kv } \
                        else { warn "settings: ignoring malformed settings for plugin '$n'" }
                    }
                } else {
                    warn "settings: ignoring malformed plugins setting"
                }
            }
        }
    }
}

# True if plugin name has -default auto and its visibility is still controlled by the
# monitored machine's facts (not overridden by an explicit user choice).
proc tkrellm::isAutoPanel {name} {
    variable reg; variable show; variable autoPending; variable autoSet
    if {![dict exists $reg $name] || [dict get $reg $name default] ne "auto"} { return 0 }
    if {$name in $autoPending} { return 1 }
    return [expr {[info exists autoSet($name)] && $show($name) eq $autoSet($name)}]
}

# Write all settings to the rc file, atomically (temp file, then rename), and
# record the current window position and width first. Does nothing with
# --no-config.
proc tkrellm::saveConfig {} {
    variable cfg; variable show; variable pcfg; variable nosave; variable cfgfile
    variable saveId
    after cancel $saveId
    if {$nosave || $cfgfile eq ""} return
    # window position and width
    if {[regexp {^\d+x\d+\+(-?\d+)\+(-?\d+)$} [wm geometry .] -> x y]} {
        set cfg(x) $x
        set cfg(y) $y
    }
    # The window is wider than its canvases by a fixed border. Measure a real panel
    # frame rather than the window request width: a long status message must not make
    # the saved panel width drift. Convert back to design pixels, so the saved width
    # does not depend on the Scale setting.
    set base ""
    foreach n [panelOrder] {
        if {[winfo exists .f_$n] && [winfo ismapped .f_$n]} {
            set real [expr {[winfo width .f_$n] - 2}]   ;# minus frame highlight
            if {$real > 0} {
                if {$real == [px $cfg(width)]} {
                    set base $cfg(width)
                } else {
                    set base [expr {int($real / (double([px 100]) / 100) + 0.5)}]
                }
            }
            break
        }
    }
    if {$base eq ""} {
        set overhead [expr {[winfo reqwidth .] - [px $cfg(width)]}]
        set real [expr {[winfo width .] - $overhead}]
        if {$real == [px $cfg(width)]} {
            set base $cfg(width)
        } else {
            set base [expr {int($real / (double([px 100]) / 100) + 0.5)}]
        }
    }
    if {$base >= 120 && $base <= 3000} { set cfg(width) $base }

    set lines [list "# tkrellm settings - rewritten by the program, unknown keys are ignored"]
    foreach k {interval width scale fontsize histlen theme x y host sshopts sshpersist tclsh} {
        lappend lines [list $k $cfg($k)]
    }
    # A -default auto panel's visibility is decided by the machine being watched. Do not
    # save that decision: on the next start (or another machine) the facts decide again.
    # Only a visibility the user chose is saved. While the first hello is still pending,
    # the value is not a decision yet either.
    set shown [dict create]
    foreach n [array names show] {
        if {[isAutoPanel $n]} continue
        dict set shown $n $show($n)
    }
    lappend lines [list show $shown]
    lappend lines [list plugins [array get pcfg]]
    # Atomic write: a crash or a full disk can never leave a half-written settings
    # file behind.
    set tmp $cfgfile.tmp[pid]
    set fh ""
    if {[catch {
        file mkdir [file dirname $cfgfile]
        set fh [open $tmp w]
        fconfigure $fh -encoding utf-8
        puts $fh [join $lines \n]
        close $fh
        set fh ""
        file rename -force $tmp $cfgfile
    } err]} {
        if {$fh ne ""} { catch { close $fh } }
        catch { file delete -force $tmp }
        warn "cannot save settings: $err"
    }
}

# Schedule a save in 1.5 s. Further changes within that time restart the timer
# (debouncing), so dragging the window does not write the file continuously.
proc tkrellm::saveSoon {} {
    variable saveId
    after cancel $saveId
    set saveId [after 1500 tkrellm::saveConfig]
}

# Menu command: after confirmation, restore the factory settings.
proc tkrellm::resetDefaults {} {
    variable cfg; variable defaults; variable reg; variable show; variable pcfg
    variable autoPending; variable autoSet; variable ready
    set ans [tk_messageBox -type yesno -icon question -title tkrellm \
        -message "Reset all settings to their defaults?"]
    if {$ans ne "yes"} return
    foreach k {interval width scale fontsize histlen theme} { set cfg($k) $defaults($k) }
    # -default auto is not a boolean: decide it from the facts again, as at startup.
    array unset autoSet
    set autoPending {}
    dict for {n s} $reg {
        if {[dict get $s default] eq "auto"} {
            set show($n) 0
            lappend autoPending $n
        } else {
            set show($n) [dict get $s default]
        }
    }
    array unset pcfg
    conn::sendConfig
    if {$ready} { resolveAuto }
    restyle
    reschedule
}

# ================================================== panels & scheduling

# Panels are built lazily (only when shown, and only once the agent has said hello,
# because a plugin's facts may decide how its panel looks), and destroyed and rebuilt when
# the theme, scale or font changes. Each panel is a frame .f_<name>; its contents belong to
# the plugin. Data does not arrive through a timer any more: the agent sends it, and
# onData hands it to the plugin's show command.

# Create the frame for a plugin and let the plugin fill it, passing the facts the monitored
# machine reported for it. A build that fails shows the error inside the panel instead of
# stopping the program. A rebuilt panel (after a theme change) draws the latest data at
# once, so it is never blank.
proc tkrellm::buildPanel {name} {
    variable reg; variable col; variable built; variable facts; variable lastData
    variable cfg; variable rebuilding
    set f .f_$name
    frame $f -bg $col(panel) -bd 0 -highlightthickness 1 \
        -highlightbackground $col(border) -highlightcolor $col(border)
    set fa [expr {[dict exists $facts $name] ? [dict get $facts $name] : {}}]
    if {[catch {{*}[dict get $reg $name build] $f $fa} err]} {
        warn "plugin $name: build failed: $err"
        label $f.err -text "$name: $err" -bg $col(panel) -fg $col(crit) \
            -font tkrellm.small -wraplength [px [expr {max(120, $cfg(width) - 16)}]] -justify left
        pack $f.err -fill x
        set built($name) 0
        return
    }
    set built($name) 1
    if {[info exists lastData($name)]} {
        set rebuilding 1
        catch { onData $name $lastData($name) }
        set rebuilding 0
    }
}

# Destroy every panel frame (which destroys the plugins' widgets) and forget which were
# built, so relayout rebuilds the visible ones.
proc tkrellm::destroyPanels {} {
    variable built
    foreach name [array names built] { destroy .f_$name }
    array unset built
}

# Pack the visible panels in order, building any that do not exist yet, and hide the
# others. Call it after anything that changes what should be shown. Nothing is built before
# the first hello. Resetting the geometry lets the window shrink or grow to fit.
proc tkrellm::relayout {} {
    variable show; variable built; variable reg; variable ready
    foreach name [panelOrder] { catch {pack forget .f_$name} }
    if {$ready} {
        foreach name [panelOrder] {
            if {!$show($name)} continue
            if {![info exists built($name)]} { buildPanel $name }
            pack .f_$name -fill x -padx 3 -pady {3 0}
        }
    }
    if {![dict size $reg]} {
        if {![winfo exists .noplug]} {
            label .noplug -text "no plugins found" -bg [color bg] -fg [color dim] \
                -font tkrellm.small
            pack .noplug -padx 10 -pady 10
        }
    } else {
        destroy .noplug
    }
    wm geometry . {}
}

# Menu command for the panel check buttons. name is the plugin whose check button was
# clicked; when the new value differs from what -default auto chose, the user's choice is
# remembered (and saved) instead of being replaced by the next machine's facts.
proc tkrellm::togglePanel {{name ""}} {
    variable show; variable autoSet; variable autoPending
    if {$name ne ""} {
        # A click is an explicit choice, even before the first hello has resolved an
        # automatic panel: stop the facts from overriding it.
        set i [lsearch -exact $autoPending $name]
        if {$i >= 0} { set autoPending [lreplace $autoPending $i $i] }
        if {[info exists autoSet($name)] && $show($name) ne $autoSet($name)} {
            unset autoSet($name)
        }
    }
    relayout
    reschedule
    saveSoon
}

# Apply a changed theme, scale or font size: recompute the metrics, recolor the window and
# the status strip, and rebuild all panels. Chart history and the last data survive,
# because they are stored outside the widgets.
proc tkrellm::restyle {} {
    variable col; variable cfg; variable lastStatus
    updateMetrics
    applyTheme
    makeFonts
    . configure -bg $col(bg)
    wm minsize . [px 120] 1
    set lastStatus {}
    catch { .status configure -bg $col(panel) -font tkrellm.small \
        -wraplength [px [expr {max(120, $cfg(width) - 16)}]] }
    connChanged
    destroyPanels
    relayout
    reschedule
    saveSoon
}

# Menu command: forget all plugins and themes, read them again from disk, rebuild the window
# and the menu, and reconnect (the agent is a new process, so it receives the new plugin
# files). Handy while developing a plugin.
proc tkrellm::reloadPlugins {} {
    variable reg; variable orderL; variable pluginSrc; variable ready
    variable themes; variable midnightBase
    variable lastData; variable errSeen
    destroyPanels
    set reg [dict create]
    set orderL {}
    set pluginSrc {}
    set ready 0
    # Old data may not match the new plugin version; let the next hello fill the panels.
    array unset lastData
    array unset errSeen
    # Forget themes that were removed from disk; the original Midnight remains the base.
    set themes [dict create]
    if {$midnightBase ne ""} { dict set themes Midnight $midnightBase }
    loadThemes
    loadPlugins
    applyTheme
    . configure -bg [color bg]
    variable lastStatus
    set lastStatus {}
    catch { .status configure -bg [color panel] }
    connChanged
    buildMenu
    conn::start
}

# Tell the agent about a change in what is visible or in the interval. The agent answers
# with fresh data at once, so a newly shown panel fills in without waiting a full interval.
proc tkrellm::reschedule {} {
    conn::sync
}

# ====================================================== connection events

# The connection manager (lib/conn.tcl) reports what happens on the pipe to the agent
# through these commands.

# Decide the visibility of the plugins whose -default is auto from the facts of the machine
# that has just said hello (or from the facts we already have, when the defaults are reset).
# A plugin that says nothing about availability stays hidden: that is what -default auto
# means in the README.
proc tkrellm::resolveAuto {} {
    variable facts; variable show; variable autoPending; variable autoSet
    foreach n $autoPending {
        set avail 0
        if {[dict exists $facts $n available]} { set avail [dict get $facts $n available] }
        if {![string is boolean -strict $avail]} { set avail 0 }
        set avail [expr {$avail ? 1 : 0}]
        set show($n) $avail
        set autoSet($n) $avail
    }
    set autoPending {}
}

# The agent is up and has told us which plugins it has and their facts. On the first hello,
# or when the facts changed (a different machine), the panels are rebuilt, because a panel's
# layout can depend on them (the CPU panel draws one bar per core).
proc tkrellm::onHello {info} {
    variable facts; variable ready; variable reg; variable show
    variable autoPending; variable autoSet; variable errSeen
    set old $facts
    # A new connection deserves a fresh chance to report a plugin's draw errors.
    array unset errSeen
    set facts [dict create]
    dict for {n p} [dict get $info plugins] { dict set facts $n [dict get $p facts] }
    # Keep following the facts for automatic panels (the machine may have changed, or
    # ZFS may have appeared); an explicit user choice is never touched.
    foreach n [dict keys $reg] {
        if {[isAutoPanel $n] && $n ni $autoPending} { lappend autoPending $n }
    }
    resolveAuto
    if {$old ne $facts} { destroyPanels }
    set ready 1
    relayout
    reschedule
    connChanged
}

# One collect result. It is remembered (so a rebuilt panel can draw it immediately) and, if
# the panel exists, handed to the plugin's show command. A show command that fails is
# reported once.
proc tkrellm::onData {name data} {
    variable lastData; variable built; variable reg; variable errSeen
    set lastData($name) $data
    if {![info exists built($name)] || !$built($name) || ![dict exists $reg $name]} return
    set cmd [dict get $reg $name show]
    if {$cmd eq ""} return
    if {[catch {{*}$cmd $data} err] && ![info exists errSeen($name)]} {
        set errSeen($name) 1
        warn "plugin $name: show failed: $err"
    }
}

# A warning or error from the agent (a plugin that failed on the monitored machine).
proc tkrellm::agentLog {level text} { warn "agent $level: $text" }

# The window title names the machine being watched.
proc tkrellm::updateTitle {} {
    variable cfg; variable lastTitle
    set t [expr {$cfg(host) eq "" ? "tkrellm" : "tkrellm - $cfg(host)"}]
    if {$t ne $lastTitle} {
        set lastTitle $t
        wm title . $t
    }
}

# Show or hide the status strip at the top of the window: it carries the connection state
# (connecting, disconnected and why, retry countdown) and is hidden while all is well.
proc tkrellm::showStatus {text} {
    variable lastStatus
    if {![winfo exists .status]} return
    if {$text eq ""} {
        if {$lastStatus ne ""} {
            set lastStatus {}
            if {[lsearch [pack slaves .] .status] >= 0} { pack forget .status; wm geometry . {} }
        }
        return
    }
    set fg [color [expr {$::tkrellm::conn::state eq "lost" ? "crit" : "warn"}]]
    set key [list $text $fg]
    if {$key ne $lastStatus} {
        set lastStatus $key
        .status configure -text $text -fg $fg
    }
    if {[lsearch [pack slaves .] .status] < 0} {
        set first [lindex [pack slaves .] 0]
        if {$first eq ""} {
            pack .status -fill x -padx 3 -pady {3 0}
        } else {
            pack .status -fill x -padx 3 -pady {3 0} -before $first
        }
        wm geometry . {}
    }
}

# Called by the connection manager whenever the state or the status text changes.
proc tkrellm::connChanged {} {
    variable notice
    set text [conn::status]
    if {$notice ne ""} {
        if {$text ne ""} { append text "\n" }
        append text $notice
    }
    showStatus $text
    updateTitle
}

# Monitor a different machine (the host setting changed): throw away everything that
# belonged to the old one - panels, chart history, data, facts - and connect again.
proc tkrellm::switchHost {} {
    variable hist; variable lastData; variable facts; variable ready
    variable reg; variable show; variable autoPending; variable autoSet
    variable errSeen
    # A -default auto panel that the user did not switch by hand is decided again for the
    # new machine. (An explicit choice keeps its value on every machine.)
    foreach n [dict keys $reg] {
        if {[isAutoPanel $n] && $n ni $autoPending} {
            unset autoSet($n)
            set show($n) 0
            lappend autoPending $n
        }
    }
    destroyPanels
    array unset hist
    array unset lastData
    array unset errSeen
    set facts [dict create]
    set ready 0
    updateTitle
    buildMenu
    saveSoon
    conn::start
}

# Menu command: ask for the ssh destination of the machine to monitor.
proc tkrellm::askHost {} {
    variable cfg; variable dlgHost
    set w .hostdlg
    destroy $w
    toplevel $w
    wm title $w "Monitor another machine"
    wm transient $w .
    wm resizable $w 0 0
    label $w.l -justify left -text "ssh destination (user@host, or a name from ~/.ssh/config).\nThe machine needs tclsh and key-based ssh login."
    entry $w.e -width 36 -textvariable tkrellm::dlgHost
    frame $w.b
    button $w.b.ok -text OK -command {tkrellm::hostOk}
    button $w.b.cancel -text Cancel -command {destroy .hostdlg}
    pack $w.b.ok $w.b.cancel -side left -padx 4 -pady 6
    pack $w.l -padx 10 -pady {10 4}
    pack $w.e -padx 10
    pack $w.b
    set dlgHost $cfg(host)
    bind $w <Return> tkrellm::hostOk
    bind $w <Escape> {destroy .hostdlg}
    focus $w.e
}

# OK in the host dialog: accept a plain destination (no spaces, no leading dash, so it can
# never be taken for an ssh option) and switch to it.
proc tkrellm::hostOk {} {
    variable cfg; variable dlgHost
    set h [string trim $dlgHost]
    if {$h ne "" && ![regexp {^[^\s-]\S*$} $h]} {
        tk_messageBox -parent .hostdlg -icon error -title tkrellm \
            -message "That is not a valid ssh destination."
        return
    }
    destroy .hostdlg
    set cfg(host) $h
    switchHost
}

# ====================================================== window & menu

# Window behavior: the right-click menu and the saved position. Everything about the
# window frame (title bar, stacking order, moving) is left to the window manager.

# Show the right-click menu at the mouse position.
proc tkrellm::popup {X Y} { tk_popup .menu $X $Y }

# Menu command: show the version and where settings, plugins and themes are read from.
proc tkrellm::about {} {
    variable version; variable home
    tk_messageBox -title "About tkrellm" -message "tkrellm $version" -detail \
"Settings:  [file join [configdir] rc]
Plugins:   [file join $home plugins]
                  [file join [configdir] plugins]
Themes:    [file join $home themes]
                  [file join [configdir] themes]"
}

# Save the settings, stop the agent and exit. Used by the menu and by the window's close
# button.
proc tkrellm::quit {} {
    saveConfig
    conn::stop 1
    exit
}

# (Re)create the right-click menu: panel check buttons (from the plugin registry),
# the Theme, Scale, Font size and Update interval sub-menus, and the maintenance
# commands. The radio buttons are bound directly to the cfg array, so
# choosing an entry changes the setting before its command runs.
proc tkrellm::buildMenu {} {
    variable version; variable reg; variable themes
    destroy .menu
    menu .menu -tearoff 0
    .menu add command -label "tkrellm $version" -command tkrellm::about
    .menu add separator
    foreach name [panelOrder] {
        .menu add checkbutton -label [dict get $reg $name title] \
            -variable tkrellm::show($name) -command [list tkrellm::togglePanel $name]
    }
    .menu add separator

    # Which machine to monitor: this one, or another one over ssh.
    menu .menu.conn -tearoff 0
    .menu.conn add command -label "Monitoring: [conn::label]" -state disabled
    # Rebuilding the menu from inside a posted menu command is fragile; do the work
    # after Tk has unposted it.
    .menu.conn add radiobutton -label "This machine" -variable tkrellm::cfg(host) -value "" \
        -command {after idle tkrellm::switchHost}
    .menu.conn add command -label "Another machine (ssh)..." -command tkrellm::askHost
    .menu add cascade -label "Machine" -menu .menu.conn

    menu .menu.theme -tearoff 0
    foreach t [lsort -dictionary [dict keys $themes]] {
        .menu.theme add radiobutton -label $t -variable tkrellm::cfg(theme) -value $t \
            -command tkrellm::restyle
    }
    .menu add cascade -label "Theme" -menu .menu.theme

    menu .menu.scale -tearoff 0
    foreach {v l} {0.75 "75%" 1.0 "100%" 1.25 "125%" 1.5 "150%" 2.0 "200%" 3.0 "300%"} {
        .menu.scale add radiobutton -label $l -variable tkrellm::cfg(scale) -value $v \
            -command tkrellm::restyle
    }
    .menu add cascade -label "Scale" -menu .menu.scale

    menu .menu.font -tearoff 0
    foreach s {7 8 9 10 11 12 14} {
        .menu.font add radiobutton -label "$s pt" -variable tkrellm::cfg(fontsize) \
            -value $s -command tkrellm::restyle
    }
    .menu add cascade -label "Font size" -menu .menu.font

    menu .menu.int -tearoff 0
    foreach {ms l} {250 "0.25 s" 500 "0.5 s" 1000 "1 s" 2000 "2 s" 5000 "5 s"} {
        .menu.int add radiobutton -label $l -variable tkrellm::cfg(interval) -value $ms \
            -command {tkrellm::reschedule; tkrellm::saveSoon}
    }
    .menu add cascade -label "Update interval" -menu .menu.int

    .menu add separator
    .menu add command -label "Save settings now" -command tkrellm::saveConfig
    .menu add command -label "Reload plugins and themes" -command {after idle tkrellm::reloadPlugins}
    .menu add command -label "Reset to defaults..." -command tkrellm::resetDefaults
    .menu add separator
    .menu add command -label "Quit" -command tkrellm::quit
}

# Give the window its icon. The PNG files in icons/png are loaded at a few sizes and handed
# to the window manager (wm iconphoto), which picks the one that suits its title bar, task
# switcher or dock. The small sizes are a simplified drawing, so they stay readable. A missing
# or unreadable file is not an error: the window just keeps Tk's default icon. (Tk 8.6 reads
# PNG natively.)
proc tkrellm::setIcon {} {
    variable home
    set imgs {}
    foreach n {16 32 48 64 128} {
        set f [file join $home icons png tkrellm-$n.png]
        if {[file readable $f] && ![catch {image create photo tkrellm.icon$n -file $f}]} {
            lappend imgs tkrellm.icon$n
        }
    }
    if {[llength $imgs]} { catch { wm iconphoto . -default {*}$imgs } }
}

# One-time window setup: title, size policy (the width can be resized, the height
# always follows the content), close handler, mouse bindings, then the first
# layout.
proc tkrellm::buildUI {} {
    variable col
    updateTitle
    wm resizable . 1 0
    wm minsize . [px 120] 1
    wm protocol . WM_DELETE_WINDOW tkrellm::quit
    setIcon
    . configure -bg $col(bg) -pady 3
    # The connection status strip; packed above the panels only while it has something to
    # say (see showStatus).
    label .status -bg $col(panel) -fg $col(warn) -font tkrellm.small -justify left \
        -anchor w -padx 6 -pady 3 -wraplength [px [expr {max(120, $::tkrellm::cfg(width) - 16)}]]
    bind . <Configure> {if {"%W" eq "."} tkrellm::saveSoon}
    bind all <Button-3> {tkrellm::popup %X %Y}
    if {[tk windowingsystem] eq "aqua"} {
        bind all <Button-2> {tkrellm::popup %X %Y}
        bind all <Control-Button-1> {tkrellm::popup %X %Y}
    }
    relayout
    flushNotices
}

# Put the window back where it was, unless the saved position is off screen or
# nearly so (for example after a monitor was unplugged).
proc tkrellm::restoreGeometry {} {
    variable cfg
    if {![string is integer -strict $cfg(x)] || ![string is integer -strict $cfg(y)]} return
    set sw [winfo screenwidth .]
    set sh [winfo screenheight .]
    if {$cfg(x) < -200 || $cfg(y) < -50 || $cfg(x) > $sw - 40 || $cfg(y) > $sh - 40} return
    wm geometry . +$cfg(x)+$cfg(y)
}

# ============================================================== startup

# Command line first, then main, which wires everything together in the right
# order.

# Print the command-line help and exit.
proc tkrellm::usage {} {
    puts "usage: wish tkrellm.tcl \[options\]
  --host user@host  monitor another machine over ssh (default: this machine)
  --ssh-opt OPT     extra option for ssh, e.g. --ssh-opt -p --ssh-opt 2222 (repeatable)
  --ssh-persist     reuse one ssh connection for reconnects (ControlMaster)
  --tclsh PATH      the tclsh command on the monitored machine
  --interval ms     update interval (100..60000)
  --width px        panel width at scale 1.0
  --scale f         UI scale factor (0.5..4)
  --font pt         font size in points (5..32)
  --histlen n       samples kept per chart (10..20000)
  --theme name      color theme
  --config file     settings file (default: ~/.config/tkrellm/rc)
  --no-config       do not read or write a settings file
  --plugin-dir dir  extra plugin directory (repeatable)
  --theme-dir dir   extra theme directory (repeatable)"
    exit 0
}

# The value after option opt, or an error that main turns into a short message (instead
# of silently using the default).
proc tkrellm::needArg {argv i opt} {
    if {$i >= [llength $argv]} { error "option $opt needs a value" }
    return [lindex $argv $i]
}

# Parse the command line. Returns a dict of setting overrides; the options about files
# (--config, --no-config, --plugin-dir, --theme-dir) are applied directly. Standard wish
# options such as -geometry are consumed by Tk before this runs.
proc tkrellm::parseArgs {argv} {
    variable cfgfile; variable nosave; variable extraDirs; variable extraThemeDirs
    set cfgfile [file join [configdir] rc]
    set ov [dict create]
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        switch -- $a {
            -i - --interval  { dict set ov interval [needArg $argv [incr i] $a] }
            -w - --width     { dict set ov width    [needArg $argv [incr i] $a] }
            --scale          { dict set ov scale    [needArg $argv [incr i] $a] }
            --font           { dict set ov fontsize [needArg $argv [incr i] $a] }
            --histlen        { dict set ov histlen  [needArg $argv [incr i] $a] }
            --theme          { dict set ov theme    [needArg $argv [incr i] $a] }
            --host           { dict set ov host     [needArg $argv [incr i] $a] }
            --ssh-opt        { dict lappend ov sshopts [needArg $argv [incr i] $a] }
            --ssh-persist    { dict set ov sshpersist 1 }
            --tclsh          { dict set ov tclsh    [needArg $argv [incr i] $a] }
            --config         { set cfgfile [file normalize [needArg $argv [incr i] $a]] }
            --no-config      { set nosave 1; set cfgfile "" }
            --plugin-dir     {
                set d [file normalize [needArg $argv [incr i] $a]]
                if {![file isdirectory $d]} { warn "plugin directory '$d' does not exist" }
                lappend extraDirs $d
            }
            --theme-dir      {
                set d [file normalize [needArg $argv [incr i] $a]]
                if {![file isdirectory $d]} { warn "theme directory '$d' does not exist" }
                lappend extraThemeDirs $d
            }
            -h - --help      { usage }
            default          { warn "unknown option '$a'"; exit 1 }
        }
    }
    if {[dict exists $ov host] && [dict get $ov host] ne "" &&
        ![regexp {^[^\s-]\S*$} [dict get $ov host]]} {
        warn "invalid --host '[dict get $ov host]'"
        exit 1
    }
    return $ov
}

# Apply the command-line overrides on top of the loaded settings, with the same
# range checks as the settings file.
proc tkrellm::applyOverrides {ov} {
    variable cfg; variable numSpec
    dict for {k v} $ov {
        if {[dict exists $numSpec $k]} {
            lassign [dict get $numSpec $k] lo hi cast flag
            if {[isnum $v $lo $hi]} {
                set cfg($k) [expr {$cast eq "double" ? double($v) : int($v)}]
            } else {
                error "invalid $flag '$v' ($lo..$hi)"
            }
        } else {
            set cfg($k) $v
        }
    }
}

# Start-up sequence. The order matters: settings are read before the plugins register (so
# saved visibility applies), themes and plugins are loaded before the theme is applied, and
# the theme and fonts exist before any widget is created. The last step starts the agent;
# the panels appear when it answers.
proc tkrellm::main {argv} {
    variable cfgfile
    if {[catch {parseArgs $argv} ov]} {
        warn "command line: $ov"
        exit 1
    }
    if {$cfgfile ne ""} { loadConfig $cfgfile }
    if {[catch {applyOverrides $ov} err]} {
        warn "command line: $err"
        exit 1
    }
    loadThemes
    loadPlugins
    updateMetrics
    applyTheme
    makeFonts
    buildUI
    buildMenu
    restoreGeometry
    conn::start
}

# The base theme. It is defined here so the program works even if themes/ is
# missing, and it supplies the keys that other themes leave out.
tkrellm::deftheme Midnight {
    bg #16161b panel #1f1f26 border #3a3a46 grid #2f2f3a text #d0d8e0 dim #7d8590
    accent #58a6ff ok #3fb950 warn #d29922 crit #f85149
    user #3fb950 sys #d29922 io #f85149 rx #58a6ff tx #f0883e rd #a371f7 wr #e05fa6
    mem #3fb950 cache #2f7a3b swap #d29922 fs #58a6ff shadow #000000
}

# Everything here reads /proc and /sys, so this is Linux only.
# Go.
source [file join $::tkrellm::home lib conn.tcl]
tkrellm::main $argv
