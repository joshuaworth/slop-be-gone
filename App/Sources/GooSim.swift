import SwiftUI
import SlopEngine

// Turns the scan's items into goo hanging on the glass and
// moves it through time: pouring in, sagging, dripping, being scraped by the blade.
//
// Model, in short:
// - The curtain is an analytic function of (x, time): a settled depth from the data (mean depth
//   from total bytes, a per-kind weight, layered value noise for lumps) shaped by a pour curve,
//   a slow creep, a slow breathing swell and gaussian sags under heavy drips.
// - Drips are analytic too: each lets down on its own clock (fast, then creeping), sways, and
//   after shedding a bead snaps up and slowly regrows.
// - Beads (shed drops and scan streaks) are the only integrated bodies: fixed 1/120 s sub-steps,
//   gravity against viscous drag, so they start slow and reach a terminal speed.
// - The wipe is a one-way ratchet on the blade's rubber edge. Everything it passes is scraped
//   into the roll, whose thickness and color come from the area and color of what it took.
// All randomness comes from a generator seeded by the items, so a scan always looks the same.
final class GooSim {
    var scanning = false

    // MARK: Tuning

    private static let step = 1.0 / 120.0
    private static let maxFrameStep = 0.25
    private static let maxDripCount = 14
    private static let minShare: Float = 0.06
    private static let rollCap: Float = 46
    private static let drainSeconds = 0.4
    private static let drySeconds = 2.5

    // MARK: Loaded scene

    private struct Span { var a: Float; var b: Float; var color: SIMD3<Float>; var mul: Float }

    private struct Drip {
        let name: String
        let bytes: Int64
        let kind: SlopKind
        let u: Float            // home position across the width, 0...1
        let radius: Float       // full bulb radius, points
        let lenFrac: Float      // share of the room between hem and floor it hangs into
        let color: SIMD3<Float>
        let swayA: Float, swayW: Float, swayP: Float, bobP: Float
        let start: Double       // seconds after load when it starts to let down
        var nextShed: Double
        var lastShed: Double = -1e9
    }

    private struct Bead {
        var x: Float, y: Float, vx: Float, vy: Float, r: Float
        var color: SIMD3<Float>
        var gravity: Float, drag: Float, phase: Float
        /// A streak that runs during a scan (not a drop shed by a drip).
        var scan = false
    }

    private struct DripShape { var x: Float, top: Float, head: Float, r: Float, neck: Float, progress: Float }

    private var spans: [Span] = []
    private var drips: [Drip] = []
    private var beads: [Bead] = []
    private var depth: Float = 0              // mean settled depth, fraction of the pane
    private var seed: UInt64 = 0x5EED
    private var rng = SplitMix64(seed: 0x5EED)

    // Drip x positions in points, relaxed so bulbs do not sit on each other; cached per width.
    private var placedWidth: Float = -1
    private var placedX: [Float] = []

    // MARK: Clock and clear state

    private var simT: Double = 0
    private var lastWall: Double?
    private var loadPending = false
    private var loadT: Double = -1e9
    private var lastPhase: AppModel.Phase?
    private var doneT: Double?
    private var nextScanBead: Double = 0

    private var wipeY: Float = 0
    private var cleared = false
    private var scrapedArea: Float = 0
    private var scrapedColor = SIMD3<Float>(repeating: 0)
    private var roll: Float = 0
    private var rollColor = SIMD3<Float>(0.62, 0.90, 0.20)
    private var drainT: Double?
    private var rollAtDrain: Float = 0
    private var wiped = false

    private var hasGoo: Bool { !spans.isEmpty && !cleared }

    // MARK: Load

    func load(items: [GooItem]) {
        let list = items.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
        loadPending = true
        wipeY = 0; cleared = false; wiped = false
        scrapedArea = 0; scrapedColor = .zero; roll = 0; drainT = nil; rollAtDrain = 0
        doneT = nil
        spans = []; drips = []; placedWidth = -1; placedX = []
        beads.removeAll { !$0.scan }  // shed drops of the old goo; scan streaks drain on their own
        guard !list.isEmpty else { depth = 0; return }

        var h: UInt64 = 0xcbf29ce484222325
        for it in list {
            for b in it.name.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
            h = (h ^ UInt64(bitPattern: it.bytes)) &* 0x100000001b3
        }
        seed = h
        rng = SplitMix64(seed: h)

        let total = list.reduce(Int64(0)) { $0 + $1.bytes }
        let gb = Double(total) / 1e9
        depth = Float(min(0.62, max(0.10, 0.10 + 0.085 * log2(1 + gb))))

        // Kinds across the width: one span per family of goo, biggest on the left.
        var famBytes: [String: Int64] = [:], famColor: [String: SIMD3<Float>] = [:]
        for it in list {
            let f = Palette.family(it.kind)
            famBytes[f, default: 0] += it.bytes
            if famColor[f] == nil { famColor[f] = Palette.gooRGB(it.kind) }
        }
        let fams = famBytes.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        let raw = fams.map { Float(Double($0.value) / Double(total)) }
        let shares = Self.waterFill(raw, min: Self.minShare)
        let maxRaw = raw.max() ?? 1
        var a: Float = 0
        var famIndex: [String: Int] = [:]
        var mulSum: Float = 0
        for (i, f) in fams.enumerated() {
            let m = 0.9 + 0.2 * raw[i] / maxRaw   // heavier kinds hang a little lower
            spans.append(Span(a: a, b: a + shares[i], color: famColor[f.key]!, mul: m))
            famIndex[f.key] = i
            mulSum += shares[i] * m
            a += shares[i]
        }
        spans[spans.count - 1].b = 1
        for i in spans.indices { spans[i].mul /= mulSum }   // keep the mean depth exact

        // Drips: one per big item, placed inside its kind's span.
        let top = Array(list.prefix(Self.maxDripCount))
        let bmax = Double(top[0].bytes)
        let heaviness = (depth - 0.10) / 0.52
        let maxFrac: Float = 0.55 * (0.35 + 0.65 * heaviness)
        var byFam: [Int: [Int]] = [:]
        for (j, it) in top.enumerated() { byFam[famIndex[Palette.family(it.kind)]!, default: []].append(j) }
        var us = [Float](repeating: 0.5, count: top.count)
        for (fi, members) in byFam.sorted(by: { $0.key < $1.key }) {
            let s = spans[fi]
            var slots = Array(0..<members.count)
            for k in stride(from: slots.count - 1, to: 0, by: -1) { slots.swapAt(k, Int(rng.next() % UInt64(k + 1))) }
            for (m, j) in members.enumerated() {
                let jitter = (rng.float() - 0.5) * 0.5
                us[j] = s.a + (Float(slots[m]) + 0.5 + jitter) / Float(members.count) * (s.b - s.a)
            }
        }
        for (j, it) in top.enumerated() {
            let b = Double(it.bytes)
            let r = 12 + 34 * Float(min(1, b / 16e9).squareRoot())
            let lf = maxFrac * max(0.18, 1 + Float(log10(b / bmax)) / 2.5)
            let start = Motion.pourSeconds * 0.55 + Double(j) * 0.11
            drips.append(Drip(name: it.name, bytes: it.bytes, kind: it.kind, u: us[j], radius: r, lenFrac: lf,
                              color: Palette.gooRGB(it.kind),
                              swayA: 0.8 + rng.float() * 1.4 + r * 0.03, swayW: 2 * .pi / (5.5 + rng.float() * 3.5),
                              swayP: rng.float() * 2 * .pi, bobP: rng.float() * 2 * .pi,
                              start: start, nextShed: start + 5 + Double(rng.float()) * 14))
        }
    }

    /// Shares that sum to 1 with every one at least `min`, the rest kept in proportion.
    private static func waterFill(_ raw: [Float], min lo: Float) -> [Float] {
        var fixed = Set<Int>()
        var out = raw
        while true {
            let free = 1 - lo * Float(fixed.count)
            let sumFree = raw.indices.filter { !fixed.contains($0) }.reduce(Float(0)) { $0 + raw[$1] }
            var changed = false
            for i in raw.indices {
                if fixed.contains(i) { out[i] = lo; continue }
                out[i] = sumFree > 0 ? raw[i] / sumFree * free : free
                if out[i] < lo { fixed.insert(i); changed = true }
            }
            if !changed || fixed.count == raw.count { return out }
        }
    }

    // MARK: Advance

    func advance(to t: Double, size: CGSize, blade: BladeState, phase: AppModel.Phase, reduceMotion: Bool) -> GooFrame {
        let dt = min(Self.maxFrameStep, max(0, lastWall.map { t - $0 } ?? 0))
        lastWall = t
        let w = Float(size.width), floorY = Float(size.height - Layout.sill)
        let motion = !reduceMotion

        if loadPending { loadPending = false; loadT = simT }
        if phase != lastPhase {
            if phase == .done { doneT = simT }
            if phase == .clearing { doneT = nil }
            lastPhase = phase
        }
        placeDrips(width: w)

        // Fixed sub-steps for everything that integrates: beads, sheds, scan streaks.
        var remaining = dt
        while remaining > 1e-9 {
            let h = min(Self.step, remaining)
            stepBodies(h, width: w, floorY: floorY, phase: phase, motion: motion)
            simT += h
            remaining -= h
        }

        let age = motion ? simT - loadT : 1e6
        let n = GooFrame.hemSamples
        var f = GooFrame()
        f.size = size
        f.time = Float(simT.truncatingRemainder(dividingBy: 3600))
        f.floorY = floorY

        // Geometry at this instant, before the blade takes its share.
        var hemRaw = [Float](repeating: 0, count: n)
        if hasGoo {
            for i in 0..<n {
                let u = Float(i) / Float(n - 1)
                hemRaw[i] = hemDepth(u: u, x: u * w, age: age, floorY: floorY, motion: motion)
            }
        }
        var shapes: [DripShape?] = drips.indices.map { hasGoo ? dripShape($0, age: age, floorY: floorY, motion: motion) : nil }

        // The wipe: a ratchet on the rubber edge while it presses the glass.
        let scraping = (phase == .clearing || phase == .done) && blade.contact >= 0.5
        var newWipe = wipeY
        if scraping { newWipe = max(wipeY, Float(blade.y)) }
        if phase == .done && !scraping && hasGoo {
            // The blade left the glass before the bottom: finish the stroke so done is clean.
            newWipe = wipeY + floorY / 0.9 * Float(dt)
        }
        newWipe = min(newWipe, floorY)
        if newWipe > wipeY {
            wiped = true
            let dx = w / Float(n - 1)
            for i in 0..<n where hemRaw[i] > wipeY {
                let a = (min(hemRaw[i], newWipe) - wipeY) * dx * ((i == 0 || i == n - 1) ? 0.5 : 1)
                scrape(a, color: hemColorAt(Float(i) / Float(n - 1)))
            }
            for j in drips.indices {
                guard let s = shapes[j] else { continue }
                scrape(Self.areaAbove(newWipe, s) - Self.areaAbove(wipeY, s), color: drips[j].color)
            }
            let gone = beads.filter { $0.y + $0.r < newWipe }
            for b in gone { scrape(.pi * b.r * b.r, color: b.color) }
            beads.removeAll { $0.y + $0.r < newWipe }
            wipeY = newWipe
        }
        if wiped && !cleared && wipeY >= floorY - 1.5 {
            wipeY = floorY
            cleared = true
            beads.removeAll()
            shapes = shapes.map { _ in nil }
        }

        // The roll along the blade: grows with what it took, drains into the gutter at the bottom.
        if wiped {
            let target = Self.rollCap * (1 - exp(-scrapedArea / max(1, w * 110)))
            if cleared {
                if drainT == nil { drainT = simT; rollAtDrain = roll }
                let s = Float(min(1, (simT - drainT!) / Self.drainSeconds))
                roll = rollAtDrain * pow(1 - s, 1.6)
            } else {
                roll += (target - roll) * Float(1 - exp(-dt / 0.06))
            }
            if scrapedArea > 0 { rollColor = scrapedColor / scrapedArea }
        }
        f.wipeY = wipeY
        f.roll = roll < 0.05 ? 0 : roll
        f.rollColor = rollColor
        if wiped {
            if let d = doneT { f.wet = 1 - Self.smoothstep(0, Float(Self.drySeconds), Float(simT - d)) } else { f.wet = 1 }
        }

        // The curtain, cut by the wipe. Columns the blade has passed sit exactly on the wipe line
        // (zero visible goo, since nothing shows above wipeY) so the hem stays a smooth curve for
        // the shader's spline; once the blade is below the whole curtain the hem is all zero.
        let curtainLeft = wipeY > 0 ? hemRaw.contains { $0 > wipeY + 0.5 } : true
        for i in 0..<n {
            let u = Float(i) / Float(n - 1)
            let h = hemRaw[i]
            if h < 0.5 || !curtainLeft { f.hem[i] = 0 } else { f.hem[i] = wipeY > 0 ? max(h, wipeY) : h }
            f.hemColor[i] = hemColorAt(u)
        }

        // Drips, cut by the wipe; each big one carries its hover tag.
        for j in drips.indices {
            guard var s = shapes[j] else { continue }
            if wipeY > 0 {
                if s.head + s.r <= wipeY { continue }
                s.top = min(max(s.top, wipeY), s.head)
            }
            let d = drips[j]
            f.drips.append(GooDrip(x: s.x, top: s.top, head: s.head, headR: s.r, neckR: s.neck, color: d.color))
            if s.progress > 0.35 {
                let side = CGFloat(max(44, 2 * s.r + 10))
                f.tags.append(GooTag(title: d.name, bytes: d.bytes, kind: d.kind,
                                     rect: CGRect(x: CGFloat(s.x) - side / 2, y: CGFloat(s.head) - side / 2, width: side, height: side)))
            }
        }

        for b in beads.prefix(GooFrame.maxBeads) {
            f.beads.append(GooBead(x: b.x, y: b.y, r: b.r, color: b.color))
        }
        return f
    }

    private func scrape(_ area: Float, color: SIMD3<Float>) {
        guard area > 0 else { return }
        scrapedArea += area
        scrapedColor += color * area
    }

    // MARK: Bodies

    private func stepBodies(_ h: Double, width w: Float, floorY: Float, phase: AppModel.Phase, motion: Bool) {
        let hf = Float(h)
        let T = simT + h
        let age = T - loadT

        // A drip that has hung a while lets go of its bulb; it snaps up and slowly regrows.
        if motion && hasGoo && phase == .ready && wipeY == 0 {
            for j in drips.indices where T >= drips[j].nextShed && age - drips[j].start > 2.5 {
                drips[j].nextShed = T + 13 + Double(rng.float()) * 16
                guard beads.count < GooFrame.maxBeads - 4, let s = dripShape(j, age: age, floorY: floorY, motion: true) else { continue }
                drips[j].lastShed = T
                beads.append(Bead(x: s.x, y: s.head + s.r * 0.15, vx: 0, vy: 24, r: s.r * 0.58, color: drips[j].color,
                                  gravity: 900, drag: 2.0 + rng.float() * 0.8, phase: rng.float() * 6.28))
            }
        }

        // While looking, on clean glass: a few small drops run down from the top and leave nothing.
        if motion && scanning && !hasGoo && T >= nextScanBead {
            nextScanBead = T + 0.55 + Double(rng.float()) * 0.8
            if beads.count < 5 {
                let palette: [SIMD3<Float>] = [Palette.gooRGB(.buildOutput), Palette.gooRGB(.buildOutput), Palette.gooRGB(.dependencies),
                                               Palette.gooRGB(.toolCache), Palette.gooRGB(.simulator), Palette.gooRGB(.worktree),
                                               Palette.gooRGB(.oldSymbols)]
                let r = 3.5 + rng.float() * 3.5
                beads.append(Bead(x: (0.06 + 0.88 * rng.float()) * w, y: -r - 2, vx: 0, vy: 0, r: r,
                                  color: palette[Int(rng.next() % UInt64(palette.count))],
                                  gravity: 1000, drag: 2.3 + rng.float() * 1.0, phase: rng.float() * 6.28, scan: true))
            }
        }

        // Gravity against the drag of goo on glass: slow to start, then a steady run that stutters.
        // Once the scan is over (or goo pours in) scan streaks let go of the glass: no drag, a hard
        // pull of gravity, so any still on the pane are in the gutter within about 0.65 s.
        let flush = !scanning || hasGoo
        let tf = Float(T)
        for k in beads.indices {
            var b = beads[k]
            if b.scan && flush {
                b.vy += 3000 * hf
            } else {
                let stutter = 1 + 0.45 * sin(tf * 3.1 + b.phase)
                b.vy += (b.gravity - b.drag * stutter * b.vy) * hf
            }
            b.vx = 6 * sin(tf * 0.9 + b.phase * 2) * min(1, b.vy / 200)
            b.y += b.vy * hf
            b.x += b.vx * hf
            beads[k] = b
        }
        beads.removeAll { $0.y - $0.r > floorY }
    }

    // MARK: Curtain

    /// Depth of the curtain's lower edge at u (0...1 across), in points from the top.
    private func hemDepth(u: Float, x: Float, age: Double, floorY: Float, motion: Bool) -> Float {
        let lumps = 0.22 * noise(u * 2.3, 1) + 0.10 * noise(u * 5.9, 2) + 0.045 * noise(u * 13.7, 3)
        let settled = depth * floorY * familyMul(u) * (1 + lumps)
        var d = settled
        if motion {
            // Pour: each column starts a moment apart, falls fast, then creeps to rest.
            let delay = 0.18 * Double(0.5 + 0.5 * noise(u * 3.1, 4))
            let dur = (Motion.pourSeconds - delay) * Double(0.82 + 0.18 * (0.5 + 0.5 * noise(u * 4.3, 5)))
            let tau = Float(min(1, max(0, (age - delay) / dur)))
            let pour = 1 - pow(1 - tau, 3)
            let creep = Float(1 - exp(-max(0, age - Motion.pourSeconds) / 4.0))
            let breathe = 0.016 * sin(Float(simT) * 0.42 + 6 * noise(u * 1.7, 6))
            d = settled * pour * (1 + 0.035 * creep + breathe)
        } else {
            d = settled * 1.035
        }
        // Heavy drips pull the hem down around where they hang.
        for j in drips.indices {
            let p = motion ? Self.letdown(age - drips[j].start) : 1
            guard p > 0, j < placedX.count else { continue }
            let r = drips[j].radius
            let sigma = 1.3 * r + 8
            let dx = x - placedX[j]
            d += 0.5 * r * p * exp(-dx * dx / (2 * sigma * sigma))
        }
        return min(d, floorY - 8)
    }

    private func weights(_ u: Float) -> [Float] {
        let e: Float = 0.012
        return spans.enumerated().map { i, s in
            let lo: Float = i == 0 ? 1 : Self.smoothstep(s.a - e, s.a + e, u)
            let hi: Float = i == spans.count - 1 ? 0 : Self.smoothstep(s.b - e, s.b + e, u)
            return max(0, lo - hi)
        }
    }

    private func familyMul(_ u: Float) -> Float {
        let ws = weights(u)
        let sum = ws.reduce(0, +)
        guard sum > 0 else { return 1 }
        return zip(ws, spans).reduce(Float(0)) { $0 + $1.0 * $1.1.mul } / sum
    }

    private func hemColorAt(_ u: Float) -> SIMD3<Float> {
        guard !spans.isEmpty else { return Palette.gooRGB(.buildOutput) }
        let ws = weights(u)
        let sum = ws.reduce(0, +)
        guard sum > 0 else { return spans[0].color }
        return zip(ws, spans).reduce(SIMD3<Float>(repeating: 0)) { $0 + $1.0 * $1.1.color } / sum
    }

    // MARK: Drips

    /// Fast at first, then creeping: most of the length in the first second, the rest over many.
    private static func letdown(_ e: Double) -> Float {
        guard e > 0 else { return 0 }
        let s = smoothstep(0, 0.12, Float(e))
        return s * Float(0.9 * (1 - exp(-e / 0.42)) + 0.1 * (1 - exp(-e / 5)))
    }

    private func dripShape(_ j: Int, age: Double, floorY: Float, motion: Bool) -> DripShape? {
        guard j < placedX.count else { return nil }
        let d = drips[j]
        let e = age - d.start
        let p = motion ? Self.letdown(e) : 1
        guard p > 0 else { return nil }
        let T = Float(simT)
        // After a shed: up quickly, back slowly.
        let s = motion ? age - (d.lastShed - loadT) : 1e9
        let shed = s > 0 ? Float((1 - exp(-s / 0.07)) * exp(-s / 3.2)) : 0

        let hem = hemDepth(u: d.u, x: placedX[j], age: age, floorY: floorY, motion: motion)
        let settledHem = hemDepth(u: d.u, x: placedX[j], age: 1e6, floorY: floorY, motion: false)
        let grow: Float = motion ? Float(1 - exp(-max(0, e) / 0.3)) : 1
        let r = d.radius * (0.35 + 0.65 * grow) * (1 - 0.38 * shed)
        let room = floorY - settledHem
        let lmax = max(min(d.lenFrac * room, room - d.radius - 6), min(d.radius * 1.8, room - d.radius - 6))
        let bob: Float = motion ? 0.012 * sin(T * 0.6 + d.bobP) : 0
        let len = max(0, lmax) * p * (1 - 0.42 * shed) * (1 + bob)
        let sway: Float = motion ? d.swayA * sin(d.swayW * T + d.swayP) * p : 0
        let head = min(hem + max(len, r * 0.3), floorY - r - 2)
        return DripShape(x: placedX[j] + sway, top: hem - 0.45 * r, head: head, r: r,
                         neck: max(3, r * (0.44 - 0.14 * p)), progress: p)
    }

    /// Area of a drip lying above y, for what the blade scrapes.
    private static func areaAbove(_ y: Float, _ s: DripShape) -> Float {
        let neck = 2 * s.neck * min(max(y - s.top, 0), max(0, s.head - s.top))
        let bulb = Float.pi * s.r * s.r * min(1, max(0, (y - (s.head - s.r)) / (2 * s.r)))
        return neck + bulb
    }

    /// Spread drips so bulbs do not pile onto each other; stays inside the glass.
    private func placeDrips(width w: Float) {
        guard abs(w - placedWidth) > 0.5 || placedX.count != drips.count else { return }
        placedWidth = w
        var xs = drips.map { $0.u * w }
        for _ in 0..<32 {
            for i in xs.indices {
                for k in xs.indices where k > i {
                    let need = 0.9 * (drips[i].radius + drips[k].radius) + 6
                    let dx = xs[k] - xs[i]
                    if abs(dx) < need {
                        let push = (need - abs(dx)) / 2 * (dx >= 0 ? 1 : -1)
                        xs[i] -= push; xs[k] += push
                    }
                }
            }
            for i in xs.indices { xs[i] = min(max(xs[i], drips[i].radius + 8), w - drips[i].radius - 8) }
        }
        placedX = xs
    }

    // MARK: Noise and helpers

    /// Smooth 1D value noise in -1...1, seeded per channel.
    private func noise(_ x: Float, _ channel: UInt64) -> Float {
        let i = floor(x)
        let f = x - i
        let s = f * f * f * (f * (f * 6 - 15) + 10)
        let a = lattice(Int64(i), channel), b = lattice(Int64(i) + 1, channel)
        return a + (b - a) * s
    }

    private func lattice(_ i: Int64, _ channel: UInt64) -> Float {
        var z = (UInt64(bitPattern: i) &* 0x9E3779B97F4A7C15) ^ (seed &+ channel &* 0xD1B54A32D192ED03)
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Float(z >> 40) / Float(1 << 24) * 2 - 1
    }

    private static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}

/// Small, fast, deterministic generator.
private struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    /// 0..<1
    mutating func float() -> Float { Float(next() >> 40) / Float(1 << 24) }
}
