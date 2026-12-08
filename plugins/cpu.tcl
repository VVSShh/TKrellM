# cpu - user/system/iowait history plus per-core bars
namespace eval ::tkrellm::p::cpu {
    namespace path ::tkrellm

    variable prev; array set prev {}

    proc facts {} {
        set stat [slurp [pget cpu stat /proc/stat]]
        set cores [llength [regexp -all -inline -line {^cpu\d+} $stat]]
        return [dict create cores $cores]
    }

    proc collect {dt} {
        variable prev
        set cores {}
        set res ""
        foreach line [split [slurp [pget cpu stat /proc/stat]] \n] {
            if {![regexp {^(cpu\d*)\s+(.+)$} $line -> name rest]} continue
            set f [lrange $rest 0 7]
            while {[llength $f] < 8} { lappend f 0 }
            if {[llength $f] != 8} continue
            foreach v $f { if {![string is wideinteger -strict $v] || $v < 0} { set f {}; break } }
            if {[llength $f] == 0} continue
            if {[info exists prev($name)]} {
                set d {}
                set reset 0
                foreach a $f b $prev($name) {
                    set dv [expr {$a - $b}]
                    if {$dv < 0} { set reset 1 }
                    lappend d [expr {max(0, $dv)}]
                }
                if {$reset} { set prev($name) $f; continue }
                set total [::tcl::mathop::+ {*}$d]
                if {$total > 0} {
                    lassign $d u n s i w q sq st
                    set busy [expr {100.0 * ($total - $i - $w) / $total}]
                    if {$name eq "cpu"} {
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

    variable chart "" cores "" coreItems {} coreFill {} coreVals {}

    proc build {f fa} {
        variable chart; variable cores; variable coreItems; variable coreFill; variable coreVals
        set coreVals {}
        set chart [::tkrellm::chart::create $f.cpu -title CPU -series {user sys io} \
            -max 100 -height 56 -lines 2]
        set coreItems {}
        set coreFill {}
        set cores ""
        set n [expr {min(512, max(0, [dict get $fa cores]))}]
        if {$n > 1} {
            set cores [newCanvas $f.cores [px 16] -bg bg \
                -pack [list -fill x -padx [px 2] -pady [px 2]]]
            for {set i 0} {$i < $n} {incr i} {
                lappend coreItems [$cores create rectangle 0 0 0 0 -outline "" -fill [color ok]]
                lappend coreFill ""
            }
            bind $cores <Configure> +::tkrellm::p::cpu::drawCores
            bind $cores <Map>       +::tkrellm::p::cpu::drawCores
        }
    }

    proc drawCores {} {
        variable cores; variable coreItems; variable coreFill; variable coreVals
        if {$cores eq "" || ![winfo exists $cores] || ![winfo viewable $cores]} return
        set n [llength $coreVals]
        if {!$n} return
        set w [winfo width $cores]
        set h [winfo height $cores]
        set gap [expr {$w / $n > [px 6] ? [px 2] : 0}]
        set bw [expr {double($w - $gap * ($n + 1)) / $n}]
        set x $gap
        set i 0
        foreach v $coreVals item $coreItems {
            if {$item eq ""} break
            set bh [expr {($h - 2) * max(0.0, min(100.0, $v)) / 100.0}]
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
        ::tkrellm::chart::configure $chart \
            -labels [list [list [format "%.0f%%" [dict get $data busy]] text]]
        ::tkrellm::chart::push $chart [list [dict get $data user] [dict get $data sys] \
            [dict get $data io]]
        if {[dict exists $data cores]} {
            set coreVals [dict get $data cores]
        } else {
            set coreVals {}
        }
        drawCores
    }
}

tkrellm::register cpu -title CPU -order 20 \
    -facts ::tkrellm::p::cpu::facts -collect ::tkrellm::p::cpu::collect \
    -build ::tkrellm::p::cpu::build -show ::tkrellm::p::cpu::show
