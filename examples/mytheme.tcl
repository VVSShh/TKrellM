# mytheme.tcl - an example color theme, with every color key explained
#
# TRY IT without installing anything:
#     wish tkrellm.tcl --theme-dir examples --theme "My Theme"
#
# INSTALL it permanently:
#     mkdir -p ~/.config/tkrellm/themes
#     cp examples/mytheme.tcl ~/.config/tkrellm/themes/
# then restart tkrellm, or right-click -> "Reload plugins and themes". The theme
# then appears in the right-click menu under Theme and is remembered between runs.
#
# RULES
#   - A theme is a list of "key color" pairs. Colors are #rrggbb or a Tk color
#     name such as "gray20". Keys you leave out are taken from the Midnight theme,
#     so a theme can be as short as a few lines.
#   - Inside the braces, a line that starts with "# " (hash and a space) is a
#     comment. Comments cannot follow a value on the same line.
#   - The name in quotes is what the menu shows. Using an existing name replaces
#     that theme (so you can adjust a built-in one).
#   - Two themes in one file are fine: just call deftheme twice.
#
# This example is a dark blue-grey scheme with warm accents.

tkrellm::deftheme "My Theme" {

    # ---- surfaces -------------------------------------------------------------

    # Window background. Also the dark "track" behind meter bars and core bars.
    bg      #0f141a
    # Panel and chart background.
    panel   #18202a
    # Thin outline around each panel.
    border  #34404e
    # Horizontal grid lines inside charts.
    grid    #232d39

    # ---- text -----------------------------------------------------------------

    # Normal text: values, meter labels, the clock.
    text    #dbe4ee
    # Quieter text: titles, units, row labels, inactive column headers.
    dim     #7c8a9b
    # Highlights: the active sort column in "top", the series in "procs".
    accent  #4fb3ff
    # Text shadow, which keeps labels readable on top of bars and charts. Use {}
    # (an empty value) for no shadow, as light themes do.
    shadow  #000000

    # ---- status colors --------------------------------------------------------
    # Used together as a gradient (ok -> warn -> crit) for per-core load bars and
    # temperature, and on their own for warnings (a filesystem 80% full is warn,
    # 90% full is crit; a degraded ZFS pool is crit).

    ok      #4cc38a
    warn    #e8b84a
    crit    #ef5d5d

    # ---- CPU chart (stacked, bottom to top) -------------------------------------

    # Time in user programs.
    user    #4cc38a
    # Time in the kernel (system, interrupts).
    sys     #e8b84a
    # Time waiting for disk or network I/O.
    io      #ef5d5d

    # ---- network and disk charts ----------------------------------------------

    # Network receive and transmit.
    rx      #4fb3ff
    tx      #ff9b54
    # Disk read and write.
    rd      #b08cff
    wr      #ff7ab8

    # ---- memory and storage meters --------------------------------------------

    # Memory in use by programs.
    mem     #4cc38a
    # Memory used as disk cache (the darker segment after "mem").
    cache   #2d7a57
    # Swap in use.
    swap    #e8b84a
    # Filesystem usage bars (below 80% full).
    fs      #4fb3ff
}
