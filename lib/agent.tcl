# tkrellm agent runtime
#
# This script runs under a plain tclsh (no Tk, no X) on the MONITORED machine. The
# display streams it, followed by the plugin files, over a pipe (locally) or over ssh
# (remotely), so nothing has to be installed on the monitored machine except tclsh and
# the monitored machine always runs exactly the code that matches the display.
#
# How it is started: the display writes this file as one tclsh command, then the command
# ::agent::main. main takes over stdin and runs the event loop; from then on stdin
# carries protocol messages and stdout carries the replies.
#
# PROTOCOL (both directions): one message per line, pure ASCII.
#   A message is a Tcl list, escaped by esc so it fits on one line and survives any
#   locale or terminal: backslash, newline and carriage return are written as \\ \n \r
#   and every non-ASCII character as \uXXXX. unesc reverses it.
#
#   display -> agent   plugin NAME TEXT   load a plugin file (source text)
#                      config DICT        plugin settings (what pget reads)
#                      hello              reply with the plugin facts, start working
#                      subscribe LIST     plugins to collect (the visible panels)
#                      interval MS        collection period
#                      quit
#   agent -> display   hello DICT         protocol version, host name, plugin facts
#                      data NAME DICT     one collect result
#                      beat SEQ           sent every tick, so silence means trouble
#                      log LEVEL TEXT     a warning or error worth showing
#   Every agent line starts with "@@tk3 ", so stray output from a login script or a
#   shell banner cannot be mistaken for a message.
#
# NOTE: this file must stay pure ASCII.

namespace eval ::tkrellm {
    # Marks the agent environment (plugin files can test it).
    variable agent 1
    # Collector registry: plugin name -> dict (collect facts every).
    variable reg [dict create]
    # Plugin settings sent by the display; pget reads them.
    variable pcfg [dict create]
    # Background commands, see async.
    variable jobs  [dict create]
    variable stuck [dict create]
    # How much output one background command may produce before it is cancelled.
    variable maxbuf 4194304
    # Keys whose last timeout was already reported (not once per collect).
    variable asyncWarned; array set asyncWarned {}
}

namespace eval ::agent {
    variable version 3.0
    variable proto 3
    variable done 0           ;# set to 1 to leave the event loop
    variable ready 0          ;# 1 once hello has been answered
    variable subs {}          ;# subscribed plugin names
    variable interval 1000    ;# ms between ticks
    variable last             ;# plugin name -> time (ms) of its previous collect
    array set last {}
    variable afterId ""
    variable seq 0
    variable errSeen          ;# report each plugin's errors once, not once per tick
    array set errSeen {}
    variable slowSeen
    array set slowSeen {}
    # Monotonic-enough millisecond clock (a backward clock step must not stall timers).
    variable monoLast 0
    # setsid, if available, makes every background command its own process group.
    variable setsid ""
    # 1 during tick, so data/beat lines are flushed together in a single write.
    variable batching 0
}

proc ::agent::nowms {} {
    variable monoLast
    set t [clock milliseconds]
    if {$t < $monoLast} { set t $monoLast } else { set monoLast $t }
    return $t
}

# ------------------------------------------------------------------ codec
# Wire escaping lives in lib/codec.tcl (streamed right before this file).
interp alias {} ::agent::esc   {} ::tkrellm::codec::esc
interp alias {} ::agent::unesc {} ::tkrellm::codec::unesc

# send type args... - write one message to the display. During a tick, lines stay in the
# full-buffered stdout channel until flushOut sends the whole tick in one write / SSH packet.
# A closed stdout means the display is gone, so stop.
proc ::agent::send {args} {
    variable batching
    if {[catch {puts stdout "@@tk3 [esc $args]"}]} { set ::agent::done 1; return }
    if {!$batching} { flushOut }
}

proc ::agent::flushOut {} {
    if {[catch {flush stdout}]} { set ::agent::done 1 }
}

# log level text - tell the display about a problem (always flushed immediately).
proc ::agent::log {level text} {
    if {[catch {puts stdout "@@tk3 [esc [list log $level $text]]"; flush stdout}]} {
        set ::agent::done 1
    }
}

# ------------------------------------------- commands available to plugins

# register name ?options? - the agent side of tkrellm::register. Only the options that
# concern the monitored machine are used; the others (-title -order -build -show -default)
# belong to the display and are ignored.
proc ::tkrellm::register {name args} {
    variable reg
    if {![regexp {^[a-z][a-z0-9_]*$} $name]} { error "bad plugin name \"$name\"" }
    set s [dict create collect "" facts "" every 0]
    # -title, -order, -build, -show and -default only concern the display.
    foreach {k v} $args {
        switch -- $k {
            -collect { dict set s collect $v }
            -facts   { dict set s facts $v }
            -every   {
                if {![string is double -strict $v] || $v < 0} {
                    error "register $name: -every must be a non-negative number"
                }
                dict set s every $v
            }
            -title - -order - -build - -show - -default { }
            -sample  { error "plugin $name: -sample was removed in tkrellm 3.0; use -collect and -show" }
            default  { error "register $name: unknown option $k" }
        }
    }
    dict set reg $name $s
}

# nowms - monotonic-enough millisecond clock for plugins on the agent.
proc ::tkrellm::nowms {} { return [::agent::nowms] }

# warn text - a problem worth showing to the user.
proc ::tkrellm::warn {msg} { ::agent::log warn $msg }

# slurp file - the content of a file, or "" if it cannot be read. For /proc and other
# files that do not block; use async for anything that can.
proc ::tkrellm::slurp {path} {
    if {[catch {open $path r} fh]} { return "" }
    fconfigure $fh -encoding utf-8
    if {[catch {read $fh} data]} { set data "" }
    catch {close $fh}
    return $data
}

# pget plugin key default - a plugin setting from the display's settings file.
proc ::tkrellm::pget {plugin key default} {
    variable pcfg
    if {[dict exists $pcfg $plugin] && [dict exists [dict get $pcfg $plugin] $key]} {
        return [dict get [dict get $pcfg $plugin] $key]
    }
    return $default
}

# emit name data - send a collect result to the display at once. For collectors that
# finish later (see async); a collect proc that has its data immediately just returns it.
proc ::tkrellm::emit {name data} { ::agent::send data $name $data }

# ============================================================= background commands
#
# Anything that can block (external commands, network or removable storage, misbehaving
# drivers) must not run inside a collect proc, because the agent is single threaded and
# a blocked collector would silence every panel. Use this instead:
#
#   async key {cmd arg ...} callback ?timeoutSeconds?
#
# Runs the command in the background; when it exits, callback is invoked with its output
# (stdout and stderr merged). One job per key: if the previous one is still running the
# call is ignored. Every job gets its own timer, so a hidden panel's hung command is killed
# at its timeout too, not only when the panel is collected again. A killed command that
# ignores the kill (stuck in the kernel) is remembered, and no new one is started for that
# key until it is gone, so a broken device can never pile up processes. Returns 1 if a
# command was started.
proc ::tkrellm::async {key argv cb {timeout 60}} {
    variable jobs; variable stuck
    if {![string is double -strict $timeout] || $timeout <= 0} { set timeout 60 }
    # A command cancelled earlier that is still alive blocks a restart.
    if {[dict exists $stuck $key]} {
        if {[pidAlive [dict get $stuck $key]]} { return 0 }
        dict unset stuck $key
    }
    # The per-job timer (asyncTimeout) owns the lifetime; a second collect while the
    # job runs must not start another one.
    if {[dict exists $jobs $key]} { return 0 }
    # Use the plugin namespace as the owner, so subscribe can cancel jobs of panels that
    # were just hidden (custom plugins follow the ::tkrellm::p::NAME convention).
    set owner ""
    if {![catch {set ns [uplevel 1 {namespace current}]}]} {
        regexp {^::tkrellm::p::([a-z][a-z0-9_]*)$} $ns -> owner
    }
    set cmd [list {*}$argv]
    if {$::agent::setsid ne ""} { set cmd [list $::agent::setsid {*}$cmd] }
    if {[catch {open "|[list {*}$cmd] 2>@1" r} fh]} { return 0 }
    # Non-blocking, so reading returns whatever is available and the agent never waits
    # for the command.
    fconfigure $fh -blocking 0 -encoding utf-8
    set pid ""
    catch { set pid [lindex [pid $fh] 0] }
    set timer [after [expr {int($timeout * 1000)}] [list ::tkrellm::asyncTimeout $key]]
    dict set jobs $key [list $fh [::agent::nowms] "" $timer $owner $pid $timeout]
    fileevent $fh readable [list ::tkrellm::asyncRead $key $cb]
    return 1
}

# fileevent handler: collect the command's output; at end of file close the pipe and hand
# everything to the callback.
proc ::tkrellm::asyncRead {key cb} {
    variable jobs; variable maxbuf
    if {![dict exists $jobs $key]} return
    lassign [dict get $jobs $key] fh t0 buf timer owner pid timeout
    if {[catch {read $fh} chunk]} { set chunk "" }
    append buf $chunk
    if {[string length $buf] > $maxbuf} {
        set buf [string range $buf 0 [expr {$maxbuf - 1}]]
        append buf "\n"
        ::agent::log warn "async $key: output exceeded [expr {$maxbuf / 1024}] KB; command killed"
        asyncCancel $key
        if {[catch {{*}$cb $buf} err]} { ::agent::log warn "async $key: $err" }
        return
    }
    if {[eof $fh]} {
        dict unset jobs $key
        after cancel $timer
        unset -nocomplain ::tkrellm::asyncWarned($key)
        catch { fileevent $fh readable {} }
        catch { fconfigure $fh -blocking 1 }
        catch { close $fh }                      ;# a non-zero exit status only raises
        if {[catch {{*}$cb $buf} err]} { ::agent::log warn "async $key: $err" }
    } else {
        dict set jobs $key [list $fh $t0 $buf $timer $owner $pid $timeout]
    }
}

# The timer for one job: say so once, then kill the command and everything it started.
proc ::tkrellm::asyncTimeout {key} {
    variable jobs; variable asyncWarned
    if {![dict exists $jobs $key]} return
    if {![info exists asyncWarned($key)]} {
        set asyncWarned($key) 1
        ::agent::log warn "async $key: command timed out and was killed"
    }
    asyncCancel $key
}

# Kill the job for key together with its process group / children and remember its pid in
# stuck, so async will not start another until it has really died.
proc ::tkrellm::asyncCancel {key} {
    variable jobs; variable stuck
    if {![dict exists $jobs $key]} return
    lassign [dict get $jobs $key] fh t0 buf timer owner pid timeout
    dict unset jobs $key
    catch { after cancel $timer }
    catch { fileevent $fh readable {} }
    if {$pid ne ""} {
        signalTree $pid TERM
        dict set stuck $key $pid
        after 2000 [list ::tkrellm::asyncKillHard $key $pid]
    }
    catch { fconfigure $fh -blocking 0 }
    catch { close $fh }
}

# True if the job for key has been running longer than secs, or could not be killed.
proc ::tkrellm::asyncStale {key secs} {
    variable jobs; variable stuck
    if {[dict exists $stuck $key] && [pidAlive [dict get $stuck $key]]} {
        return 1
    }
    if {[dict exists $jobs $key]} {
        return [expr {[::agent::nowms] - [lindex [dict get $jobs $key] 1] > $secs * 1000}]
    }
    return 0
}

# --------------------------------------------------- process cleanup for async jobs

# True if pid exists (a zombie still counts; it will be reaped by close).
proc ::tkrellm::pidAlive {pid} {
    return [expr {$pid > 1 && ![catch {exec kill -0 $pid}]}]
}

# The process group of pid (field 5 of /proc/PID/stat), or "" if unknown.
proc ::tkrellm::procPgrp {pid} {
    set s [slurp /proc/$pid/stat]
    set a [string first "(" $s]
    set b [string last ")" $s]
    if {$a < 0 || $b < $a} { return "" }
    return [lindex [string range $s [expr {$b + 2}] end] 2]
}

# All descendants of pid, from /proc/PID/task/PID/children (Linux), recursively.
proc ::tkrellm::descendants {pid} {
    set out {}
    set f /proc/$pid/task/$pid/children
    if {![file readable $f]} { return {} }
    foreach c [split [slurp $f]] {
        if {![string is integer -strict $c] || $c <= 1} continue
        lappend out $c
        lappend out {*}[descendants $c]
    }
    return $out
}

# signalTree pid sig - signal a command's whole process group and descendants, then the
# command itself. The negative-pid group kill only happens when the command really is a
# group leader (setsid), so it can never hit the agent's own process group.
proc ::tkrellm::signalTree {pid sig} {
    if {$pid eq "" || $pid <= 1} return
    if {[procPgrp $pid] eq $pid} { catch {exec kill -$sig -- -$pid} }
    foreach c [descendants $pid] { catch {exec kill -$sig $c} }
    catch {exec kill -$sig $pid}
}

# After the TERM grace period, make sure a cancelled job is really gone.
proc ::tkrellm::asyncKillHard {key pid {tries 0}} {
    variable stuck
    if {![dict exists $stuck $key] || [dict get $stuck $key] ne $pid} return
    if {![pidAlive $pid]} { dict unset stuck $key; return }
    signalTree $pid KILL
    # Keep the key blocked while the process really exists; async clears it when a later
    # call finds the pid gone. A few retries catch a process that ignores TERM.
    if {[pidAlive $pid] && $tries < 5} {
        after 1000 [list ::tkrellm::asyncKillHard $key $pid [expr {$tries + 1}]]
    }
}

# ------------------------------------------------------------ the agent proper

# Load one plugin file. A plugin that fails to load is reported and skipped; it cannot
# stop the others.
proc ::agent::loadplugin {label text} {
    if {[catch {uplevel #0 $text} err]} { log error "plugin file $label: $err" }
}

# Answer the display's hello: run every plugin's facts command (static information the
# display needs to build its panel, such as the number of CPU cores) and report them.
proc ::agent::hello {} {
    variable proto; variable version; variable ready
    set plugins [dict create]
    dict for {name s} $::tkrellm::reg {
        set facts {}
        set cmd [dict get $s facts]
        if {$cmd ne ""} {
            if {[catch {{*}$cmd} facts]} {
                log warn "plugin $name: facts failed: $facts"
                set facts {}
            }
        }
        dict set plugins $name [dict create facts $facts]
    }
    send hello [dict create proto $proto agent $version host [info hostname] \
        pid [pid] tcl [info patchlevel] plugins $plugins]
    set ready 1
    reschedule
}

# Run the collect command of every subscribed plugin and send what they return. Each
# plugin is told how many seconds passed since its previous collect (0 the first time),
# so rate computations know when they have no previous value.
proc ::agent::tick {} {
    variable subs; variable interval; variable last; variable afterId; variable seq
    variable errSeen; variable slowSeen; variable batching
    set now [nowms]
    # Flush the very first tick per plugin so fast panels populate immediately without
    # waiting for slower ones (e.g. top's /proc scan); batch steady-state ticks into one
    # write / SSH packet.
    set batching [expr {$seq > 0}]
    foreach name $subs {
        if {![dict exists $::tkrellm::reg $name]} continue
        set s [dict get $::tkrellm::reg $name]
        set cmd [dict get $s collect]
        if {$cmd eq ""} continue
        set l [expr {[info exists last($name)] ? $last($name) : 0}]
        set every [dict get $s every]
        # -every: skip the plugin if it was collected less than that many seconds ago
        # (with 100 ms of slack for timer jitter).
        if {$l && $every > 0 && $now - $l + 100 < $every * 1000} continue
        set dt [expr {$l ? ($now - $l) / 1000.0 : 0}]
        set last($name) $now
        set checkSlow [expr {![info exists slowSeen($name)]}]
        if {$checkSlow} { set t0 [clock microseconds] }
        if {[catch {{*}$cmd $dt} res]} {
            if {![info exists errSeen($name)]} {
                set errSeen($name) 1
                log error "plugin $name: collect failed: $res"
            }
            continue
        }
        # A collector that blocks stalls every panel: say so once.
        if {$checkSlow} {
            set ms [expr {([clock microseconds] - $t0) / 1000.0}]
            if {$ms > 250} {
                set slowSeen($name) 1
                log warn [format "plugin %s: collect blocked the agent for %.0f ms - use tkrellm::async for slow commands" $name $ms]
            }
        }
        if {$res ne ""} { send data $name $res }
    }
    incr seq
    send beat $seq
    set batching 0
    flushOut
    # The first tick is followed quickly (300 ms) by a second one, so that rates appear
    # almost immediately instead of after a full interval.
    set afterId [after [expr {$seq == 1 ? 300 : $interval}] ::agent::tick]
}

# Run a tick now (after the subscription or the interval changed) and restart the timer.
proc ::agent::reschedule {} {
    variable afterId; variable ready
    after cancel $afterId
    if {$ready} { set afterId [after 0 ::agent::tick] }
}

# Execute one message from the display. The command word is matched against a fixed list;
# nothing in a message is ever evaluated as a script.
proc ::agent::dispatch {msg} {
    variable subs; variable interval; variable last
    switch -- [lindex $msg 0] {
        plugin    { loadplugin [lindex $msg 1] [lindex $msg 2] }
        config    { set ::tkrellm::pcfg [lindex $msg 1] }
        hello     { hello }
        subscribe {
            set subs [lindex $msg 1]
            # Plugins that are no longer subscribed forget their timing, so they start
            # with dt 0 when they are shown again.
            foreach n [array names last] { if {$n ni $subs} { unset last($n) } }
            # Do not leave a hidden panel's background command running until the agent
            # exits (the shadowed panel is no longer visible, so its data is useless).
            foreach k [dict keys $::tkrellm::jobs] {
                set owner [lindex [dict get $::tkrellm::jobs $k] 4]
                if {$owner ne "" && $owner ni $subs} {
                    ::tkrellm::asyncCancel $k
                }
            }
            reschedule
        }
        interval  {
            set v [lindex $msg 1]
            if {[string is integer -strict $v] && $v >= 100} { set interval $v }
            reschedule
        }
        quit      { set ::agent::done 1 }
        default   { log warn "unknown command [lindex $msg 0]" }
    }
}

# fileevent handler for stdin: read every complete line and execute it.
proc ::agent::onStdin {} {
    while {1} {
        if {[catch {gets stdin line} n]} { set ::agent::done 1; return }
        if {$n < 0} {
            if {[eof stdin]} { set ::agent::done 1 }
            return
        }
        if {[catch {dispatch [unesc $line]} err]} { log error "bad message: $err" }
    }
}

# Kill the background commands that are still running. On exit there is no time for the
# TERM grace period: signal the whole tree with KILL right away.
proc ::agent::shutdown {} {
    foreach k [dict keys $::tkrellm::jobs] { ::tkrellm::asyncCancel $k }
    foreach k [dict keys $::tkrellm::stuck] {
        ::tkrellm::signalTree [dict get $::tkrellm::stuck $k] KILL
    }
}

# Entry point: the last command of the streamed script. Takes over stdin (tclsh has been
# reading its script from it) and runs until the display goes away or says quit.
proc ::agent::main {} {
    # Run background commands in their own session/process group when setsid exists, so
    # a hung command's children can be signalled as a group.
    if {![catch {auto_execok setsid} p] && [llength $p]} {
        set ::agent::setsid [lindex $p 0]
    }
    fconfigure stdin -blocking 0 -translation lf -encoding binary
    fconfigure stdout -translation lf -buffering full
    fileevent stdin readable ::agent::onStdin
    # Messages that arrived in the same read as this command are already buffered.
    onStdin
    vwait ::agent::done
    shutdown
    exit 0
}
