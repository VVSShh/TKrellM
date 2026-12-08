# Tiny test framework: check, waitfor, settle. Run a test file with
#   xvfb-run -a wish tests/t_xxx.tcl
set ::failures 0
set ::checks 0
proc check {name cond {detail ""}} {
    incr ::checks
    if {[catch {uplevel 1 [list expr $cond]} v]} {
        incr ::failures
        puts "FAIL  $name   $detail (condition error: $v)"
    } elseif {$v} {
        puts "ok    $name"
    } else {
        incr ::failures
        puts "FAIL  $name   $detail"
    }
}
# Wait (running the event loop) until cond is true, at most ms milliseconds. A condition
# error (for example a variable that does not exist yet) counts as false, not as an
# abort of the whole test.
proc waitfor {cond {ms 10000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $end} {
        if {![catch {uplevel 1 [list expr $cond]} v] && $v} { return 1 }
        set ::__w 0
        after 50 {set ::__w 1}
        vwait ::__w
    }
    return 0
}
proc settle {ms} { set ::__s 0; after $ms {set ::__s 1}; vwait ::__s }
proc alive {pid} { expr {![catch {exec kill -0 $pid}]} }
proc finish {} {
    puts "== [expr {$::failures ? "$::failures of $::checks FAILED" : "all $::checks passed"}]"
    catch {tkrellm::conn::stop 1}
    exit [expr {$::failures ? 1 : 0}]
}
# Collect everything the program writes to stderr (warnings) instead of printing it. Call
# before sourcing tkrellm.tcl so that messages printed while it loads are caught too.
set ::warnings {}
proc capture_warnings {} {
    rename ::puts ::tk_puts_orig
    proc ::puts {args} {
        if {[llength $args] >= 2 && [lindex $args end-1] eq "stderr"} {
            lappend ::warnings [lindex $args end]
            return
        }
        tailcall ::tk_puts_orig {*}$args
    }
}
proc bgerror {m} { puts "BGERROR: $m\n$::errorInfo"; incr ::failures }
set ::here [file dirname [file normalize [info script]]]
set ::root [file dirname $::here]
