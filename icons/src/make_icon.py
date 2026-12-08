#!/usr/bin/env python3
"""Generate the tkrellm icon (SVG) from parametric geometry.

Concept: a quill pen (the feather of Tcl/Tk) draws the CPU history chart used by the
program: one column per sample, stacked from the theme's user (green), system (amber) and
iowait (red) colors, newest at the right where the nib sits.  The empty grid to its right
is the future.  Two variants are produced:
  tkrellm.svg        detailed master (barbs, notches, grid, glow)       for >= 48 px
  tkrellm-small.svg  simplified, bolder, no fine detail                 for <= 32 px
"""
import math, sys

# The chart's colors are the Midnight theme's CPU series colors (plugins/cpu.tcl).
CPU_USER = '#3fb950'
CPU_SYS = '#d29922'
CPU_IO = '#f85149'

def lerp(a, b, t): return a + (b - a) * t

class Feather:
    """A feather in local coordinates: nib (quill tip) at (0,0), tip at the top, curved shaft."""
    def __init__(self, L, bend, W_r, W_l, t0=0.16, notches=True, slit=0.022, depth=0.55, b=0.9):
        self.L, self.bend, self.Wr, self.Wl, self.t0, self.notches = L, bend, W_r, W_l, t0, notches
        self.slit, self.depth = slit, depth   # width (fraction of the vane length) and depth of the slits
        a = 0.6                               # vane profile exponents: widest near the base, long taper
        self.b = b
        u = a / (a + b)
        self.norm = (u ** a) * ((1 - u) ** b)

    def axis(self, t):
        return (self.bend * t * t, -self.L * t)

    def normal(self, t):
        dx, dy = 2 * self.bend * t, -self.L
        n = math.hypot(dx, dy)
        tx, ty = dx / n, dy / n
        return (-ty, tx)                    # pointing to the right of the direction of travel

    def width(self, t, W, side):
        if t <= self.t0: return 0.0
        u = (t - self.t0) / (1 - self.t0)
        w = W * (u ** 0.6) * ((1 - u) ** self.b) / self.norm
        if self.notches and side == 'r':     # two slits in the right vane
            for c in (0.36, 0.62):
                w *= 1 - self.depth * math.exp(-(((u - c) / self.slit) ** 2))
        if self.notches and side == 'l':
            w *= 1 - 0.85 * self.depth * math.exp(-(((u - 0.5) / self.slit) ** 2))
        return w

    def edge(self, t, side):
        ax, ay = self.axis(t)
        nx, ny = self.normal(t)
        if side == 'r': w = self.width(t, self.Wr, 'r'); s = 1
        else:           w = self.width(t, self.Wl, 'l'); s = -1
        return (ax + s * nx * w, ay + s * ny * w)

    def vane(self, side, n=90):
        """Closed polygon of one half of the vane (axis on one side, edge on the other)."""
        ts = [self.t0 + (1 - self.t0) * i / n for i in range(n + 1)]
        edge = [self.edge(t, side) for t in ts]
        axis = [self.axis(t) for t in reversed(ts)]
        return edge + axis

    def shaft(self, n=40):
        """Tapered shaft polygon from the nib point to the tip."""
        left, right = [], []
        for i in range(n + 1):
            t = i / n
            ax, ay = self.axis(t); nx, ny = self.normal(t)
            s = 3.9 * min(1.0, t / 0.03) * (1 - 0.8 * t) + 0.5
            left.append((ax - nx * s, ay - ny * s)); right.append((ax + nx * s, ay + ny * s))
        return left + list(reversed(right))

def pts(poly):
    return ' '.join('%.1f,%.1f' % p for p in poly)

def build(small=False):
    # ---- CPU chart: contiguous stacked columns, cropped on the left and bottom. Each
    # sample is (total height, system part, iowait part); the rest is user time. The
    # newest column is at the right edge and the feather's nib sits on its top. Heights
    # are deliberately jagged (idle, busy, spikes) with no upward trend: this is CPU
    # history, not a stock chart.
    bars = ([(215, 34, 10), (100, 14, 2), (245, 38, 12), (135, 20, 5), (225, 36, 10)] if small else
            [(190, 30, 8), (80, 12, 0), (235, 34, 10), (120, 16, 4), (165, 24, 6),
             (250, 40, 14), (105, 14, 3), (215, 32, 9), (140, 20, 5), (255, 42, 15),
             (170, 26, 7), (225, 36, 11)])
    base = 520
    chart_x, chart_w = 0, 312
    bw = chart_w / len(bars)
    nib = (chart_x + chart_w, base - bars[-1][0])

    if small:
        fe = Feather(L=250, bend=26, W_r=64, W_l=60, t0=0.12, notches=True, slit=0.045, depth=0.8, b=1.2)
        dot_r, shaft_scale = 15, 1.5
    else:
        fe = Feather(L=244, bend=28, W_r=61, W_l=56, t0=0.15, notches=True)
        dot_r, shaft_scale = 11, 1.0
    angle = 25

    o = []
    o.append('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">')
    o.append('<title>tkrellm</title>')
    o.append('<defs>')
    o.append('<linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">'
             '<stop offset="0" stop-color="#2a3046"/><stop offset="1" stop-color="#10131a"/></linearGradient>')
    L = fe.L
    o.append('<linearGradient id="fl" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="0" y2="%d">'
             '<stop offset="0" stop-color="#f97316"/><stop offset="1" stop-color="#ffd76e"/></linearGradient>' % -L)
    o.append('<linearGradient id="fr" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="0" y2="%d">'
             '<stop offset="0" stop-color="#c2410c"/><stop offset="1" stop-color="#f59e0b"/></linearGradient>' % -L)
    o.append('<radialGradient id="glow"><stop offset="0" stop-color="#7ee787" stop-opacity="0.55"/>'
             '<stop offset="1" stop-color="#7ee787" stop-opacity="0"/></radialGradient>')
    o.append('<clipPath id="tile"><rect x="16" y="16" width="480" height="480" rx="108"/></clipPath>')
    o.append('</defs>')
    o.append('<rect x="16" y="16" width="480" height="480" rx="108" fill="url(#bg)"/>')
    o.append('<g clip-path="url(#tile)">')
    if not small:
        for y in (130, 210, 290, 370, 450):          # the chart's grid, extending into the "future"
            o.append('<line x1="0" y1="%d" x2="512" y2="%d" stroke="#ffffff" stroke-opacity="0.07" stroke-width="3"/>' % (y, y))
    for i, (total, sysp, iop) in enumerate(bars):
        x = chart_x + i * bw
        userp = total - sysp - iop
        # user at the bottom, system above it, iowait at the top: the same stacking as
        # the CPU panel.
        o.append('<rect x="%.1f" y="%d" width="%.2f" height="%d" fill="%s"/>'
                 % (x, base - userp, bw + 0.02, userp, CPU_USER))
        if sysp:
            o.append('<rect x="%.1f" y="%d" width="%.2f" height="%d" fill="%s"/>'
                     % (x, base - userp - sysp, bw + 0.02, sysp, CPU_SYS))
        if iop:
            o.append('<rect x="%.1f" y="%d" width="%.2f" height="%d" fill="%s"/>'
                     % (x, base - total, bw + 0.02, iop, CPU_IO))
    if not small:
        o.append('<circle cx="%d" cy="%d" r="34" fill="url(#glow)"/>' % nib)
    # ---- the feather
    o.append('<g transform="translate(%d,%d) rotate(%d)">' % (nib[0], nib[1], angle))
    o.append('<polygon points="%s" fill="url(#fl)"/>' % pts(fe.vane('l')))
    o.append('<polygon points="%s" fill="url(#fr)"/>' % pts(fe.vane('r')))
    if not small:                                    # barbs: fine strokes from the shaft to the edge
        for side, col in (('l', '#fff3cf'), ('r', '#fff3cf')):
            for i in range(9):
                t = fe.t0 + 0.06 + i * 0.085
                if t > 0.86: break
                sx, sy = fe.axis(t)
                ex, ey = fe.edge(min(1.0, t + 0.11), side)
                o.append('<line x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f" stroke="%s" stroke-opacity="0.38" '
                         'stroke-width="2.4" stroke-linecap="round"/>' % (sx, sy, ex, ey, col))
    shaft = fe.shaft()
    if shaft_scale != 1.0:                           # a bolder shaft for the small variant
        shaft = [(x * 1.0, y) for x, y in shaft]
        o.append('<polygon points="%s" fill="#fff0c8" stroke="#fff0c8" stroke-width="%.1f" stroke-linejoin="round"/>'
                 % (pts(shaft), 2.2))
    else:
        o.append('<polygon points="%s" fill="#fff0c8"/>' % pts(shaft))
    o.append('</g>')
    o.append('<circle cx="%d" cy="%d" r="%d" fill="#e6ffe9"/>' % (nib[0], nib[1], dot_r))
    o.append('</g>')
    o.append('<rect x="17.5" y="17.5" width="477" height="477" rx="106.5" fill="none" '
             'stroke="#ffffff" stroke-opacity="0.14" stroke-width="3"/>')
    o.append('</svg>')
    return '\n'.join(o) + '\n'

if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else '.'
    open(out + '/tkrellm.svg', 'w').write(build(False))
    open(out + '/tkrellm-small.svg', 'w').write(build(True))
    print('written to', out)
