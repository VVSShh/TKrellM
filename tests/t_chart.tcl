# Chart widget: pixel-exact checks of the one-pixel stacked bars. Works with the real photo image the
# widget paints, so what is tested is what is on screen.
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set argv [list --no-config]
capture_warnings
source $::root/tkrellm.tcl

# ---------------------------------------------------------------- helpers
proc imgname {c} { return $::tkrellm::chart::ch($c,img) }
# colors the widget uses (series colors are theme keys: rx, tx, ...)
proc hex {key} { return [string tolower [tkrellm::color $key]] }
# the color a series is drawn with (the theme color mixed a little with the panel color)
proc barc {key} { return [tkrellm::chart::barColor $key] }
proc empty_color {col} { return [expr {$col eq [hex panel] || $col eq [hex grid]}] }

# The bar in image column x as runs from the bottom: {color count color count ...}. Everything
# above the bar must be background (panel or grid color), otherwise the result has the word
# "junk" in it.
proc column_runs {img x h} {
    set col [lmap row [$img data -from $x 0 [expr {$x + 1}] $h] { string tolower [lindex $row 0] }]
    set runs {}
    set seenEmpty 0
    for {set y [expr {$h - 1}]} {$y >= 0} {incr y -1} {
        set c [lindex $col $y]
        if {[empty_color $c]} { set seenEmpty 1; continue }
        if {$seenEmpty} { lappend runs junk $c; continue }
        if {[llength $runs] && [lindex $runs end-1] eq $c} {
            lset runs end [expr {[lindex $runs end] + 1}]
        } else {
            lappend runs $c 1
        }
    }
    return $runs
}
proc bar {c x} { set img [imgname $c]; return [column_runs $img $x [image height $img]] }
proc snapshot {c} { return [[imgname $c] data] }

# Test charts live in a toplevel of their own: the main window changes size while the application
# builds its panels, which would change the chart's width under the test.
proc new_chart {name args} {
    destroy .tt
    # history is kept per canvas path on purpose (it survives rebuilds), so a scratch path that
    # is reused must start from nothing
    array unset ::tkrellm::hist .tt.*
    toplevel .tt
    tkrellm::chart::create .tt.$name {*}$args
    update
    return .tt.$name
}
proc right {c} { return [expr {[winfo width $c] - 1}] }
proc chart_images {} { return [llength [lsearch -all -inline -glob [image names] tkrellm.chart*]] }

proc run {} {
    # ============================ the bar color ============================
    lassign [winfo rgb . [tkrellm::color rx]] r1 g1 b1
    lassign [winfo rgb . [tkrellm::color panel]] r2 g2 b2
    set want [format #%02x%02x%02x [expr {int(($r1 + ($r2 - $r1) * 0.2) / 257)}] [expr {int(($g1 + ($g2 - $g1) * 0.2) / 257)}] [expr {int(($b1 + ($b2 - $b1) * 0.2) / 257)}]]
    check "bars use the theme color mixed 20% with the panel color ($want)" {[barc rx] eq $want} [barc rx]
    check "...which is not the raw theme color, but close to it" {[barc rx] ne [hex rx] && [barc rx] ne [hex panel]}

    # ============================ geometry of one bar ============================
    set c [new_chart c -series {rx tx} -max 100 -height 60 -lines 1]
    check "the chart is visible and has an image" {[winfo viewable $c] && [image width [imgname $c]] == [winfo width $c]}
    set W [winfo width $c]
    set H [winfo height $c]
    check "image fills the canvas" {[image height [imgname $c]] == $H}
    check "the image is the lowest item (text sits above it)" {[$c type [lindex [$c find all] 0]] eq "image"}
    check "empty chart is background only" {[bar $c [right $c]] eq {}}

    tkrellm::chart::push $c {20 10}
    update
    set n1 [expr {int(20 / 100.0 * $H + 0.5)}]
    set n2 [expr {int(30 / 100.0 * $H + 0.5) - $n1}]
    set want [list [barc rx] $n1 [barc tx] $n2]
    check "one sample: receive below transmit, heights exact (rx $n1 px, tx $n2 px)" {[bar $c [right $c]] eq $want} "got [bar $c [right $c]] want $want"
    check "height is the total (rx+tx = [expr {$n1+$n2}] px)" {[expr {$n1 + $n2}] == int(30 / 100.0 * $H + 0.5)}

    # ============================ one pixel per sample ============================
    foreach s {{50 40} {5 0} {0 0} {90 10}} { tkrellm::chart::push $c $s }
    update
    set samples {{20 10} {50 40} {5 0} {0 0} {90 10}}
    set ok 1
    for {set i 0} {$i < 5} {incr i} {
        set x [expr {$W - 5 + $i}]
        lassign [lindex $samples $i] a b
        set na [expr {int($a / 100.0 * $H + 0.5)}]
        set nb [expr {int(($a + $b) / 100.0 * $H + 0.5) - $na}]
        set exp {}
        if {$na > 0} { lappend exp [barc rx] $na }
        if {$nb > 0} { lappend exp [barc tx] $nb }
        if {[bar $c $x] ne $exp} { set ok 0; puts "   column $x: got [bar $c $x] want $exp" }
    }
    check "five samples occupy exactly the five rightmost columns, one pixel each" {$ok}
    check "the column left of them is still empty" {[bar $c [expr {$W - 6}]] eq {}}
    check "the all-zero sample is an empty column between two bars" {[bar $c [expr {$W - 2}]] eq {} && [bar $c [expr {$W - 3}]] ne {} && [bar $c [right $c]] ne {}}
    # no connecting line: where a bar is shorter than its neighbour, the pixels above it are background
    check "bars are not connected (nothing above a short bar)" {[string first junk [bar $c [expr {$W - 4}]]] < 0 && [string first junk [bar $c [expr {$W - 5}]]] < 0}

    # ============================ edge cases ============================
    tkrellm::chart::push $c {0.0001 0}
    update
    check "a tiny non-zero value still gets one pixel" {[bar $c [right $c]] eq [list [barc rx] 1]} [bar $c [right $c]]
    tkrellm::chart::push $c {500 500}
    update
    check "values over the scale are clipped to the full height" {[bar $c [right $c]] eq [list [barc rx] $H]} [bar $c [right $c]]
    tkrellm::chart::push $c {0 7}
    update
    check "second series alone sits on the floor" {[bar $c [right $c]] eq [list [barc tx] [expr {int(7 / 100.0 * $H + 0.5)}]]}

    # ============================ incremental == full repaint ============================
    proc random_check {name opts seqproc} {
        set c [new_chart $name {*}$opts]
        for {set i 0} {$i < 450} {incr i} { tkrellm::chart::push $c [$seqproc $i] }
        update
        set inc [snapshot $c]
        tkrellm::chart::redraw $c
        set full [snapshot $c]
        return [expr {$inc eq $full}]
    }
    proc seq_fixed {i} { return [list [expr {int(rand() * 60)}] [expr {int(rand() * 45)}] [expr {rand() < 0.1 ? 0 : 0.3}]] }
    proc seq_auto {i} {
        # a huge spike early, then small values, so the automatic scale goes up and later down
        if {$i == 20} { return [list 60000 50000] }
        if {$i == 200} { return [list 4000 1000] }
        return [list [expr {int(rand() * 900)}] [expr {int(rand() * 400)}]]
    }
    check "fixed scale: 450 random pushes (incremental) give the same image as a full repaint" {[random_check r1 {-series {user sys io} -max 100 -height 56 -lines 2} seq_fixed]}
    check "auto scale (scale rises, then falls as the spike scrolls off): same image" {[random_check r2 {-series {rx tx} -auto 1 -floor 8192 -height 52 -lines 3} seq_auto]}

    # ============================ resize, hide, show ============================
    set c [new_chart c -series {rx tx} -max 100 -height 60 -lines 1]
    for {set i 0} {$i < 40} {incr i} { tkrellm::chart::push $c [list [expr {$i * 2}] 10] }
    update
    $c configure -width 330
    update
    check "image follows the canvas width after a resize" {[image width [imgname $c]] == [winfo width $c]}
    set inc [snapshot $c]
    tkrellm::chart::redraw $c
    check "resized chart is identical to a full repaint" {$inc eq [snapshot $c]}
    check "newest sample still at the right edge" {[bar $c [expr {[winfo width $c] - 1}]] ne {}}

    wm withdraw .tt
    update
    for {set i 0} {$i < 7} {incr i} { tkrellm::chart::push $c [list 33 [expr {$i * 5}]] }
    wm deiconify .tt
    update
    set shown [snapshot $c]
    tkrellm::chart::redraw $c
    check "samples pushed while hidden appear when shown again (full repaint on map)" {$shown eq [snapshot $c]}
    check "...and they are really there" {[bar $c [expr {[winfo width $c] - 1}]] ne {}}

    # ============================ scaling: a design pixel is step real pixels ============================
    set oldpxf $tkrellm::pxf
    set tkrellm::pxf 2.0
    set c [new_chart c -series {rx tx} -max 100 -height 30 -lines 1]
    set W [winfo width $c]
    tkrellm::chart::push $c {40 20}
    tkrellm::chart::push $c {10 5}
    update
    set cols {}
    foreach k {1 2 3 4 5} { lappend cols [bar $c [expr {$W - $k}]] }
    lassign $cols a1 a2 b1 b2 e
    check "at scale 2 a sample is 2 pixels wide (the newest fills columns W-1 and W-2)" {$a1 eq $a2 && $a1 ne {}} $cols
    check "...the one before fills W-3 and W-4, with a different height" {$b1 eq $b2 && $b1 ne {} && $b1 ne $a1} $cols
    check "...and nothing is painted left of them" {$e eq {}} $cols
    set tkrellm::pxf $oldpxf

    # ============================ labels and overlay ============================
    set c [new_chart c -title Net -series {rx tx} -auto 1 -floor 8192 -maxfmt ::tkrellm::fmtRate -height 52 -lines 3]
    tkrellm::chart::configure $c -labels {{down rx} {up tx}} -foot "totals"
    tkrellm::chart::push $c {3000 1000}
    update
    check "title, labels, foot and scale text are drawn" {[dict get $tkrellm::tx($c,title) text] eq "Net" && [dict get $tkrellm::tx($c,lab1) text] eq "up" && [dict get $tkrellm::tx($c,foot) text] eq "totals" && [string match "*/s" [dict get $tkrellm::tx($c,max) text]]}
    toplevel .tt2
    set bad [catch {tkrellm::chart::create .tt2.c -series {rx nosuchcolor}} badmsg]
    check "a bad series color is reported by create, clearly" {$bad && [string match "*unknown color \"nosuchcolor\" in -series*" $badmsg]} $badmsg
    check "...and leaves no half-built canvas or state behind" {![winfo exists .tt2.c] && [llength [array names tkrellm::chart::ch .tt2.*]] == 0}
    destroy .tt2
    check "a literal Tk color is fine as a series color" {![catch {tkrellm::chart::create .tt.lit -series {#ff8800 red}}]}
    check "the -stacked option of earlier versions is accepted" {![catch {tkrellm::chart::create .tt.old -series {ok} -stacked 0}]}

    # ============================ cleanup ============================
    destroy .tt
    update
    set app [chart_images]                       ;# the application's own charts are alive too
    set c1 [new_chart c1 -series {ok warn}]
    set img1 [imgname $c1]
    check "a chart owns exactly one image" {[chart_images] == $app + 1}
    destroy .tt
    update
    check "destroying a chart deletes its image" {$img1 ni [image names] && [chart_images] == $app}
    check "and its state" {[llength [array names tkrellm::chart::ch .tt.*]] == 0}
    for {set i 0} {$i < 100} {incr i} { toplevel .tt; tkrellm::chart::create .tt.c -series {ok warn}; destroy .tt }
    check "100 create/destroy cycles leak no images" {[chart_images] == $app} "[chart_images] vs $app"

    # ============================ in the real application ============================
    check "the application's charts exist (cpu net disk)" {[waitfor {[winfo exists .f_cpu.cpu] && [winfo exists .f_net.net] && [winfo exists .f_disk.disk]} 15000]}
    check "they are painted (a bar at the right edge once data arrived)" {[waitfor {[llength [bar .f_cpu.cpu [right .f_cpu.cpu]]] > 0} 10000]}
    check "some history has accumulated" {[waitfor {[llength $tkrellm::hist(.f_cpu.cpu)] > 4} 15000]}
    set hbefore [llength $tkrellm::hist(.f_cpu.cpu)]
    set before [chart_images]
    set tkrellm::cfg(theme) Nord
    tkrellm::restyle
    check "restyle does not duplicate samples in chart history" {[llength $tkrellm::hist(.f_cpu.cpu)] == $hbefore} "[llength $tkrellm::hist(.f_cpu.cpu)] vs $hbefore"
    update
    set after [chart_images]
    check "a theme change rebuilds the charts without leaking images ($before -> $after)" {$before == $after}
    check "history survived the theme change" {[llength $tkrellm::hist(.f_cpu.cpu)] >= $hbefore}
    check "niceMax handles 0 with floor 0 without domain error" {![catch {tkrellm::niceMax 0 0} nm] && $nm > 0}

    # per-push cost, for information
    set c [new_chart c -series {rx tx} -auto 1 -floor 8192 -height 52 -lines 3]
    for {set i 0} {$i < 300} {incr i} { tkrellm::chart::push $c [list [expr {$i % 50 * 100}] 500] }
    set us [lindex [time {tkrellm::chart::push $c {1500 500}} 400] 0]
    puts "info  push + draw of one sample into a [winfo width $c]x[winfo height $c] chart: [format %.0f $us] microseconds"
    check "a push is cheap (under 2 ms)" {$us < 2000} $us
    check "no warnings" {[llength $::warnings] == 0} $::warnings
    finish
}
after 0 run
