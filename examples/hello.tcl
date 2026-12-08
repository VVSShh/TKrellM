# hello.tcl - the smallest useful tkrellm plugin ("Hello world")
#
# TRY IT without installing anything:
#     wish tkrellm.tcl --plugin-dir examples
#   or watch another machine with it:
#     wish tkrellm.tcl --plugin-dir examples --host user@server
#
# INSTALL it permanently:
#     mkdir -p ~/.config/tkrellm/plugins
#     cp examples/hello.tcl ~/.config/tkrellm/plugins/
# then restart tkrellm, or right-click -> "Reload plugins and themes".
#
# TWO HALVES
#   tkrellm runs in two programs. The AGENT runs on the machine that is being monitored
#   (under a plain tclsh, no Tk) and collects data. The DISPLAY runs where you sit and
#   draws it. They are connected by a pipe (this machine) or by ssh (another machine).
#   A plugin is ONE file that both programs read; each uses its own half:
#
#       agent    -facts    static information, asked once per connection  (optional)
#                -collect  called on every tick; returns a dict of data
#       display  -build    creates the widgets (receives the facts)
#                -show     called with every collect result; updates the widgets
#
#   Because the plugin file is streamed to the agent, a plugin you install on the display
#   machine works for every machine you monitor, with nothing installed on them.
#
# RULES
#   - The file is also loaded by a Tk-less tclsh, so at the top level of the file (outside
#     procs) do not call Tk commands. Procs that only run on the display may use them.
#   - Keep the agent half free of anything that can block (see fs.tcl: async).
#   - Put only plain data in the dict that collect returns; the display decides how it
#     looks (formatting, colors), so themes and fonts keep working.
#
# FURTHER EXAMPLES in plugins/ (all are ordinary plugins):
#     procs.tcl   a history chart plus text rows
#     fs.tcl      running a slow command in the background (tkrellm::async)
#     top.tcl     a clickable table with settings that are saved
#     cpu.tcl     facts, stacked chart, and per-core bars on a custom canvas
#
# The full list of helper commands is in the README ("Writing a plugin").

# Plugins live in their own namespace so their variables and procs cannot clash with
# another plugin. The name follows the convention ::tkrellm::p::<name>.
namespace eval ::tkrellm::p::hello {

    # Lets code in this namespace call toolkit commands (slurp, pget on the agent;
    # newCanvas, settext, px, lineh on the display) without the ::tkrellm:: prefix.
    namespace path ::tkrellm

    # ====================== runs on the monitored machine ======================

    # collect dt - called on every tick while the panel is visible. dt is the number of
    # seconds since the previous call (0 the first time); this plugin does not need it.
    # The result is sent to the display. slurp reads a file (use it for /proc; anything
    # slow must go through async instead).
    proc collect {dt} {
        return [dict create \
            time [clock format [clock seconds] -format %T] \
            load [lindex [slurp /proc/loadavg] 0]]
    }

    # ============================ runs on the display ==========================

    # c  path of our canvas, remembered between build and show
    # n  how many updates arrived; lives in the namespace, so it survives a rebuild
    #    caused by a theme change
    variable c ""
    variable n 0

    # build f fa - create the widgets. f is the panel's frame, already packed; fa is the
    # facts dict of this plugin (empty here, because there is no -facts command).
    proc build {f fa} {
        variable c

        # Every size is in "design pixels" and must go through px, which scales it for the
        # user's Scale setting and display DPI. lineh is the height of one line of the
        # small font. Two lines of text plus a little padding:
        set height [expr {2 * [lineh] + [px 10]}]
        set c [newCanvas $f.c $height]

        # settext creates a text item the first time it is called for a tag ("greeting",
        # "info") and only updates it afterwards. The text is placed relative to the
        # canvas, so it stays centered when the window is resized.
        #   -halign  left | center | right
        #   -y       pixels from the top (negative: from the bottom), or "mid"
        #   -color   a theme color name (text, dim, accent, ok, warn, crit, ...) or any
        #            literal color such as #ff8800
        #
        # pget reads a saved per-plugin setting, with a default. To change the greeting,
        # put this line in ~/.config/tkrellm/rc (while tkrellm is not running, or it will
        # overwrite the file):
        #     plugins {hello {greeting {Hi there!}}}
        set y1 [expr {[px 4] + [lineh] / 2}]
        settext $c greeting [pget hello greeting "Hello, world!"] \
            -halign center -y $y1 -color accent
        settext $c info "" -halign center -y [expr {$y1 + [lineh]}] -color dim
    }

    # show data - called with every collect result (a dict). settext only touches the
    # display when the text really changed, so calling it on every update is cheap.
    proc show {data} {
        variable c; variable n
        incr n
        settext $c info "[dict get $data time]  load [dict get $data load]  (#$n)"
    }
}

# Tell both programs that this plugin exists.
#   name        letters, digits and _ only; it is also the key in the settings file
#   -title      label in the right-click menu                              (display)
#   -order      position in the window (clock is 10, cpu 20, ... sys 70)   (display)
#   -default    1 = shown the first time, 0 = hidden until enabled         (display)
#   -build      command to create the widgets                              (display)
#   -show       command that draws one collect result                      (display)
#   -collect    command that gathers the data                              (agent)
# Other options: -facts COMMAND (agent: static information for the display), and
# -every SECONDS (agent: call -collect at most this often; the fs plugin uses 10).
# Registering a name that already exists replaces the earlier plugin, so a file here can
# override a built-in panel.
tkrellm::register hello -title "Hello world" -order 90 -default 1 \
    -collect ::tkrellm::p::hello::collect \
    -build ::tkrellm::p::hello::build -show ::tkrellm::p::hello::show
