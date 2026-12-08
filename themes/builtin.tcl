# Built-in themes. A theme is a dict of color keys; missing keys fall back to
# Midnight. To add your own, put a file like this in ~/.config/tkrellm/themes/
#
#   tkrellm::deftheme "My Theme" { bg #101010 panel #181818 ... }
#
# Keys: bg panel border grid text dim accent ok warn crit
#       user sys io rx tx rd wr mem cache swap fs shadow
# (shadow = text shadow color; use {} for none)

# Light: dark text on pale panels. The empty shadow key turns the text shadow off.
tkrellm::deftheme Light {
    bg #e6e8ec panel #f6f7f9 border #b9bec7 grid #dfe2e7 text #1f2328 dim #6b7280
    accent #0969da ok #1a7f37 warn #bf8700 crit #cf222e
    user #1a7f37 sys #bf8700 io #cf222e rx #0969da tx #d4570b rd #8250df wr #bf3989
    mem #1a7f37 cache #8fd19e swap #bf8700 fs #0969da shadow {}
}

# Classic: green phosphor on black, in the spirit of the original GKrellM.
tkrellm::deftheme Classic {
    bg #000000 panel #0a120d border #1f3d2a grid #12281a text #7fff9f dim #3f8f5a
    accent #33ff77 ok #33ff77 warn #e6e633 crit #ff4040
    user #33ff77 sys #e6e633 io #ff4040 rx #33ddff tx #ffaa33 rd #cc77ff wr #ff77bb
    mem #33ff77 cache #1b8c44 swap #e6e633 fs #33ddff shadow #000000
}

# Nord: the cool blue-grey Nord palette, with muted status colors.
tkrellm::deftheme Nord {
    bg #2b303b panel #3b4252 border #4c566a grid #434c5e text #eceff4 dim #8f9bb3
    accent #88c0d0 ok #a3be8c warn #ebcb8b crit #bf616a
    user #a3be8c sys #ebcb8b io #bf616a rx #88c0d0 tx #d08770 rd #b48ead wr #e5a3c0
    mem #a3be8c cache #6b8a5a swap #ebcb8b fs #81a1c1 shadow #1f232b
}

# Solarized Dark: the low-contrast teal-based Solarized scheme.
tkrellm::deftheme "Solarized Dark" {
    bg #00212b panel #002b36 border #586e75 grid #073642 text #93a1a1 dim #657b83
    accent #268bd2 ok #859900 warn #b58900 crit #dc322f
    user #859900 sys #b58900 io #dc322f rx #268bd2 tx #cb4b16 rd #6c71c4 wr #d33682
    mem #859900 cache #4f5a00 swap #b58900 fs #2aa198 shadow #00141a
}

# Amber: a monochrome amber terminal look; the series differ only in shade.
tkrellm::deftheme Amber {
    bg #0d0800 panel #150e00 border #4a3000 grid #2a1b00 text #ffb000 dim #a06b00
    accent #ffd060 ok #ffb000 warn #ffd060 crit #ff5a2a
    user #ffb000 sys #ff8c00 io #ff4a1a rx #ffd060 tx #ff8c00 rd #ffcf70 wr #ff6a30
    mem #ffb000 cache #7a5400 swap #ff8c00 fs #ffd060 shadow #000000
}
