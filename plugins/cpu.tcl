# cpu - user/system/iowait history (stacked bars) plus one bar per core
#
# Setting (monitored machine):  plugins {cpu {stat /path}}  (default /proc/stat)
#
#   monitored machine   facts    {cores N}
#                       collect  {user sys io busy ?cores {pct ...}?}   (all percent)
#   display             build    history chart, and per-core bars if cores > 1
#                       show     feeds the chart and the bars
namespace eval ::tkrellm::p::cpu {
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    # prev  counters from the previous /proc/stat read, per line name (cpu, cpu0,
    #       ...). The kernel reports totals since boot, so usage is the change
    #       between two reads.
    variable prev; array set prev {}

    proc facts {} {
        # Count the per-core lines (cpu0, cpu1, ...); the display only draws a row
        # of bars when there are at least two cores.
        return [dict create cores [llength [regexp -all -inline -line {^cpu\d+} [slurp [pget cpu stat /proc/stat]]]]]
    }

    # Read /proc/stat. The first call only stores the counters (usage needs two
    # reads), so it returns nothing.
    proc collect {dt} {
        variable prev
        set cores {}
        set res ""
        # The file can be changed with the setting plugins {cpu {stat /path}} (to watch a
        # container's procfs, or for tests).
        foreach line [split [slurp [pget cpu stat /proc/stat]] \n] {
            if {![string match "cpu*" $line]} continue
            if {![regexp {^(cpu\d*)\s+(.+)$} $line -> name rest]} continue
            # The first eight counters: user nice system idle iowait irq softirq
            # steal. Older kernels report fewer, so pad with zeros.
            set f [lrange $rest 0 7]
            while {[llength $f] < 8} { lappend f 0 }
            # Usage is the change in the counters since the previous read.
            if {[info exists prev($name)]} {
                set d {}
                set reset 0
                foreach a $f b $prev($name) {
                    set dv [expr {$a - $b}]
                    # A container/VM restart or a truncated procfs can reset the
                    # counters. Skip this sample instead of reporting nonsense.
                    if {$dv < 0} { set reset 1 }
                    lappend d [expr {max(0, $dv)}]
                }
                if {$reset} {
                    set prev($name) $f
                    continue
                }
                set total [::tcl::mathop::+ {*}$d]
                if {$total > 0} {
                    # u user, n nice, s system, i idle, w iowait, q irq,
                    # sq softirq, st steal (steal only counts towards the total)
                    lassign $d u n s i w q sq st
                    # Busy means everything except idle and iowait.
                    set busy [expr {100.0 * ($total - $i - $w) / $total}]
                    if {$name eq "cpu"} {
                        # The line named plain cpu is the total over all cores.
                        set res [dict create \
                            user [format %.2f [expr {100.0 * ($u + $n) / $total}]] \
                            sys  [format %.2f [expr {100.0 * ($s + $q + $sq) / $total}]] \
                            io   [format %.2f [expr {100.0 * $w / $total}]] \
                            busy [format %.2f $busy]]
                    } else {
                        lappend cores [format %.1f $busy]
                    }
                }
            }
            set prev($name) $f
        }
        if {$res ne "" && [llength $cores]} { dict set res cores $cores }
        return $res
    }

    # ============================ runs on the display ==========================

    # chart      the history chart (all cores together)
    # cores      canvas with one bar per core; empty on a single-core machine
    # coreItems  the bars' canvas rectangles, one per core
    # coreFill   the color each bar currently has, to avoid redundant updates
    # coreVals   last load of every core in percent
    variable chart "" cores "" coreItems {} coreFill {} coreVals {}

    proc build {f fa} {
        variable chart; variable cores; variable coreItems; variable coreFill
        set chart [::tkrellm::chart::create $f.cpu -title CPU -series {user sys io} \
            -max 100 -height 56 -lines 2]
        set coreItems {}
        set coreFill {}
        set cores ""
        # The core count comes from the monitored machine: keep it sane.
        set n [expr {min(512, [dict get $fa cores])}]
        if {$n > 1} {
            set p2 [px 2]
            set cores [newCanvas $f.cores [px 16] -bg bg -wpad [expr {2 * $p2}] \
                -pack [list -fill x -padx $p2 -pady $p2]]
            # One rectangle per core; drawCores moves and recolors them.
            for {set i 0} {$i < $n} {incr i} {
                lappend coreItems [$cores create rectangle 0 0 0 0 -outline "" -fill [color ok]]
                lappend coreFill ""
            }
            # Redraw the bars when the panel is resized or becomes visible.
            bind $cores <Configure> +::tkrellm::p::cpu::drawCores
            bind $cores <Map>       +::tkrellm::p::cpu::drawCores
        }
    }

    # Draw one vertical bar per core, as tall as the core's load, colored with the
    # theme's ok/warn/crit gradient. Skipped while the panel is not on screen.
    proc drawCores {} {
        variable cores; variable coreItems; variable coreFill; variable coreVals
        if {$cores eq "" || ![winfo exists $cores] || ![winfo viewable $cores]} return
        set n [llength $coreVals]
        if {!$n} return
        set w [winfo width $cores]
        set h [winfo height $cores]
        # The gaps between the bars disappear when there are very many cores.
        set gap [expr {$w / $n > [px 6] ? [px 2] : 0}]
        set bw  [expr {double($w - $gap * ($n + 1)) / $n}]
        set x $gap
        set i 0
        foreach v $coreVals item $coreItems {
            if {$item eq ""} break
            if {$v eq "" || ![string is double -strict $v]} {
                $cores coords $item 0 0 0 0
                incr i
                continue
            }
            set bh [expr {($h - 2) * min(100.0, max(0.0, $v)) / 100.0}]
            $cores coords $item $x [expr {$h - 1}] [expr {$x + $bw}] [expr {$h - 1 - $bh}]
            set clr [heat $v]
            if {$clr ne [lindex $coreFill $i]} {
                $cores itemconfigure $item -fill $clr
                lset coreFill $i $clr
            }
            set x [expr {$x + $bw + $gap}]
            incr i
        }
    }

    proc show {data} {
        variable chart; variable coreVals
        # Annotate first, then push: push redraws the chart.
        ::tkrellm::chart::configure $chart \
            -labels [list [list [format "%.0f%%" [dict get $data busy]] text]]
        ::tkrellm::chart::push $chart [list [dict get $data user] [dict get $data sys] \
            [dict get $data io]]
        if {[dict exists $data cores]} {
            set coreVals [dict get $data cores]
            drawCores
        }
    }
}

# Order 20.
tkrellm::register cpu -title CPU -order 20 \
    -facts ::tkrellm::p::cpu::facts -collect ::tkrellm::p::cpu::collect \
    -build ::tkrellm::p::cpu::build -show ::tkrellm::p::cpu::show
