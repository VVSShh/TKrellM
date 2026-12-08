# Test plugin: sends awkward strings through the wire and reports settings and timing.
namespace eval ::tkrellm::p::echo {
    namespace path ::tkrellm
    variable n 0
    proc facts {} { return [dict create tag "facts-\u00e9-\u03a3"] }
    proc collect {dt} {
        variable n
        incr n
        return [dict create \
            n $n dt $dt \
            unicode "h\u00e9llo \u03a3 \u2026 \u00fc \u4e2d\u6587" \
            weird "line1\nline2 \{unbalanced \\ back\\slash \$dollar \[bracket\] \"quote\r\ttab" \
            big [string repeat "x" 50000] \
            greeting [pget echo greeting none] \
            locale [encoding system]]
    }
    variable c "" fa {}
    proc build {f facts} {
        variable c; variable fa
        set fa $facts
        set c [newCanvas $f.c [px 18]]
        settext $c t "echo" -color dim
    }
    proc show {data} {
        variable c
        set ::echo_last $data
        incr ::echo_count
        if {[winfo exists $c]} { settext $c t "echo [dict get $data n]" }
    }
}
set ::echo_count 0
tkrellm::register echo -title Echo -order 95 \
    -facts ::tkrellm::p::echo::facts -collect ::tkrellm::p::echo::collect \
    -build ::tkrellm::p::echo::build -show ::tkrellm::p::echo::show
