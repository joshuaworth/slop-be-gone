import SwiftUI
import AppKit

// The squeegee: the app's one button and the hero of the clear.
//
// At rest it lies on the sill: black rubber in an aluminium channel, two posts and a moulded
// slime grip with the label pressed into it. Pressed, it dips, flies to the top of the pane,
// slaps onto the glass and pulls down at the speed the files really go, then lifts off at the
// floor and drops back onto the sill with one small bounce.
//
// Timeline after `phase` becomes `.clearing` (seconds from the press):
//   0.00 to 0.16   anticipation: sinks 5 points into the sill, squashing; the label sinks into the grip
//   0.16 to 0.71   flight (Motion.liftSeconds): fast launch, arcs right and leans, rises past the top
//                  and comes back down onto it; widens from the sill width to the full pane
//   0.71           slap: contact 1, a short damped squash
//   0.71 onward    pull: a critically damped spring toward fraction of the pane, never ahead of an
//                  eased curve that spans Motion.minPullSeconds, held at 92 percent until `.done`
//   at the floor   retreat: lift off the glass 0.16, fall to the sill 0.30, bounce 0.22, settle 0.14

// MARK: - Geometry shared by the driver and the view

private enum Tool {
    static let rubberH: CGFloat = 14
    static let channelH: CGFloat = 21
    /// Open space between the channel and the grip, where the fingers go. Two moulded arms bridge it.
    static let gapH: CGFloat = 19
    /// The grip's front face at its waist; the ends swell by `bulge` above and below.
    static let gripH: CGFloat = 36
    static let bulge: CGFloat = 2.5
    /// The grip's top face, seen because the handle leans toward the viewer.
    static let topFace: CGFloat = 0
    static var height: CGFloat { rubberH + channelH + gapH + gripH + bulge + topFace }
    /// Canvas padding around the tool for shadows.
    static let padX: CGFloat = 34
    static let padTop: CGFloat = 10
    static let padBottom: CGFloat = 30
    static let labelSize: CGFloat = 30
    static let labels = ["Clear the slop", "Look again", "Looking"]

    /// The grip is sized once for the longest label, like a real moulding.
    static let gripW: CGFloat = {
        let font = NSFont(name: "BagelFatOne-Regular", size: labelSize) ?? .systemFont(ofSize: labelSize, weight: .black)
        let widest = labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 220
        return ceil(widest) + 120
    }()

    /// The rubber edge when the tool lies on the sill.
    static func restY(_ s: CGSize) -> CGFloat { s.height - 10 }
    static func floorY(_ s: CGSize) -> CGFloat { s.height - Layout.sill }
    /// Where the rubber meets the glass at the top of the pull.
    static let topY: CGFloat = 46
    static func restWidth(_ s: CGSize) -> CGFloat { max(Tool.gripW + 200, s.width - 2 * 40) }
    static func pullWidth(_ s: CGSize) -> CGFloat { s.width + 48 }
}

/// The parts of the tool's pose that BladeState does not carry. The driver writes it, the view reads it.
struct SqueegeePose: Equatable {
    /// Sideways swing of the flight arc, points.
    var dx: CGFloat = 0
    /// 0 = sill width, 1 = the full pane.
    var spread: CGFloat = 0
    /// Positive squashes the tool toward the rubber; brief, on impacts.
    var squash: CGFloat = 0
    /// 0 = on a surface, 1 = high off it: lengthens and softens the shadow.
    var air: CGFloat = 0
    /// 0 = label showing, 1 = sunk into the grip while the tool is at work.
    var labelOut: CGFloat = 0
}

// MARK: - Driver

final class SqueegeeDriver {
    private static var poses: [String: SqueegeePose] = [:]
    private static func key(_ s: CGSize) -> String { "\(Int(s.width.rounded()))x\(Int(s.height.rounded()))" }
    static func pose(for size: CGSize) -> SqueegeePose { poses[key(size)] ?? SqueegeePose() }

    private enum Stage { case rest, anticipate, flight, pull, retreat }
    private static let anticipation = 0.16
    private static let retreatLift = 0.16, retreatDrop = 0.30, retreatBounce = 0.22, retreatSettle = 0.14

    private var stage = Stage.rest
    private var lastPhase: AppModel.Phase?
    private var lastT: Double?
    private var stageStart = 0.0
    private var finished = false        // the clear itself has ended; the pull may finish
    private var y: CGFloat = 0
    private var v: CGFloat = 0

    func state(at t: Double, size: CGSize, phase: AppModel.Phase, fraction: Double, reduceMotion: Bool) -> BladeState {
        let restY = Tool.restY(size), floorY = Tool.floorY(size), topY = min(Tool.topY, floorY * 0.5)
        let range = max(1, floorY - topY)
        let dt = min(0.1, max(0, t - (lastT ?? t)))
        lastT = t

        if phase != lastPhase {
            if phase == .clearing, stage == .rest || stage == .retreat {
                finished = false
                if reduceMotion { enterPull(at: t, y: topY) } else { stage = .anticipate; stageStart = t }
            }
            lastPhase = phase
        }
        if phase != .clearing { finished = true }

        var blade = BladeState(y: restY, contact: 0, tilt: 0, resting: false)
        var pose = SqueegeePose()

        // Reduce Motion: no flight and no bounce. It appears at the top, moves down steadily, returns.
        if reduceMotion, stage == .anticipate || stage == .flight { enterPull(at: t, y: topY) }
        if reduceMotion, stage == .retreat { stage = .rest }

        if stage == .anticipate, t - stageStart >= Self.anticipation { stage = .flight; stageStart += Self.anticipation }
        if stage == .flight, t - stageStart >= Motion.liftSeconds { enterPull(at: stageStart + Motion.liftSeconds, y: topY) }

        switch stage {
        case .rest:
            blade.resting = phase != .clearing

        case .anticipate:
            let u = min(1, (t - stageStart) / Self.anticipation)
            let s = CGFloat(sin(u * .pi / 2))
            blade.y = restY + 5 * s
            pose.squash = 0.55 * s
            pose.labelOut = CGFloat(u * u)

        case .flight:
            let u = min(1, (t - stageStart) / Motion.liftSeconds)
            let start = restY + 5, apex = topY - 18
            if u < 0.8 {
                blade.y = start + (apex - start) * CGFloat(easeOutCubic(u / 0.8))
            } else {
                let k = (u - 0.8) / 0.2
                blade.y = apex + (topY - apex) * CGFloat(k * k)
            }
            let arc = CGFloat(sin(.pi * u))
            pose.dx = min(80, size.width * 0.07) * arc
            blade.tilt = -0.085 * arc
            pose.spread = CGFloat(smoothstep(0.08, 0.85, u))
            pose.air = arc
            pose.squash = 0.55 * CGFloat(max(0, 1 - u / 0.12))
            pose.labelOut = 1

        case .pull:
            return pullFrame(t: t, dt: dt, topY: topY, range: range, floorY: floorY, restY: restY, fraction: fraction, reduceMotion: reduceMotion, size: size)

        case .retreat:
            let s = t - stageStart
            let lift = Self.retreatLift, drop = Self.retreatDrop, bounce = Self.retreatBounce, settle = Self.retreatSettle
            pose.labelOut = 1
            if s < lift {
                let u = s / lift
                blade.y = floorY - 10 * CGFloat(easeOutCubic(u))
                blade.contact = CGFloat(1 - smoothstep(0, 0.5, u))
                pose.spread = 1 - 0.25 * CGFloat(u)
                pose.air = 0.35 * CGFloat(u)
            } else if s < lift + drop {
                let u = (s - lift) / drop
                let from = floorY - 10
                blade.y = from + (restY - from) * CGFloat(u * u)
                pose.spread = 0.75 * (1 - CGFloat(smoothstep(0, 1, u)))
                pose.air = 0.35 * (1 - CGFloat(u))
            } else if s < lift + drop + bounce {
                let u = (s - lift - drop) / bounce
                blade.y = restY - 7 * CGFloat(sin(.pi * u))
                pose.squash = 0.8 * CGFloat(pow(1 - min(1, u / 0.45), 3))
                pose.air = 0.12 * CGFloat(sin(.pi * u))
            } else if s < lift + drop + bounce + settle {
                let u = (s - lift - drop - bounce) / settle
                blade.y = restY + 1.2 * CGFloat(sin(.pi * u))
                pose.squash = 0.35 * CGFloat(sin(.pi * u))
            } else {
                stage = .rest
                blade.resting = phase != .clearing
                pose = SqueegeePose()
            }
        }
        Self.poses[Self.key(size)] = pose
        return blade
    }

    private var slapAt = 0.0

    private func enterPull(at t: Double, y top: CGFloat) {
        stage = .pull
        slapAt = t
        y = top
        v = 0
    }

    private func pullFrame(t: Double, dt: Double, topY: CGFloat, range: CGFloat, floorY: CGFloat, restY: CGFloat,
                           fraction: Double, reduceMotion: Bool, size: CGSize) -> BladeState {
        let since = max(0, t - slapAt)
        // Real progress, held at 92 percent until the clear has really ended.
        let real = finished ? 1 : min(0.92, max(0, fraction))
        let before = y
        if reduceMotion {
            let target = topY + range * CGFloat(real)
            y = min(target, y + range / CGFloat(Motion.minPullSeconds) * CGFloat(dt))
        } else {
            // Never ahead of a steady pull that spans the whole pane in Motion.minPullSeconds. The spring
            // trailing it supplies the weight: a slow heavy start, then a steady stroke.
            let u = min(1, since / Motion.minPullSeconds)
            let cap = u
            var target = topY + range * CGFloat(min(real, cap))
            // Once the clear is over and the minimum pull has run, aim a little past the floor so the
            // spring arrives in finite time instead of creeping up on it.
            if finished && u >= 1 { target += range * 0.06 }
            // Critically damped spring: heavy, no overshoot. Fixed sub-steps.
            let omega: CGFloat = 7
            var remaining = dt
            while remaining > 0 {
                let h = CGFloat(min(remaining, 1.0 / 240))
                let a = omega * omega * (target - y) - 2 * omega * v
                v += a * h
                y += v * h
                remaining -= Double(h)
            }
        }
        y = min(floorY, max(y, before))     // the blade never goes back up the pane

        var pose = SqueegeePose(dx: 0, spread: 1, squash: 0, air: 0, labelOut: 1)
        if !reduceMotion {
            let s = CGFloat(since)
            pose.squash = 0.6 * exp(-s * 13) * cos(s * 36)
        }
        let blade = BladeState(y: y, contact: 1, tilt: 0, resting: false)

        if finished && y >= floorY - 0.6 {
            y = floorY
            if reduceMotion { stage = .rest } else { stage = .retreat; stageStart = t }
        }
        Self.poses[Self.key(size)] = pose
        return BladeState(y: min(blade.y, floorY), contact: blade.contact, tilt: blade.tilt, resting: false)
    }
}

private func easeOutCubic(_ x: Double) -> Double { let p = 1 - min(1, max(0, x)); return 1 - p * p * p }
private func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let k = min(1, max(0, (x - a) / (b - a))); return k * k * (3 - 2 * k)
}

// MARK: - The view: a real Button

struct SqueegeeView: View {
    let blade: BladeState
    let size: CGSize
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canClear: Bool { model.phase == .ready && model.slopBytes > 0 }
    private var canLook: Bool { (model.phase == .ready && model.slopBytes == 0) || model.phase == .done }
    private var label: String {
        switch model.phase {
        case .idle, .scanning: return "Looking"
        case .clearing: return "Clearing the slop"
        case .ready: return canClear ? "Clear the slop" : "Look again"
        case .done: return "Look again"
        }
    }

    var body: some View {
        let pose = SqueegeeDriver.pose(for: size)
        let width = Tool.restWidth(size) + (Tool.pullWidth(size) - Tool.restWidth(size)) * pose.spread
        let canvas = CGSize(width: width + 2 * Tool.padX, height: Tool.padTop + Tool.height + Tool.padBottom)
        let edge = Tool.padTop + Tool.height
        let enabled = blade.resting && !model.showLedger && (canClear || canLook)
        // While it works, the grip keeps the words it was pressed with (they sink into it); once the clear
        // is over it is blank until it lands, and then the new label rises.
        let shown = model.phase == .clearing ? "Clear the slop" : !blade.resting ? "" : label

        Button {
            if canClear { model.clear() } else if canLook { model.scanAgain() }
        } label: {
            Text(label)
        }
        .buttonStyle(SqueegeeStyle(pose: pose, contact: blade.contact, toolWidth: width, canvas: canvas, edge: edge,
                                   label: shown, dim: model.phase == .idle || model.phase == .scanning,
                                   dark: scheme == .dark, reduceMotion: reduceMotion))
        .keyboardShortcut(.defaultAction)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityHint(canClear ? "Removes the slop listed on the receipt" : canLook ? "Scans this Mac again" : "")
        .frame(width: canvas.width, height: canvas.height)
        .rotationEffect(.radians(blade.tilt), anchor: UnitPoint(x: 0.5, y: edge / canvas.height))
        .position(x: size.width / 2 + pose.dx, y: blade.y - edge + canvas.height / 2)
        .allowsHitTesting(blade.resting)
    }
}

private struct SqueegeeStyle: ButtonStyle {
    let pose: SqueegeePose
    let contact: CGFloat
    let toolWidth: CGFloat
    let canvas: CGSize
    let edge: CGFloat
    let label: String
    let dim: Bool
    let dark: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        SqueegeeBody(style: self, pressed: configuration.isPressed)
    }
}

private struct SqueegeeBody: View {
    let style: SqueegeeStyle
    let pressed: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let s = style
        let live = enabled && !s.reduceMotion
        Color.clear
            .keyframeAnimator(initialValue: CGFloat(1), trigger: s.label) { _, reveal in
                SqueegeeArt(hover: live && hovering ? 1 : 0, press: enabled && pressed ? 1 : 0,
                            dimK: s.dim ? 1 : 0, reveal: s.reduceMotion ? 1 : reveal,
                            pose: s.pose, contact: s.contact, toolWidth: s.toolWidth, edge: s.edge,
                            label: s.label, dark: s.dark)
                    .animation(Motion.snap, value: hovering)
                    .animation(Motion.snap, value: pressed)
                    .animation(Motion.settle, value: s.dim)
            } keyframes: { _ in
                KeyframeTrack {
                    MoveKeyframe(0)
                    SpringKeyframe(1, duration: 0.7, spring: Spring(response: 0.5, dampingRatio: 0.7))
                }
            }
            .frame(width: s.canvas.width, height: s.canvas.height)
            .contentShape(ToolSilhouette(toolWidth: s.toolWidth, edge: s.edge))
            .onHover { hovering = $0 }
    }
}

/// The hit area: the tool itself, not its padding, so nothing around it is blocked.
private struct ToolSilhouette: Shape {
    let toolWidth: CGFloat
    let edge: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addRect(CGRect(x: r.midX - toolWidth / 2, y: edge - Tool.rubberH - Tool.channelH - 2, width: toolWidth, height: Tool.rubberH + Tool.channelH + 4))
        p.addRect(CGRect(x: r.midX - Tool.gripW / 2, y: edge - Tool.height - 2, width: Tool.gripW, height: Tool.height + 4))
        return p
    }
}

// MARK: - Drawing

private typealias RGB = SIMD3<Double>

private extension Color {
    var rgb: RGB {
        let n = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        return RGB(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent))
    }
}

private func col(_ c: RGB, _ a: Double = 1) -> Color {
    Color(.sRGB, red: min(1, max(0, c.x)), green: min(1, max(0, c.y)), blue: min(1, max(0, c.z)), opacity: a)
}
private func mixc(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { a + (b - a) * t }

private enum Material {
    static let rubber = Palette.rubber.rgb
    static let aluminium = Palette.channel.rgb
    static let grip = Palette.grip.rgb
    static let gripDeep = Palette.slimeDeep.rgb
    static let ink = RGB(0.07, 0.13, 0.03)
    static let white = RGB(1, 1, 1)
    /// Hairlines for the brushed finish: (alpha, light or dark), fixed so it never shimmers.
    static let brush: [(Double, Bool)] = (0..<80).map { i in
        var h = UInt32(truncatingIfNeeded: i &* 2_654_435_761) ^ 0x9E37_79B9
        h ^= h >> 15; h = h &* 0x2C1B_3C6D; h ^= h >> 12
        return (Double(h % 1000) / 1000 * 0.09, h & 1 == 0)
    }
}

private struct SqueegeeArt: View, Animatable {
    var hover: CGFloat
    var press: CGFloat
    var dimK: CGFloat
    var reveal: CGFloat
    let pose: SqueegeePose
    let contact: CGFloat
    let toolWidth: CGFloat
    let edge: CGFloat
    let label: String
    let dark: Bool

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(hover, press), AnimatablePair(dimK, reveal)) }
        set { hover = newValue.first.first; press = newValue.first.second; dimK = newValue.second.first; reveal = newValue.second.second }
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in draw(&ctx, size) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let M = Material.self
        let light = dark ? 0.74 : 1.0
        let cx = size.width / 2
        let hov = max(0, hover), prs = max(0, min(1, press))
        let squash = pose.squash + 0.45 * prs
        // The rubber bows as the tool lifts on hover (it lags the lift), and spreads when pressed.
        let flex = 2.6 * sin(.pi * min(1, hov)) - 0.7 * prs
        let ry = edge - 4 * hov + 2 * prs
        let k = 1 - 0.07 * squash
        let rubberH = Tool.rubberH * (1 - 0.2 * max(0, squash))
        let channelH = Tool.channelH * k
        let gapH = Tool.gapH * (1 - 0.4 * squash)
        let gripH = Tool.gripH * k
        let topFace = Tool.topFace * (1 - 0.5 * max(0, squash))
        let gripW = Tool.gripW * (1 + 0.025 * squash)
        let spread = 3 + 2.5 * prs
        let x0 = cx - toolWidth / 2, x1 = cx + toolWidth / 2
        let rubberTop = ry - rubberH
        let channelTop = rubberTop - channelH
        let gripBottom = channelTop - gapH
        let gripTop = gripBottom - gripH
        let gx0 = cx - gripW / 2, gx1 = cx + gripW / 2
        let front = gripPath(gx0, gx1, gripTop, gripBottom, bulge: Tool.bulge)
        let topSide = front.offsetBy(dx: 0, dy: -topFace)
        let underSide = front.offsetBy(dx: 0, dy: 2.5)
        let a = M.aluminium * light

        // Cast shadow. The key light is behind the glass, upper right: shadows fall down and left,
        // longer and softer the further the tool is off the surface.
        let air = min(1.2, pose.air + 0.3 * hov)
        ctx.drawLayer { l in
            l.addFilter(.blur(radius: 2.5 + 11 * air))
            l.opacity = (dark ? 0.65 : 0.32) * (1 - 0.45 * min(1, air))
            l.translateBy(x: -(2 + 14 * air), y: 3 + 20 * air)
            l.fill(Path(CGRect(x: x0, y: channelTop, width: toolWidth, height: ry - channelTop)), with: .color(.black))
            l.fill(topSide, with: .color(.black))
            l.fill(front, with: .color(.black))
        }
        // Contact: the rubber sitting on the sill or pressed on the glass, darkest under the handle.
        let onSurface = max(0, 1 - min(1, air * 2.2))
        if onSurface > 0.01 {
            ctx.drawLayer { l in
                l.addFilter(.blur(radius: 2.4 + 2.5 * hov))
                l.opacity = (dark ? 0.9 : 0.62) * onSurface * (1 - 0.5 * hov)
                l.fill(Path(ellipseIn: CGRect(x: x0 + 2, y: ry + 4 * hov - 2.5, width: toolWidth - 4, height: 7)), with: .color(.black))
                l.fill(Path(ellipseIn: CGRect(x: cx - 90, y: ry + 4 * hov - 2, width: 180, height: 10)), with: .color(.black.opacity(0.7)))
            }
        }

        // Rubber blade: matte, a satin band, and a knife edge that catches the light.
        var rubber = Path()
        let rx0 = x0 - spread, rx1 = x1 + spread
        rubber.move(to: CGPoint(x: rx0, y: rubberTop - 2))
        rubber.addLine(to: CGPoint(x: rx1, y: rubberTop - 2))
        rubber.addLine(to: CGPoint(x: rx1, y: ry - 2.5))
        rubber.addQuadCurve(to: CGPoint(x: rx1 - 3, y: ry), control: CGPoint(x: rx1, y: ry))
        rubber.addQuadCurve(to: CGPoint(x: rx0 + 3, y: ry), control: CGPoint(x: cx, y: ry + 2 * flex))
        rubber.addQuadCurve(to: CGPoint(x: rx0, y: ry - 2.5), control: CGPoint(x: rx0, y: ry))
        rubber.closeSubpath()
        let rb = M.rubber
        ctx.fill(rubber, with: .linearGradient(Gradient(stops: [
            .init(color: col(rb * 0.3), location: 0), .init(color: col(rb + 0.03), location: 0.28),
            .init(color: col(rb + 0.12), location: 0.48), .init(color: col(rb + 0.025), location: 0.74),
            .init(color: col(rb + 0.07), location: 1)]),
            startPoint: CGPoint(x: 0, y: rubberTop - 2), endPoint: CGPoint(x: 0, y: ry + flex)))
        ctx.drawLayer { l in
            l.clip(to: rubber)
            l.addFilter(.blur(radius: 6))
            l.fill(Path(ellipseIn: CGRect(x: x1 - toolWidth * 0.34, y: rubberTop, width: toolWidth * 0.26, height: rubberH * 0.5)),
                   with: .color(.white.opacity(dark ? 0.06 : 0.10)))
        }
        var bevel = Path()
        bevel.move(to: CGPoint(x: rx0 + 4, y: ry - 2.6))
        bevel.addQuadCurve(to: CGPoint(x: rx1 - 4, y: ry - 2.6), control: CGPoint(x: cx, y: ry - 2.6 + 2 * flex))
        ctx.stroke(bevel, with: .linearGradient(Gradient(colors: [.white.opacity(0.05), .white.opacity(dark ? 0.18 : 0.28), .white.opacity(0.12)]),
                                                startPoint: CGPoint(x: rx0, y: 0), endPoint: CGPoint(x: rx1, y: 0)), lineWidth: 0.9)
        if contact > 0.01 {
            // A wet line where the rubber rides the glass.
            var wet = Path()
            wet.move(to: CGPoint(x: rx0 + 3, y: ry - 0.7)); wet.addLine(to: CGPoint(x: rx1 - 3, y: ry - 0.7))
            ctx.stroke(wet, with: .color(.white.opacity(0.32 * contact)), lineWidth: 0.8)
        }

        // Aluminium channel: a folded U profile seen from the front, brushed, with a hot streak toward the light.
        let ch = CGRect(x: x0, y: channelTop, width: toolWidth, height: rubberTop + 1 - channelTop)
        let chPath = Path(roundedRect: ch, cornerRadius: 2)
        ctx.fill(chPath, with: .linearGradient(Gradient(stops: [
            .init(color: col(a * 0.55), location: 0), .init(color: col(a * 1.20), location: 0.06),
            .init(color: col(a * 1.04), location: 0.16), .init(color: col(a * 0.90), location: 0.40),
            .init(color: col(a * 0.70), location: 0.55), .init(color: col(a * 0.80), location: 0.60),
            .init(color: col(a * 1.10), location: 0.68), .init(color: col(a * 0.94), location: 0.80),
            .init(color: col(a * 0.62), location: 0.93), .init(color: col(a * 0.40), location: 1)]),
            startPoint: CGPoint(x: 0, y: ch.minY), endPoint: CGPoint(x: 0, y: ch.maxY)))
        ctx.drawLayer { l in
            l.clip(to: chPath)
            let lines = max(10, Int(ch.height * 2.4))
            for i in 0..<lines {
                let (alpha, lightLine) = Material.brush[i % Material.brush.count]
                let yy = ch.minY + (CGFloat(i) + 0.5) * ch.height / CGFloat(lines)
                var p = Path(); p.move(to: CGPoint(x: x0, y: yy)); p.addLine(to: CGPoint(x: x1, y: yy))
                l.stroke(p, with: .color(lightLine ? .white.opacity(alpha) : .black.opacity(alpha * 0.8)), lineWidth: 0.5)
            }
            // Broad sheen toward the light, and a sharper streak on the upper fold.
            l.fill(Path(CGRect(x: x0, y: ch.minY, width: toolWidth, height: ch.height)),
                   with: .linearGradient(Gradient(stops: [
                    .init(color: .white.opacity(0), location: 0.25), .init(color: .white.opacity(dark ? 0.10 : 0.16), location: 0.72),
                    .init(color: .white.opacity(0), location: 1)]),
                    startPoint: CGPoint(x: x0, y: 0), endPoint: CGPoint(x: x1, y: 0)))
            l.fill(Path(CGRect(x: x0, y: ch.minY + ch.height * 0.03, width: toolWidth, height: ch.height * 0.14)),
                   with: .linearGradient(Gradient(stops: [
                    .init(color: .white.opacity(0), location: 0.45), .init(color: .white.opacity(dark ? 0.45 : 0.75), location: 0.8),
                    .init(color: .white.opacity(0), location: 0.97)]),
                    startPoint: CGPoint(x: x0, y: 0), endPoint: CGPoint(x: x1, y: 0)))
        }
        var slot = Path(); slot.move(to: CGPoint(x: x0 + 1, y: rubberTop + 0.5)); slot.addLine(to: CGPoint(x: x1 - 1, y: rubberTop + 0.5))
        ctx.stroke(slot, with: .color(.black.opacity(0.55)), lineWidth: 1)
        // Moulded end caps.
        for ex in [x0 - 4, x1 - 10] {
            let r = CGRect(x: ex, y: channelTop - 1.5, width: 14, height: rubberTop + 2.5 - channelTop + 1.5)
            ctx.fill(Path(roundedRect: r, cornerRadius: 4), with: .linearGradient(Gradient(colors: [col(RGB(0.32, 0.33, 0.32) * light), col(RGB(0.08, 0.08, 0.08))]),
                                                                                   startPoint: CGPoint(x: 0, y: r.minY), endPoint: CGPoint(x: 0, y: r.maxY)))
            ctx.stroke(Path(roundedRect: r.insetBy(dx: 0.6, dy: 0.6), cornerRadius: 3.5), with: .color(.white.opacity(0.14)), lineWidth: 0.8)
        }

        // The grip's two moulded arms, rising from feet clipped over the channel.
        let greyed = RGB(0.56, 0.60, 0.54)
        let g = mixc(M.grip, greyed, 0.6 * Double(dimK)) * light
        let gDeep = mixc(M.gripDeep, greyed * 0.6, 0.6 * Double(dimK)) * light
        let gLift = Double(0.05 * hov)
        for side in [-1.0, 1.0] {
            let bx = cx + side * (gripW / 2 - 30), tx = cx + side * (gripW / 2 - 38)
            let footY = channelTop + 6
            var arm = Path()
            arm.move(to: CGPoint(x: bx - 16, y: footY))
            arm.addQuadCurve(to: CGPoint(x: bx - 12, y: footY - 7), control: CGPoint(x: bx - 16, y: footY - 7))
            arm.addLine(to: CGPoint(x: tx - 10, y: gripBottom))
            arm.addLine(to: CGPoint(x: tx + 10, y: gripBottom))
            arm.addLine(to: CGPoint(x: bx + 12, y: footY - 7))
            arm.addQuadCurve(to: CGPoint(x: bx + 16, y: footY), control: CGPoint(x: bx + 16, y: footY - 7))
            arm.closeSubpath()
            ctx.drawLayer { l in
                l.addFilter(.blur(radius: 1.8))
                l.opacity = 0.4
                l.fill(arm.offsetBy(dx: -1.5, dy: 1.5), with: .color(.black))
            }
            ctx.fill(arm, with: .linearGradient(Gradient(stops: [
                .init(color: col(mixc(g, gDeep, 0.7)), location: 0), .init(color: col(mixc(g, gDeep, 0.15)), location: 0.35),
                .init(color: col(mixc(g, M.white, 0.25 + gLift)), location: 0.7), .init(color: col(mixc(g, gDeep, 0.45)), location: 1)]),
                startPoint: CGPoint(x: bx - 16, y: 0), endPoint: CGPoint(x: bx + 16, y: 0)))
            ctx.fill(arm, with: .linearGradient(Gradient(colors: [.black.opacity(0.2), .black.opacity(0), .black.opacity(0.18)]),
                                                startPoint: CGPoint(x: 0, y: gripBottom), endPoint: CGPoint(x: 0, y: footY)))
            // The seam where the foot clips over the channel lip.
            var seam = Path(); seam.move(to: CGPoint(x: bx - 15, y: footY)); seam.addLine(to: CGPoint(x: bx + 15, y: footY))
            ctx.stroke(seam, with: .color(.black.opacity(0.45)), lineWidth: 1)
        }

        // The moulded grip: an underside, a top face and the front face that carries the label.
        ctx.drawLayer { l in
            l.addFilter(.blur(radius: 3))
            l.opacity = dark ? 0.7 : 0.4
            l.fill(front.offsetBy(dx: -2, dy: 5), with: .color(.black))
        }
        ctx.fill(underSide, with: .color(col(gDeep * 0.62)))
        if topFace > 0.2 {
            ctx.fill(topSide, with: .linearGradient(Gradient(colors: [col(mixc(g, M.white, 0.62 + gLift)), col(mixc(g, M.white, 0.30 + gLift))]),
                                                    startPoint: CGPoint(x: 0, y: gripTop - Tool.bulge - topFace), endPoint: CGPoint(x: 0, y: gripTop)))
        }
        // A round moulded bar: light wraps over the top, the underside turns away, a little bounce light at the bottom.
        ctx.fill(front, with: .linearGradient(Gradient(stops: [
            .init(color: col(mixc(g, gDeep, 0.25)), location: 0),
            .init(color: col(mixc(g, M.white, 0.50 + gLift)), location: 0.10),
            .init(color: col(mixc(g, M.white, 0.18 + gLift)), location: 0.24),
            .init(color: col(g * (1 + gLift)), location: 0.46),
            .init(color: col(mixc(g, gDeep, 0.42)), location: 0.74),
            .init(color: col(mixc(g, gDeep, 0.85)), location: 0.92),
            .init(color: col(mixc(g, gDeep, 0.55)), location: 1)]),
            startPoint: CGPoint(x: 0, y: gripTop - Tool.bulge), endPoint: CGPoint(x: 0, y: gripBottom + Tool.bulge)))
        ctx.drawLayer { l in
            l.clip(to: front)
            // The ends are rounded: darker toward each end.
            l.fill(Path(CGRect(x: gx0, y: gripTop - 6, width: gripW, height: gripH + 12)),
                   with: .linearGradient(Gradient(stops: [
                    .init(color: .black.opacity(0.26), location: 0), .init(color: .black.opacity(0), location: 0.1),
                    .init(color: .black.opacity(0), location: 0.9), .init(color: .black.opacity(0.30), location: 1)]),
                    startPoint: CGPoint(x: gx0, y: 0), endPoint: CGPoint(x: gx1, y: 0)))
            // Broad soft sheen and a crisp hotspot from the key light, upper right.
            var soft = l
            soft.addFilter(.blur(radius: 10))
            soft.fill(Path(ellipseIn: CGRect(x: gx1 - gripW * 0.6, y: gripTop - gripH * 0.25, width: gripW * 0.55, height: gripH * 0.7)),
                      with: .color(.white.opacity(dark ? 0.14 : 0.24)))
            var hot = l
            hot.addFilter(.blur(radius: 3))
            hot.fill(Path(ellipseIn: CGRect(x: gx1 - gripW * 0.36, y: gripTop + 1.5, width: gripW * 0.28, height: gripH * 0.16)),
                     with: .color(.white.opacity(dark ? 0.45 : 0.72)))
            // The label, pressed into the plastic, rising into place from inside the grip.
            if !label.isEmpty {
                let r = max(0, min(1.2, reveal))
                let drop = (1 - r) * 32 + pose.labelOut * 32
                let at = CGPoint(x: cx, y: (gripTop + gripBottom) / 2 + 1 + drop)
                let font = Typo.display(Tool.labelSize)
                let lip = l.resolve(Text(label).font(font).foregroundColor(.white.opacity(0.45 * (1 - 0.6 * Double(dimK)))))
                let shade = l.resolve(Text(label).font(font).foregroundColor(.black.opacity(0.25)))
                let ink = l.resolve(Text(label).font(font).foregroundColor(col(M.ink, 0.93 - 0.45 * Double(dimK))))
                l.draw(lip, at: CGPoint(x: at.x + 0.4, y: at.y + 1.3))
                l.draw(shade, at: CGPoint(x: at.x - 0.3, y: at.y - 0.8))
                l.draw(ink, at: at)
            }
        }
        // The edge where the top face turns into the front catches the light.
        var rim = Path()
        rim.move(to: CGPoint(x: gx0 + 20, y: gripTop - Tool.bulge * 0.6))
        rim.addCurve(to: CGPoint(x: gx1 - 20, y: gripTop - Tool.bulge * 0.6),
                     control1: CGPoint(x: gx0 + gripW * 0.3, y: gripTop + Tool.bulge / 3), control2: CGPoint(x: gx1 - gripW * 0.3, y: gripTop + Tool.bulge / 3))
        ctx.stroke(rim, with: .linearGradient(Gradient(colors: [.white.opacity(0.15), .white.opacity(dark ? 0.6 : 0.9)]),
                                              startPoint: CGPoint(x: gx0, y: 0), endPoint: CGPoint(x: gx1, y: 0)), lineWidth: 1.2)
        ctx.stroke(topSide.union(front), with: .color(col(gDeep * 0.6, 0.45)), lineWidth: 0.8)
    }

    /// A moulded bar: a waist in the middle and ends that swell by `bulge` above and below.
    private func gripPath(_ x0: CGFloat, _ x1: CGFloat, _ top: CGFloat, _ bottom: CGFloat, bulge b: CGFloat) -> Path {
        let h = bottom - top + 2 * b, r = h * 0.48, w = x1 - x0, midY = (top + bottom) / 2
        var p = Path()
        p.move(to: CGPoint(x: x0 + r, y: top - b))
        p.addCurve(to: CGPoint(x: x1 - r, y: top - b),
                   control1: CGPoint(x: x0 + r + (w - 2 * r) * 0.3, y: top + b / 3), control2: CGPoint(x: x1 - r - (w - 2 * r) * 0.3, y: top + b / 3))
        p.addCurve(to: CGPoint(x: x1, y: midY), control1: CGPoint(x: x1 - r * 0.35, y: top - b), control2: CGPoint(x: x1, y: top - b + r * 0.4))
        p.addCurve(to: CGPoint(x: x1 - r, y: bottom + b), control1: CGPoint(x: x1, y: bottom + b - r * 0.4), control2: CGPoint(x: x1 - r * 0.35, y: bottom + b))
        p.addCurve(to: CGPoint(x: x0 + r, y: bottom + b),
                   control1: CGPoint(x: x1 - r - (w - 2 * r) * 0.3, y: bottom - b / 3), control2: CGPoint(x: x0 + r + (w - 2 * r) * 0.3, y: bottom - b / 3))
        p.addCurve(to: CGPoint(x: x0, y: midY), control1: CGPoint(x: x0 + r * 0.35, y: bottom + b), control2: CGPoint(x: x0, y: bottom + b - r * 0.4))
        p.addCurve(to: CGPoint(x: x0 + r, y: top - b), control1: CGPoint(x: x0, y: top - b + r * 0.4), control2: CGPoint(x: x0 + r * 0.35, y: top - b))
        p.closeSubpath()
        // Finger grooves moulded into the underside, between the arms.
        var grooves = Path()
        let span = w - 2 * 62, n = 4
        for i in 0..<n {
            let gx = x0 + 62 + span * (CGFloat(i) + 0.5) / CGFloat(n)
            grooves.addEllipse(in: CGRect(x: gx - span / CGFloat(n) * 0.42, y: bottom - 2.2, width: span / CGFloat(n) * 0.84, height: 9))
        }
        return p.subtracting(grooves)
    }
}
