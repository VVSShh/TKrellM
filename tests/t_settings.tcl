# Settings: the removed always-on-top / borderless options are gone from the menu, and an old
# settings file that still contains them is accepted and cleaned up on the next save.
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set rc /tmp/tk3_rc_old[pid]
set fh [open $rc w]
puts $fh "interval 1000\nwidth 190\nscale 1.0\nfontsize 8\ntheme Nord\nontop 1\nborderless 1\nhost {}\nsomething_unknown 42"
close $fh
set argv [list --config $rc]
capture_warnings
source $::root/tkrellm.tcl

proc menu_labels {m} {
    set out {}
    for {set i 0} {$i <= [$m index end]} {incr i} {
        if {[$m type $i] in {separator tearoff}} continue
        lappend out [$m entrycget $i -label]
        if {[$m type $i] eq "cascade"} { lappend out {*}[menu_labels [$m entrycget $i -menu]] }
    }
    return $out
}

proc run {} {
    # Reset asks for confirmation; answer it (there is no one to click under Xvfb).
    proc ::tk_messageBox {args} { return yes }
    check "connects" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    check "old settings file with removed keys is accepted" {$tkrellm::cfg(theme) eq "Nord"}
    check "no warnings about it" {[llength $::warnings] == 0} $::warnings
    set labels [menu_labels .menu]
    check "no 'Always on top' entry" {[lsearch -glob $labels "*top*"] < 0} $labels
    check "no 'Borderless' entry" {[lsearch -glob $labels "*orderless*"] < 0} $labels
    check "other entries are still there" {"Reload plugins and themes" in $labels && "Quit" in $labels && "Theme" in $labels}
    check "no cfg(ontop) / cfg(borderless)" {![info exists tkrellm::cfg(ontop)] && ![info exists tkrellm::cfg(borderless)]}
    check "applyWm and the drag procs are gone" {[info commands tkrellm::applyWm] eq "" && [info commands tkrellm::dragStart] eq ""}
    check "no drag bindings" {[bind all <B1-Motion>] eq "" && [bind all <ButtonPress-1>] eq ""}
    check "right-click menu binding still there" {[bind all <Button-3>] ne ""}
    check "reset to defaults still works" {[expr {![catch {set tkrellm::cfg(theme) Midnight; tkrellm::restyle}]}]}
    tkrellm::saveConfig
    set fh [open $::rc]; set saved [read $fh]; close $fh
    check "removed keys are not written back" {![regexp {ontop|borderless} $saved]} $saved
    check "unknown keys do not come back either" {![regexp {something_unknown} $saved]}
    check "real settings are saved" {
        [regexp {theme Midnight} $saved] && [regexp {interval 1000} $saved] &&
        [regexp {histlen 1000} $saved]
    }

    # ---- Reset to defaults: -default auto is not a boolean, and settings that live on
    # the monitored machine must be cleared there too.
    set tkrellm::cfg(theme) Nord
    set tkrellm::cfg(scale) 1.5
    tkrellm::pset probe greeting hi
    set err [catch {tkrellm::resetDefaults} msg]
    check "reset to defaults does not fail on a -default auto plugin" {!$err} $msg
    check "...and leaves boolean visibility values" {
        [string is boolean -strict $tkrellm::show(zfs)] &&
        [string is boolean -strict $tkrellm::show(cpu)]
    } [expr {[info exists tkrellm::show(zfs)] ? $tkrellm::show(zfs) : "missing"}]
    check "...restores the theme and scale" {
        $tkrellm::cfg(theme) eq "Midnight" && $tkrellm::cfg(scale) == 1.0
    }
    check "...clears the plugin settings" {[array size tkrellm::pcfg] == 0}
    tkrellm::saveConfig
    set fh [open $::rc]; set saved [read $fh]; close $fh
    # (No braced regular expression here: its braces would end the condition early.)
    check "an automatic panel is not saved as a fixed choice" {
        [string first zfs $saved] < 0
    } $saved
    check "cleared plugin settings are saved" {[regexp {plugins \{\}} $saved]} $saved
    # Optional ssh connection sharing.
    set oldhost $tkrellm::cfg(host)
    set oldpersist $tkrellm::cfg(sshpersist)
    set tkrellm::cfg(host) user@example
    set tkrellm::cfg(sshpersist) 1
    set cmd [tkrellm::conn::command]
    check "sshpersist adds ControlMaster options" {
        "ControlMaster=auto" in $cmd && [lsearch -glob $cmd "ControlPath=*"] >= 0
    } $cmd
    set tkrellm::cfg(sshpersist) 0
    set cmd [tkrellm::conn::command]
    check "without sshpersist the command is unchanged" {
        [lsearch -glob $cmd "ControlMaster*"] < 0
    } $cmd
    set tkrellm::cfg(host) $oldhost
    set tkrellm::cfg(sshpersist) $oldpersist

    set failed [catch {exec wish $::root/tkrellm.tcl --ontop --no-config 2>@1} msg]
    check "--ontop is no longer an option" {$failed && [string match "*unknown option*--ontop*" $msg]} $msg
    set failed [catch {exec wish $::root/tkrellm.tcl --no-config --scale 2>@1} msg]
    check "an option without a value is explained" {$failed && [string match "*needs a value*" $msg]} $msg
    set failed [catch {exec wish $::root/tkrellm.tcl --no-config --scale nope 2>@1} msg]
    check "an invalid option value is explained" {$failed && [string match "*invalid --scale*nope*" $msg]} $msg
    set failed [catch {exec wish $::root/tkrellm.tcl --no-config --histlen 0 2>@1} msg]
    check "an out-of-range histlen is explained" {$failed && [string match "*invalid --histlen*0*" $msg]} $msg

    # Scale change updates wm minsize, and fractional scale does not drift width on save.
    set tkrellm::cfg(scale) 2.0
    tkrellm::restyle
    update
    set m2 [lindex [wm minsize .] 0]
    set tkrellm::cfg(scale) 0.75
    tkrellm::restyle
    update
    set m075 [lindex [wm minsize .] 0]
    check "restyle updates wm minsize with scale ($m2 vs $m075)" {$m2 > $m075} "$m2 vs $m075"
    set w0 $tkrellm::cfg(width)
    tkrellm::saveConfig
    check "fractional scale does not drift saved width ($w0 -> $tkrellm::cfg(width))" {$tkrellm::cfg(width) == $w0}

    # UTF-8 settings round-trip cleanly even if system encoding is iso8859-1.
    set origEnc [encoding system]
    encoding system iso8859-1
    tkrellm::pset top filter "caf\u00e9-\u03a3"
    tkrellm::saveConfig
    array unset tkrellm::pcfg
    tkrellm::loadConfig $::rc
    encoding system $origEnc
    check "UTF-8 plugin settings round-trip under iso8859-1" {[tkrellm::pget top filter ""] eq "caf\u00e9-\u03a3"} [tkrellm::pget top filter ""]

    finish
}
after 0 run
