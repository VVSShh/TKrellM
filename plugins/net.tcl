# net - receive/transmit history, rates and session totals
#
#   monitored machine   collect  {rx tx rxtot txtot}   (bytes/s and bytes)
#   display             build    stacked receive and transmit bars
#                       show     labels, totals and one new chart sample
#
# Setting (monitored machine):  plugins {net {exclude <regex>}}
namespace eval ::tkrellm::p::net {
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    # prev  {received transmitted} byte counters at the previous sample
    # tot   bytes transferred since the agent started (not since boot)
    variable prev {} tot {rx 0 tx 0}

    proc collect {dt} {
        variable prev; variable tot
        # Interfaces to ignore: loopback and container or VM bridges by default.
        set ex [pget net exclude {^(lo|docker|veth|br-|virbr)}]
        set rx 0
        set tx 0
        foreach line [split [slurp /proc/net/dev] \n] {
            if {![regexp {^\s*([^:\s]+):\s*(.*)$} $line -> ifc rest]} continue
            if {[regexp -- $ex $ifc]} continue
            set fields [lrange [split [string trim $rest]] 0 8]
            if {[llength $fields] < 9} continue
            foreach f [lrange $fields {0 8}] {
                if {![string is wideinteger -strict $f] || $f < 0} continue
            }
            set rx [expr {$rx + [lindex $fields 0]}]
            set tx [expr {$tx + [lindex $fields 8]}]
        }
        set res ""
        if {[llength $prev] && $dt > 0} {
            lassign $prev prx ptx
            # A decrease means a counter reset or interface replacement.  Do not
            # add it to session totals; the reset baseline is retained for next time.
            set drx [expr {$rx >= $prx ? $rx - $prx : 0}]
            set dtx [expr {$tx >= $ptx ? $tx - $ptx : 0}]
            dict incr tot rx $drx
            dict incr tot tx $dtx
            set res [dict create rx [format %.0f [expr {$drx / $dt}]] \
                tx [format %.0f [expr {$dtx / $dt}]] \
                rxtot [dict get $tot rx] txtot [dict get $tot tx]]
        }
        set prev [list $rx $tx]
        return $res
    }

    variable chart ""

    proc build {f fa} {
        variable chart
        set chart [::tkrellm::chart::create $f.net -title Net -series {rx tx} \
            -auto 1 -floor 8192 -maxfmt ::tkrellm::fmtRate -height 52 -lines 3]
    }

    proc show {data} {
        variable chart
        foreach k {rx tx rxtot txtot} { set $k [dict get $data $k] }
        ::tkrellm::chart::configure $chart \
            -labels [list [list "\u25bc [fmtRate $rx]" rx] [list "\u25b2 [fmtRate $tx]" tx]] \
            -foot "\u03a3 \u25bc[fmtBytes $rxtot] \u25b2[fmtBytes $txtot]"
        ::tkrellm::chart::push $chart [list $rx $tx]
    }
}

tkrellm::register net -title Network -order 40 \
    -collect ::tkrellm::p::net::collect \
    -build ::tkrellm::p::net::build -show ::tkrellm::p::net::show
