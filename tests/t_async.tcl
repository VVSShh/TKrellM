# Background jobs: hiding a panel cancels its command, and every job has its own timeout
# even while the panel stays visible.
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set argv [list --no-config --plugin-dir $::here/plugins]
capture_warnings
source $::root/tkrellm.tcl

proc procs_matching {pattern} {
    set n 0
    foreach f [glob -nocomplain /proc/\[0-9\]*/cmdline] {
        set c [string map [list \0 { }] [tkrellm::readfile $f]]
        if {[string match $pattern $c]} { incr n }
    }
    return $n
}

proc kill_matching {pattern} {
    foreach f [glob -nocomplain /proc/\[0-9\]*/cmdline] {
        set c [string map [list \0 { }] [tkrellm::readfile $f]]
        if {[string match $pattern $c]} {
            regexp {/proc/(\d+)/} $f -> pid
            catch {exec kill -9 $pid}
        }
    }
}

proc run {} {
    kill_matching "sleep 31338*"
    check "clean baseline" {[waitfor {[procs_matching "sleep 31338*"] == 0} 3000]}
    check "connects" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    check "timeoutcmd panel is selectable" {[waitfor {[dict exists $tkrellm::reg timeoutcmd]} 3000]}

    # Hiding a panel cancels the background command that belongs to it.
    set tkrellm::show(timeoutcmd) 1
    tkrellm::togglePanel
    check "background command starts when the panel is shown" {
        [waitfor {[procs_matching "sleep 31338*"] >= 1} 8000]
    } [procs_matching "sleep 31338*"]
    set tkrellm::show(timeoutcmd) 0
    tkrellm::togglePanel
    check "hiding the panel kills its background command" {
        [waitfor {[procs_matching "sleep 31338*"] == 0} 6000]
    } [procs_matching "sleep 31338*"]

    # The per-job timer works while the panel stays visible, even with -every 60.
    set tkrellm::show(timeoutcmd) 1
    tkrellm::togglePanel
    check "command starts again" {[waitfor {[procs_matching "sleep 31338*"] >= 1} 8000]}
    check "the job's own timer kills it" {[waitfor {[procs_matching "sleep 31338*"] == 0} 9000]} [procs_matching "sleep 31338*"]
    check "the timeout is reported once" {
        [waitfor {
            [llength [lsearch -all -glob $::warnings "*async timeoutcmd: command timed out*"]] == 1
        } 3000]
    } $::warnings
    check "the agent and the connection are still alive" {
        $tkrellm::conn::state eq "connected" && [alive [dict get $tkrellm::conn::agentInfo pid]]
    }
    finish
}
after 0 run
