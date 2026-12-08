# its collector raises an error, and a second one blocks the agent for 400 ms
namespace eval ::tkrellm::p::collecterr {
    proc collect {dt} { error "collector exploded" }
    proc build {f facts} {}
}
tkrellm::register collecterr -build ::tkrellm::p::collecterr::build -collect ::tkrellm::p::collecterr::collect
namespace eval ::tkrellm::p::blocker {
    proc collect {dt} { after 400; return [dict create ok 1] }
    proc build {f facts} {}
}
tkrellm::register blocker -build ::tkrellm::p::blocker::build -collect ::tkrellm::p::blocker::collect
