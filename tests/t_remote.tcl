# Remote mode through the mock ssh: the agent script is streamed over ssh's stdin, and the
# "remote" side runs in a C locale (tclsh's system encoding is then iso8859-1).
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set ::env(PATH) "$::here/mock:$::env(PATH)"
set ::sshlog /tmp/tk3_ssh.[pid].log
set ::env(MOCK_SSH_LOG) $::sshlog
set ::env(MOCK_REMOTE_LC) C
file delete $::sshlog
set argv [list --no-config --host tester@box --ssh-opt -p --ssh-opt 2222 --plugin-dir $::here/plugins]
set ::weird "line1\nline2 \{unbalanced \\ back\\slash \$dollar \[bracket\] \"quote\r\ttab"
capture_warnings
source $::root/tkrellm.tcl

proc run {} {
    check "connects over (mock) ssh" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    set log [string trim [exec cat $::sshlog]]
    check "ssh command line" {$log eq "-T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 -p 2222 -- tester@box tclsh"} "got: $log"
    check "window title names the host" {[wm title .] eq "tkrellm - tester@box"}
    check "agent reports its host" {[dict get $tkrellm::conn::agentInfo host] eq [info hostname]}
    check "agent runs in a different pid" {[alive [dict get $tkrellm::conn::agentInfo pid]]}
    check "panels appear after hello" {[waitfor {[llength [array names tkrellm::built]] >= 8} 8000]}
    check "all expected panels built (zfs shows because the mock zpool is on PATH)" {[lsort [array names tkrellm::built]] eq [lsort {clock cpu mem net disk fs sys top echo zfs}]} [lsort [array names tkrellm::built]]
    check "status strip hidden when connected" {[lsearch [pack slaves .] .status] < 0}
    check "data keeps flowing" {[waitfor {$::echo_count > 4} 8000]}
    set d $::echo_last
    check "agent really ran with the C locale" {[dict get $d locale] eq "iso8859-1"} [dict get $d locale]
    check "non-ASCII text survives the C locale" {[dict get $d unicode] eq "h\u00e9llo \u03a3 \u2026 \u00fc \u4e2d\u6587"}
    check "newlines, braces, backslashes survive" {[dict get $d weird] eq $::weird}
    check "a 50 KB value survives" {[string length [dict get $d big]] == 50000}
    check "facts with non-ASCII survive" {[dict get $tkrellm::facts echo tag] eq "facts-\u00e9-\u03a3"}
    check "plugin settings reach the agent" {[tkrellm::pset echo greeting "h\u00f3la"; waitfor {[dict get $::echo_last greeting] eq "h\u00f3la"} 6000]}
    check "no warnings" {[llength $::warnings] == 0} $::warnings
    finish
}
after 0 run
