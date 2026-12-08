# Test plugin with literal non-ASCII text in the file (not \u escapes). The display and
# the agent must decode the same UTF-8 bytes even when the display runs in a C locale.
namespace eval ::tkrellm::p::literal {
    namespace path ::tkrellm
    proc collect {dt} { return [dict create text "café Σ"] }
    variable c ""
    proc build {f facts} {
        variable c
        set c [newCanvas $f.c [px 18]]
        settext $c t "café"
    }
    proc show {data} { set ::literal_last [dict get $data text] }
}
tkrellm::register literal -title "Café Σ" -order 98 \
    -collect ::tkrellm::p::literal::collect \
    -build ::tkrellm::p::literal::build -show ::tkrellm::p::literal::show
