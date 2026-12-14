# zfs - ZFS pools: one usage meter per pool, with health / scrub / error status,
#       plus an ARC (cache) meter. Like the fs panel, but for zpools.
#
#   monitored machine   facts    {available 0|1}
#                       collect  {found pools arc stale}
#                         found  1 if a zpool binary was found
#                         pools  list of {name size alloc health activity bad}
#                         arc    {size max hit} or empty
#                         stale  1 if zpool has been running too long
#   display             build    remembers the frame; meters are created on demand
#                       show     creates / updates the meters
#
# Pools come from `zpool list` (every 10 s) and scrub/error state from `zpool
# status` (every 60 s). Both run in the background on the monitored machine
# (tkrellm::async), so a hung or suspended pool can never freeze anything; if the
# data is more than 30 s old the meters show "stale".
#
# Meter text:
#   tank  45%  1.2T/2.7T      normal
#   tank  45%  scrub 30%      scrub / resilver in progress
#   tank  DEGRADED  45%       pool not ONLINE   (red)
#   tank  ERRORS  45%         data errors reported (red)
# Bar color: normal, warm at 80% full, red at 90% or on any problem.
# ARC meter: cache size against its maximum, with the recent hit rate.
#
# Settings (monitored machine), stored under  plugins {zfs {...}} :
#   zpool    /path/to/zpool      use this binary instead of searching PATH
#   arc      0|1                 show the ARC meter (default 1, if ARC stats exist)
#   arcstats /path               ARC stats file (default /proc/spl/kstat/zfs/arcstats)
#
# The panel is shown by default only if the monitored machine has a zpool binary or
# the ZFS kernel module (-default auto); otherwise enable it from the menu.
namespace eval ::tkrellm::p::zfs {
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    # pools    list of dicts from zpool list: name size alloc health
    # pstat    pool name -> dict from zpool status: state scan errors
    # statusT  time of the last zpool status call (it runs every 60 s)
    # arc      last ARC reading (size, max, hit rate); empty if unavailable
    # arcPrev  hit and miss counters at the previous sample, for the hit rate
    # zp       path of the zpool binary, or empty
    variable pools {} pstat [dict create] statusT 0 arc {} arcPrev {} zp ""

    # Find the zpool binary: the zpool setting first, then PATH, then the usual
    # sbin directories (a desktop session often lacks /usr/sbin in its PATH).
    # Returns an empty string if there is none.
    proc findZpool {} {
        set p [pget zfs zpool ""]
        if {$p ne "" && [file executable $p]} { return $p }
        set dirs {}
        if {[info exists ::env(PATH)]} { set dirs [split $::env(PATH) :] }
        lappend dirs /usr/sbin /sbin /usr/local/sbin /usr/local/bin
        foreach d $dirs {
            set f [file join $d zpool]
            if {[file isfile $f] && [file executable $f]} { return $f }
        }
        return ""
    }

    # Used for the panel's default visibility: show it from the start only on
    # machines where ZFS appears to be installed or loaded.
    proc facts {} {
        return [dict create available \
            [expr {[findZpool] ne "" || [file isdirectory /proc/spl/kstat/zfs]}]]
    }

    # Called on every call of the plugin (every 10 s): start zpool list (and, once
    # a minute, zpool status) in the background and read the ARC file. Never waits
    # for zpool, which can hang.
    proc collect {dt} {
        variable zp; variable statusT
        set zp [findZpool]
        if {$zp ne ""} {
            async zfs.list [list $zp list -Hp -o name,size,alloc,health] ::tkrellm::p::zfs::onList
            set now [nowms]
            # dt == 0 on first collect or after the panel was hidden (which cancelled any
            # in-flight zpool status): refresh immediately instead of waiting up to 60 s.
            if {$dt == 0 || !$statusT || $now - $statusT >= 60000} {
                set statusT $now
                async zfs.status [list $zp status] ::tkrellm::p::zfs::onStatus
            }
        }
        sampleArc
        return [snapshot]
    }

    # Everything the display needs, in one dict.
    proc snapshot {} {
        variable pools; variable pstat; variable arc; variable zp
        set out {}
        foreach p $pools {
            set name [dict get $p name]
            set s [expr {[dict exists $pstat $name] ? [dict get $pstat $name] : {}}]
            lassign [interpret $s] act bad
            lappend out [dict create name $name size [dict get $p size] \
                alloc [dict get $p alloc] health [dict get $p health] activity $act bad $bad]
        }
        return [dict create found [expr {$zp ne ""}] pools $out arc $arc \
            stale [asyncStale zfs.list 30]]
    }

    # Called when zpool list has finished. One line per pool, tab separated: name,
    # size, allocated bytes, health. Anything else (an error message, no output) is
    # ignored.
    proc onList {out} {
        variable pools
        set l {}
        foreach line [split $out \n] {
            set f [split $line \t]
            if {[llength $f] < 4} continue
            lassign $f name size alloc health
            # zpool prints "-" for size/alloc of a UNAVAIL pool. Such a pool is exactly
            # what the panel is for, so show it (as 0 bytes) instead of dropping it.
            if {$size eq "-"} { set size 0 }
            if {$alloc eq "-"} { set alloc 0 }
            set health [string trim $health]
            if {![string is wideinteger -strict $size] || $size < 0 ||
                ![string is wideinteger -strict $alloc] || $alloc < 0} continue
            lappend l [dict create name $name size $size alloc $alloc health $health]
        }
        set pools $l
        emit zfs [snapshot]
    }

    # Called when zpool status has finished. Collect, per pool, the state, the scan
    # text (scrub or resilver progress) and the errors line.
    proc onStatus {out} {
        variable pstat
        set st [dict create]
        set cur ""
        set inscan 0
        foreach line [split $out \n] {
            # A pool: line starts a block; the lines that follow belong to that pool.
            if {[regexp {^\s*pool:\s*(\S+)} $line -> cur]} {
                dict set st $cur [dict create state "" scan "" errors ""]
                set inscan 0
                continue
            }
            if {$cur eq ""} continue
            if {[regexp {^\s*state:\s*(\S+)} $line -> v]} {
                dict set st $cur state $v
                set inscan 0
            } elseif {[regexp {^\s*scan:\s*(.*)$} $line -> v]} {
                dict set st $cur scan $v
                # The scan text continues on the following indented lines (progress,
                # estimated time), so keep appending to it until the next key.
                set inscan 1
            } elseif {[regexp {^\s*errors:\s*(.*)$} $line -> v]} {
                dict set st $cur errors $v
                set inscan 0
            } elseif {[regexp {^\s*config:} $line]} {
                set inscan 0
            } elseif {$inscan && [string trim $line] ne ""} {
                dict set st $cur scan "[dict get $st $cur scan] [string trim $line]"
            }
        }
        set pstat $st
        emit zfs [snapshot]
    }

    # interpret status - turn a pool's status dict into {activity bad}. activity is
    # text such as "scrub 30%" or "resilver paused", or empty; bad is 1 if errors
    # were reported.
    proc interpret {s} {
        set s [dict merge [dict create scan "" errors ""] $s]
        set scan [dict get $s scan]
        set act ""
        # zpool wording: "scrub in progress since ..." and, further on, "29.63% done".
        if {[regexp {(scrub|resilver)\s+in progress} $scan -> kind]} {
            set act $kind
            if {[regexp {([0-9.]+)%\s+done} $scan -> p]} { set act "$kind [format %.0f $p]%" }
        } elseif {[regexp {(scrub|resilver)\s+paused} $scan -> kind]} {
            set act "$kind paused"
        }
        set e [dict get $s errors]
        set bad [expr {$e ne "" && ![regexp -nocase {no known data errors} $e]}]
        return [list $act $bad]
    }

    # Read the ARC (ZFS read cache) statistics from the kernel module's stats file:
    # size, maximum size, and the hit rate over the interval since the previous
    # sample. arc stays empty when ARC is unavailable or switched off.
    proc sampleArc {} {
        variable arc; variable arcPrev
        set f [pget zfs arcstats /proc/spl/kstat/zfs/arcstats]
        if {![pget zfs arc 1] || ![file readable $f]} {
            set arc {}
            return
        }
        array set a {}
        foreach line [split [slurp $f] \n] {
            # Lines are: name, type, value. Only parse the four counters we use.
            if {[regexp {^(size|c_max|hits|misses)\s+\d+\s+(\d+)\s*$} $line -> k v]} {
                set a($k) $v
            }
        }
        if {![info exists a(size)] || ![info exists a(c_max)] || $a(c_max) <= 0} {
            set arc {}
            return
        }
        # Hit rate = hits / (hits + misses) since the previous sample. When nothing
        # was accessed in between, the previous value stays on screen.
        set hit [expr {[dict exists $arc hit] ? [dict get $arc hit] : "-"}]
        if {[info exists a(hits)] && [info exists a(misses)]} {
            if {[llength $arcPrev]} {
                lassign $arcPrev ph pm
                set dh [expr {$a(hits) - $ph}]
                set dm [expr {$a(misses) - $pm}]
                if {$dh >= 0 && $dm >= 0 && $dh + $dm > 0} {
                    set hit [format "%.0f%%" [expr {100.0 * $dh / ($dh + $dm)}]]
                }
            }
            set arcPrev [list $a(hits) $a(misses)]
        }
        set arc [dict create size $a(size) max $a(c_max) hit $hit]
    }

    # ============================ runs on the display ==========================

    # frame   the panel's frame; meters are created inside it on demand
    # layout  what the meters currently represent (pool names, ARC, zpool found);
    #         when it changes the meters are recreated
    variable frame "" layout {__init__}

    proc build {f fa} {
        variable frame; variable layout
        set frame $f
        set layout {__init__}
    }

    # Create the meters when the set of pools changed and update them in place. The
    # text shows usage, or the problem if there is one.
    proc show {data} {
        variable frame; variable layout
        if {$frame eq "" || ![winfo exists $frame]} return
        set pools [dict get $data pools]
        set arc   [dict get $data arc]
        set haveArc [expr {[dict size $arc] > 0}]
        set found [dict get $data found]
        set names [lmap p $pools { dict get $p name }]
        set key [list $names $haveArc $found]
        # Recreate the meters only when the set of pools (or the ARC) changed.
        if {$key ne $layout} {
            foreach ch [winfo children $frame] { destroy $ch }
            set layout $key
            if {![llength $names] && !$haveArc} {
                set c [newCanvas $frame.none [expr {[lineh] + [px 6]}]]
                settext $c t [expr {$found ? "no ZFS pools" : "zpool not found"}] -color dim
                return
            }
            for {set i 0} {$i < [llength $names]} {incr i} { newMeter $frame.p$i }
            if {$haveArc} { newMeter $frame.arc }
        }

        set stale [dict get $data stale]
        set i 0
        foreach p $pools {
            foreach k {name size alloc health activity bad} { set $k [dict get $p $k] }
            set shown $name
            if {[string length $shown] > 12} { set shown "[string range $shown 0 10]\u2026" }
            # An UNAVAIL pool has no size: draw an empty bar and show its state instead.
            set frac [expr {$size > 0 ? min(1.0, max(0.0, double($alloc) / $size)) : 0.0}]
            set pct  [expr {int($frac * 100 + 0.5)}]
            # Bar color by fullness: normal, warm at 80%, red at 90%. Problems below
            # override it.
            set clr [expr {$pct >= 90 ? "crit" : ($pct >= 80 ? "warn" : "fs")}]
            # Priority of the status text: an unhealthy pool, then reported data
            # errors, then stale data, then scrub or resilver activity, then plain
            # usage.
            if {$health ne "ONLINE"} {
                set text "$shown  $health  $pct%"
                set clr crit
            } elseif {$bad} {
                set text "$shown  ERRORS  $pct%"
                set clr crit
            } elseif {$stale} {
                set text "$shown  $pct%  stale"
            } elseif {$activity ne ""} {
                set text "$shown  $pct%  $activity"
            } else {
                set text "$shown  $pct%  [fmtBytes $alloc]/[fmtBytes $size]"
            }
            setMeter $frame.p$i [list [list $frac $clr]] $text
            incr i
        }
        if {$haveArc} {
            set size [dict get $arc size]
            set max  [dict get $arc max]
            setMeter $frame.arc [list [list [expr {min(1.0, double($size) / $max)}] mem]] \
                "ARC  [fmtBytes $size]/[fmtBytes $max]  hit [dict get $arc hit]"
        }
    }
}

# Order 62; -every 10; -default auto lets the monitored machine decide (facts).
tkrellm::register zfs -title "ZFS pools" -order 62 -every 10 -default auto \
    -facts ::tkrellm::p::zfs::facts -collect ::tkrellm::p::zfs::collect \
    -build ::tkrellm::p::zfs::build -show ::tkrellm::p::zfs::show
