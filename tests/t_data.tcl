# Data path details: locale independence, subscriptions, the remote wall clock, unicode
# process names, plugin settings, theme rebuilds.
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set ::env(LC_ALL) C                     ;# the agent (a child) inherits a C locale
set ::fake_state ""
set argv [list --no-config --plugin-dir $::here/plugins --tclsh $::here/mock/tclsh_tokyo]
capture_warnings
source $::root/tkrellm.tcl

proc run {} {
    check "connects" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    check "echo data flows" {[waitfor {$::echo_count > 3} 8000]}
    check "agent is in the C locale" {[dict get $::echo_last locale] eq "iso8859-1"}

    # ---- the clock shows the MONITORED machine's wall clock (the agent believes UTC+9)
    check "clock data has the agent's UTC offset" {[waitfor {[info exists tkrellm::lastData(clock)]} 5000]}
    set off [dict get $tkrellm::lastData(clock) offset]
    check "agent offset is +9 h" {$off == 32400} $off
    set shown [dict get $tkrellm::tx(.f_clock.c,time) text]
    set want  [clock format [expr {[clock seconds] + 32400}] -format %H:%M:%S -gmt 1]
    set diff [expr {abs([clock scan $shown -format %H:%M:%S -gmt 1] - [clock scan $want -format %H:%M:%S -gmt 1])}]
    check "clock panel shows remote time ($shown vs $want)" {$diff <= 2 || $diff >= 86398}

    # ---- subscriptions: hidden panels are not collected
    set tkrellm::show(echo) 0
    tkrellm::togglePanel
    settle 1500
    set n0 $::echo_count
    settle 2500
    check "hidden panel is not collected" {$::echo_count == $n0} "$n0 -> $::echo_count"
    unset ::echo_last
    set tkrellm::show(echo) 1
    tkrellm::togglePanel
    check "collected again when shown" {[waitfor {[info exists ::echo_last]} 5000]}
    check "first sample after re-show has dt 0" {[dict get $::echo_last dt] == 0} [dict get $::echo_last dt]

    # ---- a minimized window unsubscribes from everything. Xvfb has no window manager, so
    # the window state is simulated by wrapping wm.
    rename ::wm ::wm_orig
    proc ::wm {args} { if {$::fake_state ne "" && $args eq "state ."} { return $::fake_state }; tailcall ::wm_orig {*}$args }
    set ::fake_state iconic
    tkrellm::conn::sync
    check "minimized window subscribes to nothing" {$tkrellm::conn::sentSubs eq {}} $tkrellm::conn::sentSubs
    settle 1500
    set n1 $::echo_count
    settle 2500
    check "agent stops collecting while minimized" {$::echo_count == $n1} "$n1 -> $::echo_count"
    check "...but keeps the connection alive (beats)" {$tkrellm::conn::state eq "connected"}
    set ::fake_state ""
    tkrellm::conn::sync
    check "restored window subscribes again" {[llength $tkrellm::conn::sentSubs] > 3} $tkrellm::conn::sentSubs
    check "collecting resumes" {[waitfor {$::echo_count > $n1} 5000]}

    # ---- non-ASCII process names reach the display intact, even from a C-locale agent
    set py [exec sh -c {n=$(printf 'h\303\251llo_py'); cp "$(command -v python3)" "/tmp/$n"; exec "/tmp/$n" -c "import time; x='a'*90000000; time.sleep(30)"} &]
    set want "h\u00e9llo_py"
    check "unicode process name arrives" {[waitfor {[info exists tkrellm::lastData(top)] && $want in [lmap p [dict get $tkrellm::lastData(top) procs] {lindex $p 1}]} 10000]}
    catch {exec kill $py}

    # ---- top: the core count sizes the CPU column, and a name filter can narrow the list
    check "top reports the CPU count in its facts" {
        [waitfor {[dict exists $tkrellm::facts top ncpu] &&
                  [string is integer -strict [dict get $tkrellm::facts top ncpu]]} 5000]
    }
    check "top data is present" {[waitfor {[info exists tkrellm::lastData(top)]} 5000]}
    tkrellm::pset top filter {^definitely-no-such-process$}
    tkrellm::p::top::render
    check "top filter hides every non-matching process" {
        [dict get $tkrellm::tx(.f_top.c,name0) text] eq ""
    } [dict get $tkrellm::tx(.f_top.c,name0) text]
    tkrellm::pset top filter {}
    tkrellm::p::top::render
    check "clearing the filter shows processes again" {
        [dict get $tkrellm::tx(.f_top.c,name0) text] ne ""
    } [dict get $tkrellm::tx(.f_top.c,name0) text]

    # ---- a theme / scale / font change redraws the last data at once (no blank panels)
    set before [dict get $tkrellm::tx(.f_mem.mem,t) text]
    set tkrellm::cfg(theme) Nord
    set tkrellm::cfg(scale) 1.5
    tkrellm::restyle
    update
    check "memory text present right after a rebuild" {[dict get $tkrellm::tx(.f_mem.mem,t) text] ne ""}
    check "...and it is the same text" {[string range [dict get $tkrellm::tx(.f_mem.mem,t) text] 0 3] eq [string range $before 0 3]}
    check "chart history survived the rebuild" {[llength $tkrellm::hist(.f_cpu.cpu)] > 3}

    # ---- shared wire codec: round-trip on ASCII fast path and awkward/unicode strings
    set codecSrc [tkrellm::readfile $::root/lib/codec.tcl]
    check "lib/codec.tcl is pure ASCII" {$codecSrc ne "" && ![regexp {[^\x00-\x7f]} $codecSrc]}
    set samples [list "" "plain ascii 123" "back\\slash" "line1\nline2\r\ttab" \
        "\x00\x01\x1f\x7f" {literal \u00e9 \n \\ $var [cmd] {braces} "q"} \
        "h\u00e9llo \u03a3 \u2026 \u4e2d\u6587"]
    set codecOk 1
    foreach s $samples {
        set e1 [tkrellm::codec::esc $s]
        set e2 [tkrellm::conn::esc $s]
        if {$e1 ne $e2 || ![regexp {^[\x20-\x7e]*$} $e1] || [tkrellm::codec::unesc $e1] ne $s} {
            set codecOk 0
            puts "   codec mismatch for [list $s] -> [list $e1]"
        }
    }
    check "shared codec round-trips ASCII, control, escape and Unicode strings" {$codecOk}

    # ---- hiding and re-showing sys resets its sensor throttle so fresh values appear immediately
    set sysdir /tmp/tk3_sysfs[pid]
    file mkdir $sysdir/class/thermal/thermal_zone0
    set fh [open $sysdir/class/thermal/thermal_zone0/temp w]; puts $fh 42000; close $fh
    tkrellm::pset sys sysfs $sysdir
    set tkrellm::show(sys) 0; tkrellm::togglePanel sys
    settle 300
    set tkrellm::show(sys) 1; tkrellm::togglePanel sys
    check "sys reads fake sensor immediately after re-show (42 C)" {
        [waitfor {[info exists tkrellm::lastData(sys)] && [dict exists $tkrellm::lastData(sys) temp] &&
                  [dict get $tkrellm::lastData(sys) temp] == 42.0} 4000]
    } [expr {[info exists tkrellm::lastData(sys)] ? $tkrellm::lastData(sys) : "missing"}]
    set fh [open $sysdir/class/thermal/thermal_zone0/temp w]; puts $fh 67000; close $fh
    set tkrellm::show(sys) 0; tkrellm::togglePanel sys
    settle 300
    set tkrellm::show(sys) 1; tkrellm::togglePanel sys
    check "sys refreshes sensor immediately on second hide/show without waiting 10 s (67 C)" {
        [waitfor {[dict exists $tkrellm::lastData(sys) temp] &&
                  [dict get $tkrellm::lastData(sys) temp] == 67.0} 4000]
    } $tkrellm::lastData(sys)
    file delete -force $sysdir

    check "no warnings" {[llength $::warnings] == 0} $::warnings
    finish
}
after 0 run
