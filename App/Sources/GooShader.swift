import SwiftUI

// Draws the goo described by a GooFrame over the layer it is applied
// to (the glass and the type behind it), refracting and tinting what is underneath.
//
// Argument packing (must match `gooGlass` in Shaders.metal):
//   box     float4  (width, height, time, dark 0|1)
//   wipe    float4  (wipeY, roll, wet, floorY)
//   rollC   float4  (rollColor r, g, b, lowest y any goo, shadow or roll can reach)
//   counts  float4  (drip count, bead count, highest hem y, 0)
//   hem     floatArray  hemSamples values
//   hemCol  floatArray  hemSamples * 3 (r, g, b per sample)
//   drips   floatArray  8 per drip: x, top, head, headR, neckR, r, g, b   (one zero dummy when empty;
//           the shader paints drips with the blended curtain color at their x, so r, g, b are spare)
//   beads   floatArray  6 per bead: x, y, r, r, g, b                      (one zero dummy when empty)
extension View {
    func gooGlass(_ frame: GooFrame, dark: Bool) -> some View {
        modifier(GooGlassEffect(frame: frame, dark: dark))
    }
}

private struct GooGlassEffect: ViewModifier {
    let frame: GooFrame
    let dark: Bool

    /// How far the shader may look away from a pixel: refraction through the thickest gel.
    static let maxOffset = CGSize(width: 40, height: 40)

    func body(content: Content) -> some View {
        let idle = frame.isClean && frame.wet <= 0.001
        content.compositingGroup().layerEffect(Self.shader(frame, dark: dark), maxSampleOffset: Self.maxOffset, isEnabled: !idle)
    }

    static func shader(_ f: GooFrame, dark: Bool) -> Shader {
        let n = GooFrame.hemSamples
        var hem = [Float](repeating: 0, count: n)
        var hemCol = [Float](repeating: 0, count: n * 3)
        for i in 0..<n {
            hem[i] = i < f.hem.count ? f.hem[i] : 0
            let c = i < f.hemColor.count ? f.hemColor[i] : SIMD3(0.62, 0.90, 0.20)
            hemCol[i * 3] = c.x; hemCol[i * 3 + 1] = c.y; hemCol[i * 3 + 2] = c.z
        }
        let hemTop = hem.max() ?? 0

        let drips = f.drips.prefix(GooFrame.maxDrips)
        var dripData: [Float] = []
        dripData.reserveCapacity(max(1, drips.count) * 8)
        var lowest: Float = f.wipeY + f.roll * 1.6
        if hemTop > 0.5 { lowest = max(lowest, hemTop) }
        for d in drips {
            dripData += [d.x, d.top, d.head, d.headR, d.neckR, d.color.x, d.color.y, d.color.z]
            lowest = max(lowest, d.head + d.headR * 1.1)
        }
        if dripData.isEmpty { dripData = [Float](repeating: 0, count: 8) }

        let beads = f.beads.prefix(GooFrame.maxBeads)
        var beadData: [Float] = []
        beadData.reserveCapacity(max(1, beads.count) * 6)
        for b in beads {
            beadData += [b.x, b.y, b.r, b.color.x, b.color.y, b.color.z]
            lowest = max(lowest, b.y + b.r * 1.2)
        }
        if beadData.isEmpty { beadData = [Float](repeating: 0, count: 6) }
        // Room for the contact shadow and caustic just outside the lowest edge.
        lowest += 22

        return ShaderLibrary.gooGlass(
            .float4(Float(f.size.width), Float(f.size.height), f.time, dark ? 1 : 0),
            .float4(f.wipeY, f.roll, f.wet, f.floorY),
            .float4(f.rollColor.x, f.rollColor.y, f.rollColor.z, lowest),
            .float4(Float(drips.count), Float(beads.count), hemTop, 0),
            .floatArray(hem),
            .floatArray(hemCol),
            .floatArray(dripData),
            .floatArray(beadData)
        )
    }
}
