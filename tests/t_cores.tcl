# Per-core bars: a fake /proc/stat with four cores whose load we control.
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set statfile /tmp/tk3_stat[pid]
set rc /tmp/tk3_rc[pid]
set load {10 40 70 100}
set ::acc [list [list 0 0 0 0 0 0 0 0] {*}[lrepeat 4 [list 0 0 0 0 0 0 0 0]]]
proc writeStat {} {
    set f [open $::statfile w]
    # line 0 = total, lines 1..4 = cores: user nice system idle iowait irq softirq steal
    puts $f "cpu  [lindex $::acc 0]"
    for {set i 1} {$i <= 4} {incr i} { puts $f "cpu[expr {$i - 1}] [lindex $::acc $i]" }
    puts $f "processes 1000"
    close $f
}
proc feed {} {
    set tot [list 0 0 0 0 0 0 0 0]
    for {set i 1} {$i <= 4} {incr i} {
        set p [lindex $::load [expr {$i - 1}]]
        set a [lindex $::acc $i]
        lset a 0 [expr {[lindex $a 0] + $p}]
        lset a 3 [expr {[lindex $a 3] + 100 - $p}]
        lset ::acc $i $a
    }
    set t [list 0 0 0 0 0 0 0 0]
    for {set i 1} {$i <= 4} {incr i} { foreach k {0 3} { lset t $k [expr {[lindex $t $k] + [lindex [lindex $::acc $i] $k]}] } }
    lset ::acc 0 $t
    writeStat
    after 200 feed
}
feed
set fh [open $rc w]; puts $fh "plugins {cpu {stat $statfile}}"; close $fh
set argv [list --config $rc]
capture_warnings
source $::root/tkrellm.tcl

proc run {} {
    check "connects" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    check "agent reports 4 cores in its facts" {[dict get $tkrellm::facts cpu cores] == 4}
    check "per-core bars canvas exists" {[waitfor {[winfo exists .f_cpu.cores]} 5000]}
    check "one bar per core" {[llength $tkrellm::p::cpu::coreItems] == 4}
    check "per-core data arrives" {[waitfor {[info exists tkrellm::lastData(cpu)] && [dict exists $tkrellm::lastData(cpu) cores]} 8000]}
    settle 1500
    set cores [dict get $tkrellm::lastData(cpu) cores]
    foreach v $cores want {10 40 70 100} { lappend errs [expr {abs($v - $want)}] }
    check "core loads match the fake file ($cores)" {[tcl::mathfunc::max {*}$errs] < 1.0} $cores
    set h {}
    foreach item $tkrellm::p::cpu::coreItems { lassign [.f_cpu.cores coords $item] x1 y1 x2 y2; lappend h [expr {$y2 - $y1}] }
    check "bar heights increase with load" {[lindex $h 0] < [lindex $h 1] && [lindex $h 1] < [lindex $h 2] && [lindex $h 2] < [lindex $h 3]} $h
    check "bar colors follow the ok/warn/crit gradient" {[lindex $tkrellm::p::cpu::coreFill 0] ne [lindex $tkrellm::p::cpu::coreFill 3]}
    set offlineErr [catch {tkrellm::p::cpu::show [dict create user 10 sys 5 io 0 busy 15 cores {20 50}]} msg]
    check "fewer cores than built bars (offline core) does not fail" {!$offlineErr} $msg
    check "no warnings" {[llength $::warnings] == 0} $::warnings
    finish
}
after 0 run
