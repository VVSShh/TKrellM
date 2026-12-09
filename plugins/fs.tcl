# fs - one usage meter per mounted block-device filesystem
#
#   monitored machine   collect  {rows {{mount percent used size} ...} stale 0|1}
#   display             build    remembers the frame; meters are created on demand
#                       show     creates / updates one meter per mount
#
# `df` runs in the background on the monitored machine (see tkrellm::async), so a
# hung NFS, FUSE or removable mount can never freeze anything. If df takes longer
# than 20 s the meters show "stale" instead of numbers that may be out of date.
namespace eval ::tkrellm::p::fs {
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    # rows  last parsed df result, a list of {mount percent used size}
    variable rows {}

    # Called every 10 s (-every 10). Starts df and returns at once; the result is
    # sent from onDf when df finishes. Only a stuck df produces data here.
    proc collect {dt} {
        variable rows
        async fs {df -P -k} ::tkrellm::p::fs::onDf
        if {[asyncStale fs 20]} { return [dict create rows $rows stale 1] }
        return ""
    }

    # Called when df has finished: parse its output and send it to the display.
    proc onDf {out} {
        variable rows
        set l {}
        array set seen {}
        # Which filesystems to show (settings on the monitored machine):
        #   match    device must match this regular expression (default /dev/*)
        #   exclude  device or mount point matching this is skipped (loop devices
        #            by default)
        #   rows     maximum number of meters (default 8)
        set match [pget fs match {^/dev/}]
        set exclude [pget fs exclude {^/dev/loop}]
        set max [pget fs rows 8]
        if {![string is integer -strict $max]} { set max 8 }
        set max [expr {min(50, max(1, $max))}]
        # df -P prints one line per filesystem: device, 1K-blocks, used, available,
        # capacity percent, mount point.
        foreach line [split $out \n] {
            if {![regexp {^(\S+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)%\s+(.+)$} $line \
                    -> dev blocks used avail pct mnt]} continue
            if {[catch {regexp -- $match $dev} ok] || !$ok} continue
            if {(![catch {regexp -- $exclude $dev} x] && $x) ||
                (![catch {regexp -- $exclude $mnt} x] && $x)} continue
            # Repeated mounts of the same device (bind mounts, btrfs subvolumes).
            if {[info exists seen($dev)]} continue
            set seen($dev) 1
            lappend l [list $mnt $pct [expr {$used * 1024}] [expr {($used + $avail) * 1024}]]
        }
        set rows [lrange $l 0 [expr {$max - 1}]]
        emit fs [dict create rows $rows stale 0]
    }

    # ============================ runs on the display ==========================

    # frame   the panel's frame; the meters are created inside it on demand
    # mounts  mount points that currently have a meter (__init__ forces the first
    #         render to create them)
    # data    last data received
    variable frame "" mounts {__init__} data {}

    proc build {f fa} {
        variable frame; variable mounts
        set frame $f
        set mounts {__init__}
    }

    # Create the meters when the set of mounts changed, then update them in place.
    proc show {data_} {
        variable frame; variable mounts; variable data
        set data $data_
        if {$frame eq "" || ![winfo exists $frame]} return
        set rows [dict get $data rows]
        set stale [dict get $data stale]
        set names [lmap r $rows { lindex $r 0 }]
        # Meters are only recreated when the set of mount points changed.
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
            # Bar color by fullness: normal, warm at 80%, red at 90%.
            set clr [expr {$pct >= 90 ? "crit" : ($pct >= 80 ? "warn" : "fs")}]
            set info [expr {$stale ? "stale" : "[fmtBytes $used]/[fmtBytes $size]"}]
            setMeter $frame.m$i [list [list [expr {$pct / 100.0}] $clr]] \
                [format "%s  %d%%  %s" $mnt $pct $info]
            incr i
        }
    }
}

# Order 60; -every 10 starts df at most every 10 seconds.
tkrellm::register fs -title Filesystems -order 60 -every 10 \
    -collect ::tkrellm::p::fs::collect \
    -build ::tkrellm::p::fs::build -show ::tkrellm::p::fs::show
