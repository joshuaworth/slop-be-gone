import SwiftUI
import AppKit
import SlopEngine

// The pieces SceneView composes: timing curves, type metrics, the
// glass and its light, the sill, masked lines of type, the sill links and the hover tag.
// Everything here is a pure function of time so every frame can be captured and judged.

// MARK: - Curves

enum Curve {
    static func clamp(_ x: Double, _ lo: Double = 0, _ hi: Double = 1) -> Double { min(hi, max(lo, x)) }

    /// A damped spring from 0 to 1 started at t = 0. `response` is the period of the
    /// undamped oscillation, `damping` the damping fraction (1 = critically damped).
    static func spring(_ t: Double, response: Double = 0.6, damping: Double = 0.78) -> Double {
        guard t > 0 else { return 0 }
        let w = 2 * Double.pi / response
        if damping >= 1 { return 1 - exp(-w * t) * (1 + w * t) }
        let wd = w * sqrt(1 - damping * damping)
        return 1 - exp(-damping * w * t) * (cos(wd * t) + (damping * w / wd) * sin(wd * t))
    }

    /// Falls away under gravity: slow to start, fast at the end.
    static func easeIn(_ p: Double) -> Double { let x = clamp(p); return x * x * x }
    static func easeOut(_ p: Double) -> Double { let x = clamp(p); return 1 - pow(1 - x, 3) }
    /// Counting digits: races off, creeps into the final figure.
    static func expoOut(_ p: Double) -> Double { let x = clamp(p); return x >= 1 ? 1 : (1 - pow(2, -10 * x)) / (1 - pow(2, -10)) }
}

// MARK: - Type metrics

/// Real font metrics, so type can be set on a baseline and masks can hug a line.
struct FaceMetrics {
    let size: CGFloat
    let ascent: CGFloat
    let descent: CGFloat   // positive
    let cap: CGFloat
    let nsFont: NSFont

    var lineHeight: CGFloat { ascent + descent }

    static func display(_ size: CGFloat) -> FaceMetrics {
        let f = NSFont(name: "BagelFatOne-Regular", size: size) ?? .systemFont(ofSize: size, weight: .black)
        return FaceMetrics(size: size, ascent: f.ascender, descent: -f.descender, cap: f.capHeight, nsFont: f)
    }

    static func text(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> FaceMetrics {
        let f = NSFont.systemFont(ofSize: size, weight: weight)
        return FaceMetrics(size: size, ascent: f.ascender, descent: -f.descender, cap: f.capHeight, nsFont: f)
    }

    func width(_ s: String, tracking: CGFloat = 0) -> CGFloat {
        let w = (s as NSString).size(withAttributes: [.font: nsFont]).width
        return ceil(w + tracking * CGFloat(s.count))
    }

    /// Greedy word wrap at a width.
    func wrap(_ s: String, width: CGFloat) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in s.split(separator: " ") {
            let next = line.isEmpty ? String(word) : line + " " + word
            if !line.isEmpty && self.width(next) > width {
                lines.append(line); line = String(word)
            } else { line = next }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }
}

/// A byte count split the way it is set: a huge figure and a small raised unit.
struct ByteFigure: Equatable {
    let figure: String
    let unit: String
    let decimals: Int
    let multiplier: Double

    init(_ bytes: Int64) {
        let s = Format.bytes(bytes)
        let parts = s.split(separator: " ")
        figure = parts.first.map(String.init) ?? s
        unit = parts.count > 1 ? String(parts[1]) : ""
        decimals = figure.contains(".") ? 1 : 0
        switch unit {
        case "GB": multiplier = 1_000_000_000
        case "MB": multiplier = 1_000_000
        default: multiplier = 1_000
        }
    }

    /// The figure for some other byte count, set in this figure's unit and precision,
    /// so a count up never changes unit or width class halfway.
    func figure(for bytes: Double) -> String {
        String(format: decimals == 1 ? "%.1f" : "%.0f", max(0, bytes) / multiplier)
    }
}

// MARK: - The glass and its light

/// Clean glass with light behind it, upper right. `light` 0...1 is how much light the
/// glass lets through: slop blocks it, a clean pane floods with it.
struct GlassBackdrop: View {
    let dark: Bool
    let light: Double
    let size: CGSize

    var body: some View {
        let reach = max(size.width, size.height)
        let source = UnitPoint(x: 0.9, y: -0.04)
        ZStack {
            LinearGradient(colors: [Palette.glassTop(dark), Palette.glassBottom(dark)], startPoint: .top, endPoint: .bottom)
            // The broad wash of light through the pane.
            RadialGradient(colors: [Palette.bloom(dark), Palette.bloom(dark).opacity(0)], center: source,
                           startRadius: 0, endRadius: reach * (0.55 + 0.5 * light))
                .opacity(0.35 + 0.65 * light)
            // The hot core of the source.
            RadialGradient(colors: [Palette.bloom(dark), Palette.bloom(dark).opacity(0)], center: source,
                           startRadius: 0, endRadius: reach * (0.18 + 0.16 * light))
                .opacity(light)
            // Light blocked: the pane goes a little dull.
            Palette.ink(false).opacity((dark ? 0.30 : 0.07) * (1 - light))
            // A faint darkening toward the frame.
            EllipticalGradient(colors: [.clear, .clear, Palette.ink(false).opacity(dark ? 0.42 : 0.10)],
                               center: UnitPoint(x: 0.56, y: 0.42), startRadiusFraction: 0, endRadiusFraction: 0.82)
        }
        .colorEffect(ShaderLibrary.grain(.float(dark ? 0.05 : 0.035)))
        .accessibilityHidden(true)
    }
}

/// The window sill: a painted ledge the glass meets, where the squeegee rests and the goo drains.
struct SillView: View {
    let dark: Bool
    let size: CGSize

    var body: some View {
        let top = size.height - Layout.sill
        ZStack(alignment: .topLeading) {
            // Where glass meets frame, the pane darkens a touch.
            LinearGradient(colors: [.clear, Palette.ink(false).opacity(dark ? 0.35 : 0.07)], startPoint: .top, endPoint: .bottom)
                .frame(height: 22).offset(y: top - 22)
            // The ledge.
            LinearGradient(colors: [Palette.glassBottom(dark), Palette.glassTop(dark)], startPoint: .top, endPoint: .bottom)
                .overlay(Palette.ink(false).opacity(dark ? 0.32 : 0.05))
                .frame(height: Layout.sill).offset(y: top)
            // The lit lip of the ledge, then its shadow falling onto the ledge face.
            Rectangle().fill(Color.white.opacity(dark ? 0.10 : 0.75)).frame(height: 1).offset(y: top)
            LinearGradient(colors: [Palette.ink(false).opacity(dark ? 0.45 : 0.10), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 9).offset(y: top + 1)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Type on a baseline

extension View {
    /// Sets this view's top alignment to its first baseline, so `.offset(y:)` in a
    /// top-leading frame puts the baseline exactly at y.
    /// The guide lives inside an overlay so it never leaks up and shifts the parent stack.
    func onBaseline(x: CGFloat, y: CGFloat) -> some View {
        Color.clear.frame(width: 1, height: 1)
            .overlay(alignment: .topLeading) {
                self.fixedSize().alignmentGuide(.top) { $0[.firstTextBaseline] }
            }
            .offset(x: x, y: y)
    }
}

/// One line of type that rises into place from behind its own mask, and slides up and out
/// of it when it is replaced.
struct MaskedLine: View {
    let text: String
    let previous: String?
    let font: Font
    let metrics: FaceMetrics
    let color: Color
    let x: CGFloat
    let baseline: CGFloat
    let previousBaseline: CGFloat
    /// Seconds since this line's text changed.
    let age: Double
    let delay: Double
    let size: CGSize
    let still: Bool
    /// Glass colored halo, so a small line still reads where goo runs over it.
    var halo: Color? = nil

    var body: some View {
        let h = metrics.lineHeight
        let pin = Curve.spring(age - delay, response: 0.58, damping: 0.86)
        let pout = Curve.easeIn(age / 0.24)
        ZStack(alignment: .topLeading) {
            if let previous, !still, pout < 1 {
                Text(previous).font(font).foregroundStyle(color)
                    .shadow(color: halo ?? .clear, radius: halo == nil ? 0 : 3)
                    .shadow(color: halo ?? .clear, radius: halo == nil ? 0 : 9)
                    .onBaseline(x: x, y: previousBaseline - CGFloat(pout) * h * 1.05)
                    .mask(alignment: .topLeading) { band(previousBaseline) }
            }
            if !text.isEmpty {
                Text(text).font(font).foregroundStyle(color)
                    .shadow(color: halo ?? .clear, radius: halo == nil ? 0 : 3)
                    .shadow(color: halo ?? .clear, radius: halo == nil ? 0 : 9)
                    .onBaseline(x: x, y: baseline + (still ? 0 : CGFloat(1 - pin) * h * 1.05))
                    .mask(alignment: .topLeading) { band(baseline) }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func band(_ b: CGFloat) -> some View {
        Rectangle().frame(width: size.width, height: metrics.lineHeight + 4).offset(y: b - metrics.ascent - 2)
    }
}

// MARK: - The links on the sill

struct SillLinks: View {
    let kept: String
    let link: String
    let dark: Bool
    let s: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 6 * s) {
            Text(kept)
                .font(Typo.text(17 * s, .semibold))
                .foregroundStyle(Palette.ink(dark).opacity(0.88))
            Button(action: action) {
                Text(link)
                    .font(Typo.text(15 * s, .medium))
                    .underline(true, color: hovering ? (dark ? Palette.slime : Palette.slimeDeep) : Palette.inkSoft(dark))
                    .foregroundStyle(hovering ? Palette.ink(dark) : Palette.ink(dark).opacity(0.72))
                    .offset(y: hovering ? -1.5 : 0)
                    .padding(.vertical, 8).padding(.leading, 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { h in withAnimation(Motion.snap) { hovering = h } }
            .accessibilityLabel(link)
            .accessibilityHint("Shows the receipt of what goes and what stays")
        }
        .fixedSize()
    }
}

// MARK: - The hover tag

/// A paper tag shape: a strip with its top corners clipped, like a shipping tag.
struct TagShape: Shape {
    func path(in r: CGRect) -> Path {
        let c = min(14, r.width * 0.2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + c, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - c, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + c))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        p.closeSubpath()
        // The punched hole the string goes through.
        p.addEllipse(in: CGRect(x: r.midX - 3.5, y: r.minY + 6, width: 7, height: 7))
        return p
    }
}

/// The tag tied to a drip's head: name, size and plain kind, on paper, swinging on its string.
struct HoverTag: View {
    let tag: GooTag
    /// Seconds since the pointer arrived on this drip.
    let age: Double
    let size: CGSize
    let still: Bool

    var body: some View {
        let r = tag.rect
        let headR = min(r.width, r.height) / 2
        let knot = CGPoint(x: r.midX, y: r.midY + headR * 0.55)
        let string: CGFloat = 34
        let line2 = FaceMetrics.text(15, .semibold).width(Format.bytes(tag.bytes)) * 1.2 + 10 + FaceMetrics.text(13).width(Palette.family(tag.kind))
        let tagW: CGFloat = min(300, max(170, max(FaceMetrics.text(15, .semibold).width(tag.title), line2) + 36))
        let tagH: CGFloat = 80
        // Hang below the head; if the sill is in the way, hang beside the drip instead.
        var top = knot.y + string
        var cx = knot.x
        let floor = size.height - Layout.sill - 8
        if top + tagH > floor {
            top = max(12, min(knot.y - 6, floor - tagH))
            let side = headR + 22 + tagW / 2
            cx = knot.x + side + tagW / 2 > size.width - 12 ? knot.x - side : knot.x + side
        }
        cx = min(max(cx, tagW / 2 + 12), size.width - tagW / 2 - 12)
        let hole = CGPoint(x: cx, y: top + 9)
        // Arrives with a drop and a swing that dies away.
        let drop = still ? 1 : Curve.spring(age, response: 0.42, damping: 0.62)
        let swing = still ? 0 : 7 * exp(-age / 0.7) * sin(2 * .pi * age / 0.95)

        return ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: knot)
                // A string with a little slack in it.
                p.addQuadCurve(to: hole, control: CGPoint(x: (knot.x + hole.x) / 2, y: max(knot.y, hole.y) + 10))
            }
            .trim(from: 0, to: drop)
            .stroke(Palette.paperInk.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))

            ZStack(alignment: .topLeading) {
                TagShape().fill(Palette.paper, style: FillStyle(eoFill: true))
                    .shadow(color: .black.opacity(0.22), radius: 10, y: 5)
                TagShape().stroke(Palette.paperInk.opacity(0.10), lineWidth: 0.5)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tag.title)
                        .font(Typo.text(15, .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(Format.bytes(tag.bytes)).font(Typo.mono(14, .semibold))
                        Text(Palette.family(tag.kind)).font(Typo.text(13)).opacity(0.62).fixedSize()
                    }
                }
                .foregroundStyle(Palette.paperInk)
                .padding(.horizontal, 16).padding(.top, 24)
                .frame(width: tagW, alignment: .leading)
            }
            .frame(width: tagW, height: tagH)
            .scaleEffect(0.7 + 0.3 * drop, anchor: .top)
            .rotationEffect(.degrees(swing), anchor: UnitPoint(x: 0.5, y: 9 / tagH))
            .offset(x: cx - tagW / 2, y: top - (1 - drop) * 18)
            .opacity(min(1, drop * 3))
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tag.title), \(Format.bytes(tag.bytes)), \(Palette.family(tag.kind))")
    }
}
