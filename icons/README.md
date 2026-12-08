# tkrellm icon

A quill pen (the feather of Tcl/Tk) draws the monitor's CPU history chart: stacked green
(user), amber (system) and red (iowait) columns, newest at the right under the nib, with the
empty grid to its right as the future. The colors are the CPU panel's own Midnight theme
colors; the feather keeps the Tcl/Tk orange.

![the icon at its real sizes](preview.png)

| file | what |
|---|---|
| `tkrellm.svg` | master: barbs, slits, grid, glow. Use for 48 px and larger |
| `tkrellm-small.svg` | simplified (bolder line, bigger feather with bold slits, no fine detail). Use for 32 px and smaller |
| `png/tkrellm-N.png` | 16 22 24 32 (small drawing), 48 64 96 128 192 256 512 (detailed drawing) |
| `tkrellm.ico` | Windows icon: 16 24 32 48 64 128 256, each size rendered separately |
| `tkrellm.desktop` | launcher entry (point `Exec` at `tkrellm.tcl`) |
| `install.sh` | installs the icons and the launcher for the current user |
| `build.sh`, `src/` | regenerate everything (python3, rsvg-convert, ImageMagick; PIL for the preview) |

The window uses the icon automatically: tkrellm loads `png/tkrellm-{16,32,48,64,128}.png` and
passes them to the window manager (`wm iconphoto`), which picks the size for its title bar,
task switcher or dock. If the files are missing the window simply keeps Tk's default icon.

To get the icon in application menus and launchers (freedesktop systems):

```
icons/install.sh              # uses the tkrellm.tcl next to this directory
icons/install.sh /path/to/tkrellm.tcl
```

That copies the PNGs and the SVG to `~/.local/share/icons/hicolor/` and a `tkrellm.desktop`
to `~/.local/share/applications/`.

To change the drawing, edit the parameters in `src/make_icon.py` (feather length, bend,
widths, slits, the CPU bar heights and segments) and run `sh build.sh`.
