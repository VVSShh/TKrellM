# fs and zfs panels against mock df / zpool (which run on the agent, in the background).
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set ::env(PATH) "$::here/mock:$::env(PATH)"
set argv [list --no-config]
capture_warnings
source $::root/tkrellm.tcl

proc texts {frame} {
    set out {}
    foreach c [lsort -dictionary [winfo children $frame]] {
        if {[info exists tkrellm::tx($c,t)]} { lappend out [dict get $tkrellm::tx($c,t) text] }
    }
    return $out
}
proc segcolor {c} { return [lindex [lindex $tkrellm::mt($c,segs) 0] 1] }

proc run {} {
    check "connects" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    tkrellm::pset zfs arcstats $::here/mock/arcstats
    check "fs meters appear" {[waitfor {[llength [texts .f_fs]] == 3} 15000]} [texts .f_fs]
    set t [texts .f_fs]
    check "root filesystem" {[string match "/  42%  *" [lindex $t 0]]} $t
    check "88% full is warn" {[segcolor .f_fs.m1] eq "warn"}
    check "94% full is crit" {[segcolor .f_fs.m2] eq "crit"}
    check "long mount names are shortened" {[string match "\u2026*" [lindex $t 2]]} $t
    check "nfs, tmpfs, loop and duplicate mounts are skipped" {[llength $t] == 3}

    check "zfs shows by default because the agent found zpool (-default auto)" {$tkrellm::show(zfs) == 1}
    check "zfs meters appear (5 pools + ARC)" {[waitfor {[llength [texts .f_zfs]] == 6} 20000]} [texts .f_zfs]
    check "scrub progress shown" {[waitfor {"tank  40%  scrub 30%" in [texts .f_zfs]} 20000]} [texts .f_zfs]
    set z [texts .f_zfs]
    check "degraded pool" {"backup  DEGRADED  93%" in $z} $z
    check "healthy pool" {"scratch  20%  93G/466G" in $z} $z
    check "pool with data errors" {"media  ERRORS  83%" in $z} $z
    check "UNAVAIL pool is shown, not silently dropped" {"unavail  UNAVAIL  0%" in $z} $z
    check "ARC meter" {[lsearch -glob $z "ARC  3.2G/8.0G*"] >= 0} $z
    check "degraded pool bar is crit" {[segcolor .f_zfs.p1] eq "crit"}
    check "unavailable pool bar is crit" {[segcolor .f_zfs.p4] eq "crit"}

    # plugin settings travel to the agent: switch the ARC meter off
    tkrellm::pset zfs arc 0
    check "ARC meter disappears after the setting changes" {[waitfor {[llength [texts .f_zfs]] == 5} 20000]} [texts .f_zfs]

    # A -default auto panel follows the machine: switching hosts makes it pending again,
    # and the new machine's facts decide whether it appears.
    set tkrellm::cfg(host) a@b
    tkrellm::switchHost
    check "automatic panel is decided again after switching machines" {
        $tkrellm::show(zfs) == 0 && "zfs" in $tkrellm::autoPending
    } "show=$tkrellm::show(zfs) pending={$tkrellm::autoPending}"
    check "connects to the new machine" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    check "...and zfs appears again where the facts say it is available" {
        [waitfor {$tkrellm::show(zfs) == 1} 8000]
    }

    # Hiding and re-showing zfs resets its 60 s statusT timer so zpool status runs immediately.
    set zlog /tmp/tk3_zstat[pid].log
    set zwrap /tmp/tk3_zpool[pid].sh
    file delete -force $zlog $zwrap
    set fh [open $zwrap w]
    puts $fh "#!/bin/sh\necho \"\$1\" >> \"$zlog\"\nexec \"$::here/mock/zpool\" \"\$@\""
    close $fh
    file attributes $zwrap -permissions 0755
    tkrellm::pset zfs zpool $zwrap
    set tkrellm::show(zfs) 0; tkrellm::togglePanel zfs
    settle 300
    set tkrellm::show(zfs) 1; tkrellm::togglePanel zfs
    check "re-showing zfs immediately runs zpool status (does not wait 60 s)" {
        [waitfor {[file exists $zlog] && [string first "status" [tkrellm::readfile $zlog]] >= 0} 4000]
    } [expr {[file exists $zlog] ? [tkrellm::readfile $zlog] : "no log"}]
    file delete -force $zlog $zwrap

    check "no warnings" {[llength $::warnings] == 0} $::warnings
    finish
}
after 0 run
