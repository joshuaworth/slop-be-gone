import SwiftUI
import AppKit
import SlopEngine

// The menu bar icon and its panel.
// The menu bar panel is a miniature of the main window: one small pane of the same glass,
// slimed across the top in proportion to the slop, the number written on it, and a small
// squeegee lying on the sill as the button. Pressed, the squeegee flies to the top of the
// pane and pulls it clean as the files go.

/// Panel geometry. The goo simulation is given exactly this size, so its floor (size.height
/// minus Layout.sill) is the top of the sill the squeegee rests on.
private enum Pane {
    static let width: CGFloat = 280
    static let glass: CGFloat = 196
    static let height: CGFloat = glass + Layout.sill
    static var size: CGSize { CGSize(width: width, height: height) }
    static let corner: CGFloat = 12
    static let inset: CGFloat = 18
    /// The rubber edge of the squeegee while it lies on the sill.
    static let restEdge: CGFloat = glass + 46
    /// The rubber edge when it slaps onto the glass at the top.
    static let topEdge: CGFloat = 7
    /// Height of the tool above its rubber edge (grip plate, ferrule, channel, rubber).
    static let toolHeight: CGFloat = 42
    static let restWidth: CGFloat = width - 24
    static let pullWidth: CGFloat = width + 6
}

struct MenuPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sim = GooSim()
    @State private var driver = MiniSqueegeeDriver()

    var body: some View {
        let dark = scheme == .dark
        // Reduce Motion: a still pane, except while the clear is really moving the blade.
        let still = reduceMotion && model.phase != .clearing && !driver.isMoving
        TimelineView(.animation(minimumInterval: nil, paused: still)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let pose = driver.pose(at: t, phase: model.phase, fraction: model.clearFraction, reduceMotion: reduceMotion)
            let frame = MiniGoo.shallow(sim.advance(to: t, size: MiniGoo.simSize, blade: MiniGoo.toSim(pose.blade),
                                                    phase: model.phase, reduceMotion: reduceMotion))
            ZStack(alignment: .topLeading) {
                // The glass is built at twice the panel's size, the scale the goo and the shader
                // are tuned for, and shrunk into place: a true miniature of the main window.
                ZStack(alignment: .topLeading) {
                    PaneGlass(dark: dark, headline: headline)
                        .gooGlass(frame, dark: dark)
                    if model.options.gooDebug { GooDebugOverlay(frame: frame) }
                }
                .frame(width: MiniGoo.simSize.width, height: MiniGoo.simSize.height)
                .scaleEffect(1 / MiniGoo.k, anchor: .topLeading)
                .frame(width: Pane.width, height: MiniGoo.simSize.height / MiniGoo.k, alignment: .topLeading)
                Sill(dark: dark, toolResting: pose.blade.resting)
                links(dark: dark)
                squeegee(pose: pose, dark: dark)
            }
            .frame(width: Pane.width, height: Pane.height, alignment: .topLeading)
        }
        .frame(width: Pane.width, height: Pane.height)
        .background(Palette.glassBottom(dark))
        .clipShape(RoundedRectangle(cornerRadius: Pane.corner, style: .continuous))
        .task { if model.phase == .idle { model.scan() } }
        .onChange(of: model.generation, initial: true) { _, _ in sim.load(items: model.gooItems) }
        .onChange(of: model.phase, initial: true) { _, p in sim.scanning = p == .scanning }
    }

    // MARK: Words

    private var headline: Headline {
        switch model.phase {
        case .idle, .scanning:
            return Headline(caption: model.status.isEmpty ? "Looking for agent sessions" : model.status, figure: "Looking", unit: "", spoken: "Looking")
        case .clearing:
            return Headline(bytes: model.clearedBytes, caption: "Down the drain")
        case .done:
            return Headline(bytes: model.receipt?.freedBytes ?? model.clearedBytes, caption: "Back on your Mac")
        case .ready:
            if model.slopBytes > 0 { return Headline(bytes: model.slopBytes, caption: "Agent slop on this Mac") }
            return Headline(caption: model.keptBytes > 0 ? "Everything found is kept safe" : "No agent slop found",
                            figure: "Spotless.", unit: "", spoken: "Spotless")
        }
    }

    private var canClear: Bool { model.phase == .ready && model.slopBytes > 0 }

    private var toolLabel: String {
        switch model.phase {
        case .idle, .scanning: return "Looking"
        case .clearing: return "Clear the slop"
        case .ready: return canClear ? "Clear the slop" : "Look again"
        case .done: return "Look again"
        }
    }

    // MARK: Parts

    private func squeegee(pose: MiniSqueegeeDriver.Pose, dark: Bool) -> some View {
        let enabled = model.phase == .ready || model.phase == .done
        let width = Pane.restWidth + (Pane.pullWidth - Pane.restWidth) * pose.spread
        return Button {
            if canClear { model.clear() } else { model.scanAgain() }
        } label: {
            Text(toolLabel)
        }
        .buttonStyle(SqueegeeBarStyle(width: width, squash: pose.squash, tilt: pose.blade.tilt,
                                      dimmed: !enabled && model.phase != .clearing, resting: pose.blade.resting))
        .disabled(!enabled)
        .keyboardShortcut(.defaultAction)
        .accessibilityLabel(toolLabel)
        .accessibilityHint(canClear ? "Removes the agent slop shown above. Everything is checked again right before it goes." : "")
        .frame(width: width, height: Pane.toolHeight)
        .position(x: Pane.width / 2, y: pose.blade.y - Pane.toolHeight / 2)
    }

    private func links(dark: Bool) -> some View {
        HStack {
            Button("Open Slop Be Gone") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            .accessibilityLabel("Open Slop Be Gone")
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .accessibilityLabel("Quit Slop Be Gone")
        }
        .buttonStyle(TextLinkStyle(dark: dark))
        .padding(.horizontal, Pane.inset)
        .frame(width: Pane.width, height: Pane.height - Pane.restEdge)
        .offset(y: Pane.restEdge)
    }
}

// MARK: - Fitting the goo to a small pane

/// The panel's glass is built at twice its size (the scale the simulation and shader are tuned
/// for: drip bulbs of 12 to 46 points, a 30 point lip) and shrunk into place. The simulation hangs
/// the curtain a fixed share of the pane; here the depth is eased (slope 0.45 near the top edge)
/// so the curtain stays a shallow band across the top, while drips and falling beads still reach
/// the sill. The mapping is monotone, so heavier slop still hangs lower.
private enum MiniGoo {
    static let k: CGFloat = 2
    static var simSize: CGSize { CGSize(width: Pane.width * k, height: Pane.glass * k + Layout.sill) }
    private static var simFloor: Float { Float(Pane.glass * k) }

    /// 0...1 of the pane to 0...1 of the pane: g(0) = 0, g(1) = 1, increasing.
    private static func g(_ u: Float) -> Float {
        if u <= 0 { return 0.45 * u }
        if u >= 1 { return 1 + 2.65 * (u - 1) }
        return 0.45 * u + 0.55 * u * u * u * u
    }
    private static func gInverse(_ v: Float) -> Float {
        if v <= 0 { return v / 0.45 }
        if v >= 1 { return 1 + (v - 1) / 2.65 }
        var lo: Float = 0, hi: Float = 1
        for _ in 0..<24 { let m = (lo + hi) / 2; if g(m) < v { lo = m } else { hi = m } }
        return (lo + hi) / 2
    }
    private static func y(_ yv: Float) -> Float { simFloor * g(yv / simFloor) }

    /// A blade in panel points to the simulation's coordinates.
    static func toSim(_ b: BladeState) -> BladeState {
        var v = b
        v.y = CGFloat(simFloor * gInverse(Float(b.y / Pane.glass)))
        return v
    }

    static func shallow(_ v: GooFrame) -> GooFrame {
        var f = v
        f.hem = v.hem.map { $0 <= 0 ? 0 : y($0) }
        f.drips = v.drips.map { d in
            GooDrip(x: d.x, top: y(d.top), head: y(d.head), headR: d.headR, neckR: d.neckR, color: d.color)
        }
        f.beads = v.beads.map { GooBead(x: $0.x, y: y($0.y), r: $0.r, color: $0.color) }
        f.wipeY = v.wipeY <= 0 ? 0 : y(v.wipeY)
        f.tags = v.tags.map { t in
            let top = CGFloat(y(Float(t.rect.minY))), bottom = CGFloat(y(Float(t.rect.maxY)))
            return GooTag(title: t.title, bytes: t.bytes, kind: t.kind, rect: CGRect(x: t.rect.minX, y: top, width: t.rect.width, height: bottom - top))
        }
        return f
    }
}

// MARK: - The headline written on the glass

private struct Headline: Equatable {
    var caption: String
    var figure: String
    var unit: String
    var spoken: String

    init(caption: String, figure: String, unit: String, spoken: String) {
        self.caption = caption; self.figure = figure; self.unit = unit; self.spoken = spoken
    }

    init(bytes: Int64, caption: String) {
        let s = Format.bytes(bytes)
        if let i = s.lastIndex(of: " ") {
            figure = String(s[..<i]); unit = String(s[s.index(after: i)...])
        } else { figure = s; unit = "" }
        self.caption = caption
        spoken = s
    }
}

/// The glass layer: backdrop, light, sheen, grain, and the type written on it. Everything here
/// is drawn through .gooGlass, so the goo refracts and tints it.
private struct PaneGlass: View {
    let dark: Bool
    let headline: Headline
    private let k = MiniGoo.k

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Palette.glassTop(dark), Palette.glassBottom(dark)], startPoint: .top, endPoint: .bottom)
            // Light behind the glass, upper right.
            RadialGradient(colors: [Palette.bloom(dark), Palette.bloom(dark).opacity(0)],
                           center: UnitPoint(x: 0.92, y: 0.0), startRadius: 0, endRadius: 230 * k)
            // Two soft reflections running across the pane, the way clean glass catches a window.
            LinearGradient(stops: [
                .init(color: .white.opacity(0), location: 0.30),
                .init(color: .white.opacity(dark ? 0.035 : 0.22), location: 0.36),
                .init(color: .white.opacity(0), location: 0.44),
                .init(color: .white.opacity(0), location: 0.49),
                .init(color: .white.opacity(dark ? 0.02 : 0.12), location: 0.52),
                .init(color: .white.opacity(0), location: 0.56),
            ], startPoint: UnitPoint(x: 1, y: 0), endPoint: UnitPoint(x: 0.1, y: 1))
            // A faint darkening toward the frame.
            RadialGradient(colors: [.black.opacity(0), .black.opacity(dark ? 0.34 : 0.07)],
                           center: UnitPoint(x: 0.62, y: 0.4), startRadius: 90 * k, endRadius: 260 * k)

            VStack(alignment: .leading, spacing: 0) {
                Text(headline.caption)
                    .font(Typo.text(13 * k, .semibold))
                    .foregroundStyle(Palette.ink(dark).opacity(0.72))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.bottom, 2 * k)
                HStack(alignment: .top, spacing: 4 * k) {
                    Text(headline.figure)
                        .font(Typo.display((headline.unit.isEmpty ? 44 : 52) * k))
                        .foregroundStyle(Palette.ink(dark))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.numericText())
                    if !headline.unit.isEmpty {
                        Text(headline.unit)
                            .font(Typo.display(21 * k))
                            .foregroundStyle(Palette.ink(dark))
                            .padding(.top, 11 * k)
                    }
                }
                .animation(Motion.snap, value: headline.figure)
            }
            .padding(.leading, Pane.inset * k)
            .padding(.bottom, 4 * k)
            .frame(width: Pane.width * k, height: Pane.glass * k, alignment: .bottomLeading)
            .frame(width: MiniGoo.simSize.width, height: MiniGoo.simSize.height, alignment: .topLeading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(headline.caption), \(headline.spoken)")
            .accessibilityAddTraits(.isHeader)
        }
        .frame(width: MiniGoo.simSize.width, height: MiniGoo.simSize.height)
        .colorEffect(ShaderLibrary.grain(.float(dark ? 0.035 : 0.022)))
    }
}

/// The ledge under the glass: the goo's gutter, and where the squeegee lies.
private struct Sill: View {
    let dark: Bool
    let toolResting: Bool

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [
                Palette.glassBottom(dark).mix(.black, dark ? 0.32 : 0.10),
                Palette.glassBottom(dark).mix(.black, dark ? 0.42 : 0.16),
            ], startPoint: .top, endPoint: .bottom)
            // Where glass meets the ledge: a lit lip, and the shadow it throws.
            Rectangle().fill(.white.opacity(dark ? 0.10 : 0.75)).frame(height: 1)
            LinearGradient(colors: [.black.opacity(dark ? 0.35 : 0.10), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 9).offset(y: 1)
            // The squeegee's shadow on the ledge.
            Ellipse()
                .fill(.black.opacity(dark ? 0.55 : 0.22))
                .frame(width: Pane.restWidth - 10, height: 7)
                .blur(radius: 3.5)
                .offset(y: Pane.restEdge - Pane.glass - 3)
                .opacity(toolResting ? 1 : 0)
        }
        .frame(width: Pane.width, height: Layout.sill)
        .offset(y: Pane.glass)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

// MARK: - The squeegee bar

/// The button, drawn as the tool: black rubber blade in an aluminium channel, and a slime
/// grip plate on a short ferrule with the label pressed into it.
private struct SqueegeeBarStyle: ButtonStyle {
    let width: CGFloat
    let squash: CGFloat
    let tilt: CGFloat
    let dimmed: Bool
    let resting: Bool

    func makeBody(configuration: Configuration) -> some View {
        SqueegeeBar(label: configuration.label, pressed: configuration.isPressed, width: width,
                    squash: squash, tilt: tilt, dimmed: dimmed, resting: resting)
    }
}

private struct SqueegeeBar<Label: View>: View {
    let label: Label
    let pressed: Bool
    let width: CGFloat
    let squash: CGFloat
    let tilt: CGFloat
    let dimmed: Bool
    let resting: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    private let gripW: CGFloat = 164
    private let gripH: CGFloat = 31

    var body: some View {
        let lift: CGFloat = resting && enabled && hovering && !pressed ? -2.5 : 0
        let press: CGFloat = pressed ? 0.88 : 1
        let gripColor = dimmed ? Palette.grip.mix(Palette.channel, 0.55) : Palette.grip
        VStack(spacing: 0) {
            // The handle: a moulded grip that flares down into a clamp over the channel.
            ZStack(alignment: .top) {
                GripHandle()
                    .fill(LinearGradient(colors: [gripColor.mix(.white, 0.30), gripColor, gripColor.mix(Palette.slimeDeep, 0.55)],
                                         startPoint: .top, endPoint: .bottom))
                GripHandle()
                    .stroke(LinearGradient(colors: [.white.opacity(0.6), .black.opacity(0.22)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                HStack {
                    grooves
                    Spacer()
                    grooves
                }
                .padding(.horizontal, 15)
                .frame(height: gripH - 6)
                label
                    .font(Typo.display(16))
                    .foregroundStyle(Color(red: 0.07, green: 0.11, blue: 0.03).opacity(dimmed ? 0.55 : 1))
                    .shadow(color: .white.opacity(0.35), radius: 0, y: 0.8)
                    .lineLimit(1)
                    .frame(height: gripH - 6)
            }
            .frame(width: gripW, height: gripH)
            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
            .zIndex(1)
            // Aluminium channel.
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(LinearGradient(stops: [
                        .init(color: Palette.channel.mix(.white, 0.6), location: 0),
                        .init(color: Palette.channel, location: 0.3),
                        .init(color: Palette.channel.mix(.black, 0.2), location: 0.75),
                        .init(color: Palette.channel.mix(.black, 0.5), location: 1),
                    ], startPoint: .top, endPoint: .bottom))
                Rectangle().fill(.white.opacity(0.8)).frame(height: 0.5).padding(.horizontal, 3).offset(y: 1.5)
                // End caps.
                HStack {
                    Rectangle().fill(.black.opacity(0.28)).frame(width: 1)
                    Spacer()
                    Rectangle().fill(.black.opacity(0.28)).frame(width: 1)
                }
                .padding(.horizontal, 5)
            }
            .frame(width: width, height: 9)
            .padding(.top, -3)
            // Rubber blade, squashed against the glass on the slap or under the finger.
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(LinearGradient(colors: [Palette.rubber.mix(.white, 0.14), Palette.rubber], startPoint: .top, endPoint: .bottom))
                .frame(width: width - 4, height: 5 * (1 - 0.35 * squash) * (pressed ? 0.75 : 1))
        }
        .frame(width: width, height: Pane.toolHeight, alignment: .bottom)
        .scaleEffect(x: 1, y: press * (1 - 0.06 * squash), anchor: .bottom)
        .rotationEffect(.radians(Double(tilt)))
        .offset(y: lift)
        .animation(Motion.snap, value: hovering)
        .animation(Motion.snap, value: pressed)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var grooves: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<3, id: \.self) { _ in
                Capsule().fill(Palette.slimeDeep.opacity(0.45)).frame(width: 1.5, height: 13)
                    .overlay(alignment: .trailing) { Capsule().fill(.white.opacity(0.35)).frame(width: 0.5) }
            }
        }
    }
}

/// Grip plate outline: rounded top, straight sides, flaring out at the foot where it clamps the channel.
private struct GripHandle: Shape {
    func path(in r: CGRect) -> Path {
        let inset: CGFloat = 8, rad: CGFloat = 8, foot: CGFloat = 7
        return Path { p in
            p.move(to: CGPoint(x: r.minX + inset + rad, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - inset - rad, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX - inset, y: r.minY + rad), control: CGPoint(x: r.maxX - inset, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - inset, y: r.maxY - foot))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.maxX - inset, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.minX + inset, y: r.maxY - foot), control: CGPoint(x: r.minX + inset, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX + inset, y: r.minY + rad))
            p.addQuadCurve(to: CGPoint(x: r.minX + inset + rad, y: r.minY), control: CGPoint(x: r.minX + inset, y: r.minY))
            p.closeSubpath()
        }
    }
}

private struct TextLinkStyle: ButtonStyle {
    let dark: Bool
    func makeBody(configuration: Configuration) -> some View { TextLink(label: configuration.label, pressed: configuration.isPressed, dark: dark) }
}

private struct TextLink<Label: View>: View {
    let label: Label
    let pressed: Bool
    let dark: Bool
    @State private var hovering = false

    var body: some View {
        label
            .font(Typo.text(12, .medium))
            .foregroundStyle(Palette.ink(dark).opacity(hovering ? 0.95 : 0.6))
            .underline(hovering, color: Palette.ink(dark).opacity(0.5))
            .opacity(pressed ? 0.6 : 1)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - The panel's squeegee motion

/// Drives the small squeegee: rests on the sill; on clear, dips, flies to the top, slaps onto
/// the glass and pulls down as the files really go (never faster than Motion.minPullSeconds for
/// the whole pane, holding at 92 percent until the clear is done), then drops back onto the sill
/// with one small bounce.
final class MiniSqueegeeDriver {
    struct Pose {
        var blade: BladeState
        /// 0 while resting, 1 while spanning the glass.
        var spread: CGFloat
        /// 0...1, the rubber squashing against the glass on the slap.
        var squash: CGFloat
    }

    private enum Mode { case rest, dip, lift, pull, drop }
    private var mode: Mode = .rest
    private var modeStart = 0.0
    private var y = Pane.restEdge
    private var v: CGFloat = 0
    private var lastT = 0.0
    private var slapAt = -10.0
    private var dropFrom = Pane.glass

    var isMoving: Bool { mode != .rest }

    private static let dip = 0.09
    private static let lift = Motion.liftSeconds * 0.8
    private static let drop = 0.55

    func pose(at t: Double, phase: AppModel.Phase, fraction: Double, reduceMotion: Bool) -> Pose {
        let dt = CGFloat(min(max(t - lastT, 0), 1.0 / 30))
        lastT = t
        let floorY = Pane.glass
        func enter(_ m: Mode) { mode = m; modeStart = t }

        switch phase {
        case .clearing, .done:
            if mode == .rest && phase == .clearing {
                if reduceMotion { y = Pane.topEdge; v = 0; enter(.pull) } else { enter(.dip) }
            }
        default:
            if mode != .rest { mode = .rest; y = Pane.restEdge; v = 0 }
        }

        let p = t - modeStart
        switch mode {
        case .rest:
            y = Pane.restEdge
            return Pose(blade: BladeState(y: y, contact: 0, tilt: 0, resting: true), spread: 0, squash: 0)

        case .dip:
            let q = min(1, p / Self.dip)
            y = Pane.restEdge + 3 * CGFloat(sin(.pi * q))
            if q >= 1 { enter(.lift) }
            return Pose(blade: BladeState(y: y, contact: 0, tilt: 0, resting: false), spread: 0, squash: 0)

        case .lift:
            let q = min(1, p / Self.lift)
            let e = CGFloat(1 - pow(1 - q, 3))
            y = Pane.restEdge + (Pane.topEdge - Pane.restEdge) * e
            let tilt = 0.05 * CGFloat(sin(.pi * q))
            if q >= 1 { y = Pane.topEdge; v = 0; slapAt = t; enter(.pull) }
            return Pose(blade: BladeState(y: y, contact: 0, tilt: tilt, resting: false), spread: e, squash: 0)

        case .pull:
            let span = floorY - Pane.topEdge
            let cap = phase == .done ? 1 : min(0.92, fraction)
            let target = Pane.topEdge + CGFloat(cap) * span
            let maxSpeed = span / Motion.minPullSeconds
            if reduceMotion {
                if y < target { y = min(target, y + maxSpeed * dt) }
            } else {
                // Critically damped toward where the files really are, never back up, speed limited.
                let w: CGFloat = 7
                v += (w * w * (target - y) - 2 * w * v) * dt
                v = min(max(v, 0), maxSpeed)
                y = min(max(y, y + v * dt), floorY)
            }
            if phase == .done && y >= floorY - 0.5 {
                y = floorY
                if reduceMotion { mode = .rest; y = Pane.restEdge }
                else { dropFrom = y; enter(.drop) }
            }
            let since = t - slapAt
            let squash = reduceMotion ? 0 : CGFloat(max(0, 1 - since / 0.16))
            return Pose(blade: BladeState(y: y, contact: 1, tilt: 0, resting: false), spread: 1, squash: squash)

        case .drop:
            let q = min(1, p / Self.drop)
            let fall = 0.6
            if q < fall {
                let a = CGFloat(q / fall)
                y = dropFrom + (Pane.restEdge - dropFrom) * a * a
            } else {
                y = Pane.restEdge - 3.5 * CGFloat(sin(.pi * (q - fall) / (1 - fall)))
            }
            let spread = CGFloat(max(0, 1 - q / fall))
            if q >= 1 { mode = .rest; y = Pane.restEdge }
            return Pose(blade: BladeState(y: y, contact: 0, tilt: 0, resting: false), spread: spread, squash: 0)
        }
    }
}

private extension Color {
    /// Mix toward another color in sRGB.
    func mix(_ other: Color, _ amount: Double) -> Color {
        let a = NSColor(self).usingColorSpace(.sRGB) ?? .black
        let b = NSColor(other).usingColorSpace(.sRGB) ?? .black
        let k = CGFloat(max(0, min(1, amount)))
        return Color(.sRGB,
                     red: Double(a.redComponent + (b.redComponent - a.redComponent) * k),
                     green: Double(a.greenComponent + (b.greenComponent - a.greenComponent) * k),
                     blue: Double(a.blueComponent + (b.blueComponent - a.blueComponent) * k),
                     opacity: Double(a.alphaComponent + (b.alphaComponent - a.alphaComponent) * k))
    }
}

// MARK: - The menu bar glyph

/// A small pane of glass with goo hanging from its top edge: lower and with longer drips as
/// slop builds up. Clean glass shows a glint. Template image, 16 by 18 points, drawn on whole
/// and half point positions so it stays crisp at 1x and 2x.
enum MenuIcon {
    static func image(fill: Double) -> NSImage {
        let level = max(0, min(1, fill))
        let size = NSSize(width: 16, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.set()
            // The pane: a 1 point outline centred on half points (crisp at 1x and 2x).
            let pane = NSRect(x: 1.5, y: 1.5, width: 13, height: 15)
            let outline = NSBezierPath(roundedRect: pane, xRadius: 2.5, yRadius: 2.5)
            outline.lineWidth = 1
            outline.stroke()

            guard level > 0.02 else {
                // Clean glass: one glint in the upper right.
                let glint = NSBezierPath()
                glint.move(to: NSPoint(x: 9, y: 11)); glint.line(to: NSPoint(x: 12, y: 14))
                glint.move(to: NSPoint(x: 9, y: 8)); glint.line(to: NSPoint(x: 10.5, y: 9.5))
                glint.lineWidth = 1.25
                glint.lineCapStyle = .round
                glint.stroke()
                return true
            }

            NSGraphicsContext.saveGraphicsState()
            outline.addClip()
            // Hem: whole points, 1 to 6 below the inner top edge (y = 16).
            let depth = 1 + (level * 5).rounded()
            let hem = 16 - depth
            let goo = NSBezierPath()
            goo.move(to: NSPoint(x: 0, y: 18))
            goo.line(to: NSPoint(x: 0, y: hem))
            // Drip A, the big one, centred on x = 5: neck 2 wide, bulb radius 2.
            let lenA = min((1.5 + level * 4).rounded(), hem - 5.5)
            let headA = hem - max(1, lenA)
            goo.line(to: NSPoint(x: 3, y: hem))
            goo.curve(to: NSPoint(x: 4, y: hem - 1.5), controlPoint1: NSPoint(x: 3.8, y: hem), controlPoint2: NSPoint(x: 4, y: hem - 0.7))
            goo.line(to: NSPoint(x: 4, y: headA))
            goo.appendArc(withCenter: NSPoint(x: 5, y: headA), radius: 2, startAngle: 150, endAngle: 30, clockwise: false)
            goo.line(to: NSPoint(x: 6, y: hem - 1.5))
            goo.curve(to: NSPoint(x: 7, y: hem), controlPoint1: NSPoint(x: 6, y: hem - 0.7), controlPoint2: NSPoint(x: 6.2, y: hem))
            // Between the drips the hem lifts a little, the way goo pulls up between two drips.
            if level > 0.25 {
                goo.curve(to: NSPoint(x: 10, y: hem), controlPoint1: NSPoint(x: 8, y: hem + 1), controlPoint2: NSPoint(x: 9, y: hem + 1))
                // Drip B, smaller, centred on x = 11.
                let lenB = min((0.5 + level * 2.5).rounded(), hem - 5)
                let headB = hem - max(1, lenB)
                goo.curve(to: NSPoint(x: 10.5, y: hem - 1), controlPoint1: NSPoint(x: 10.4, y: hem), controlPoint2: NSPoint(x: 10.5, y: hem - 0.5))
                goo.line(to: NSPoint(x: 10.5, y: headB))
                goo.appendArc(withCenter: NSPoint(x: 11, y: headB), radius: 1.5, startAngle: 160, endAngle: 20, clockwise: false)
                goo.line(to: NSPoint(x: 11.5, y: hem - 1))
                goo.curve(to: NSPoint(x: 12, y: hem), controlPoint1: NSPoint(x: 11.5, y: hem - 0.5), controlPoint2: NSPoint(x: 11.6, y: hem))
            } else {
                goo.curve(to: NSPoint(x: 12, y: hem), controlPoint1: NSPoint(x: 9, y: hem + 1), controlPoint2: NSPoint(x: 10.5, y: hem + 1))
            }
            goo.line(to: NSPoint(x: 16, y: hem))
            goo.line(to: NSPoint(x: 16, y: 18))
            goo.close()
            goo.fill()
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = level > 0.02 ? "Slop Be Gone, agent slop on this Mac" : "Slop Be Gone, clean"
        return img
    }
}
