# The icon: the window loads the PNGs, they contain the intended picture (checked by sampling pixel
# colors), a missing icons directory is harmless, and install.sh installs a correct hicolor tree.
source [file join [file dirname [file normalize [info script]]] lib.tcl]
set argv [list --no-config]
capture_warnings
source $::root/tkrellm.tcl

# true if the pixel of image img at (x,y) satisfies the color predicate
proc px_is {img x y what} {
    lassign [$img get $x $y] r g b
    switch -- $what {
        green  { return [expr {$g > $r + 25 && $g > $b + 25}] }
        orange { return [expr {$r > 180 && $r > $g + 40 && $g > $b + 40}] }
        dark   { return [expr {$r < 70 && $g < 70 && $b < 90}] }
    }
}

proc run {} {
    check "connects" {[waitfor {$tkrellm::conn::state eq "connected"} 15000]}
    set imgs [lsort -dictionary [lsearch -all -inline -glob [image names] tkrellm.icon*]]
    check "five icon images loaded" {[llength $imgs] == 5} $imgs
    check "with sizes 16 32 48 64 128" {[lmap i $imgs {image width $i}] eq {16 32 48 64 128}}
    # sample the 128 px image: chart area bottom-left is green, feather is orange, empty top-left is dark
    check "chart area is green" {[px_is tkrellm.icon128 24 112 green]}
    check "feather is orange" {[px_is tkrellm.icon128 91 40 orange]}
    check "background is dark" {[px_is tkrellm.icon128 30 28 dark]}
    check "small (simplified) 32 px icon also green + orange" {[px_is tkrellm.icon32 6 28 green] && [px_is tkrellm.icon32 23 10 orange]}
    set missing {}
    foreach sz {16 22 24 32 48 64 96 128 192 256 512} {
        if {![file exists $::root/icons/png/tkrellm-$sz.png]} { lappend missing $sz }
    }
    check "icon files: every size listed in the docs exists" {$missing eq {}} $missing
    check "svg masters and ico exist" {[file exists $::root/icons/tkrellm.svg] && [file exists $::root/icons/tkrellm-small.svg] && [file size $::root/icons/tkrellm.ico] > 10000}
    set xmlerr [catch {exec python3 -c {import sys, xml.dom.minidom as m; [m.parse(f) for f in sys.argv[1:]]} \
        $::root/icons/tkrellm.svg $::root/icons/tkrellm-small.svg} xmlmsg]
    check "svgs are well-formed xml" {!$xmlerr} $xmlmsg

    set old $tkrellm::home
    set tkrellm::home /nonexistent
    check "missing icons directory is harmless" {![catch {tkrellm::setIcon}]}
    set tkrellm::home $old

    # install.sh into a throw-away XDG_DATA_HOME
    set d /tmp/tk3_xdg[pid]
    file delete -force $d
    set ::env(XDG_DATA_HOME) $d
    set insterr [catch {exec sh $::root/icons/install.sh $::root/tkrellm.tcl} insmsg]
    check "install.sh runs" {!$insterr} $insmsg
    check "installs all hicolor sizes" {[llength [glob -nocomplain $d/icons/hicolor/*x*/apps/tkrellm.png]] == 11}
    check "installs the scalable svg" {[file exists $d/icons/hicolor/scalable/apps/tkrellm.svg]}
    set fh [open $d/applications/tkrellm.desktop]; set desk [read $fh]; close $fh
    check "desktop entry points at tkrellm.tcl" {[string match "*Exec=wish $::root/tkrellm.tcl*" $desk]} $desk
    check "desktop entry names the icon" {[string match "*Icon=tkrellm*" $desk]}
    check "no warnings" {[llength $::warnings] == 0} $::warnings
    finish
}
after 0 run
