#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Generate the "Vellum" isobath wallpaper package sources for dc1-desktop.

Deterministic (fixed seed, stdlib only, no network).  The artwork is a
topographic contour map of a low hill: nested closed rings whose spacing
grows outward and whose shape drifts with coherent noise, so spurs and
re-entrants persist from ring to ring like real terrain.  A second hill
bleeds off the top-left corner.  Rings are built cumulatively from strictly
positive radial gaps, and the smoothed output curves are re-sampled to
assert that no two contours cross.

Usage: make-wallpaper.py [OUTDIR]   (default: aports/dc1-desktop)
"""

import json
import math
import os
import random
import sys

SEED = 0x0DC1
SAMPLES = 64          # Bezier knots per ring
CHECK = 1440          # angular bins for the crossing check

THEMES = {
    "light": {"paper": "#EAE8E3", "line": "#A8A6A1", "index": "#74726D"},
    "dark": {"paper": "#1A1917", "line": "#363431", "index": "#4F4D49"},
}
LINE_W, INDEX_W = 1.25, 2.0


class Noise1D:
    """Seeded cubic value noise: smooth in x, deterministic per seed."""

    def __init__(self, rng, n=64):
        self.v = [rng.uniform(-1.0, 1.0) for _ in range(n)]

    def __call__(self, x):
        n = len(self.v)
        i = math.floor(x)
        t = x - i
        p = [self.v[(i + d) % n] for d in (-1, 0, 1, 2)]
        # Catmull-Rom interpolation of the lattice values.
        return 0.5 * (2 * p[1] + (-p[0] + p[2]) * t
                      + (2 * p[0] - 5 * p[1] + 4 * p[2] - p[3]) * t * t
                      + (-p[0] + 3 * p[1] - 3 * p[2] + p[3]) * t * t * t)


class Hill:
    """Polar contour field around one summit."""

    def __init__(self, rng, rings, r0, gap0, gap1, grow, harmonics,
                 wobble, ridge_angle, ridge, steep_angle, steep):
        self.rings = rings
        self.r0, self.gap0, self.gap1, self.grow = r0, gap0, gap1, grow
        self.wobble = wobble
        self.ridge_angle, self.ridge = ridge_angle, ridge
        self.steep_angle, self.steep = steep_angle, steep
        # Per harmonic: amplitude and phase drift slowly with ring index.
        self.harm = []
        for h in range(1, harmonics + 1):
            self.harm.append((h, Noise1D(rng), Noise1D(rng),
                              rng.uniform(0, 2 * math.pi), 1.0 / h ** 1.1))

    def shape(self, theta, k):
        """Coherent noise in [-~1, ~1] for ring k at angle theta."""
        x = k / 4.5
        s = 0.0
        for h, amp, ph, base, w in self.harm:
            s += w * (0.6 + 0.4 * amp(x)) * math.cos(
                h * theta + base + 0.9 * ph(x + 17.0))
        return s

    def radii(self, theta):
        """Radius of every ring along one ray; strictly increasing."""
        # Inner ring: a gently elongated, slightly irregular oval.
        r = self.r0 * (1 + 0.32 * math.cos(2 * (theta - self.ridge_angle))
                       + 0.10 * self.shape(theta, 0))
        out = [r]
        for k in range(1, self.rings):
            f = (k - 1) / max(1, self.rings - 2)
            g = self.gap0 + (self.gap1 - self.gap0) * f ** self.grow
            g *= math.exp(self.wobble * self.shape(theta, k))
            g *= 1 + self.ridge * math.cos(2 * (theta - self.ridge_angle))
            g *= 1 - self.steep * math.cos(theta - self.steep_angle)
            r += g
            out.append(r)
        return out


def ring_points(cx, cy, hill, n):
    thetas = [2 * math.pi * i / n for i in range(n)]
    per_ray = [hill.radii(t) for t in thetas]
    return [[(cx + per_ray[i][k] * math.cos(t), cy + per_ray[i][k] * math.sin(t))
             for i, t in enumerate(thetas)] for k in range(hill.rings)]


def bezier_segments(pts):
    """Closed Catmull-Rom spline through pts as cubic Bezier segments."""
    n = len(pts)
    segs = []
    for i in range(n):
        p0, p1, p2, p3 = pts[i - 1], pts[i], pts[(i + 1) % n], pts[(i + 2) % n]
        c1 = (p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6)
        c2 = (p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6)
        segs.append((p1, c1, c2, p2))
    return segs


def fmt(v):
    s = "%.1f" % v
    if s.endswith(".0"):
        s = s[:-2]
    return "0" if s == "-0" else s


def path_d(pts):
    segs = bezier_segments(pts)
    p = lambda q: fmt(q[0]) + " " + fmt(q[1])
    d = ["M" + p(segs[0][0]), "C" + p(segs[0][1]) + " " + p(segs[0][2]) + " " + p(segs[0][3])]
    # Catmull-Rom control points mirror across each knot, so S suffices.
    for _, _, c2, end in segs[1:]:
        d.append("S" + p(c2) + " " + p(end))
    return "".join(d) + "Z"


def dense_polar(pts, cx, cy):
    """Sample the smoothed curve densely; return radius per angular bin."""
    bins = [None] * CHECK
    for a, c1, c2, b in bezier_segments(pts):
        for j in range(24):
            t = j / 24
            u = 1 - t
            x = u ** 3 * a[0] + 3 * u * u * t * c1[0] + 3 * u * t * t * c2[0] + t ** 3 * b[0]
            y = u ** 3 * a[1] + 3 * u * u * t * c1[1] + 3 * u * t * t * c2[1] + t ** 3 * b[1]
            ang = math.atan2(y - cy, x - cx) % (2 * math.pi)
            i = int(ang / (2 * math.pi) * CHECK) % CHECK
            r = math.hypot(x - cx, y - cy)
            lo, hi = bins[i] or (r, r)
            bins[i] = (min(lo, r), max(hi, r))
    if any(b is None for b in bins):
        raise SystemExit("contour sampling left an angular gap")
    return bins


def assert_nested(rings, cx, cy, label, min_gap=3.0):
    prev = None
    for k, pts in enumerate(rings):
        cur = dense_polar(pts, cx, cy)
        if prev is not None:
            worst = min(c[0] - p[1] for c, p in zip(cur, prev))
            if worst < min_gap:
                raise SystemExit("%s: ring %d crosses or touches ring %d "
                                 "(clearance %.2f px)" % (label, k, k - 1, worst))
        prev = cur


def assert_apart(outer_main, mcx, mcy, other, margin):
    """Every point of the other hill lies well outside the main hill."""
    bins = dense_polar(outer_main, mcx, mcy)
    for pts in other:
        for a, c1, c2, b in bezier_segments(pts):
            for t in (0, 0.25, 0.5, 0.75):
                u = 1 - t
                x = u ** 3 * a[0] + 3 * u * u * t * c1[0] + 3 * u * t * t * c2[0] + t ** 3 * b[0]
                y = u ** 3 * a[1] + 3 * u * u * t * c1[1] + 3 * u * t * t * c2[1] + t ** 3 * b[1]
                ang = math.atan2(y - mcy, x - mcx) % (2 * math.pi)
                i = int(ang / (2 * math.pi) * CHECK) % CHECK
                if math.hypot(x - mcx, y - mcy) < bins[i][1] + margin:
                    raise SystemExit("second hill touches the main hill")


def build(width, height, theme):
    rng = random.Random(SEED)
    main = Hill(rng, rings=21, r0=26, gap0=18, gap1=74, grow=1.45,
                harmonics=6, wobble=0.42, ridge_angle=math.radians(-28),
                ridge=0.22, steep_angle=math.radians(150), steep=0.30)
    side = Hill(rng, rings=9, r0=34, gap0=20, gap1=36, grow=1.3,
                harmonics=5, wobble=0.55, ridge_angle=math.radians(20),
                ridge=0.30, steep_angle=math.radians(60), steep=0.30)

    landscape = width >= height
    mcx, mcy = (0.66 * width, 0.60 * height) if landscape else (0.64 * width, 0.62 * height)
    scx, scy = -0.02 * width, -0.05 * height

    main_rings = ring_points(mcx, mcy, main, SAMPLES)
    side_rings = ring_points(scx, scy, side, SAMPLES)
    assert_nested(main_rings, mcx, mcy, "main hill")
    assert_nested(side_rings, scx, scy, "corner hill")
    assert_apart(main_rings[-1], mcx, mcy, side_rings, margin=60.0)

    c = THEMES[theme]
    out = ['<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" '
           'viewBox="0 0 %d %d">' % (width, height, width, height),
           '<rect width="%d" height="%d" fill="%s"/>' % (width, height, c["paper"]),
           '<g fill="none" stroke-linejoin="round" stroke-linecap="round">']

    def emit(rings, offset):
        normal = [path_d(p) for k, p in enumerate(rings) if (k + offset) % 5 != 4]
        index = [path_d(p) for k, p in enumerate(rings) if (k + offset) % 5 == 4]
        if normal:
            out.append('<path stroke="%s" stroke-width="%s" d="%s"/>'
                       % (c["line"], LINE_W, "".join(normal)))
        if index:
            out.append('<path stroke="%s" stroke-width="%s" d="%s"/>'
                       % (c["index"], INDEX_W, "".join(index)))

    emit(main_rings, 0)
    emit(side_rings, 2)

    # Spot height: a small cross marks the summit. (No free-standing dots:
    # on a reflective panel they read as dust on the glass.)
    a = 6
    out.append('<path stroke="%s" stroke-width="1.5" d="M%s %sh%dM%s %sv%d"/>'
               % (c["index"], fmt(mcx - a), fmt(mcy), 2 * a,
                  fmt(mcx), fmt(mcy - a), 2 * a))
    out.append('</g>')
    out.append('</svg>\n')
    return "\n".join(out)


def main():
    outdir = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "..", "aports", "dc1-desktop")
    files = {
        "dc1-wallpaper-vellum.svg": (1600, 1200, "light"),
        "dc1-wallpaper-vellum-dark.svg": (1600, 1200, "dark"),
        "dc1-wallpaper-vellum-portrait.svg": (1200, 1600, "light"),
        "dc1-wallpaper-vellum-portrait-dark.svg": (1200, 1600, "dark"),
    }
    for name, (w, h, theme) in files.items():
        data = build(w, h, theme)
        with open(os.path.join(outdir, name), "w", encoding="ascii") as f:
            f.write(data)
        print("%s %dx%d %s %d bytes" % (name, w, h, theme, len(data)))
    meta = {"KPlugin": {"Authors": [{"Name": "DC-1 Alpine"}],
                        "Id": "Vellum", "License": "MIT", "Name": "Vellum"}}
    with open(os.path.join(outdir, "dc1-wallpaper-metadata.json"), "w",
              encoding="ascii") as f:
        json.dump(meta, f, indent=4, sort_keys=True)
        f.write("\n")


if __name__ == "__main__":
    main()
