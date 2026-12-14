# sys - uptime, load, hottest temperature sensor, battery
#
#   monitored machine   collect  {uptime load ?temp? ?bat?}
#                         uptime  seconds        load  {1min 5min 15min}
#                         temp    degrees C      bat   {percent status}
#   display             build    one canvas of label/value rows
#                       show     formats the values into rows
#
# Uptime and load come from /proc (kernel memory, never blocks). Temperature and
# battery come from sysfs, where a misbehaving driver can stall a read for seconds
# or forever, so they are read by a small background command every 10 s (see
# tkrellm::async), each file with its own 3 s limit. If a sensor stalls, the other
# sensors and rows keep updating.
#
# Setting (monitored machine):  plugins {sys {sysfs /path}}  (default /sys)
namespace eval ::tkrellm::p::sys {
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    # sensT     time of the last sensor refresh (they are read every 10 s)
    # sensAt    time of the last successful sensor result (0: never)
    # sens      last known sensor values: a dict with temp and/or bat
    # lastBase  last uptime/load dict, so onSensors can emit fresh sensor data at once
    variable sensT 0 sensAt 0 sens {} lastBase {}

    proc collect {dt} {
        variable sensT; variable sensAt; variable sens; variable lastBase
        set d [dict create load [lrange [slurp /proc/loadavg] 0 2]]
        set up [lindex [slurp /proc/uptime] 0]
        if {$up ne ""} { dict set d uptime [expr {int($up)}] }
        set lastBase $d

        set now [nowms]
        # dt == 0 on first collect or after the panel was hidden (which cancelled any
        # in-flight sensor job): refresh immediately instead of waiting out the 10 s timer.
        if {$dt == 0 || !$sensT || $now - $sensT >= 10000} {
            set sensT $now
            # Where sysfs is mounted; a setting so it can point at a test tree.
            set root [pget sys sysfs /sys]
            set files [concat [glob -nocomplain $root/class/thermal/thermal_zone*/temp] \
                              [glob -nocomplain $root/class/hwmon/hwmon*/temp1_input]]
            # Only the first battery is shown.
            set bat [lindex [lsort [glob -nocomplain $root/class/power_supply/BAT*]] 0]
            if {$bat ne ""} { lappend files $bat/capacity $bat/status }
            if {[llength $files]} {
                # Prints "<path><TAB><first line>" per file. Every file is read in its
                # own subshell with a 3 s limit (when `timeout` exists), so one stalled
                # sensor neither delays the others nor leaves a process behind.
                set script {
                    T=; command -v timeout >/dev/null 2>&1 && T="timeout 3"
                    for f in "$@"; do
                        ( v=$($T head -n 1 "$f" 2>/dev/null); printf '%s\t%s\n' "$f" "$v" ) &
                    done
                    wait
                }
                async sys [list sh -c $script sh {*}$files] ::tkrellm::p::sys::onSensors 15
            }
        }
        set out [dict merge $d $sens]
        # sysfs reads can fail or time out; keep the last known values for a while, but
        # say they are stale instead of pretending they are current forever.
        if {[dict size $sens] && [nowms] - $sensAt > 35000} { dict set out stale 1 }
        return $out
    }

    # Called when the sensor read has finished. Every output line is a file path and
    # its first line, separated by a tab. A sensor that timed out has an empty value.
    proc onSensors {out} {
        variable sens; variable sensAt; variable lastBase
        set tmax ""
        set cap ""
        set st ""
        foreach line [split $out \n] {
            set f [split $line \t]
            if {[llength $f] < 2} continue
            lassign $f path val
            set val [string trim $val]
            if {[regexp {/temp1_input$|/thermal_zone[0-9]+/temp$} $path]} {
                # Several temperature sensors may exist; the hottest one is the number
                # worth watching.
                if {[string is integer -strict $val] && ($tmax eq "" || $val > $tmax)} {
                    set tmax $val
                }
            } elseif {[regexp {/capacity$} $path]} {
                set cap $val
            } elseif {[regexp {/status$} $path]} {
                set st [string tolower $val]
            }
        }
        set s [dict create]
        if {$tmax ne ""} { dict set s temp [expr {$tmax / 1000.0}] }
        if {[string is integer -strict $cap]} { dict set s bat [list $cap $st] }
        # A completely empty result (all reads failed) keeps the previous values; the
        # stale flag above then tells the truth.
        if {[dict size $s] == 0 && [dict size $sens] > 0} return
        set sens $s
        set sensAt [nowms]
        if {[dict size $lastBase]} { emit sys [dict merge $lastBase $sens] }
    }

    # ============================ runs on the display ==========================

    # c  the canvas with the label/value rows
    variable c ""

    proc build {f fa} {
        variable c
        set c [newCanvas $f.c [expr {[lineh] * 2 + [px 10]}]]
    }

    proc show {data} {
        variable c
        set r {}
        set stale [dict exists $data stale]
        if {[dict exists $data uptime]} {
            set s [dict get $data uptime]
            lappend r [list Uptime [format "%dd %02d:%02d" [expr {$s / 86400}] \
                [expr {$s % 86400 / 3600}] [expr {$s % 3600 / 60}]]]
        } else {
            lappend r [list Uptime n/a]
        }
        lappend r [list Load [join [dict get $data load] "  "]]
        if {[dict exists $data temp]} {
            set t [dict get $data temp]
            set txt [format "%.0f\u00b0C" $t]
            if {$stale} { append txt "  stale" }
            lappend r [list Temp $txt [expr {$stale ? "dim" : [heat [expr {($t - 30) * 2.0}]]}]]
        }
        if {[dict exists $data bat]} {
            lassign [dict get $data bat] cap st
            set txt "$cap%  $st"
            if {$stale} { append txt "  stale" }
            lappend r [list Battery $txt [expr {$stale ? "dim" : ($cap < 15 ? "crit" : "text")}]]
        }
        rows $c $r
    }
}

# Order 70: the last of the built-in panels.
tkrellm::register sys -title System -order 70 \
    -collect ::tkrellm::p::sys::collect \
    -build ::tkrellm::p::sys::build -show ::tkrellm::p::sys::show
