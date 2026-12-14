# tkrellm wire codec (shared by display and agent)
#
# Makes any Tcl list/string safe for one pure-ASCII protocol line across any locale or
# terminal: backslash, newline and carriage return are written as \\ \n \r and every
# non-printable or non-ASCII character as \uXXXX (or \UXXXXXXXX above U+FFFF).
# unesc reverses it without evaluating commands or variables.
#
# NOTE: this file is streamed to the monitored machine before lib/agent.tcl and must stay
# pure ASCII.

namespace eval ::tkrellm::codec {}

proc ::tkrellm::codec::esc {s} {
    # Fast path: printable ASCII without backslashes needs no escaping at all.
    if {![regexp {[^\x20-\x5b\x5d-\x7e]} $s]} { return $s }
    set s [string map [list \\ \\\\ \n \\n \r \\r] $s]
    if {![regexp {[^\x20-\x7e]} $s]} { return $s }
    set map {}
    foreach c [lsort -unique [regexp -all -inline {[^\x20-\x7e]} $s]] {
        scan $c %c n
        # \u takes four hex digits; characters above U+FFFF (Tcl 9 and later) need \U.
        if {$n > 0xffff} {
            lappend map $c [format {\U%08x} $n]
        } else {
            lappend map $c [format {\u%04x} $n]
        }
    }
    return [string map $map $s]
}

proc ::tkrellm::codec::unesc {s} { return [subst -nocommands -novariables $s] }
