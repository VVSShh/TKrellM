# Test plugin: a background command with a one-second timeout. -every 60 keeps the
# collector from starting another one while the test waits for the timer to kill it.
namespace eval ::tkrellm::p::timeoutcmd {
    namespace path ::tkrellm
    variable n 0
    proc collect {dt} {
        variable n
        incr n
        async timeoutcmd {sleep 31338} ::tkrellm::p::timeoutcmd::done 1
        return [dict create n $n stale [asyncStale timeoutcmd 3]]
    }
    proc done {out} {}
    variable c ""
    proc build {f facts} {
        variable c
        set c [newCanvas $f.c [px 18]]
        settext $c t "timeoutcmd"
    }
    proc show {data} { set ::timeoutcmd_last $data }
}
tkrellm::register timeoutcmd -title Timeoutcmd -order 97 -default 0 -every 60 \
    -collect ::tkrellm::p::timeoutcmd::collect \
    -build ::tkrellm::p::timeoutcmd::build -show ::tkrellm::p::timeoutcmd::show
