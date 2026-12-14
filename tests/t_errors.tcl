# Broken plugins must be reported (on both sides) and must not take anything else down.
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set argv [list --no-config --plugin-dir $::here/plugins_bad]
capture_warnings
source $::root/tkrellm.tcl

proc count {pattern} { llength [lsearch -all -glob $::warnings $pattern] }

proc run {} {
    check "connects despite broken plugins" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    check "display reports the plugin that fails to load" {[count "*broken.tcl: boom at load*"] >= 1} $::warnings
    check "display explains the removed -sample option" {[count "*uses -sample, which was removed*"] >= 1} $::warnings
    check "agent reports the same load failure" {[waitfor {[count "*agent error: plugin file *broken.tcl: boom at load"] == 1} 5000]} $::warnings
    check "agent explains -sample too" {[count "*agent error: plugin file *oldapi.tcl*-sample was removed*"] == 1} $::warnings
    check "built-in panels are unaffected" {[waitfor {[info exists tkrellm::lastData(cpu)] && [info exists tkrellm::lastData(mem)]} 8000]}
    settle 4500
    check "collector error reported exactly once (not once per tick)" {[count "*collector exploded*"] == 1} [count "*collector exploded*"]
    check "a collector that blocks is reported once" {[count "*blocked the agent*"] == 1} [count "*blocked the agent*"]
    check "the blocking collector still delivers data" {[info exists tkrellm::lastData(blocker)]}
    check "runtime warnings are visible in the window" {
        [waitfor {[lsearch [pack slaves .] .status] >= 0 &&
                  [string match "*agent*" [.status cget -text]]} 5000]
    } [expr {[winfo exists .status] ? [.status cget -text] : "no status"}]

    # A failed -build must not trigger a secondary -show error on onData.
    proc ::bad_build {f fa} { error "build boom" }
    proc ::bad_show {d} { error "show should not run" }
    tkrellm::register badbuild -build ::bad_build -show ::bad_show -default 1
    set tkrellm::lastData(badbuild) {x 1}
    tkrellm::relayout
    tkrellm::onData badbuild {x 2}
    check "failed build marks panel unbuilt and skips show" {
        $tkrellm::built(badbuild) == 0 && [count "*show should not run*"] == 0
    } $::warnings

    # Blank non-protocol lines must not overwrite diag with empty strings.
    set savedDiag $tkrellm::conn::diag
    set tkrellm::conn::diag {}
    tkrellm::conn::handleLine "Permission denied"
    tkrellm::conn::handleLine "   "
    check "blank non-protocol lines are ignored in diag" {$tkrellm::conn::diag eq [list "Permission denied"]} $tkrellm::conn::diag
    set tkrellm::conn::diag $savedDiag

    # Invalid regexes in net/disk settings warn once instead of crashing collectors.
    tkrellm::pset net exclude {[unclosed}
    tkrellm::pset disk match {[unclosed}
    check "invalid net exclude regex warns once" {[waitfor {[count "*net: bad exclude*"] == 1} 5000]} $::warnings
    check "invalid disk match regex warns once" {[waitfor {[count "*disk: bad match*"] == 1} 5000]} $::warnings
    finish
}
after 0 run
