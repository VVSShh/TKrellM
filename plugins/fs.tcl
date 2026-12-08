# fs - one usage meter per mounted block-device filesystem
namespace eval ::tkrellm::p::fs {
    namespace path ::tkrellm

    variable rows {}

    proc collect {dt} {
        variable rows
        async fs {df -P -k} ::tkrellm::p::fs::onDf
        if {[asyncStale fs 20]} { return [dict create rows $rows stale 1] }
        return ""
    }

    proc onDf {out} {
        variable rows
        set l {}
        array set seen {}
        set match [pget fs match {^/dev/}]
        set exclude [pget fs exclude {^/dev/loop}]
        set max [pget fs rows 8]
        if {![string is integer -strict $max]} { set max 8 }
        set max [expr {min(50, max(1, $max))}]
        foreach line [split $out \n] {
            if {![regexp {^(\S+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)%(?:\s+)(.+)$} $line \
                    -> dev blocks used avail pct mnt]} continue
            if {[catch {regexp -- $match $dev} ok] || !$ok} continue
            if {(![catch {regexp -- $exclude $dev} x] && $x) ||
                (![catch {regexp -- $exclude $mnt} x] && $x)} continue
            set mnt [string trim $mnt]
            if {[info exists seen($mnt)]} continue
            set seen($mnt) 1
            lappend l [list $mnt $pct [expr {$used * 1024}] [expr {($used + $avail) * 1024}]]
        }
        set rows [lrange $l 0 [expr {$max - 1}]]
        emit fs [dict create rows $rows stale 0]
    }

    variable frame "" mounts {__init__} data {}

    proc build {f fa} {
        variable frame; variable mounts
        set frame $f
        set mounts {__init__}
    }

    proc show {data_} {
        variable frame; variable mounts; variable data
        set data $data_
        if {$frame eq "" || ![winfo exists $frame]} return
        set rows [dict get $data rows]
        set stale [dict get $data stale]
        set names [lmap r $rows { lindex $r 0 }]
        if {$names ne $mounts} {
            foreach ch [winfo children $frame] { destroy $ch }
            set mounts $names
            if {![llength $rows]} {
                set c [newCanvas $frame.none [expr {[lineh] + [px 6]}]]
                settext $c t "no filesystems" -color dim
                return
            }
            for {set i 0} {$i < [llength $rows]} {incr i} { newMeter $frame.m$i }
        }
        set i 0
        foreach r $rows {
            lassign $r mnt pct used size
            if {[string length $mnt] > 14} { set mnt "\u2026[string range $mnt end-12 end]" }
            set clr [expr {$pct >= 90 ? "crit" : ($pct >= 80 ? "warn" : "fs")}]
            set info [expr {$stale ? "stale" : "[fmtBytes $used]/[fmtBytes $size]"}]
            setMeter $frame.m$i [list [list [expr {$pct / 100.0}] $clr]] \
                [format "%s  %d%%  %s" $mnt $pct $info]
            incr i
        }
    }
}

tkrellm::register fs -title Filesystems -order 60 -every 10 \
    -collect ::tkrellm::p::fs::collect \
    -build ::tkrellm::p::fs::build -show ::tkrellm::p::fs::show
