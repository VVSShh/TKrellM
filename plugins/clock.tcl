# clock - hostname, time and date of the MONITORED machine
#
#   monitored machine   facts    {host NAME}
#                       collect  {now EPOCH offset UTC-OFFSET-SECONDS}
#   display             build    one canvas with three texts
#                       show     formats the time and updates the texts
#
# The offset lets the display show the wall clock of the machine being watched,
# not its own, even when the two are in different time zones.
namespace eval ::tkrellm::p::clock {
    # Lets this namespace call toolkit commands without the ::tkrellm:: prefix.
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    # Static facts, sent once when the connection is set up.
    proc facts {} {
        return [dict create host [info hostname]]
    }

    # Called on every tick. Returns the data to send to the display.
    proc collect {dt} {
        set now [clock seconds]
        # Offset from UTC via %z (±HHMM, correct across DST changes); fall back to wall-clock
        # scan if the platform returns an unexpected format.
        if {[scan [clock format $now -format %z] {%c%2d%2d} sign h m] == 3 &&
            ($sign == 43 || $sign == 45)} {
            set off [expr {($sign == 45 ? -1 : 1) * ($h * 3600 + $m * 60)}]
        } else {
            set fmt {%Y-%m-%d %H:%M:%S}
            set wall [clock scan [clock format $now -format $fmt] -format $fmt -gmt 1]
            set off [expr {$wall - $now}]
        }
        return [dict create now $now offset $off]
    }

    # ============================ runs on the display ==========================

    # c  path of the canvas that shows hostname, time and date
    variable c ""

    # build f fa - create the widgets inside frame f. fa is the facts dict. All
    # heights come from font metrics, so the panel follows the font size and scale.
    proc build {f fa} {
        variable c
        set lh [lineh]
        set bh [font metrics tkrellm.big -linespace]
        # Vertical layout: every line is centered on its own y, stacked from the top.
        set y1 [expr {$lh / 2 + [px 3]}]
        set y2 [expr {$y1 + $lh / 2 + $bh / 2}]
        set y3 [expr {$y2 + $bh / 2 + $lh / 2}]
        set c [newCanvas $f.c [expr {$y3 + $lh / 2 + [px 3]}]]
        settext $c host [dict get $fa host] -halign center -y $y1 -color dim
        settext $c time "" -halign center -y $y2 -font tkrellm.big
        settext $c date "" -halign center -y $y3 -color dim
    }

    # show data - called whenever the display receives a collect result.
    proc show {data} {
        variable c
        # The remote wall clock: its epoch time plus its UTC offset, formatted as UTC.
        set t [expr {[dict get $data now] + [dict get $data offset]}]
        settext $c time [clock format $t -format %H:%M:%S -gmt 1]
        settext $c date [clock format $t -format {%a %d %b %Y} -gmt 1]
    }
}

# Order 10: the clock is the first panel.
tkrellm::register clock -title Clock -order 10 \
    -facts ::tkrellm::p::clock::facts -collect ::tkrellm::p::clock::collect \
    -build ::tkrellm::p::clock::build -show ::tkrellm::p::clock::show
