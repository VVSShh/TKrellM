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

    variable prev {} tot {r 0 w 0}

    proc collect {dt} {
        variable prev; variable tot
        set match [pget disk match {^(sd[a-z]+|vd[a-z]+|xvd[a-z]+|hd[a-z]+|nvme\d+n\d+|mmcblk\d+)$}]
        set r 0
        set w 0
        foreach line [split [slurp /proc/diskstats] \n] {
            set f [string trim $line]
            if {[llength $f] < 10} continue
            if {![regexp -- $match [lindex $f 2]]} continue
            set rs [lindex $f 5]
            set ws [lindex $f 9]
            if {![string is wideinteger -strict $rs] || $rs < 0} continue
            if {![string is wideinteger -strict $ws] || $ws < 0} continue
            set r [expr {$r + $rs * 512}]
            set w [expr {$w + $ws * 512}]
        }
        set res ""
        if {[llength $prev] && $dt > 0} {
            lassign $prev pr pw
            set dr [expr {$r >= $pr ? $r - $pr : 0}]
            set dw [expr {$w >= $pw ? $w - $pw : 0}]
            dict incr tot r $dr
            dict incr tot w $dw
            set res [dict create r [format %.0f [expr {$dr / $dt}]] \
                w [format %.0f [expr {$dw / $dt}]] \
                rtot [dict get $tot r] wtot [dict get $tot w]]
        }
        set prev [list $r $w]
        return $res
    }

    variable chart ""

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

tkrellm::register disk -title "Disk I/O" -order 50 \
    -collect ::tkrellm::p::disk::collect \
    -build ::tkrellm::p::disk::build -show ::tkrellm::p::disk::show
