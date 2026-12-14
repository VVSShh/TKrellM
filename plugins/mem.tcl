# mem - memory and swap meters
#
#   monitored machine   collect  {total used cache stotal sused}   (bytes)
#   display             build    two meters
#                       show     formats the numbers and updates the meters
namespace eval ::tkrellm::p::mem {
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    proc collect {dt} {
        # m(Name) becomes the value in bytes of that /proc/meminfo line (the file
        # reports kB).
        array set m {}
        foreach line [split [slurp /proc/meminfo] \n] {
            if {[regexp {^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SReclaimable|SwapTotal|SwapFree):\s+(\d+)} $line -> k v]} {
                set m($k) [expr {$v * 1024}]
            }
        }
        # Make sure every field used below exists; some are missing on very old kernels.
        foreach k {MemTotal MemFree Buffers Cached SReclaimable SwapTotal SwapFree} {
            if {![info exists m($k)]} { set m($k) 0 }
        }
        set total $m(MemTotal)
        if {$total == 0} { return "" }
        # Cache: buffers, page cache and reclaimable kernel memory. It can be given
        # back when needed.
        set cache [expr {$m(Buffers) + $m(Cached) + $m(SReclaimable)}]
        # MemAvailable (kernel 3.14 and later) is the kernel's own estimate of how
        # much memory programs could get without swapping. On older kernels fall
        # back to free memory plus cache.
        if {[info exists m(MemAvailable)]} {
            set used [expr {$total - $m(MemAvailable)}]
        } else {
            set used [expr {$total - $m(MemFree) - $cache}]
        }
        if {$used < 0} { set used 0 }
        if {$used > $total} { set used $total }
        set sused [expr {max(0, $m(SwapTotal) - $m(SwapFree))}]
        if {$sused > $m(SwapTotal)} { set sused $m(SwapTotal) }
        return [dict create total $total used $used cache $cache \
            stotal $m(SwapTotal) sused $sused]
    }

    # ============================ runs on the display ==========================

    # mm  meter for memory      sw  meter for swap
    variable mm "" sw ""

    proc build {f fa} {
        variable mm; variable sw
        set mm [newMeter $f.mem]
        set sw [newMeter $f.swap]
    }

    proc show {data} {
        variable mm; variable sw
        # Explicit dict get calls (never dict with): the keys of a received message must
        # not be able to overwrite this proc's variables.
        foreach k {total used cache stotal sused} { set $k [dict get $data $k] }
        if {$total <= 0} return
        # Two segments: memory in use (strong color) and cache (dark). Used excludes
        # the cache, so the segments never overlap.
        set fu [expr {min(1.0, max(0.0, double($used) / $total))}]
        set fc [expr {max(0.0, min(double($cache) / $total, 1.0 - $fu))}]
        setMeter $mm [list [list $fu mem] [list $fc cache]] \
            [format "Mem  %s / %s  %.0f%%" [fmtBytes $used] [fmtBytes $total] [expr {$fu * 100}]]
        # No swap configured: show a plain note instead of an empty bar.
        if {$stotal > 0} {
            set f2 [expr {double($sused) / $stotal}]
            setMeter $sw [list [list $f2 swap]] \
                [format "Swap  %s / %s  %.0f%%" [fmtBytes $sused] [fmtBytes $stotal] \
                    [expr {$f2 * 100}]]
        } else {
            setMeter $sw {} "Swap  none"
        }
    }
}

# Order 30.
tkrellm::register mem -title Memory -order 30 \
    -collect ::tkrellm::p::mem::collect \
    -build ::tkrellm::p::mem::build -show ::tkrellm::p::mem::show
