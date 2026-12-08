# Plugin files with literal UTF-8 text must mean the same thing in the display (which may
# run in a C locale) and in the agent (which receives the file as UTF-8 text).
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set ::env(LC_ALL) C
set argv [list --no-config --plugin-dir $::here/plugins_utf8]
capture_warnings
source $::root/tkrellm.tcl

proc run {} {
    set wantTitle "Caf\u00e9 \u03a3"
    set wantText  "caf\u00e9 \u03a3"
    check "display decoded the literal title as UTF-8" {
        [dict get $tkrellm::reg literal title] eq $wantTitle
    } [dict get $tkrellm::reg literal title]
    check "connects" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    check "the agent decoded the same literal text" {
        [waitfor {[info exists tkrellm::lastData(literal)] &&
                  [dict get $tkrellm::lastData(literal) text] eq $wantText} 8000]
    } [expr {[info exists tkrellm::lastData(literal)]
             ? [dict get $tkrellm::lastData(literal) text] : "missing"}]
    check "the display's own literal is correct too" {
        [dict get $tkrellm::tx(.f_literal.c,t) text] eq "caf\u00e9"
    } [dict get $tkrellm::tx(.f_literal.c,t) text]
    check "no warnings" {[llength $::warnings] == 0} $::warnings
    finish
}
after 0 run
