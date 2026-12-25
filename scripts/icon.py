#!/usr/bin/env python3
"""The app icon: a pane of slimed glass with one clean squeegee stripe through it.

    python3 scripts/icon.py

Writes App/Sources/AppIcon.icon, an Icon Composer document in three groups,
frontmost first:

  Squeegee  the tool at the end of its stroke: black rubber on the glass, an
            aluminium channel, a moulded slime grip rising toward the viewer.
            Painted here, with a neutral shadow onto the goo.
  Goo       slime green gel heaped over the pane, hanging in fat drips, cut
            by the stripe and rolled up under the rubber. A Liquid Glass layer
            with specular, so the system lights it as gel; its alpha is the
            shape, its color is the gel.
  Glass     the clean pane: light from behind, upper right, bright and wet in
            the stripe, a faint film where the slop still hangs.

The fill is the clean glass color. Colors come from Design.swift: the
buildOutput goo (slime), Palette.rubber, Palette.channel, Palette.grip and the
light glass tokens. Everything is drawn as distance fields at four times the
size and reduced, so every edge is smooth.
"""

import json
import math
import shutil
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "App/Sources/AppIcon.icon"
N = 1024
SS = 4  # drawn at four times the size, then reduced

# Design.swift
SLIME = np.array([158, 230, 51]) / 255          # Palette.slime, gooRGB(.buildOutput)
SLIME_DEEP = np.array([74, 138, 23]) / 255      # Palette.slimeDeep
RUBBER = np.array([18, 18, 19]) / 255           # Palette.rubber
CHANNEL = np.array([199, 204, 201]) / 255       # Palette.channel
GLASS = (0.957, 0.969, 0.933)                   # Palette.glassTop(light)

# The stroke. The squeegee came down from above the pane and stopped here,
# leaning a little, the way a hand pulls it.
TILT = math.radians(7.0)
BLADE = (520.0, 664.0)  # centre of the rubber's edge on the glass
HALF = 196.0            # half the stripe's width
HEM = 700.0             # where the curtain's lower edge hangs on average



# Fields --------------------------------------------------------------------

def grid():
    a = (np.arange(N * SS) + 0.5) / SS
    return np.meshgrid(a, a)


X, Y = grid()
D_MOVE = (math.sin(TILT), math.cos(TILT))    # the direction the blade travelled
D_BLADE = (math.cos(TILT), -math.sin(TILT))  # along the blade
U = (X - BLADE[0]) * D_BLADE[0] + (Y - BLADE[1]) * D_BLADE[1]
V = (X - BLADE[0]) * D_MOVE[0] + (Y - BLADE[1]) * D_MOVE[1]


def smin(a, b, k):
    h = np.clip(k - np.abs(a - b), 0, None) / k
    return np.minimum(a, b) - h * h * k * 0.25


def smax(a, b, k):
    return -smin(-a, -b, k)


def cover(d):
    """Signed distance (1024 units, negative inside) to antialiased coverage."""
    return np.clip(0.5 - d * SS, 0, 1)


def circle(cx, cy, r, x=None, y=None):
    x = X if x is None else x
    y = Y if y is None else y
    return np.hypot(x - cx, y - cy) - r


def taper(x0, y0, r0, x1, y1, r1, x=None, y=None):
    """A capsule whose radius runs from r0 at one end to r1 at the other."""
    x = X if x is None else x
    y = Y if y is None else y
    dx, dy = x1 - x0, y1 - y0
    h = math.hypot(dx, dy)
    ax, ay = dx / h, dy / h
    py = (x - x0) * ax + (y - y0) * ay      # along
    px = np.abs((x - x0) * -ay + (y - y0) * ax)  # across
    b = (r0 - r1) / h
    a = math.sqrt(1 - b * b)
    k = px * -b + py * a
    d = px * a + py * b - r0
    d = np.where(k < 0, np.hypot(px, py) - r0, d)
    d = np.where(k > a * h, np.hypot(px, py - h) - r1, d)
    return d


def rbox(u, v, u0, v0, u1, v1, r):
    cu, cv = (u0 + u1) / 2, (v0 + v1) / 2
    hu, hv = (u1 - u0) / 2 - r, (v1 - v0) / 2 - r
    qu, qv = np.abs(u - cu) - hu, np.abs(v - cv) - hv
    return np.hypot(np.maximum(qu, 0), np.maximum(qv, 0)) + np.minimum(np.maximum(qu, qv), 0) - r


def smooth(x):
    x = np.clip(x, 0, 1)
    return x * x * (3 - 2 * x)


def blotches(seed, cells=10):
    """Soft uneven smears: a few random values, enlarged smoothly, 0..1."""
    g = np.random.default_rng(seed)
    small = Image.fromarray((g.random((cells, cells * 3)) * 255).astype(np.uint8), "L")
    big = small.resize((N * SS, N * SS), Image.BICUBIC)
    return np.asarray(big).astype(np.float64) / 255


def blur(m, sigma):
    """Gaussian blur (sigma in 1024 units) by FFT, with the edges extended."""
    sg = sigma * SS
    pad = int(sg * 3)
    p = np.pad(m, pad, mode="edge")
    h, w = p.shape
    fy = np.fft.fftfreq(h)[:, None]
    fx = np.fft.rfftfreq(w)[None, :]
    k = np.exp(-2 * (math.pi * sg) ** 2 * (fx ** 2 + fy ** 2))
    out = np.fft.irfft2(np.fft.rfft2(p) * k, s=p.shape)
    return out[pad:-pad, pad:-pad]


def noise(x, y, scale, octaves=4, seed=0):
    """Smooth value noise from a few rotated sine layers: cheap and seamless."""
    g = np.random.default_rng(seed)
    out = np.zeros_like(x)
    amp, total = 1.0, 0.0
    for _ in range(octaves):
        ang = g.uniform(0, math.pi)
        f = 1.0 / scale
        out += amp * np.sin((x * math.cos(ang) + y * math.sin(ang)) * f + g.uniform(0, 6.28)) * \
            np.sin((x * -math.sin(ang) + y * math.cos(ang)) * f * 0.8 + g.uniform(0, 6.28))
        total += amp
        amp *= 0.55
        scale *= 0.5
    return out / total


# The goo -------------------------------------------------------------------

DRIPS = [
    # x at the hem, length below the hem, neck, bulb, sway
    (258, 168, 15, 46, -5),
    (800, 96, 14, 35, 4),
    (884, 40, 10, 17, -2),
]
# Hanging off the roll the blade pushed down: the heaviest of all.
ROLL_DRIPS = [
    (74, 168, 16, 44, 4),
    (-150, 50, 11, 19, -2),
]


def hem(x):
    h = HEM + 12 * np.sin(x / 61 + 1.3) + 8 * np.sin(x / 27 + 0.4) + 4 * np.sin(x / 13 + 2.1)
    for dx, length, _, _, _ in DRIPS:
        h += 0.16 * length * np.exp(-((x - dx) / 44) ** 2)  # sags where a drip pulls
    return h


def drip(x0, top, length, neck, bulb, sway, kink=0.0):
    """Leaves the goo thick, thins as it falls, gathers into a heavy bulb."""
    yb = top + length
    xm = x0 + sway * 0.45 + kink
    shoulder = taper(x0, top - 30, neck * 2.4, xm, top + length * 0.45, neck)
    fall = taper(xm, top + length * 0.45, neck, x0 + sway, yb - bulb * 0.15, bulb * 0.98)
    head = circle(x0 + sway, yb, bulb)
    return smin(smin(shoulder, fall, 18), head, 10)


def stripe_field():
    """The wiped stripe: straight where the rubber ran, a little uneven."""
    wobble = 2.2 * np.sin(V / 41 + 0.7) + 1.4 * np.sin(V / 17)
    return np.maximum(np.abs(U) - HALF - wobble, V)


def goo_field():
    d = (Y - hem(X)) * 0.92
    for x0, length, neck, bulb, sway in DRIPS:
        d = smin(d, drip(x0, hem(np.array(float(x0))), length, neck, bulb, sway), 34)
    s = stripe_field()
    d = smax(d, -s, 5)
    # The roll: everything the blade scraped, heaped against the rubber.
    lump = 7 * np.sin(U / 23 + 1.0) + 5 * np.sin(U / 11 + 0.3) + 4 * np.sin(U / 47)
    roll = rbox(U, V, -HALF - 6, -26, HALF + 6, 30 + lump, 30)
    d = smin(d, roll, 26)
    for du, length, neck, bulb, sway in ROLL_DRIPS:
        x0 = BLADE[0] + du * D_BLADE[0]
        top = BLADE[1] + du * D_BLADE[1] + 34
        d = smin(d, drip(x0, top, length, neck, bulb, sway), 30)
    return d, s


def bubbles():
    return [(168, 176, 15), (304, 402, 9), (838, 268, 13), (742, 540, 8), (140, 560, 7),
            (918, 440, 10), (236, 300, 5), (790, 120, 6), (224, 820, 11), (606, 836, 9)]


def goo_layer():
    d, s = goo_field()
    depth = np.clip(-d, 0, None)
    # Height comes from the shape blurred, not from its distance field: the
    # gel swells smoothly where shapes join, with no creases at the seams.
    m = cover(d)
    near = blur(m, 10)
    far = blur(m, 46)
    t = np.clip((near - 0.5) * 2, 0, 1)
    # A thick bead of gel: rounded at the edge, heaped and lumpy in the body.
    h = 46 * np.sqrt(t)
    lumps = noise(X, Y, 210, 3, seed=3)
    h = h + 38 * lumps * t
    # The fat lip along the lower edge, where the weight of the curtain gathers.
    lip = np.exp(-((far - 0.78) / 0.14) ** 2) * smooth((Y - 500) / 160) * t
    h += 20 * lip
    # Goo shoved aside by the rubber banks up along both walls of the stripe.
    h += 26 * np.exp(-((s - 22) / 15) ** 2) * smooth(-V / 60) * t
    # The roll: a fat bead of scraped goo lying along the rubber.
    inroll = smooth((HALF + 20 - np.abs(U)) / 40)
    h += 30 * np.exp(-((V - 16) / 22) ** 2) * inroll * t
    gy, gx = np.gradient(h, 1 / SS)
    nx, ny, nz = -gx * 0.9, -gy * 0.9, np.ones_like(h)
    ln = np.sqrt(nx ** 2 + ny ** 2 + nz ** 2)
    nx, ny, nz = nx / ln, ny / ln, nz / ln
    L = np.array([0.52, -0.62, 0.59])
    L /= np.linalg.norm(L)
    diffuse = np.clip(nx * L[0] + ny * L[1] + nz * L[2], 0, 1)
    H = L + np.array([0, 0, 1.0])
    H /= np.linalg.norm(H)
    spec = np.clip(nx * H[0] + ny * H[1] + nz * H[2], 0, 1) ** 60
    # Backlit gel: thin is bright and saturated, thick is deep.
    thick = np.clip(h / 80, 0, 1)
    edge = np.array([200, 252, 92]) / 255
    body = np.array([128, 212, 34]) / 255
    col = edge[None, None, :] * (1 - thick[..., None]) + body[None, None, :] * thick[..., None]
    shadow = np.clip(1 - diffuse, 0, 1) ** 1.5
    col = col * (1 - 0.75 * shadow[..., None]) + SLIME_DEEP * 0.75 * shadow[..., None]
    col *= (0.86 + 0.20 * diffuse)[..., None]
    glow = np.exp(-depth / 5.0)[..., None]
    col += glow * np.array([0.10, 0.10, 0.02])
    col += spec[..., None] * 0.55
    # Bubbles caught in the gel.
    for bx, by, br in bubbles():
        b = cover(circle(bx, by, br)) * (d < -br * 0.8)
        rim = cover(np.abs(circle(bx, by, br)) - 1.4) * (d < -br * 0.8)
        glint = cover(circle(bx + br * 0.35, by - br * 0.38, br * 0.28)) * (d < -br * 0.8)
        col = col * (1 - b[..., None] * 0.35) + b[..., None] * 0.35 * np.array([0.80, 0.98, 0.45])
        col = col * (1 - rim[..., None] * 0.45) + rim[..., None] * 0.45 * np.array([0.30, 0.55, 0.10])
        col = col * (1 - glint[..., None]) + glint[..., None] * np.array([0.97, 1.0, 0.88])
    return rgba(col, cover(d))


# The clean glass -----------------------------------------------------------

def glass_layer():
    _, s = goo_field()
    col = np.ones(X.shape + (3,))
    a = np.zeros(X.shape)
    # Light through the pane from behind, upper right.
    bloom = np.exp(-(((X - 800) / 430) ** 2 + ((Y - 170) / 400) ** 2))
    a = np.maximum(a, 0.85 * bloom)
    # A soft long reflection across the glass.
    band = (X * 0.62 + Y * 0.78)
    a = np.maximum(a, 0.22 * np.exp(-((band - 760) / 60) ** 2))
    # A faint film where the slop still hangs: the glass is not clean yet.
    # Smeared slime haze, dragged down by the drips: the glass is not clean yet.
    film = blotches(seed=11)
    dirty = (1 - cover(s + 2)) * (0.62 + 0.22 * film) * smooth((Y - 560) / 110)
    col = col * (1 - dirty[..., None]) + dirty[..., None] * np.array([0.66, 0.73, 0.55])
    a = np.maximum(a, dirty)
    # The stripe: bright and wet, faint uneven streaks where the rubber ran.
    inside = cover(s + 3)
    streak = noise(U * 3.0, V * 0.02, 60, 3, seed=5)
    a = np.maximum(a, inside * 0.95)
    col = col * (1 - inside[..., None] * 0.035 * np.clip(streak, 0, 1)[..., None])
    # Edge of the stripe: a thin wet line where the gel was cut away.
    line = cover(np.abs(s + 6) - 1.2) * (V < 0)
    col = col * (1 - line[..., None]) + line[..., None] * np.array([1.0, 1.0, 1.0])
    a = np.maximum(a, line)
    # Water beads left in the stripe.
    for bu, bv, br in [(-150, -330, 6), (-128, -96, 4), (140, -250, 5), (60, -420, 3.5),
                       (-40, -180, 3), (170, -60, 4.5), (-90, -470, 4), (110, -140, 3)]:
        bx = BLADE[0] + bu * D_BLADE[0] + bv * D_MOVE[0]
        by = BLADE[1] + bu * D_BLADE[1] + bv * D_MOVE[1]
        body = cover(circle(bx, by, br))
        low = cover(circle(bx - br * 0.15, by + br * 0.3, br * 0.82)) * body
        glint = cover(circle(bx + br * 0.3, by - br * 0.35, br * 0.3))
        col = col * (1 - low[..., None] * 0.5) + low[..., None] * 0.5 * np.array([0.42, 0.52, 0.46])
        col = col * (1 - glint[..., None]) + glint[..., None]
        a = np.maximum(a, np.maximum(body * 0.95, glint))
    return rgba(col, a)


# The squeegee --------------------------------------------------------------

def lerp(a, b, t):
    return a + (b - a) * t


def ramp(t, stops):
    """Piecewise linear brightness along t from (position, value) stops."""
    out = np.full_like(t, stops[0][1])
    for (p0, v0), (p1, v1) in zip(stops, stops[1:]):
        k = np.clip((t - p0) / (p1 - p0), 0, 1)
        out = np.where(t >= p0, lerp(v0, v1, k), out)
    return out


def squeegee_layer():
    col = np.zeros(X.shape + (3,))
    a = np.zeros(X.shape)

    def put(mask, color):
        nonlocal col, a
        m = mask[..., None]
        col = col * (1 - m) + color * m
        a = a + mask * (1 - a)

    L = HALF + 26
    # Rubber: a black strip pressed onto the glass, bowed a touch where the
    # hand pushes in the middle.
    bow = 2.5 * (1 - np.clip((U / L) ** 2, 0, 1))
    rub = rbox(U, V - bow, -L - 5, -44, L + 5, 0, 6)
    t = np.clip((V - bow + 44) / 44, 0, 1)
    shade = ramp(t, [(0, 0.16), (0.14, 0.24), (0.3, 0.07), (0.82, 0.04), (0.93, 0.12), (1.0, 0.30)])
    rc = RUBBER[None, None, :] * 0.5 + shade[..., None] * np.array([0.9, 0.95, 0.92])
    put(cover(rub), rc)

    # Aluminium channel: rolled lip, flat face, bright bend, shadowed underside.
    ch = rbox(U, V, -L, -100, L, -32, 8)
    t = np.clip((V + 100) / 68, 0, 1)
    face = ramp(t, [(0, 0.80), (0.06, 1.0), (0.13, 0.95), (0.17, 0.52), (0.22, 0.78),
                    (0.55, 0.70), (0.66, 0.98), (0.72, 0.74), (0.88, 0.46), (1.0, 0.36)])
    brushed = 0.035 * np.sin(V * 2.3 + 3 * np.sin(U / 90)) + 0.02 * np.sin(V * 5.1 + U / 300)
    along = 0.08 * (U / L)  # the right end catches more of the light
    c = CHANNEL[None, None, :] * (face + brushed + along)[..., None]
    put(cover(ch), np.clip(c, 0, 1))

    # End clips holding the rubber: moulded dark plastic.
    for side in (-1, 1):
        cu = side * (L - 14)
        clip = rbox(U, V, cu - 18, -106, cu + 18, -24, 10)
        t = np.clip((V + 106) / 82, 0, 1)
        cs = ramp(t, [(0, 0.30), (0.08, 0.42), (0.2, 0.22), (0.8, 0.16), (1, 0.08)])
        cs = cs + 0.10 * np.exp(-((U - cu - side * 9) / 4) ** 2) * (side > 0)
        put(cover(clip), np.stack([cs, cs * 1.03, cs * 1.01], -1))

    # Handle mount: a clamp on the channel.
    mount = rbox(U, V, -44, -124, 44, -38, 15)
    t = np.clip((V + 124) / 86, 0, 1)
    ms = ramp(t, [(0, 0.62), (0.08, 0.92), (0.2, 0.74), (0.75, 0.58), (1, 0.40)])
    ms = ms + 0.10 * (U / 44)
    put(cover(mount), CHANNEL * ms[..., None])
    screw = circle(0, -80, 11, U, V)
    put(cover(screw), np.full(X.shape + (3,), 0.24))
    slot = rbox(U, V, -8, -82, 8, -78, 1.5)
    put(cover(slot), np.full(X.shape + (3,), 0.08))
    glint = circle(3, -84, 3, U, V)
    put(cover(glint) * 0.6, np.full(X.shape + (3,), 0.75))

    # The handle rises from the clamp and comes toward the viewer: it leans
    # right and grows as it nears, and we see the round end of it.
    ang = math.radians(24)
    ax, ay = math.sin(ang), -math.cos(ang)  # in (u, v)
    base = (0.0, -112.0)
    length = 172.0

    def axis(s):
        return base[0] + ax * s, base[1] + ay * s

    pu, pv = U - base[0], V - base[1]
    along_ = pu * ax + pv * ay
    across = pu * -ay + pv * ax
    # Ferrule: an aluminium collar.
    f0, f1 = axis(4), axis(46)
    fer = taper(*f0, 22, *f1, 25, U, V)
    rad = lerp(22, 25, np.clip(along_ / 46, 0, 1))
    w = np.clip(across / rad, -1, 1)
    fs = 0.50 + 0.42 * np.clip(np.cos((w - 0.35) * 1.6), 0, 1) + 0.25 * np.exp(-((w - 0.5) / 0.12) ** 2)
    fs = fs - 0.22 * np.exp(-((along_ - 40) / 3) ** 2)
    put(cover(fer), CHANNEL * np.clip(fs, 0, 1.25)[..., None])
    # Grip: moulded, fattening toward the viewer, with finger ridges.
    g0, g1 = axis(44), axis(length)
    grip = taper(*g0, 27, *g1, 40, U, V)
    rad = lerp(27, 40, np.clip((along_ - 44) / (length - 44), 0, 1))
    w = np.clip(across / rad, -1, 1)
    lit = 0.42 + 0.58 * np.clip(np.cos((w - 0.30) * 1.45), 0, 1)
    ridge = 0.5 + 0.5 * np.cos((along_ - 44) / (length - 44) * math.pi * 2 * 4.0)
    ridge = ridge * (along_ > 60) * (along_ < length - 30)
    lit = lit * (1 - 0.22 * ridge)
    hi = np.exp(-((w - 0.48) / 0.10) ** 2) * (1 - 0.6 * ridge)
    gc = SLIME_DEEP[None, None, :] * (1 - lit[..., None]) + SLIME[None, None, :] * lit[..., None]
    gc = gc * (0.70 + 0.42 * lit[..., None]) + hi[..., None] * 0.30
    put(cover(grip) * cover(along_ - length), np.clip(gc, 0, 1))
    # The end of the handle, nearest the viewer: a foreshortened round end
    # cap, closed and gently domed, with the mould's parting line round it.
    ea, ew = 17.0, 40.0
    e = np.sqrt((across / ew) ** 2 + ((along_ - length) / ea) ** 2)
    fm = cover((e - 1) * ea)
    tilt = np.clip(0.55 + 0.45 * (across / ew) + 0.35 * (along_ - length) / ea, 0, 1)
    dome = np.sqrt(np.clip(1 - e ** 2, 0, 1))
    k = 0.30 + 0.55 * tilt * (0.5 + 0.5 * dome) + 0.15 * dome
    fcol = SLIME_DEEP + (SLIME * 1.08 - SLIME_DEEP) * k[..., None]
    seam = np.exp(-((e - 0.86) / 0.035) ** 2)
    fcol = fcol * (1 - 0.30 * seam[..., None])
    put(fm, np.clip(fcol, 0, 1))
    glint = np.exp(-(((across - 18) / 9) ** 2 + ((along_ - length - 5) / 4) ** 2))
    put(glint * 0.8 * fm, np.array([0.96, 1.0, 0.86]))

    # A sliver of wet light along the rubber where it meets the glass.
    wetline = cover(np.abs(V - bow - 1.0) - 0.8) * (np.abs(U) < L)
    put(wetline * 0.55, np.array([0.85, 0.92, 0.88]))
    return rgba(col, a)


# Output --------------------------------------------------------------------

def rgba(col, alpha):
    arr = np.dstack([np.clip(col, 0, 1) * alpha[..., None], alpha])  # premultiplied
    im = Image.fromarray((arr * 255 + 0.5).astype(np.uint8), "RGBA")
    small = im.resize((N, N), Image.BOX)
    p = np.asarray(small).astype(np.float64) / 255
    a = p[..., 3:4]
    rgb = np.where(a > 0, p[..., :3] / np.maximum(a, 1e-6), 0)
    out = np.dstack([np.clip(rgb, 0, 1), a])
    return Image.fromarray((out * 255 + 0.5).astype(np.uint8), "RGBA")


def main():
    if OUT.exists():
        shutil.rmtree(OUT)
    (OUT / "Assets").mkdir(parents=True)
    layers = {"squeegee": squeegee_layer(), "goo": goo_layer(), "glass": glass_layer()}
    for name, im in layers.items():
        im.save(OUT / "Assets" / f"{name}.png")
    fill = ",".join(f"{v:.5f}" for v in (*GLASS, 1.0))

    def group(name, glass, shadow, translucency=None, specular=None):
        g = {
            "name": name.title(),
            "layers": [{"image-name": f"{name}.png", "name": name, "glass": glass}],
            "shadow": shadow,
            "translucency": {"enabled": translucency is not None, "value": translucency or 0.0},
        }
        if specular is not None:
            g["specular"] = specular
        return g

    doc = {
        "fill": {"automatic-gradient": f"extended-srgb:{fill}"},
        # First group is frontmost.
        "groups": [
            group("squeegee", False, {"kind": "neutral", "opacity": 0.6}),
            group("goo", True, {"kind": "layer-color", "opacity": 0.55}, translucency=0.12, specular=True),
            group("glass", False, {"kind": "none", "opacity": 0.0}),
        ],
        "supported-platforms": {"squares": "shared"},
    }
    (OUT / "icon.json").write_text(json.dumps(doc, indent=2) + "\n")
    print(f"wrote {OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
