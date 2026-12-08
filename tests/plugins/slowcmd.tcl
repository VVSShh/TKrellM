# Test plugin: a command that hangs, to test async, the stale flag and cleanup.
namespace eval ::tkrellm::p::slowcmd {
    namespace path ::tkrellm
    proc collect {dt} {
        async slowcmd {sleep 31337} ::tkrellm::p::slowcmd::done 60
        return [dict create stale [asyncStale slowcmd 1]]
    }
    proc done {out} {}
    variable c ""
    proc build {f facts} { variable c; set c [newCanvas $f.c [px 18]]; settext $c t "slowcmd" }
    proc show {data} { set ::slowcmd_last $data }
}
tkrellm::register slowcmd -title Slowcmd -order 96 -default 0 \
    -collect ::tkrellm::p::slowcmd::collect \
    -build ::tkrellm::p::slowcmd::build -show ::tkrellm::p::slowcmd::show
