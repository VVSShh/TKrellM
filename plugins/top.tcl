# top - the busiest processes
#
#   monitored machine   collect  {count procs groups}
#                         count   number of processes
#                         procs   the 40 busiest by CPU and the 40 largest by memory,
#                                 as a list of {pid name cpu rss}
#                         groups  the same idea per program name, as {name cpu rss n}
#   display             build    header (title, grp, CPU, MEM) and n rows
#                       show     sorts / groups the received data and draws it
#
# CPU is shown like top(1): percent of one core, so a process using two cores shows
# ~200%. Click "CPU" or "MEM" in the header to change the sort column, click "grp" to
# merge processes with the same name (handy for browsers). Sorting and grouping are
# done on the display, so clicking is instant even over a slow link; only a bounded
# amount of data (about 3 KB per scan) crosses the connection, whatever the number of
# processes.
#
# Settings: plugins {top {rows N sort cpu|mem group 0|1}}  (display side; saved when
# you click). rows is 1..20, default 5.
namespace eval ::tkrellm::p::top {
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    # hz      clock ticks per second (CLK_TCK); /proc reports CPU time in ticks
    # page    memory page size in bytes; /proc reports resident memory in pages
    # inited  whether init has already read those two values
    variable hz 100 page 4096 inited 0
    # prev  per pid: {command-name cpu-ticks} at the previous scan
    variable prev; array set prev {}
    # tPrev tEnd cost  the plugin's own timing, for dt and for self-throttling
    variable tPrev 0 tEnd 0 cost 0

    # Read CLK_TCK and the page size once, with sensible fallbacks (100 and 4096).
    proc init {} {
        variable hz; variable page; variable inited
        if {$inited} return
        set inited 1
        if {![catch {exec getconf CLK_TCK} v] && [string is integer -strict $v] && $v > 0} {
            set hz $v
        }
        if {![catch {exec getconf PAGESIZE} v] && [string is integer -strict $v] && $v > 0} {
            set page $v
        }
    }

    # Static facts: the number of CPUs is used by the display to size the CPU column.
    proc facts {} {
        set n [llength [regexp -all -inline -line {^cpu\d+} [slurp /proc/stat]]]
        return [dict create ncpu [expr {max(1, $n)}]]
    }

    # Scan /proc and return the data for the display (or nothing if this scan is
    # skipped, see below). The dt argument is ignored on purpose: the plugin times
    # itself, because it may skip scans.
    proc collect {dt} {
        variable prev; variable hz; variable page
        variable tPrev; variable tEnd; variable cost
        init
        # Reading /proc/<pid>/stat for every process costs time proportional to the
        # number of processes, so spend at most about 5% of wall-clock time here:
        # after a slow scan wait at least 20 times as long as it took.
        set t0 [nowms]
        if {$cost > 0 && $t0 - $tEnd < 20 * $cost} { return "" }
        set dt [expr {$tPrev ? ($t0 - $tPrev) / 1000.0 : 0}]
        set tPrev $t0
        array set cur {}
        set procs {}
        # Every numeric directory in /proc is a process.
        foreach d [glob -nocomplain -directory /proc -type d -tails {[0-9]*}] {
            set s [slurp /proc/$d/stat]
            # The command name is in parentheses and may itself contain spaces or
            # parentheses, so take everything between the first "(" and the LAST ")".
            set a [string first "(" $s]
            set b [string last ")" $s]
            if {$a < 0 || $b < $a} continue
            set comm [string range $s [expr {$a + 1}] [expr {$b - 1}]]
            regsub -all {[^[:print:]]} $comm {?} comm
            # After "(comm)": field 3 is index 0, so utime(14) = 11, stime(15) = 12
            # and rss(24) = 21. A process can vanish or a kernel can omit a field
            # between the read and this parse; skip that entry instead of aborting
            # the whole scan.
            set f [string range $s [expr {$b + 2}] end]
            set ut [lindex $f 11]
            set st [lindex $f 12]
            set rp [lindex $f 21]
            if {![string is wideinteger -strict $ut] ||
                ![string is wideinteger -strict $st] ||
                ![string is wideinteger -strict $rp]} continue
            set ticks [expr {$ut + $st}]
            set rss   [expr {$rp * $page}]
            set cur($d) [list $comm $ticks]
            # CPU percent = change in CPU ticks / (elapsed seconds * ticks per second).
            # The name must match the previous scan in case the pid was reused by
            # another program.
            set cpu 0.0
            if {$dt > 0 && [info exists prev($d)] && [lindex $prev($d) 0] eq $comm} {
                set dl [expr {$ticks - [lindex $prev($d) 1]}]
                if {$dl > 0} { set cpu [expr {100.0 * $dl / ($dt * $hz)}] }
            }
            lappend procs [list $d $comm $cpu $rss]
        }
        # Keep only the pids that exist now, so this table cannot grow without bound.
        array unset prev
        array set prev [array get cur]

        set res [dict create count [llength $procs] \
            procs [pick $procs 40] groups [groups $procs 30]]
        set tEnd [nowms]
        set cost [expr {$tEnd - $t0}]
        return $res
    }

    # The busiest entries by CPU plus the largest by memory, without duplicates and
    # with the numbers shortened. list items are {pid name cpu rss}.
    proc pick {procs n} {
        set want [dict create]
        foreach col {2 3} {
            foreach p [lrange [lsort -real -decreasing -index $col $procs] 0 [expr {$n - 1}]] {
                dict set want [lindex $p 0] $p
            }
        }
        set out {}
        foreach {pid p} $want {
            lassign $p pid comm cpu rss
            lappend out [list $pid $comm [format %.1f $cpu] $rss]
        }
        return $out
    }

    # Merge all processes with the same name: CPU and memory are summed over every
    # process (not just the ones sent individually), then the top entries by CPU and
    # by memory are kept. Items are {name cpu rss count}.
    proc groups {procs n} {
        array set agg {}
        foreach p $procs {
            lassign $p pid comm cpu rss
            if {[info exists agg($comm)]} {
                lassign $agg($comm) cpu0 rss0 n0
                set agg($comm) [list [expr {$cpu0 + $cpu}] [expr {$rss0 + $rss}] [expr {$n0 + 1}]]
            } else {
                set agg($comm) [list $cpu $rss 1]
            }
        }
        set list {}
        foreach {comm v} [array get agg] { lappend list [linsert $v 0 $comm] }
        set want [dict create]
        foreach col {1 2} {
            foreach g [lrange [lsort -real -decreasing -index $col $list] 0 [expr {$n - 1}]] {
                dict set want [lindex $g 0] $g
            }
        }
        set out {}
        foreach {k g} $want {
            lassign $g comm cpu rss cnt
            lappend out [list $comm [format %.1f $cpu] $rss $cnt]
        }
        return $out
    }

    # ============================ runs on the display ==========================

    # c        the panel's canvas (header and rows are all on it)
    # n        number of rows shown
    # hdrH     height of the header in pixels      rh   height of one row
    # cpuW memW  widths of the two number columns   gap  space between columns
    variable c "" n 5 hdrH 0 rh 0 cpuW 0 memW 0 gap 0
    # data       last data received from the monitored machine
    # nameCache  results of ellipsize, so names are only measured once per width
    # filterBad  last invalid filter already reported, so it is reported only once
    variable data [dict create count 0 procs {} groups {}]
    variable nameCache {}
    variable filterBad ""

    # build f fa - create the canvas with a header (title, grp, CPU, MEM) and n empty
    # rows. Everything is created once here; render only changes the text.
    proc build {f fa} {
        variable c; variable n; variable hdrH; variable rh
        variable cpuW; variable memW; variable gap; variable nameCache
        set nameCache {}
        # The row count is a saved setting, limited to 1..20.
        set n [pget top rows 5]
        if {![string is integer -strict $n]} { set n 5 }
        set n [expr {min(20, max(1, $n))}]

        set lh  [lineh]
        set rh  [expr {$lh + [px 3]}]
        set gap [px 8]
        # Column widths are measured from the widest value each column can show, so
        # the numbers line up at any font size. CPU is percent of one core, so reserve
        # room for ncpu * 100% (the facts come from the monitored machine).
        set ncpu 1
        if {[dict exists $fa ncpu] && [string is integer -strict [dict get $fa ncpu]]} {
            set ncpu [expr {min(4096, max(1, [dict get $fa ncpu]))}]
        }
        set maxpct [expr {$ncpu * 100.0}]
        set cpuW [font measure tkrellm.small [format "%.1f%%" [expr {min($maxpct, 999.9)}]]]
        if {$maxpct >= 1000} {
            set wide [font measure tkrellm.small [format "%.0f%%" $maxpct]]
            if {$wide > $cpuW} { set cpuW $wide }
        }
        set memW [font measure tkrellm.small "1023M"]
        set hdrH [expr {$rh + [px 3]}]
        set c [newCanvas $f.c [expr {$hdrH + $n * $rh + [px 4]}]]
        # A thin rule under the header; layout positions it.
        $c create line 0 0 0 0 -fill [color grid] -tags hr

        set hy [expr {[px 2] + $rh / 2}]
        set r1 [px 5]
        settext $c title "Top" -x [px 4] -y $hy -color dim
        settext $c hgrp  "grp" -x [expr {[px 4] + [font measure tkrellm.small "Top (9999)"] + [px 6]}] \
            -y $hy -color dim
        settext $c hmem  "MEM" -halign right -x $r1 -y $hy -color dim
        settext $c hcpu  "CPU" -halign right -x [expr {$r1 + $memW + $gap}] -y $hy -color dim
        # The header labels are buttons: a click handler and a hand cursor on hover.
        foreach tag {hcpu hmem hgrp} {
            $c bind m_$tag <Button-1> [list ::tkrellm::p::top::click $tag]
            $c bind m_$tag <Enter>    [list $c configure -cursor hand2]
            $c bind m_$tag <Leave>    [list $c configure -cursor {}]
        }

        # One row = name (left), CPU column, MEM column (right). All created up front,
        # empty; render only changes their text.
        for {set i 0} {$i < $n} {incr i} {
            set y [expr {$hdrH + $i * $rh + $rh / 2 + [px 1]}]
            settext $c name$i "" -x [px 4] -y $y
            settext $c cpu$i  "" -halign right -x [expr {$r1 + $memW + $gap}] -y $y
            settext $c mem$i  "" -halign right -x $r1 -y $y
        }
        bind $c <Configure> +::tkrellm::p::top::layout
        render
    }

    # Resize handler: place the rule under the header and redraw (the names depend
    # on the width).
    proc layout {} {
        variable c; variable hdrH
        if {![winfo exists $c]} return
        set w [winfo width $c]
        $c coords hr [px 2] $hdrH [expr {$w - [px 2]}] $hdrH
        render
    }

    # A header label was clicked: store the new sort column, or toggle grouping, then
    # redraw. pset saves the choice in the settings file.
    proc click {tag} {
        switch -- $tag {
            hcpu { pset top sort cpu }
            hmem { pset top sort mem }
            hgrp { pset top group [expr {![pget top group 0]}] }
        }
        render
    }

    # ellipsize text avail - shorten text with a trailing ellipsis so it is at most
    # avail pixels wide. Uses binary search and caches results.
    proc ellipsize {text avail} {
        variable nameCache
        if {$avail <= 0} { return "" }
        set key "$avail|$text"
        if {[dict exists $nameCache $key]} { return [dict get $nameCache $key] }
        set res $text
        if {[font measure tkrellm.small $text] > $avail} {
            set lo 0
            set hi [expr {[string length $text] - 1}]
            set res "\u2026"
            while {$lo < $hi} {
                set mid [expr {($lo + $hi + 1) / 2}]
                set t "[string range $text 0 [expr {$mid - 1}]]\u2026"
                if {[font measure tkrellm.small $t] <= $avail} {
                    set res $t
                    set lo $mid
                } else {
                    set hi [expr {$mid - 1}]
                }
            }
        }
        if {[dict size $nameCache] > 400} { set nameCache {} }
        dict set nameCache $key $res
        return $res
    }

    # Order two rows {pid name cpu rss count} with sanitized numeric cpu (2) and rss (3),
    # descending, with the other number as tiebreaker, then name and pid for determinism.
    proc cmpCpu {a b} {
        set d [expr {[lindex $b 2] - [lindex $a 2]}]
        if {$d != 0} { return [expr {$d > 0 ? 1 : -1}] }
        set d [expr {[lindex $b 3] - [lindex $a 3]}]
        if {$d != 0} { return [expr {$d > 0 ? 1 : -1}] }
        set c [string compare [lindex $a 1] [lindex $b 1]]
        if {$c != 0} { return $c }
        return [string compare [lindex $a 0] [lindex $b 0]]
    }

    proc cmpMem {a b} {
        set d [expr {[lindex $b 3] - [lindex $a 3]}]
        if {$d != 0} { return [expr {$d > 0 ? 1 : -1}] }
        set d [expr {[lindex $b 2] - [lindex $a 2]}]
        if {$d != 0} { return [expr {$d > 0 ? 1 : -1}] }
        set c [string compare [lindex $a 1] [lindex $b 1]]
        if {$c != 0} { return $c }
        return [string compare [lindex $a 0] [lindex $b 0]]
    }

    # New data arrived: remember it and redraw.
    proc show {data_} {
        variable data
        set data $data_
        render
    }

    # Sort and group the data according to the saved settings and show the top rows.
    # Cheap enough to call on every click and every resize.
    proc render {} {
        variable c; variable n; variable data; variable cpuW; variable memW; variable gap
        variable filterBad
        if {$c eq "" || ![winfo exists $c]} return
        set sort  [pget top sort cpu]
        set group [pget top group 0]

        # Header: the process count, and which options are active.
        settext $c title "Top ([dict get $data count])" -color dim
        settext $c hcpu "CPU" -color [expr {$sort eq "cpu" ? "accent" : "dim"}]
        settext $c hmem "MEM" -color [expr {$sort eq "mem" ? "accent" : "dim"}]
        settext $c hgrp "grp" -color [expr {$group ? "accent" : "dim"}]

        set w [winfo width $c]
        if {$w < 20} return

        # Optional process-name filter (settings file: plugins {top {filter REGEX}}).
        # Validate once before filtering instead of inside the per-process loop.
        set filter [pget top filter ""]
        set filterOk 1
        if {$filter ne "" && [catch {regexp -- $filter ""} err]} {
            if {$filter ne $filterBad} {
                set filterBad $filter
                warn "top: bad filter \"$filter\": $err"
            }
            set filterOk 0
        }

        # Entries are {pid name cpu rss count}. Grouping uses the per-name totals the
        # monitored machine computed over all processes (no pid, count may exceed 1).
        set list {}
        if {$filterOk} {
            if {$group} {
                foreach g [dict get $data groups] {
                    lassign $g comm cpu rss cnt
                    if {$filter ne "" && ![regexp -- $filter $comm]} continue
                    if {![string is double -strict $cpu]} { set cpu 0.0 }
                    if {![string is double -strict $rss]} { set rss 0 }
                    lappend list [list "" $comm $cpu $rss $cnt]
                }
            } else {
                foreach p [dict get $data procs] {
                    lassign $p pid comm cpu rss
                    if {$filter ne "" && ![regexp -- $filter $comm]} continue
                    if {![string is double -strict $cpu]} { set cpu 0.0 }
                    if {![string is double -strict $rss]} { set rss 0 }
                    lappend list [list $pid $comm $cpu $rss 1]
                }
            }
        }
        # Primary: the chosen column, descending; secondary: the other one. The name
        # and pid make the order deterministic when both numbers are equal (many idle
        # processes have exactly 0.0 CPU), so rows do not shuffle on every update.
        set cmp [expr {$sort eq "mem" ? "::tkrellm::p::top::cmpMem" : "::tkrellm::p::top::cmpCpu"}]
        set list [lsort -command $cmp $list]

        # Room left for the name once both number columns are taken out.
        set avail [expr {$w - [px 4] - [px 5] - $memW - $gap - $cpuW - $gap}]
        for {set i 0} {$i < $n} {incr i} {
            if {$i >= [llength $list]} {
                settext $c name$i "" ; settext $c cpu$i "" ; settext $c mem$i ""
                continue
            }
            lassign [lindex $list $i] pid comm cpu rss cnt
            # A group shows a count after its name; only the name is shortened to make
            # room for it.
            if {$cnt > 1} {
                set suffix " \u00d7$cnt"
                set name "[ellipsize $comm [expr {$avail - [font measure tkrellm.small $suffix]}]]$suffix"
            } else {
                set name [ellipsize $comm $avail]
            }
            settext $c name$i $name
            # The CPU column is measured from "100.0%", but a process (or a group) can
            # use more than one core. Above 999% drop the decimal so the text still fits
            # the column instead of running into MEM.
            if {$cpu >= 1000} { set cputxt [format "%.0f%%" $cpu] } \
                             else { set cputxt [format "%.1f%%" $cpu] }
            settext $c cpu$i $cputxt \
                -color [expr {$sort eq "cpu" && $cpu >= 0.05 ? [heat [expr {min(100.0, $cpu)}]] : "dim"}]
            settext $c mem$i [fmtBytes $rss] -color [expr {$sort eq "mem" ? "text" : "dim"}]
        }
    }
}

# Order 65; -every 2 scans at most every two seconds.
tkrellm::register top -title "Top processes" -order 65 -every 2 \
    -facts ::tkrellm::p::top::facts \
    -collect ::tkrellm::p::top::collect \
    -build ::tkrellm::p::top::build -show ::tkrellm::p::top::show
