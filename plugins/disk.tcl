# disk - read/write throughput of physical disks
#
#   monitored machine   collect  {r w rtot wtot}   (bytes/s and bytes)
#   display             build    stacked read and write bars
#                       show     labels, totals and one new chart sample
#
# Setting (monitored machine):  plugins {disk {match <regex>}}
namespace eval ::tkrellm::p::disk {
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    # prev  {bytes read, bytes written} counters at the previous sample
    # tot   bytes transferred since the agent started (not since boot)
    variable prev {} tot {r 0 w 0} matchBad ""

    proc collect {dt} {
        variable prev; variable tot; variable matchBad
        # Which devices to count: whole disks (sda, nvme0n1, mmcblk0, ...) but not
        # their partitions, which would count everything twice. A regular
        # expression, changeable in the settings file.
        set defMatch {^(sd[a-z]+|vd[a-z]+|xvd[a-z]+|hd[a-z]+|nvme\d+n\d+|mmcblk\d+)$}
        set match [pget disk match $defMatch]
        if {[catch {regexp -- $match ""} err]} {
            if {$match ne $matchBad} {
                set matchBad $match
                warn "disk: bad match \"$match\": $err"
            }
            set match $defMatch
        }
        set r 0
        set w 0
        # Fields: major minor name, then counters. Field 5 is sectors read and field
        # 9 is sectors written; the kernel always counts sectors as 512 bytes.
        foreach line [split [slurp /proc/diskstats] \n] {
            set f [regexp -all -inline {\S+} $line]
            if {[llength $f] < 10} continue
            if {![regexp -- $match [lindex $f 2]]} continue
            set sr [lindex $f 5]
            set sw [lindex $f 9]
            if {![string is wideinteger -strict $sr] || ![string is wideinteger -strict $sw]} continue
            set r [expr {$r + $sr * 512}]
            set w [expr {$w + $sw * 512}]
        }
        set res ""
        # A rate needs a previous reading, so the first call only stores the counters.
        if {[llength $prev] && $dt > 0} {
            lassign $prev pr pw
            set dr [expr {max(0, $r - $pr)}]
            set dw [expr {max(0, $w - $pw)}]
            dict incr tot r $dr
            dict incr tot w $dw
            set res [dict create r [format %.0f [expr {$dr / $dt}]] \
                w [format %.0f [expr {$dw / $dt}]] \
                rtot [dict get $tot r] wtot [dict get $tot w]]
        }
        set prev [list $r $w]
        return $res
    }

    # ============================ runs on the display ==========================

    variable chart ""

    # Stacked read (bottom) and write (top) bars, so a bar's height is the total throughput;
    # auto-scaled (never below 64 KB/s).
    proc build {f fa} {
        variable chart
        set chart [::tkrellm::chart::create $f.disk -title Disk -series {rd wr} \
            -auto 1 -floor 65536 -maxfmt ::tkrellm::fmtRate -height 52 -lines 3]
    }

    proc show {data} {
        variable chart
        foreach k {r w rtot wtot} { set $k [dict get $data $k] }
        ::tkrellm::chart::configure $chart \
            -labels [list [list "R [fmtRate $r]" rd] [list "W [fmtRate $w]" wr]] \
            -foot "\u03a3 R[fmtBytes $rtot] W[fmtBytes $wtot]"
        ::tkrellm::chart::push $chart [list $r $w]
    }
}

# Order 50.
tkrellm::register disk -title "Disk I/O" -order 50 \
    -collect ::tkrellm::p::disk::collect \
    -build ::tkrellm::p::disk::build -show ::tkrellm::p::disk::show
