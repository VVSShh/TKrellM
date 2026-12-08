# Process lifecycle: agent exit, cleanup of background commands, stale flags, switching
# machines, reloading plugins.
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set ::env(PATH) "$::here/mock:$::env(PATH)"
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
        if {[string match $pattern $c]} { regexp {/proc/(\d+)/} $f -> pid; catch {exec kill $pid} }
    }
}

proc run {} {
    kill_matching "sleep 31337*"
    check "clean baseline: no leftover test processes" {[waitfor {[procs_matching "sleep 31337*"] == 0} 3000]}
    check "connects" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    check "panels built" {[waitfor {[array size tkrellm::built] >= 8} 8000]}

    # ---- restyle keeps the data on screen
    set before [dict get $tkrellm::tx(.f_mem.mem,t) text]
    tkrellm::restyle
    check "rebuilt panel shows data immediately" {[dict get $tkrellm::tx(.f_mem.mem,t) text] ne ""}

    # ---- a hanging background command: stale flag, then cleanup when the agent exits
    set tkrellm::show(slowcmd) 1
    tkrellm::togglePanel
    check "hanging command is running on the agent" {[waitfor {[procs_matching "sleep 31337*"] == 1} 8000]}
    check "its stale flag reaches the display" {[waitfor {[info exists ::slowcmd_last] && [dict get $::slowcmd_last stale]} 8000]}
    set pid [dict get $tkrellm::conn::agentInfo pid]
    tkrellm::conn::stop
    check "agent exits when the display closes the pipe" {[waitfor {![alive $pid]} 5000]}
    check "the agent's background command is killed with it" {[waitfor {[procs_matching "sleep 31337*"] == 0} 5000]} [procs_matching "sleep 31337*"]

    # ---- switching to another machine (mock ssh) and back
    set tkrellm::cfg(host) a@b
    tkrellm::switchHost
    check "chart history cleared on switch" {[array size tkrellm::hist] == 0}
    check "title follows the host" {[wm title .] eq "tkrellm - a@b"}
    check "connects to the other machine" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    check "panels rebuilt for it" {[waitfor {[array size tkrellm::built] >= 8} 8000]}
    set tkrellm::cfg(host) ""
    tkrellm::switchHost
    check "title back to plain" {[wm title .] eq "tkrellm"}
    check "back on this machine" {[waitfor {$tkrellm::conn::state eq "connected" && [array size tkrellm::built] >= 8} 15000]}

    # ---- reload plugins: new agent, new streamed plugin files
    set pid [dict get $tkrellm::conn::agentInfo pid]
    tkrellm::reloadPlugins
    check "reload reconnects" {[waitfor {$tkrellm::conn::state eq "connected" && [dict get $tkrellm::conn::agentInfo pid] != $pid} 15000]}
    check "panels are back after reload" {[waitfor {[array size tkrellm::built] >= 8} 8000]}
    check "the old agent is gone" {[waitfor {![alive $pid]} 5000]}

    # ---- quitting (the exit path kills the agent) must not orphan its background commands
    set tkrellm::show(slowcmd) 1
    tkrellm::togglePanel
    check "hanging command running again" {[waitfor {[procs_matching "sleep 31337*"] == 1} 8000]}
    tkrellm::conn::stop 1
    check "exit path cleans up the agent's background command too" {[procs_matching "sleep 31337*"] == 0} [procs_matching "sleep 31337*"]
    check "no warnings" {[llength $::warnings] == 0} $::warnings
    finish
}
after 0 run
