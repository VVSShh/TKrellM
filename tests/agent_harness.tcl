# Stand-in for the display: starts an agent under tclsh, streams it the library and every
# plugin file, subscribes to all plugins and prints what comes back.
#   tclsh tests/agent_harness.tcl ?seconds? ?tclsh-command?
set root [file dirname [file dirname [file normalize [info script]]]]
set secs [expr {$argc > 0 ? [lindex $argv 0] : 4}]
set cmd  [expr {$argc > 1 ? [lindex $argv 1] : "tclsh"}]

proc esc {s} {
    set s [string map [list \\ \\\\ \n \\n \r \\r] $s]
    set map {}
    foreach c [lsort -unique [regexp -all -inline {[^\x20-\x7e]} $s]] {
        scan $c %c n
        lappend map $c [expr {$n > 0xffff ? [format {\U%08x} $n] : [format {\u%04x} $n]}]
    }
    return [string map $map $s]
}
proc unesc {s} { return [subst -nocommands -novariables $s] }
proc slurp {f} { set h [open $f r]; fconfigure $h -encoding utf-8; set d [read $h]; close $h; return $d }

set ch [open "|$cmd 2>@1" r+]
fconfigure $ch -translation lf -buffering full -encoding ascii -blocking 0
puts $ch [list uplevel #0 [slurp $root/lib/agent.tcl]]
puts $ch ::agent::main
set names {}
foreach f [lsort [glob $root/plugins/*.tcl]] {
    puts $ch [esc [list plugin [file tail $f] [slurp $f]]]
    lappend names [file rootname [file tail $f]]
}
puts $ch [esc [list config {net {exclude {^(lo)$}}}]]
puts $ch [esc [list hello]]
puts $ch [esc [list subscribe $names]]
puts $ch [esc [list interval 1000]]
flush $ch

array set bytes {}; array set count {}; array set sample {}; set beats 0; set bytesAll 0
fileevent $ch readable {
    while {[gets $ch line] >= 0} {
        if {![string match "@@tk3 *" $line]} { puts "NOISE: $line"; continue }
        set msg [unesc [string range $line 6 end]]
        switch -- [lindex $msg 0] {
            hello { set h [lindex $msg 1]; puts "hello: proto [dict get $h proto] host [dict get $h host] plugins [lsort [dict keys [dict get $h plugins]]]"
                    dict for {n p} [dict get $h plugins] { if {[dict size [dict get $p facts]]} { puts "   facts $n = [dict get $p facts]" } } }
            data  { set n [lindex $msg 1]; incr count($n); incr bytes($n) [string length $line]; incr ::bytesAll [string length $line]; set sample($n) [lindex $msg 2] }
            beat  { incr beats }
            log   { puts "LOG [lindex $msg 1]: [lindex $msg 2]" }
        }
    }
    if {[eof $ch]} { set ::eof 1 }
}
after [expr {$secs * 1000}] { set ::eof 2 }
vwait ::eof
puts "--- after $secs s: $beats beats, [array size count] plugins sent data, $bytesAll bytes total"
foreach n [lsort [array names count]] {
    puts [format "%-6s %2d msgs  %5d bytes   e.g. %s" $n $count($n) $bytes($n) [string range $sample($n) 0 150]]
}
catch {puts $ch [esc [list quit]]; flush $ch}
catch {close $ch write}
after 300 {set ::fin 1}; vwait ::fin
catch {close $ch}
