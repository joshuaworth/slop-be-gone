#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The goo shader.
// gooGlass: thick, wet, translucent gel on backlit glass. One continuous field (curtain,
// drips, beads, the roll under the blade) joined with a smooth union; thickness comes from
// distance; normals from the thickness gradient. The gel refracts the layer beneath it,
// absorbs light by thickness in its own color, and catches a key light from the upper right.
// Argument packing is documented in GooShader.swift.

namespace goo {

constant int HEM_N = 64;
constant float CURTAIN_R = 30.0;   // radius of the curtain's rounded lip, points

inline float sat(float x) { return clamp(x, 0.0, 1.0); }
inline float sq(float x) { return x * x; }

inline float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

inline float3 hash32(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yzz) * p3.zyx);
}

inline float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash12(i), b = hash12(i + float2(1, 0));
    float c = hash12(i + float2(0, 1)), d = hash12(i + float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

struct Field {
    float d;      // signed distance to the goo surface outline, points (negative inside)
    float R;      // local dome radius: how fast thickness rises from the edge
    float3 col;   // goo color here
    float cw;     // how much of this is curtain (for the lip and runnels)
};

// Polynomial smooth minimum that also blends the carried attributes.
inline void unite(thread Field &f, float d, float R, float3 col, float cw, float k) {
    float h = sat(0.5 + 0.5 * (d - f.d) / k);   // weight of what is already there
    f.d = mix(d, f.d, h) - k * h * (1.0 - h);
    f.R = mix(R, f.R, h);
    f.col = mix(col, f.col, h);
    f.cw = mix(cw, f.cw, h);
}

struct Hem { float y; float slope; };

inline Hem hemAt(float x, float w, device const float *hem) {
    float fx = clamp(x / w, 0.0, 1.0) * float(HEM_N - 1);
    int i = clamp(int(floor(fx)), 0, HEM_N - 2);
    float t = fx - float(i);
    float p0 = hem[max(i - 1, 0)], p1 = hem[i], p2 = hem[i + 1], p3 = hem[min(i + 2, HEM_N - 1)];
    // Catmull-Rom: passes through every sample, smooth between them.
    float a = -0.5 * p0 + 1.5 * p1 - 1.5 * p2 + 0.5 * p3;
    float b = p0 - 2.5 * p1 + 2.0 * p2 - 0.5 * p3;
    float c = -0.5 * p0 + 0.5 * p2;
    Hem r;
    r.y = ((a * t + b) * t + c) * t + p1;
    r.slope = ((3.0 * a * t + 2.0 * b) * t + c) * float(HEM_N - 1) / w;
    return r;
}

// The hem color at one x, linearly between samples.
inline float3 hemColorAt(float x, float w, device const float *col) {
    float fx = clamp(x / w, 0.0, 1.0) * float(HEM_N - 1);
    int i = clamp(int(floor(fx)), 0, HEM_N - 2);
    float t = fx - float(i);
    float3 c1 = float3(col[i * 3], col[i * 3 + 1], col[i * 3 + 2]);
    float3 c2 = float3(col[(i + 1) * 3], col[(i + 1) * 3 + 1], col[(i + 1) * 3 + 2]);
    return mix(c1, c2, t);
}

// Where two kinds meet they bleed into each other like two wet paints: the lookup wanders
// slowly and irregularly (incommensurate smooth waves, no lattice, so no teeth), and the
// color is averaged over a band that is about 25 points wide high up and 45 points low down.
// The mix keeps the brightness and saturation of the paints it came from, so a seam never
// goes grey or dark.
inline float3 gooColorAt(float2 p, float hemY, float w, float time, device const float *col) {
    float low = sat(p.y / max(hemY, 1.0));
    float wander = 13.0 * sin(p.y * 0.0093 + 2.3 * sin(p.y * 0.0041 + p.x * 0.004 + time * 0.05) + p.x * 0.007)
                 + 6.0 * sin(p.y * 0.027 + 1.9 * sin(p.y * 0.011 + p.x * 0.009 - time * 0.04) + 1.3)
                 + 2.0 * sin(p.y * 0.051 + 1.4 * sin(p.y * 0.017 + 2.0) + p.x * 0.02);
    float x = p.x + wander * (0.7 + 0.5 * low);
    float W = 17.0 + 15.0 * low;
    float3 m = float3(0.0);
    float tMax = 0.0, tChroma = 0.0;
    const float taps[5] = { -1.0, -0.5, 0.0, 0.5, 1.0 };
    const float wts[5] = { 1.0 / 9.0, 2.0 / 9.0, 3.0 / 9.0, 2.0 / 9.0, 1.0 / 9.0 };
    for (int k = 0; k < 5; k++) {
        float3 c = hemColorAt(x + taps[k] * W, w, col);
        float hi = max(c.r, max(c.g, c.b)), lo = min(c.r, min(c.g, c.b));
        m += c * wts[k];
        tMax += hi * wts[k];
        tChroma += (hi - lo) * wts[k];
    }
    float hi = max(m.r, max(m.g, m.b)), lo = min(m.r, min(m.g, m.b));
    if (hi < 1e-4) { return m; }
    m *= tMax / hi;
    float chroma = (hi - lo) * tMax / hi;
    if (chroma > 1e-4) { m = tMax - (tMax - m) * mix(1.0, min(tChroma / chroma, 4.0), 0.7); }
    return clamp(m, 0.0, 1.0);
}

struct Args {
    float w, h, time;
    float wipeY, roll, floorY;
    float3 rollCol;
    int drips, beads;
    device const float *hem;
    device const float *hemCol;
    device const float *drip;
    device const float *bead;
};

struct Sample {
    float d;      // signed distance (points)
    float h;      // gel thickness (points)
    float3 col;
};

inline Sample evaluate(float2 p, thread const Args &a, bool wantColor) {
    Field f;
    f.d = 1e5; f.R = CURTAIN_R; f.col = float3(0.62, 0.90, 0.20); f.cw = 0.0;

    // The curtain: goo hangs from the top edge down to the hem.
    Hem hm = hemAt(p.x, a.w, a.hem);
    // Color only matters at the pixel itself, not at the gradient taps.
    float3 paint = wantColor ? gooColorAt(p, hm.y, a.w, a.time, a.hemCol) : float3(0.5);
    if (hm.y > 0.5) {
        float dc = (p.y - hm.y) * rsqrt(1.0 + hm.slope * hm.slope);
        f.d = dc;
        f.R = CURTAIN_R;
        f.col = paint;
        f.cw = 1.0;
    }

    // Drips: a neck that flares into the curtain, thins, then swells into a heavy bulb.
    for (int i = 0; i < a.drips; i++) {
        device const float *q = a.drip + i * 8;
        float x = q[0], top = q[1], head = q[2], hr = q[3], nr = q[4];
        float reach = hr + 30.0;
        float dx = p.x - x;
        if (abs(dx) > reach || p.y < top - 40.0 || p.y > head + hr + 30.0) { continue; }
        float3 c = paint;   // a drip is the curtain's paint where it hangs
        float len = max(head - top, 1.0);
        float yc = clamp(p.y, top, head);
        float t = (yc - top) / len;
        float r = nr * (1.0 + 1.6 * pow(1.0 - t, 4.0) + 0.55 * t * t * t);
        float dn = length(float2(dx, p.y - yc)) - r;
        // The bulb: a sphere pulled a little upward into a teardrop.
        float dy = p.y - head;
        float db = length(float2(dx, dy < 0.0 ? dy * 0.78 : dy)) - hr;
        float kb = hr * 0.85;
        float hb = sat(0.5 + 0.5 * (db - dn) / kb);
        float dd = mix(db, dn, hb) - kb * hb * (1.0 - hb);
        float rd = mix(hr, r, hb);
        unite(f, dd, rd, c, 0.0, 20.0);
    }

    // Beads: loose drops, a little teardrop with the tail up.
    for (int i = 0; i < a.beads; i++) {
        device const float *q = a.bead + i * 6;
        float2 c = float2(q[0], q[1]);
        float r = q[2];
        float2 v = p - c;
        if (abs(v.x) > r + 24.0 || abs(v.y) > r * 1.6 + 24.0) { continue; }
        float db = length(float2(v.x, v.y < 0.0 ? v.y * 0.72 : v.y)) - r;
        unite(f, db, r, float3(q[3], q[4], q[5]), 0.0, 9.0);
    }

    // Everything above the blade's line has been scraped off.
    if (a.wipeY > 0.0) {
        f.d = max(f.d, a.wipeY - p.y);
    }

    // The roll: a lumpy bead of scraped goo hanging along the blade's lower edge. A band
    // that swells and thins, with fat rounded lumps sagging out of it here and there.
    if (a.roll > 0.5) {
        float lump = 0.78 + 0.32 * vnoise(float2(p.x * 0.02, a.time * 0.5)) + 0.16 * vnoise(float2(p.x * 0.06 + 7.0, a.time * 0.9));
        float rr = a.roll * 0.5 * lump;
        float yc = a.wipeY + rr;
        float dr = abs(p.y - yc) - rr;
        float cellW = 64.0;
        float ci = floor(p.x / cellW);
        for (int k = -1; k <= 1; k++) {
            float c = ci + float(k);
            float3 rnd = hash32(float2(c, 5.0));
            if (rnd.x < 0.45) { continue; }
            float bx = (c + 0.2 + 0.6 * rnd.y) * cellW;
            float br = a.roll * (0.32 + 0.3 * rnd.z);
            float by = a.wipeY + a.roll * 0.5 + br * (0.55 + 0.6 * hash12(float2(c, 9.0)));
            float db = length(float2(p.x - bx, (p.y - by) * (p.y < by ? 0.8 : 1.0))) - br;
            float kk = 9.0;
            float hh = sat(0.5 + 0.5 * (db - dr) / kk);
            dr = mix(db, dr, hh) - kk * hh * (1.0 - hh);
        }
        unite(f, dr, max(a.roll * 0.5, 4.0), a.rollCol, 0.0, 12.0);
    }

    // Nothing below the sill: that is the gutter.
    f.d = max(f.d, p.y - a.floorY);

    Sample s;
    s.d = f.d;
    s.col = f.col;
    float depth = -f.d;
    if (depth <= 0.0) { s.h = 0.0; return s; }
    float R = max(f.R, 2.0);
    float u = min(depth / R, 1.0);
    float h = R * sqrt(u * (2.0 - u));   // a dome: steep wet edge, rounded top

    if (f.cw > 0.001) {
        // The curtain: a fat lip at the hem; above it a thinner sheet, heavier low down,
        // with slow vertical runnels where the gel slides.
        float above = max(hm.y - p.y, 0.0);
        float body = 0.48 + 0.26 * sat(p.y / max(hm.y, 1.0));
        float lip = exp(-sq(max(above - CURTAIN_R * 0.55, 0.0) / (CURTAIN_R * 1.5)));
        float n1 = vnoise(float2(p.x * 0.030, p.y * 0.0026 - a.time * 0.02));
        float n2 = vnoise(float2(p.x * 0.05 + 11.0, p.y * 0.004 + a.time * 0.012));
        float ridge = 1.0 - abs(2.0 * n2 - 1.0);           // sharp crests: wet runnels
        float sag = vnoise(float2(p.x * 0.006 + 2.0, p.y * 0.004 - a.time * 0.01));
        float sheet = body * (0.74 + 0.30 * n1 + 0.07 * ridge * ridge) * (0.62 + 0.76 * sag * sag * (3.0 - 2.0 * sag));
        float m = mix(sheet, 1.18, lip * lip * (3.0 - 2.0 * lip));
        h *= mix(1.0, m, f.cw);
    }
    s.h = h;
    return s;
}

// Tiny drops of water and squeegee streaks the blade leaves behind.
inline float3 wetGlass(float2 p, float wet, float time, SwiftUI::Layer layer, bool dark) {
    // Water drops on a coarse grid; a few cells hold one.
    float cell = 26.0;
    float2 gid = floor(p / cell);
    float3 rnd = hash32(gid + 17.0);
    float2 off = float2(0.0);
    float dropHi = 0.0, dropRim = 0.0;
    if (rnd.x < 0.22) {
        float2 c = (gid + 0.2 + 0.6 * rnd.yz) * cell;
        float r = (0.9 + 2.4 * hash12(gid + 3.0)) * sqrt(wet);
        float dist = length(p - c);
        if (dist < r + 1.0) {
            float u = sat(dist / max(r, 0.01));
            float cov = sat((r - dist) * 2.0 + 0.5);
            off = -(p - c) * 0.9 * cov;                 // a tiny lens: magnifies what is behind
            dropRim = cov * smoothstep(0.55, 1.0, u);
            float2 hv = p - (c + float2(0.32, -0.32) * r);
            dropHi = cov * smoothstep(r * 0.38, 0.0, length(hv));
        }
    }
    float3 bg = float3(layer.sample(p + off).rgb);
    // Vertical streaks: the blade's rubber is never perfectly even.
    float broad = vnoise(float2(p.x * 0.045, p.y * 0.0012));
    float fine = vnoise(float2(p.x * 0.6, p.y * 0.0008 + 3.0));
    float streak = 0.7 * smoothstep(0.35, 0.85, broad) + 0.3 * smoothstep(0.7, 0.95, fine);
    float lift = wet * (0.012 + 0.035 * streak);
    float3 col = bg + (dark ? 0.6 : 1.0) * lift;
    col = mix(col, col * (dark ? 0.7 : 0.82), dropRim * wet);
    col += dropHi * wet * (dark ? 0.55 : 0.9);
    return col;
}

} // namespace goo

[[ stitchable ]] half4 gooGlass(float2 pos, SwiftUI::Layer layer,
                                float4 box, float4 wipe, float4 rollC, float4 counts,
                                device const float *hem, int hemN,
                                device const float *hemCol, int hemColN,
                                device const float *drips, int dripsN,
                                device const float *beads, int beadsN) {
    using namespace goo;
    bool dark = box.w > 0.5;
    float wipeY = wipe.x, roll = wipe.y, wet = wipe.z, floorY = wipe.w;

    half4 base0 = layer.sample(pos);
    if (pos.y > floorY) { return base0; }

    // Above the blade's line: clean wet glass.
    if (wipeY > 0.0 && pos.y < wipeY - 1.0) {
        if (wet <= 0.001) { return base0; }
        return half4(half3(wetGlass(pos, wet, box.z, layer, dark)), 1.0h);
    }
    // Below the lowest goo there is nothing to do.
    if (pos.y > rollC.w) { return base0; }

    Args a;
    a.w = box.x; a.h = box.y; a.time = box.z;
    a.wipeY = wipeY; a.roll = roll; a.floorY = floorY;
    a.rollCol = rollC.xyz;
    a.drips = min(int(counts.x), min(48, dripsN / 8));
    a.beads = min(int(counts.y), min(48, beadsN / 6));
    a.hem = hem; a.hemCol = hemCol; a.drip = drips; a.bead = beads;
    if (hemN < HEM_N || hemColN < HEM_N * 3) { return base0; }

    Sample s0 = evaluate(pos, a, true);
    if (s0.d > 24.0) { return base0; }
    const float e = 1.0;
    Sample sx = evaluate(pos + float2(e, 0.0), a, false);
    Sample sy = evaluate(pos + float2(0.0, e), a, false);

    float2 gd = float2(sx.d - s0.d, sy.d - s0.d) / e;     // outward direction of the outline
    float2 gh = float2(sx.h - s0.h, sy.h - s0.h) / e;     // thickness slope
    float3 base = float3(base0.rgb);

    // Light: from behind the glass, upper right. y grows downward.
    float3 L = normalize(float3(0.70, -0.48, 0.55));
    float2 toLight = normalize(float2(0.70, -0.70));

    // Outside the gel: a tight contact shadow, a little longer on the side away from the
    // light, and a thin line of colored light the gel focuses onto the glass there.
    float3 outside = base;
    {
        float d = max(s0.d, 0.0);
        float2 gn = length(gd) > 1e-4 ? normalize(gd) : float2(0.0, 1.0);
        float away = sat(dot(gn, -toLight));
        float shadow = exp(-d / 1.6) * (dark ? 0.30 : 0.22) + exp(-d / 5.0) * away * (dark ? 0.12 : 0.10);
        float caustic = exp(-sq((d - 3.2) / 1.5)) * away;
        outside *= 1.0 - shadow;
        if (dark) { outside += s0.col * (caustic * 0.32 + exp(-d / 7.0) * 0.07); }
        else { outside *= mix(float3(1.0), s0.col, caustic * 0.30); }
    }

    float cov = sat(0.5 - s0.d * 2.0);
    if (cov <= 0.0) { return half4(half3(outside), 1.0h); }

    float hgt = s0.h;
    float3 col = s0.col;
    float3 n = normalize(float3(-gh * 0.9, 1.0));
    float rim = 1.0 - smoothstep(0.0, 2.2, -s0.d);       // the last two points inside the edge

    // Refraction: the gel is a lens, it pulls the layer beneath toward its thick middle.
    float2 off = -n.xy * hgt * 0.62;
    float ol = length(off);
    if (ol > 34.0) { off *= 34.0 / ol; }
    float3 seen;
    seen.r = float(layer.sample(pos + off * 1.08).r);
    seen.g = float(layer.sample(pos + off).g);
    seen.b = float(layer.sample(pos + off * 0.92).b);

    // Bubbles: slow, sparse, trapped in the thick parts and drifting up.
    float bubbleAir = 0.0, bubbleRim = 0.0, bubbleHi = 0.0;
    if (hgt > 9.0) {
        float cell = 46.0;
        float2 bp = pos + float2(0.0, box.z * 3.0);
        float2 gid = floor(bp / cell);
        float3 rnd = hash32(gid + 101.0);
        if (rnd.x < 0.13) {
            float2 c = (gid + 0.25 + 0.5 * rnd.yz) * cell;
            c.x += 3.0 * sin(box.z * 0.7 + rnd.y * 6.28);
            float r = min(1.4 + 4.4 * hash12(gid + 7.0), hgt * 0.2);
            float dist = length(bp - c);
            float bc = sat((r - dist) * 2.0 + 0.5);
            bubbleAir = bc;
            bubbleRim = bc * smoothstep(r * 0.5, r, dist);
            bubbleHi = bc * smoothstep(r * 0.36, r * 0.1, length(bp - (c + float2(0.35, -0.35) * r)));
        }
    }

    // Absorption by thickness in the goo's own color (Beer-Lambert). Even the thinnest edge
    // carries some color, so the outline reads saturated; the thick lip and bulbs go deep.
    float3 cc = clamp(col, 0.03, 1.0);
    float3 sigma = (-log(cc) * 1.6 + 0.16) / 30.0;
    float pathLen = (5.0 + hgt * 1.15) * (1.0 - bubbleAir * 0.55);
    float3 T = exp(-sigma * pathLen);
    float3 gel = seen * T;

    // Light scattered inside the gel: the backlight makes it glow. In the dark it is the
    // main light source; in daylight a little keeps the thick parts from going muddy.
    float thick = sat(hgt / 34.0);
    float back = (dark ? 0.62 : 0.8) + (dark ? 0.6 : 0.4) * sat(0.3 + (pos.x / box.x) * 0.8 - (pos.y / box.y) * 0.6);   // brighter toward the light
    if (dark) {
        float3 glowCol = mix(col * 1.2, col * col * 0.85, pow(thick, 0.8));
        gel += glowCol * (1.0 - exp(-(hgt + 2.0) / 5.0)) * back * 0.92;
    } else {
        gel += col * (0.06 + 0.16 * thick) * back;
    }

    // The edge: in daylight the steep meniscus bends light away and reads as a deep line;
    // backlit at night it catches the light and glows.
    if (dark) { gel += (col * 0.6 + 0.12) * rim * 0.6 * back; }
    else { gel = mix(gel, gel * col * 0.55, rim * 0.75); }

    // Fresnel: the steep sides reflect the room.
    float F = pow(1.0 - sat(n.z), 3.0);
    float3 env = dark ? mix(col, float3(1.0), 0.4) : float3(1.0);
    gel = mix(gel, env, F * (dark ? 0.30 : 0.16) * (1.0 - rim));

    // Bubbles: air does not absorb, a dark rim, a pin of light.
    gel = mix(gel, gel * (dark ? 0.75 : 0.62), bubbleRim);
    gel += bubbleHi * (dark ? 0.7 : 0.9);

    // Highlights: a crisp, hard-edged key from the upper right (that is what reads as wet),
    // a soft sheen around it, and a faint second glint from the lower left.
    float3 H = normalize(L + float3(0.0, 0.0, 1.0));
    float ndh = sat(dot(n, H));
    // The roll is a horizontal tube: let its upper flank catch the key too.
    float inRoll = roll > 0.5 ? 1.0 - smoothstep(roll * 0.9, roll * 1.6, abs(pos.y - wipeY - roll * 0.5)) : 0.0;
    float th = mix(0.957, 0.93, inRoll);
    float crisp = smoothstep(th, th + 0.02, ndh) * 0.95;
    float sheen = pow(ndh, 40.0) * 0.22;
    float3 H2 = normalize(normalize(float3(-0.6, 0.55, 0.6)) + float3(0.0, 0.0, 1.0));
    float glint = smoothstep(0.965, 0.985, sat(dot(n, H2))) * 0.35;
    float hiMask = smoothstep(1.0, 4.0, hgt) * (1.0 - bubbleAir);
    gel += (crisp + sheen + glint) * hiMask * (dark ? 0.9 : 1.0);

    float3 outCol = mix(outside, gel, cov);
    return half4(half3(outCol), 1.0h);
}

// Fine film grain for the glass. Static, so it costs nothing per frame.
[[ stitchable ]] half4 grain(float2 pos, half4 color, float amount) {
    float n = fract(sin(dot(floor(pos), float2(12.9898, 78.233))) * 43758.5453);
    half g = half((n - 0.5) * amount);
    return half4(color.rgb + g * color.a, color.a);
}
