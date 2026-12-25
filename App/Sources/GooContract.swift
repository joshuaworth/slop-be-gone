import SwiftUI
import SlopEngine

// The contract between the goo simulation (GooSim.swift), the shader (GooShader.swift,
// Shaders.metal), the squeegee (Squeegee.swift) and the scene (SceneView.swift).
// All coordinates are points in the scene's space: origin top left, y grows downward.
// The scene is the whole window. The simulation, the shader and the squeegee all meet here.

/// One thing the scan found that can go. The goo is the data: every big item is a drip.
struct GooItem: Equatable {
    let name: String
    let bytes: Int64
    let kind: SlopKind
}

/// A drip hanging from the curtain: a neck from the hem down to a heavy head.
struct GooDrip {
    var x: Float          // centre line
    var top: Float        // where the neck leaves the curtain
    var head: Float       // centre of the bulb at the bottom
    var headR: Float      // bulb radius
    var neckR: Float      // neck radius at its thinnest
    var color: SIMD3<Float>
}

/// A loose drop: fallen from a drip, or streaking down during a scan.
struct GooBead {
    var x: Float
    var y: Float
    var r: Float
    var color: SIMD3<Float>
}

/// A label that belongs to a drip, for hover.
struct GooTag: Identifiable {
    var id: String { title }
    let title: String
    let bytes: Int64
    let kind: SlopKind
    /// Hover target around the drip's head.
    let rect: CGRect
}

/// Everything the shader needs to draw one frame of goo on the glass.
struct GooFrame {
    static let hemSamples = 64
    static let maxDrips = 48
    static let maxBeads = 48

    var size: CGSize = .zero
    var time: Float = 0
    /// The curtain. Goo hangs from the top edge down to hem[i] points at x = i / (hemSamples - 1) * width.
    /// 0 means clean glass at that x. Always hemSamples long.
    var hem: [Float] = Array(repeating: 0, count: GooFrame.hemSamples)
    /// Goo color at each hem sample. Always hemSamples long.
    var hemColor: [SIMD3<Float>] = Array(repeating: SIMD3(0.62, 0.90, 0.20), count: GooFrame.hemSamples)
    var drips: [GooDrip] = []     // at most maxDrips
    var beads: [GooBead] = []     // at most maxBeads
    /// The squeegee has scraped everything above this y clean. 0 = nothing wiped yet.
    var wipeY: Float = 0
    /// Goo rolled up along the blade's leading (lower) edge, as a thickness in points.
    var roll: Float = 0
    var rollColor: SIMD3<Float> = SIMD3(0.62, 0.90, 0.20)
    /// 0...1: the film of water and streaks the blade leaves above wipeY. Fades to 0 as the glass dries.
    var wet: Float = 0
    /// Goo that falls below this y is in the gutter and not drawn.
    var floorY: Float = 0
    /// Hover targets, biggest first.
    var tags: [GooTag] = []

    var isClean: Bool { drips.isEmpty && beads.isEmpty && roll < 0.5 && (hem.max() ?? 0) < 0.5 }
}

/// Where the squeegee is this frame.
struct BladeState: Equatable {
    /// The rubber edge, as a y in scene points.
    var y: CGFloat = 0
    /// 0 = lifted off the glass (flying, scrapes nothing). 1 = pressed on the glass.
    var contact: CGFloat = 0
    /// Lean of the tool, radians. Positive leans the handle toward the viewer's right.
    var tilt: CGFloat = 0
    /// True while it rests on the sill as the button.
    var resting = true
}

// MARK: - Development aids (launch flags --goo-fixture and --goo-debug)

extension GooFrame {
    /// A hand-made frame, so the shader can be built and judged before the simulation exists.
    /// Loops every 12 seconds: hangs for 7, then a wipe travels down for 3.5, then clean glass.
    static func fixture(size: CGSize, t: Double) -> GooFrame {
        var f = GooFrame()
        f.size = size; f.time = Float(t.truncatingRemainder(dividingBy: 3600)); f.floorY = Float(size.height - Layout.sill)
        let w = Float(size.width), h = Float(size.height)
        let colors: [SIMD3<Float>] = [SIMD3(0.62, 0.90, 0.20), SIMD3(1.00, 0.52, 0.16), SIMD3(0.20, 0.82, 0.88), SIMD3(0.62, 0.50, 1.00)]
        for i in 0..<hemSamples {
            let u = Float(i) / Float(hemSamples - 1)
            f.hem[i] = h * 0.26 + h * 0.07 * sin(u * 9 + Float(t) * 0.3) + h * 0.03 * sin(u * 23)
            f.hemColor[i] = u < 0.62 ? colors[0] : u < 0.8 ? colors[1] : u < 0.92 ? colors[2] : colors[3]
        }
        let xs: [Float] = [0.08, 0.2, 0.33, 0.47, 0.6, 0.72, 0.86, 0.95]
        let len: [Float] = [0.30, 0.12, 0.42, 0.2, 0.34, 0.1, 0.26, 0.16]
        for (i, u) in xs.enumerated() {
            let top = f.hem[Int(u * Float(hemSamples - 1))] - 10
            let r = 14 + len[i] * 50
            f.drips.append(GooDrip(x: u * w, top: top, head: top + len[i] * h + 6 * sin(Float(t) * 1.3 + Float(i)), headR: r, neckR: r * 0.38,
                                   color: f.hemColor[Int(u * Float(hemSamples - 1))]))
            f.tags.append(GooTag(title: "project-\(i)/build", bytes: Int64(len[i] * 10_000_000_000), kind: .buildOutput,
                                 rect: CGRect(x: CGFloat(u * w - r), y: CGFloat(top + len[i] * h - r), width: CGFloat(2 * r), height: CGFloat(2 * r))))
        }
        for i in 0..<5 {
            let u = Float(i) * 0.19 + 0.12
            let y = (Float(t) * 90 + Float(i) * 140).truncatingRemainder(dividingBy: h)
            f.beads.append(GooBead(x: u * w, y: y, r: 7 + Float(i), color: colors[i % 4]))
        }
        let cycle = t.truncatingRemainder(dividingBy: 12)
        if cycle > 7 {
            let p = Float(min(1, (cycle - 7) / 3.5))
            f.wipeY = p * f.floorY
            f.roll = p < 1 ? 10 + 34 * p : 0
            f.wet = cycle < 10.5 ? 1 : Float(max(0, 1 - (cycle - 10.5) / 1.5))
        }
        return f
    }
}

/// Flat, unshaded drawing of a GooFrame: for checking the simulation's geometry by eye.
struct GooDebugOverlay: View {
    let frame: GooFrame
    var body: some View {
        Canvas { ctx, size in
            let n = GooFrame.hemSamples
            var curtain = Path()
            curtain.move(to: .zero)
            for i in 0..<n { curtain.addLine(to: CGPoint(x: size.width * CGFloat(i) / CGFloat(n - 1), y: CGFloat(frame.hem[i]))) }
            curtain.addLine(to: CGPoint(x: size.width, y: 0)); curtain.closeSubpath()
            ctx.fill(curtain, with: .color(.green.opacity(0.45)))
            for d in frame.drips {
                let c = Color(red: Double(d.color.x), green: Double(d.color.y), blue: Double(d.color.z)).opacity(0.7)
                ctx.fill(Path(CGRect(x: CGFloat(d.x - d.neckR), y: CGFloat(d.top), width: CGFloat(2 * d.neckR), height: CGFloat(d.head - d.top))), with: .color(c))
                ctx.fill(Path(ellipseIn: CGRect(x: CGFloat(d.x - d.headR), y: CGFloat(d.head - d.headR), width: CGFloat(2 * d.headR), height: CGFloat(2 * d.headR))), with: .color(c))
            }
            for b in frame.beads {
                ctx.fill(Path(ellipseIn: CGRect(x: CGFloat(b.x - b.r), y: CGFloat(b.y - b.r), width: CGFloat(2 * b.r), height: CGFloat(2 * b.r))),
                         with: .color(Color(red: Double(b.color.x), green: Double(b.color.y), blue: Double(b.color.z)).opacity(0.7)))
            }
            if frame.wipeY > 0 {
                ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: CGFloat(frame.wipeY))), with: .color(.white.opacity(0.5 * Double(frame.wet) + 0.2)))
                ctx.fill(Path(CGRect(x: 0, y: CGFloat(frame.wipeY), width: size.width, height: CGFloat(frame.roll))), with: .color(.red.opacity(0.5)))
            }
            for t in frame.tags { ctx.stroke(Path(t.rect), with: .color(.blue), lineWidth: 1) }
            ctx.stroke(Path(CGRect(x: 0, y: CGFloat(frame.floorY), width: size.width, height: 1)), with: .color(.red), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}
