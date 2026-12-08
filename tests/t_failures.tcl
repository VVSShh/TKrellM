# Connection failures: refused login, killed agent, silent (stopped) agent, missing tclsh.
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set ::env(PATH) "$::here/mock:$::env(PATH)"
set ::env(MOCK_SSH_FAIL) "Permission denied (publickey)."
set argv [list --no-config --host nobody@nowhere]
capture_warnings
source $::root/tkrellm.tcl

proc run {} {
    check "failed login ends in the lost state" {[waitfor {$tkrellm::conn::state eq "lost"} 8000]}
    set st [tkrellm::conn::status]
    check "status shows ssh's own message" {[string match "*Permission denied (publickey).*" $st]} $st
    check "status shows the retry countdown" {[regexp {Retrying in \d+ s} $st]} $st
    check "status strip is visible" {[lsearch [pack slaves .] .status] >= 0}
    check "no panels while disconnected" {[array size tkrellm::built] == 0}
    check "retries back off (3 attempts within 10 s)" {[waitfor {$tkrellm::conn::attempt >= 3} 10000]} $tkrellm::conn::attempt

    unset ::env(MOCK_SSH_FAIL)
    check "recovers once login works" {[waitfor {$tkrellm::conn::state eq "connected"} 12000]}
    check "attempt counter reset" {$tkrellm::conn::attempt == 0}
    check "status strip hidden again" {[lsearch [pack slaves .] .status] < 0}
    check "panels built" {[waitfor {[llength [array names tkrellm::built]] >= 7} 8000]}

    # ---- agent process killed
    check "chart has history" {[waitfor {[llength $tkrellm::hist(.f_cpu.cpu)] >= 3} 8000]}
    set before [llength $tkrellm::hist(.f_cpu.cpu)]
    set pid [dict get $tkrellm::conn::agentInfo pid]
    exec kill -9 $pid
    check "notices a killed agent" {[waitfor {$tkrellm::conn::state eq "lost"} 5000]}
    check "reconnects by itself" {[waitfor {$tkrellm::conn::state eq "connected"} 12000]}
    check "a new agent process" {[dict get $tkrellm::conn::agentInfo pid] != $pid}
    check "chart history kept across the reconnect" {[waitfor {[llength $tkrellm::hist(.f_cpu.cpu)] > $before} 6000]}

    # ---- agent that stops answering (SIGSTOP): detected by the watchdog
    set pid [dict get $tkrellm::conn::agentInfo pid]
    exec kill -STOP $pid
    check "notices a silent agent (about 7 s)" {[waitfor {$tkrellm::conn::state eq "lost"} 14000]}
    check "reason names the silence" {[string match "no data for*" $tkrellm::conn::reason]} $tkrellm::conn::reason
    catch {exec kill -9 $pid}
    check "recovers after the silent agent" {[waitfor {$tkrellm::conn::state eq "connected"} 14000]}

    # ---- missing tclsh locally
    set tkrellm::cfg(host) ""
    set tkrellm::cfg(tclsh) /nonexistent/tclsh
    tkrellm::conn::start
    check "missing local tclsh is explained" {[waitfor {$tkrellm::conn::state eq "lost"} 5000]}
    check "reason says the command could not be started" {[string match "*cannot start*" $tkrellm::conn::reason]} $tkrellm::conn::reason

    # ---- missing tclsh on the remote machine
    set tkrellm::cfg(host) x@y
    set tkrellm::cfg(tclsh) nosuchtclsh
    tkrellm::conn::start
    check "missing remote tclsh is explained" {[waitfor {$tkrellm::conn::state eq "lost"} 8000]}
    check "reason quotes the shell's message" {[string match "*not found*" $tkrellm::conn::reason]} $tkrellm::conn::reason

    set tkrellm::cfg(tclsh) ""
    set tkrellm::cfg(host) ""
    tkrellm::conn::start
    check "back to the local machine" {[waitfor {$tkrellm::conn::state eq "connected"} 10000]}
    finish
}
after 0 run
