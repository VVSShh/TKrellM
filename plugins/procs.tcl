# procs - process statistics: fork rate chart plus running / thread counts
#
# A companion to the "top" panel. Top shows WHICH processes are busy; this panel
# shows how busy the process table is as a whole:
#
#   Forks     chart of new tasks created per second (a sudden spike usually
#             means a runaway script or a fork bomb)
#   Running   tasks that are runnable right now (what the load average counts)
#   Threads   tasks that currently exist
#
#   monitored machine   collect  {running threads ?forks?}
#   display             build    chart plus a canvas with two text rows
#                       show     feeds both
#
# Both numbers come from procfs, so collecting never blocks. The panel is off by
# default; tick "Process stats" in the right-click menu to show it.
namespace eval ::tkrellm::p::procs {
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    # prevForks  value of the kernel's fork counter at the previous sample ("" until
    #            the first sample, so the first rate is skipped)
    variable prevForks ""

    proc collect {dt} {
        variable prevForks
        set d [dict create]
        # "processes N" in /proc/stat is the number of tasks (processes and
        # threads) created since boot. The change per second is the fork rate.
        if {[regexp {(?:^|\n)processes (\d+)} [slurp /proc/stat] -> n]} {
            if {$prevForks ne "" && $dt > 0} {
                dict set d forks [format %.2f [expr {max(0, $n - $prevForks) / $dt}]]
            }
            set prevForks $n
        }
        # Field 4 of /proc/loadavg looks like "2/412": runnable / existing tasks.
        if {[regexp {^(\d+)/(\d+)$} [lindex [slurp /proc/loadavg] 3] -> running total]} {
            dict set d running $running
            dict set d threads $total
        } else {
            dict set d running "-"
            dict set d threads "-"
        }
        return $d
    }

    # ============================ runs on the display ==========================

    # chart  path of the fork-rate chart canvas
    # rowsC  path of the canvas holding the "Running / Threads" rows
    variable chart "" rowsC ""

    proc build {f fa} {
        variable chart; variable rowsC
        # A history chart that scales itself to the data (-auto 1): the vertical
        # range is never smaller than -floor (5 forks/s), so a quiet system does not
        # turn background noise into a big graph. -maxfmt formats the scale label.
        set chart [::tkrellm::chart::create $f.forks -title "Forks" -series {accent} \
            -auto 1 -floor 5 -height 40 -lines 2 \
            -maxfmt {apply {{v} {format "%.0f/s" $v}}}]
        # A plain canvas for the two text rows; the rows command sets its height.
        set rowsC [newCanvas $f.rows [px 20]]
    }

    proc show {data} {
        variable chart; variable rowsC
        if {[dict exists $data forks]} {
            set rate [dict get $data forks]
            ::tkrellm::chart::configure $chart -labels [list [list [format "%.1f/s" $rate] text]]
            ::tkrellm::chart::push $chart [list $rate]
        }
        rows $rowsC [list [list Running [dict get $data running]] \
                          [list Threads [dict get $data threads]]]
    }
}

# Order 66 puts it after "top" (65) and before "sys" (70); -default 0 keeps it
# hidden until the user enables it.
tkrellm::register procs -title "Process stats" -order 66 -default 0 \
    -collect ::tkrellm::p::procs::collect \
    -build ::tkrellm::p::procs::build -show ::tkrellm::p::procs::show
