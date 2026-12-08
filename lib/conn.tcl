# tkrellm connection manager (display side)
#
# The display never reads /proc itself. It starts an AGENT - lib/agent.tcl running under a
# plain tclsh - and talks to it over a pipe:
#
#   this machine     tclsh                               (a local pipe)
#   another machine  ssh ... host tclsh                  (the ssh connection is the pipe)
#
# Either way the display streams the agent's code and all plugin files into the tclsh's
# stdin, so nothing is installed on the monitored machine except tclsh, and the agent
# always matches the display. After that the same two pipes carry the protocol (described
# at the top of lib/agent.tcl). This file starts the process, sends the code, reads the
# agent's messages, notices when the agent goes silent, and reconnects with a growing delay.
#
# States:  idle -> connecting -> connected -> lost -> (retry) connecting ...
#
# The rest of the program is told about events through three commands in ::tkrellm:
#   onHello info      the agent is ready; info has its host name and every plugin's facts
#   onData name data  a plugin's collect result arrived
#   connChanged       the state or the status text changed

namespace eval ::tkrellm::conn {
    variable state idle       ;# idle | connecting | connected | lost
    variable chan ""          ;# read end: the agent's stdout and stderr
    variable wchan ""         ;# write end: the agent's stdin
    variable pids {}          ;# process id(s) of the agent command (ssh or tclsh)
    variable attempt 0        ;# failed attempts in a row (drives the retry delay)
    variable retryId ""       ;# pending retry timer
    variable retryAt 0        ;# when it fires (ms)
    variable watchId ""       ;# the once-a-second watchdog
    variable startedAt 0      ;# when this attempt began (ms)
    variable lastRx 0         ;# when the last message arrived (ms)
    variable diag {}          ;# last lines the process printed that are not messages
    variable reason ""        ;# why the last connection ended
    variable agentInfo {}     ;# the agent's hello dict
    variable sentSubs {__none__}
    variable sentInterval 0
}

# ------------------------------------------------------------------ codec
# The wire is pure ASCII on one line per message; see lib/agent.tcl. These two procs are
# the same as the agent's.

proc ::tkrellm::conn::esc {s} {
    set s [string map [list \\ \\\\ \n \\n \r \\r] $s]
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
proc ::tkrellm::conn::unesc {s} { return [subst -nocommands -novariables $s] }

# ---------------------------------------------------------------- starting

# The tclsh to run on this machine: the tclsh setting, else the first of the usual names on
# PATH, else one next to the running wish.
proc ::tkrellm::conn::findTclsh {} {
    foreach n {tclsh tclsh8.6 tclsh8.7 tclsh9.0} {
        set p [auto_execok $n]
        if {$p ne ""} { return [lindex $p 0] }
    }
    set dir [file dirname [info nameofexecutable]]
    foreach n {tclsh tclsh8.6 tclsh8.7 tclsh9.0} {
        set p [file join $dir $n]
        if {[file executable $p]} { return $p }
    }
    return ""
}

# The command that starts the agent. For another machine ssh is run without a terminal
# and without password prompts (a window cannot answer them: use keys or an agent). Dead
# links are detected within about 15 s. Extra ssh options come from the sshopts setting.
# "--" keeps a host name from being read as an option.
proc ::tkrellm::conn::command {} {
    set host  $::tkrellm::cfg(host)
    set tclsh $::tkrellm::cfg(tclsh)
    if {$host eq ""} {
        if {$tclsh eq ""} { set tclsh [findTclsh] }
        if {$tclsh eq ""} { error "tclsh not found - install Tcl or set the tclsh option" }
        return [list $tclsh]
    }
    if {$tclsh eq ""} { set tclsh tclsh }
    set opts [list ssh -T -o BatchMode=yes -o ConnectTimeout=10 \
        -o ServerAliveInterval=5 -o ServerAliveCountMax=3]
    # Optional connection sharing: a reconnect after a lost link does not have to do
    # key exchange and authentication again. Off by default (it needs a writable ~/.ssh).
    if {$::tkrellm::cfg(sshpersist)} {
        if {[info exists ::env(HOME)] && $::env(HOME) ne ""} {
            set dir [file join $::env(HOME) .ssh]
            if {![file isdirectory $dir]} {
                catch { file mkdir $dir }
                catch { file attributes $dir -permissions 0700 }
            }
            if {[file isdirectory $dir] && [file writable $dir]} {
                lappend opts -o ControlMaster=auto \
                    -o [list "ControlPath=[file join $dir tkrellm-%C]"] \
                    -o ControlPersist=60
            } else {
                ::tkrellm::warn "sshpersist: cannot write $dir; continuing without sharing"
            }
        } else {
            ::tkrellm::warn "sshpersist is on but HOME is not set; continuing without it"
        }
    }
    return [concat $opts $::tkrellm::cfg(sshopts) -- [list $host] [list $tclsh]]
}

# Human-readable name of the machine being watched.
proc ::tkrellm::conn::label {} {
    set h $::tkrellm::cfg(host)
    return [expr {$h eq "" ? "this machine" : $h}]
}

# Start (or restart) the connection to the machine in the host setting. The process gets two
# pipes of its own: stdin from us, and stdout plus stderr to us. Keeping reading and writing
# on separate channels means a failed write (the process died) can never hide what the
# process printed before dying, such as ssh's "Permission denied".
proc ::tkrellm::conn::start {} {
    variable state; variable chan; variable wchan; variable pids; variable retryId
    variable startedAt; variable diag; variable watchId; variable sentSubs; variable sentInterval
    after cancel $retryId
    stopProcess
    set diag {}
    set state connecting
    set startedAt [::tkrellm::nowms]
    if {[catch {command} argv]} { lost $argv; return }
    lassign [chan pipe] inR inW
    lassign [chan pipe] outR outW
    if {[catch {exec {*}$argv <@$inR >@$outW 2>@$outW &} p]} {
        foreach c [list $inR $inW $outR $outW] { catch {close $c} }
        lost "cannot start [lindex $argv 0]: $p"
        return
    }
    # The child has its own copies of these two ends; closing ours lets end-of-file reach
    # both sides when either process goes away.
    close $inR
    close $outW
    set pids $p
    set chan $outR
    set wchan $inW
    fconfigure $inW  -blocking 0 -buffering full -translation lf -encoding utf-8
    fconfigure $outR -blocking 0 -translation lf -encoding utf-8
    fileevent $outR readable [list ::tkrellm::conn::readable $outR]
    set sentSubs {__none__}
    set sentInterval 0
    if {[catch {bootstrap} err]} { lost "cannot send the agent: $err"; return }
    after cancel $watchId
    set watchId [after 1000 ::tkrellm::conn::watch]
    changed
}

# Stream the agent to the process: its code as one tclsh command, then ::agent::main which
# takes over stdin, then the protocol messages that configure it. The plugin files go
# along, so custom plugins work on the monitored machine without installing anything. If
# the process has already died the writes fail quietly; the read side then reports why.
proc ::tkrellm::conn::bootstrap {} {
    variable wchan
    set lib [::tkrellm::readfile [file join $::tkrellm::home lib agent.tcl]]
    if {$lib eq ""} { error "lib/agent.tcl is missing or empty" }
    if {[regexp {[^\x00-\x7f]} $lib]} { error "lib/agent.tcl must be pure ASCII" }
    catch {
        puts $wchan [list uplevel #0 $lib]
        puts $wchan ::agent::main
    }
    wr [list config [array get ::tkrellm::pcfg]]
    foreach item $::tkrellm::pluginSrc {
        lassign $item label text
        wr [list plugin $label $text]
    }
    wr [list hello]
    sync
}

# ----------------------------------------------------------------- sending

# wr message - send one protocol message. Returns 1 on success. A failed write is not an
# error by itself: it means the process is gone, and the read side (which sees the end of
# file, and whatever the process said last) decides what to report.
proc ::tkrellm::conn::wr {msg} {
    variable wchan
    if {$wchan eq ""} { return 0 }
    if {[catch {puts $wchan [esc $msg]; flush $wchan}]} { return 0 }
    return 1
}

# The plugins the agent should collect for: the visible panels, or none while the window is
# minimized (nothing could be shown, so the monitored machine is left alone).
proc ::tkrellm::conn::wanted {} {
    set st [wm state .]
    if {$st eq "iconic" || $st eq "withdrawn"} { return {} }
    set subs {}
    foreach name [::tkrellm::panelOrder] {
        if {$::tkrellm::show($name)} { lappend subs $name }
    }
    return $subs
}

# Tell the agent what to collect and how often, if that changed. Called whenever the set of
# visible panels or the interval may have changed, and once a second by the watchdog (which
# is how minimizing and restoring the window are noticed).
proc ::tkrellm::conn::sync {} {
    variable state; variable sentSubs; variable sentInterval
    if {$state ne "connecting" && $state ne "connected"} return
    set subs [wanted]
    if {$subs ne $sentSubs && [wr [list subscribe $subs]]} { set sentSubs $subs }
    set iv $::tkrellm::cfg(interval)
    if {$iv != $sentInterval && [wr [list interval $iv]]} { set sentInterval $iv }
}

# Send the plugin settings again (after a pset); the monitored machine's collectors read
# them with pget.
proc ::tkrellm::conn::sendConfig {} {
    variable state
    if {$state eq "connecting" || $state eq "connected"} {
        wr [list config [array get ::tkrellm::pcfg]]
    }
}

# --------------------------------------------------------------- receiving

# fileevent handler: read every complete line the agent has printed.
proc ::tkrellm::conn::readable {ch} {
    variable chan
    if {$ch ne $chan} { catch {close $ch}; return }
    while {1} {
        if {[catch {gets $ch line} n]} { lost [why "read error: $n"]; return }
        if {$n < 0} break
        handleLine $line
        if {$chan ne $ch} return          ;# the connection was dropped inside the handler
    }
    if {[eof $ch]} {
        lost [why [expr {$::tkrellm::conn::state eq "connecting" ? "the connection could not be established" : "the connection closed"}]]
    }
}

# Why did the connection end? The last thing the process printed (ssh prints errors such as
# "Permission denied", the shell prints "tclsh: not found") is the best explanation; if it
# printed nothing, use the given default.
proc ::tkrellm::conn::why {default} {
    variable diag
    if {[llength $diag]} { return [lindex $diag end] }
    return $default
}

# One line from the agent. Lines that are not protocol messages (a login banner, an error
# from ssh or tclsh) are kept for the status display.
proc ::tkrellm::conn::handleLine {line} {
    variable lastRx; variable diag
    if {[string range $line 0 5] ne "@@tk3 "} {
        lappend diag [string trim $line]
        if {[llength $diag] > 8} { set diag [lrange $diag end-7 end] }
        changed
        return
    }
    set lastRx [::tkrellm::nowms]
    if {[catch {unesc [string range $line 6 end]} msg]} return
    # A handler must not be able to break the fileevent loop (a malformed hello would
    # otherwise end in a bgerror and leave the connection half set up).
    if {[catch {
        switch -- [lindex $msg 0] {
            hello { onHello [lindex $msg 1] }
            data  { ::tkrellm::onData [lindex $msg 1] [lindex $msg 2] }
            beat  { }
            log   { ::tkrellm::agentLog [lindex $msg 1] [lindex $msg 2] }
        }
    } err]} {
        ::tkrellm::warn "connection: ignoring bad message: $err"
    }
}

# The agent is up. A protocol mismatch cannot happen (the display sends the agent) unless
# something replaced it on the way, so treat it as an error.
proc ::tkrellm::conn::onHello {info} {
    variable state; variable attempt; variable agentInfo
    if {[dict get $info proto] != 3} { lost "agent speaks protocol [dict get $info proto], expected 3"; return }
    set agentInfo $info
    set state connected
    set attempt 0
    ::tkrellm::onHello $info
    changed
}

# ------------------------------------------------------------ watchdog, loss

# Once a second: give up on an attempt that gets no answer, drop a connection that went
# silent (the agent sends a beat every tick, so silence means a dead link), and keep the
# subscription in step with the window state.
proc ::tkrellm::conn::watch {} {
    variable state; variable startedAt; variable lastRx; variable watchId
    set now [::tkrellm::nowms]
    if {$state eq "connecting" && $now - $startedAt > 25000} {
        lost "no answer from the agent after 25 s"
    } elseif {$state eq "connected"} {
        set limit [expr {max(6000, 3 * $::tkrellm::cfg(interval) + 2000)}]
        if {$now - $lastRx > $limit} {
            lost "no data for [expr {($now - $lastRx) / 1000}] s"
        } else {
            sync
        }
    }
    changed                              ;# refreshes the retry countdown
    set watchId [after 1000 ::tkrellm::conn::watch]
}

# The connection is gone or never came up: record why, schedule a retry (1, 2, 4, 8, 16, then
# every 30 s), and tell the UI.
proc ::tkrellm::conn::lost {why} {
    variable state; variable attempt; variable retryId; variable retryAt; variable reason
    stopProcess
    set state lost
    set reason $why
    incr attempt
    set delay [expr {min(30, 1 << min(5, $attempt - 1))}]
    # A little jitter keeps several windows from reconnecting in lockstep.
    set delayMs [expr {$delay * 1000 + int(rand() * 250)}]
    set retryAt [expr {[::tkrellm::nowms] + $delayMs}]
    after cancel $retryId
    set retryId [after $delayMs ::tkrellm::conn::start]
    changed
}

# End the process. The agent is asked to quit and its stdin is closed; it then kills its own
# background commands and exits (it also does that by itself when stdin closes). A process
# that is still there after 2 s is killed. With now set (the program is exiting) the wait is
# shorter and blocking: up to 1 s for the agent to clean up, then it is killed at once, so
# quitting never leaves the agent's background commands behind.
proc ::tkrellm::conn::stopProcess {{now 0}} {
    variable chan; variable wchan; variable pids
    if {$chan eq "" && $wchan eq ""} return
    set r $chan
    set w $wchan
    set p $pids
    set chan ""
    set wchan ""
    set pids {}
    catch { fileevent $r readable {} }
    catch { puts $w [esc [list quit]]; flush $w }
    catch { close $w }
    if {$now} {
        set end [expr {[::tkrellm::nowms] + 1000}]
        while {[::tkrellm::nowms] < $end && [anyAlive $p]} { after 20 }
        # No time left for another grace period on exit: do not leave a stuck agent.
        reap $r $p 1
    } else {
        after 2000 [list ::tkrellm::conn::reap $r $p]
    }
}

# True if any of the processes still exists.
proc ::tkrellm::conn::anyAlive {pids} {
    foreach p $pids { if {![catch {exec kill -0 $p}]} { return 1 } }
    return 0
}

# Kill a process that did not exit by itself, and release its channel. With hard set
# (program exit) skip the TERM grace period; otherwise escalate to KILL after a second.
proc ::tkrellm::conn::reap {ch pids {hard 0}} {
    set alive {}
    foreach p $pids {
        if {[anyAlive [list $p]]} {
            lappend alive $p
            catch {exec kill $p}
        }
    }
    if {[llength $alive]} {
        if {$hard} {
            foreach p $alive { catch {exec kill -9 $p} }
        } else {
            after 1000 [list ::tkrellm::conn::reapHard $alive]
        }
    }
    catch { close $ch }
}

proc ::tkrellm::conn::reapHard {pids} {
    foreach p $pids {
        if {[anyAlive [list $p]]} { catch {exec kill -9 $p} }
    }
}

# Stop everything (program exit, or before switching to another machine).
proc ::tkrellm::conn::stop {{now 0}} {
    variable state; variable retryId; variable watchId
    after cancel $retryId
    after cancel $watchId
    stopProcess $now
    set state idle
}

# ------------------------------------------------------------------ status

# Text for the status strip: empty while everything is fine. The last line the process
# printed is shown too, unless it already is the reason.
proc ::tkrellm::conn::status {} {
    variable state; variable diag; variable reason; variable retryAt
    set extra ""
    if {[llength $diag]} {
        set last [string range [lindex $diag end] 0 120]
        if {$state ne "lost" || $last ne $reason} { set extra "\n$last" }
    }
    switch -- $state {
        connecting { return "Connecting to [label]...$extra" }
        lost {
            set secs [expr {max(0, int(($retryAt - [::tkrellm::nowms] + 999) / 1000))}]
            return "Disconnected from [label]: $reason\nRetrying in $secs s$extra"
        }
    }
    return ""
}

# The status strip and window title should be refreshed.
proc ::tkrellm::conn::changed {} {
    catch { ::tkrellm::connChanged }
}
