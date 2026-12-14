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
    variable prev {} tot {rx 0 tx 0} exBad ""

    proc collect {dt} {
        variable prev; variable tot; variable exBad
        # Interfaces to ignore: loopback and container or VM bridges by default. A
        # regular expression, changeable in the settings file.
        set defEx {^(lo|docker|veth|br-|virbr)}
        set ex [pget net exclude $defEx]
        if {[catch {regexp -- $ex ""} err]} {
            if {$ex ne $exBad} {
                set exBad $ex
                warn "net: bad exclude \"$ex\": $err"
            }
            set ex $defEx
        }
        set rx 0
        set tx 0
        # Every interface line looks like "eth0: bytes packets errs ...". Field 0
        # after the colon is received bytes, field 8 is transmitted bytes. The first
        # two lines of the file are headers and do not match.
        foreach line [split [slurp /proc/net/dev] \n] {
            if {![regexp {^\s*([^:\s]+):\s*(.*)$} $line -> ifc rest]} continue
            if {[regexp -- $ex $ifc]} continue
            set cols [regexp -all -inline {\S+} $rest]
            set r [lindex $cols 0]
            set t [lindex $cols 8]
            if {![string is wideinteger -strict $r] || ![string is wideinteger -strict $t]} continue
            set rx [expr {$rx + $r}]
            set tx [expr {$tx + $t}]
        }
        set res ""
        # A rate needs a previous reading, so the first call only stores the counters.
        if {[llength $prev] && $dt > 0} {
            lassign $prev prx ptx
            # max(0, ...) guards against counters that go backwards, for example
            # when an interface disappears.
            set drx [expr {max(0, $rx - $prx)}]
            set dtx [expr {max(0, $tx - $ptx)}]
            # Session totals: the sum of the increases since the agent started.
            dict incr tot rx $drx
            dict incr tot tx $dtx
            set res [dict create rx [format %.0f [expr {$drx / $dt}]] \
                tx [format %.0f [expr {$dtx / $dt}]] \
                rxtot [dict get $tot rx] txtot [dict get $tot tx]]
        }
        set prev [list $rx $tx]
        return $res
    }

    # ============================ runs on the display ==========================

    variable chart ""

    # Stacked receive (bottom) and transmit (top) bars, so a bar's height is the total
    # traffic. -auto 1 scales the chart to the traffic, never below 8 KB/s so idle noise
    # does not fill it.
    proc build {f fa} {
        variable chart
        set chart [::tkrellm::chart::create $f.net -title Net -series {rx tx} \
            -auto 1 -floor 8192 -maxfmt ::tkrellm::fmtRate -height 52 -lines 3]
    }

    proc show {data} {
        variable chart
        foreach k {rx tx rxtot txtot} { set $k [dict get $data $k] }
        # Set the text first, then push: push redraws the chart.
        ::tkrellm::chart::configure $chart \
            -labels [list [list "\u25bc [fmtRate $rx]" rx] [list "\u25b2 [fmtRate $tx]" tx]] \
            -foot "\u03a3 \u25bc[fmtBytes $rxtot] \u25b2[fmtBytes $txtot]"
        ::tkrellm::chart::push $chart [list $rx $tx]
    }
}

# Order 40.
tkrellm::register net -title Network -order 40 \
    -collect ::tkrellm::p::net::collect \
    -build ::tkrellm::p::net::build -show ::tkrellm::p::net::show
