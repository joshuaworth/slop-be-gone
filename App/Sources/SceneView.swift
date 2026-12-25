import SwiftUI
import SlopEngine

// The whole window is one pane of glass: the light behind it, the
// giant number written on it, the goo hanging over both (the shader), the sill and the tool
// resting on it, and the receipt that prints up from the sill.
//
// The frame loop: one TimelineView; squeegee state first, then the sim, then the glass layer
// drawn through .gooGlass. All choreography is a pure function of time since the moment each
// thing changed, kept in SceneClock, so every frame is reproducible in a capture.

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sim = GooSim()
    @State private var squeegee = SqueegeeDriver()
    @State private var clock = SceneClock()

    var body: some View {
        let dark = scheme == .dark
        GeometryReader { geo in
            TimelineView(.animation) { tl in
                let t = tl.date.timeIntervalSinceReferenceDate
                let blade = squeegee.state(at: t, size: geo.size, phase: model.phase, fraction: model.clearFraction, reduceMotion: reduceMotion)
                let live = sim.advance(to: t, size: geo.size, blade: blade, phase: model.phase, reduceMotion: reduceMotion)
                let frame = model.options.gooFixture ? GooFrame.fixture(size: geo.size, t: t) : live
                let still = reduceMotion
                let scene = clock.step(t: t, size: geo.size, model: model, frame: frame, still: still)
                ZStack(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        ZStack(alignment: .topLeading) {
                            GlassBackdrop(dark: dark, light: scene.light, size: geo.size)
                            GlassType(scene: scene, dark: dark, size: geo.size, t: t, still: still)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                        .gooGlass(frame, dark: dark)
                        if model.options.gooDebug { GooDebugOverlay(frame: frame) }
                        SillView(dark: dark, size: geo.size)
                        SqueegeeView(blade: blade, size: geo.size)
                        sillLinks(scene, dark: dark, size: geo.size, t: t, still: still)
                        if let tag = scene.hovered, !model.showLedger {
                            HoverTag(tag: tag, age: t - clock.hoverStart, size: geo.size, still: still)
                        }
                        headlineForVoiceOver(scene, size: geo.size)
                    }
                    .blur(radius: model.showLedger ? 7 : 0)
                    .overlay {
                        Palette.ink(false).opacity(model.showLedger ? (dark ? 0.45 : 0.22) : 0)
                            .allowsHitTesting(false)
                    }
                    .animation(.easeOut(duration: 0.35), value: model.showLedger)

                    if model.showLedger { ledger(size: geo.size) }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .animation(Motion.settle, value: model.showLedger)
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { p in
                    switch p {
                    case .active(let at): clock.pointer = at
                    case .ended: clock.pointer = nil
                    }
                }
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .ignoresSafeArea()
        .task { if model.phase == .idle { model.scan() } }
        .onChange(of: model.generation, initial: true) { _, _ in sim.load(items: model.gooItems) }
        .onChange(of: model.phase, initial: true) { _, p in sim.scanning = p == .scanning }
    }

    // MARK: The sill links

    @ViewBuilder
    private func sillLinks(_ scene: SceneState, dark: Bool, size: CGSize, t: Double, still: Bool) -> some View {
        let s = scene.stage.s
        let sillY = size.height - Layout.sill
        let age = t - clock.linksChange
        let lift: CGFloat = 90 * s
        let dy: CGFloat = still
            ? (scene.linksVisible ? 0 : lift)
            : scene.linksVisible
                ? lift * CGFloat(1 - Curve.spring(age - clock.linksDelay, response: 0.6, damping: 0.8))
                : lift * CGFloat(Curve.easeIn(age / 0.3))
        if !scene.linkText.isEmpty, dy < lift {
            SillLinks(kept: scene.keptText, link: scene.linkText, dark: dark, s: s) { model.showLedger = true }
                .padding(.trailing, Layout.margin * s - 12 * s)
                .padding(.bottom, Layout.sill + 4 * s)
                .frame(width: size.width, height: size.height, alignment: .bottomTrailing)
                .offset(y: dy)
                .mask(alignment: .topLeading) { Rectangle().frame(width: size.width, height: sillY) }
                .allowsHitTesting(scene.linksVisible)
        }
    }

    // MARK: The receipt

    private func ledger(size: CGSize) -> some View {
        ZStack(alignment: .bottom) {
            // A click anywhere off the paper puts it away.
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture { model.showLedger = false }
                .accessibilityHidden(true)
            // The paper comes out of a slot in the sill's top line and goes back into it: the
            // region above the sill is laid out on its own so the paper's bottom edge is the slot.
            VStack(spacing: 0) {
                Spacer(minLength: 28)
                LedgerSheet()
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(width: size.width, height: size.height - Layout.sill, alignment: .bottom)
            .clipped()
            .frame(width: size.width, height: size.height, alignment: .top)
            .transition(.asymmetric(insertion: .identity, removal: .move(edge: .bottom)))
            Button("Put the receipt away") { model.showLedger = false }
                .keyboardShortcut(.cancelAction)
                .opacity(0).frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: VoiceOver

    private func headlineForVoiceOver(_ scene: SceneState, size: CGSize) -> some View {
        let st = scene.stage
        let top = max(0, st.captionBaseline - 40 * st.s)
        return Color.clear
            .frame(width: max(1, st.avail), height: max(1, size.height - Layout.sill - top))
            .offset(x: st.margin, y: top)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(scene.spoken)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - The type written on the glass

/// Caption, giant number or word, and the lines under it. Lives inside the layer the goo
/// refracts, clipped at the sill so things rise from behind it.
private struct GlassType: View {
    let scene: SceneState
    let dark: Bool
    let size: CGSize
    let t: Double
    let still: Bool

    var body: some View {
        let st = scene.stage
        let ink = Palette.ink(dark)
        ZStack(alignment: .topLeading) {
            if let p = scene.exitingBig { BigType(big: p, dark: dark, t: t, still: still) }
            BigType(big: scene.big, dark: dark, t: t, still: still)
            ForEach(scene.lines) { line in
                MaskedLine(text: line.text, previous: line.previous, font: line.font, metrics: line.metrics,
                           color: line.soft ? Palette.inkSoft(dark) : ink.opacity(line.strong ? 1 : 0.84),
                           x: st.margin, baseline: line.baseline, previousBaseline: line.previousBaseline,
                           age: t - line.time, delay: line.delay, size: size, still: still,
                           halo: line.halo ? Palette.glassTop(dark) : nil)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .mask(alignment: .topLeading) { Rectangle().frame(width: size.width, height: size.height - Layout.sill) }
        .accessibilityHidden(true)
    }
}

/// The one huge thing on the glass: a figure with its raised unit, or a word set letter by letter.
private struct BigType: View {
    let big: BigState
    let dark: Bool
    let t: Double
    let still: Bool

    var body: some View {
        let m = big.metrics
        let ink = Palette.ink(dark)
        let tracking = -0.012 * m.size
        Group {
            switch big.content {
            case .bytes(let figure, let unit):
                let u = FaceMetrics.display(m.size * 0.3)
                HStack(alignment: .firstTextBaseline, spacing: m.size * 0.07) {
                    Text(figure).font(Typo.display(m.size)).tracking(tracking)
                        .frame(width: big.figureWidth, alignment: .leading)
                    Text(unit).font(Typo.display(u.size))
                        .offset(y: -(m.cap - u.cap))
                }
                .foregroundStyle(ink)
                .offset(y: big.dy)
            case .word(let word):
                let letters = Array(word)
                HStack(alignment: .firstTextBaseline, spacing: tracking) {
                    ForEach(letters.indices, id: \.self) { i in
                        Text(String(letters[i])).font(Typo.display(m.size))
                            .offset(y: big.letterDy(i, t: t, still: still))
                    }
                }
                .foregroundStyle(ink)
            }
        }
        .onBaseline(x: big.x, y: big.baseline)
    }
}

// MARK: - Scene state

enum SceneMode: Equatable { case looking, slop, spotless, draining, done }

enum BigContent: Equatable {
    case bytes(figure: String, unit: String)
    case word(String)
}

struct BigState {
    var content: BigContent
    var metrics: FaceMetrics
    var x: CGFloat
    var baseline: CGFloat
    var figureWidth: CGFloat
    /// Whole-block vertical offset (rise from behind the sill, or sink back behind it).
    var dy: CGFloat
    /// For words: each letter rises on its own beat; `wave` makes "Looking" breathe.
    var letterStart: Double = 0
    var sinking: Double? = nil
    var hidden: CGFloat = 0
    var wave = false

    func letterDy(_ i: Int, t: Double, still: Bool) -> CGFloat {
        if still { return 0 }
        if let sinking { return hidden * CGFloat(Curve.easeIn((t - sinking) / 0.32)) }
        let rise = hidden * CGFloat(1 - Curve.spring(t - letterStart - 0.045 * Double(i), response: 0.62, damping: 0.74))
        let breathe = wave ? CGFloat(sin(2 * .pi * (t * 0.8) - Double(i) * 0.7)) * metrics.cap * 0.035
            * CGFloat(Curve.clamp((t - letterStart - 0.9) / 0.6)) : 0
        return rise + breathe
    }
}

struct LineState: Identifiable {
    let id: String
    let text: String
    let previous: String?
    let font: Font
    let metrics: FaceMetrics
    let baseline: CGFloat
    let previousBaseline: CGFloat
    let time: Double
    let delay: Double
    var soft = false
    var strong = false
    var halo = false
}

/// The sizes and positions of everything on the glass for one window size.
struct Stage {
    let s: CGFloat
    let size: CGSize
    let margin: CGFloat
    let sillY: CGFloat
    let avail: CGFloat
    let caption: FaceMetrics
    let sub: FaceMetrics
    let body: FaceMetrics
    var captionBaseline: CGFloat = 0

    init(size: CGSize, rightBlock: CGFloat) {
        s = max(0.82, min(size.width / 1100, size.height / 700))
        self.size = size
        margin = Layout.margin * s
        sillY = size.height - Layout.sill
        avail = max(300, size.width - 2 * margin - rightBlock - 36 * s)
        caption = .text(24 * s, .bold)
        sub = .text(16 * s, .medium)
        body = .text(19 * s, .regular)
    }

    var bodyLine: CGFloat { body.size * 1.42 }
    var wrapWidth: CGFloat { min(620 * s, avail) }

    /// The giant figure: about 34 percent of the pane tall, smaller only if it would not fit.
    func figureMetrics(figure: String, unit: String) -> FaceMetrics {
        let probe = FaceMetrics.display(100)
        let capRatio = probe.cap / 100
        var f = 0.34 * size.height / capRatio
        let w = (probe.width(figure, tracking: -1.2) + 7 + FaceMetrics.display(30).width(unit)) / 100
        if w * f > avail { f = avail / w }
        return .display(f)
    }

    /// A display word: as big as the width allows, never bigger than the figure would be.
    func wordMetrics(_ word: String, share: CGFloat = 1) -> FaceMetrics {
        let probe = FaceMetrics.display(100)
        let capRatio = probe.cap / 100
        let ceiling = 0.34 * size.height / capRatio * 0.82
        let w = probe.width(word, tracking: -1.2) / 100
        return .display(min(ceiling, avail * share / w))
    }
}

struct SceneState {
    var stage: Stage
    var big: BigState
    var exitingBig: BigState?
    var lines: [LineState]
    var light: Double
    var linksVisible: Bool
    var keptText: String
    var linkText: String
    var hovered: GooTag?
    var spoken: String
}

/// What the headline says in each mode, before it is laid out.
private struct Headline {
    var mode: SceneMode
    var caption: String
    var sub: String
    var big: BigContent
    var figure: ByteFigure?
    var body: String
}

// MARK: - The clock

/// Remembers when each thing changed, so every motion is a function of time since then.
/// Not observed: the TimelineView redraws every frame anyway.
final class SceneClock {
    /// Set to the index of a drip to pin its tag open for a capture. Must be nil in the app.
    static let pinnedTag: Int? = nil

    var pointer: CGPoint?
    private(set) var hoverStart: Double = 0
    private(set) var linksChange: Double = -100
    private(set) var linksDelay: Double = 0

    private var launch: Double?
    private var lastT: Double = 0
    private var mode: SceneMode?
    private var modeStart: Double = 0
    private var previousMode: SceneMode?
    private var lastBig: BigState?
    private var exiting: BigState?
    private var persistFrom: CGFloat?
    private var slots: [String: (text: String, time: Double, delay: Double, previous: String?, prevBaseline: CGFloat, baseline: CGFloat)] = [:]
    private var shownCleared: Double = 0
    private var light: Double = 0
    private var linksShown = false
    private var hoverTitle: String?
    private var lastFreed: ByteFigure?

    @MainActor
    func step(t: Double, size: CGSize, model: AppModel, frame: GooFrame, still: Bool) -> SceneState {
        if launch == nil { launch = t; lastT = t }
        let dt = Curve.clamp(t - lastT, 0, 0.1)
        lastT = t

        // What the glass says right now.
        let h = headline(model)
        if h.mode != mode {
            previousMode = mode
            if let lastBig, mode != nil {
                var e = lastBig
                e.sinking = t
                exiting = (mode == .draining && h.mode == .done) ? nil : e
                persistFrom = (mode == .draining && h.mode == .done) ? lastBig.baseline : nil
            }
            if h.mode == .draining { shownCleared = 0 }
            mode = h.mode
            modeStart = t
        }
        let age = t - modeStart
        let launchAge = t - (launch ?? t)

        // Bytes gone so far, smoothed so the count climbs instead of jumping item by item.
        let drained = Double(model.phase == .clearing || model.phase == .done ? model.clearedBytes : 0)
        shownCleared = still ? drained : shownCleared + (drained - shownCleared) * (1 - exp(-dt * 5))
        if abs(drained - shownCleared) < max(1, drained * 0.002) { shownCleared = drained }

        // The sill links, to size the space the number may use.
        let kept = model.receipt.map { $0.kept.reduce(Int64(0)) { $0 + $1.bytes } } ?? model.keptBytes
        let keptText = "\(Format.bytes(kept)) kept safe"
        let linkText = model.phase == .done ? "Read the receipt" : "What goes, what stays"
        let s0 = max(0.82, min(size.width / 1100, size.height / 700))
        let rightBlock = max(FaceMetrics.text(17 * s0, .semibold).width(keptText),
                             FaceMetrics.text(15 * s0, .medium).width(linkText) + 12 * s0)
        var stage = Stage(size: size, rightBlock: rightBlock)
        let s = stage.s

        // The giant thing.
        let bigM: FaceMetrics
        var figureText = ""
        var figureWidth: CGFloat = 0
        switch h.big {
        case .bytes(let final, let unit):
            bigM = stage.figureMetrics(figure: final, unit: unit)
            figureText = final
            if let fig = h.figure {
                switch h.mode {
                case .slop:
                    let p = still ? 1 : Curve.expoOut((age - 0.3) / 1.3)
                    figureText = fig.figure(for: Double(model.slopBytes) * p)
                case .draining, .done:
                    figureText = fig.figure(for: shownCleared)
                    if shownCleared == drained, h.mode == .done { figureText = final }
                default: break
                }
            }
            let tr = -0.012 * bigM.size
            figureWidth = max(bigM.width(final, tracking: tr), bigM.width(figureText, tracking: tr))
        case .word(let w):
            bigM = stage.wordMetrics(w)
        }
        let isWord: Bool = { if case .word = h.big { return true }; return false }()

        // Lines under the giant thing.
        let bodyLines: [String] = h.body.isEmpty ? [] : stage.body.wrap(h.body, width: stage.wrapWidth)
        let gapBelow = isWord ? bigM.descent * 0.78 + 4 * s : 16 * s
        let bodyBlock: CGFloat = bodyLines.isEmpty ? 0 : gapBelow + CGFloat(bodyLines.count) * stage.bodyLine
        let targetBaseline = stage.sillY - 26 * s - bodyBlock
        var baseline = targetBaseline
        if let from = persistFrom, !still {
            baseline = from + (targetBaseline - from) * CGFloat(Curve.spring(age, response: 0.8, damping: 0.84))
        }
        let bigTop = baseline - (isWord ? bigM.ascent * 0.74 : bigM.cap)
        let hidden = stage.sillY - bigTop + 10 * s

        // Rise from behind the sill: "Looking" first after the light comes up; anything
        // else just after the old thing has started to sink.
        let riseDelay = h.mode == .looking ? (previousMode == nil ? 0.35 : 0.28) : (h.mode == .done ? 0 : 0.24)
        var big = BigState(content: .word(""), metrics: bigM, x: stage.margin - bigM.size * 0.02,
                           baseline: baseline, figureWidth: figureWidth, dy: 0)
        switch h.big {
        case .bytes(_, let unit):
            big.content = .bytes(figure: figureText, unit: unit)
            if persistFrom == nil, !still {
                big.dy = hidden * CGFloat(1 - Curve.spring(age - riseDelay, response: 0.66, damping: 0.76))
            }
        case .word(let w):
            big.content = .word(w)
            big.letterStart = modeStart + riseDelay
            big.hidden = hidden
            big.wave = h.mode == .looking
        }
        lastBig = big
        var exitingBig: BigState?
        if var e = exiting, let sinking = e.sinking, t - sinking < 0.4, !still {
            let p = CGFloat(Curve.easeIn((t - sinking) / 0.32))
            let eTop = e.baseline - (e.isWord ? e.metrics.ascent * 0.74 : e.metrics.cap)
            e.hidden = stage.sillY - eTop + 10 * s
            if !e.isWord { e.dy = e.hidden * p }
            exitingBig = e
        } else { exiting = nil }

        // Caption and the small line above the number, then the lines beneath it.
        var lines: [LineState] = []
        let subBaseline = bigTop - 22 * s
        let captionBaseline = h.sub.isEmpty && h.mode != .draining ? bigTop - 24 * s : subBaseline - stage.sub.size * 1.7
        stage.captionBaseline = captionBaseline
        let captionDelay = h.mode == .looking ? 0 : 0.12
        lines.append(line("caption", h.caption, font: Typo.text(stage.caption.size, .bold), metrics: stage.caption,
                          baseline: captionBaseline, t: t, delay: captionDelay, strong: true, halo: true))
        lines.append(line("sub", h.sub, font: Typo.text(stage.sub.size, .medium), metrics: stage.sub,
                          baseline: subBaseline, t: t, delay: 0.05, soft: true))
        let firstBody = baseline + gapBelow + stage.bodyLine - stage.body.descent - 4 * s
        let bodyDelay: Double = h.mode == .done ? 0.55 : h.mode == .looking ? 0.75 : 0.5
        for i in 0..<max(bodyLines.count, slotCount(prefix: "body")) {
            let text = i < bodyLines.count ? bodyLines[i] : ""
            lines.append(line("body\(i)", text, font: Typo.text(stage.body.size, h.mode == .looking ? .medium : .regular),
                              metrics: stage.body, baseline: firstBody + CGFloat(i) * stage.bodyLine, t: t,
                              delay: (t - modeStart < 0.02 ? bodyDelay : 0) + 0.11 * Double(i), soft: h.mode == .looking))
        }

        // Light: slop on the glass blocks it; the clean pane floods with it.
        let floor = max(1, frame.floorY)
        var cover: Float = 0
        for y in frame.hem { cover += max(0, y - frame.wipeY) }
        let coverage = Double(cover / Float(max(1, frame.hem.count)) / floor)
        let target = 1 - 0.62 * Curve.clamp(coverage / 0.42)
        light = still ? target : light + (target - light) * (1 - exp(-dt * 2.6))
        let up = still ? 1 : Curve.easeOut(launchAge / 1.1)

        // Sill links rise in once the number has landed.
        let wantLinks = model.report != nil && (h.mode == .slop || h.mode == .spotless || h.mode == .done)
        if wantLinks != linksShown {
            linksShown = wantLinks
            linksChange = t
            linksDelay = h.mode == .done ? 1.1 : 0.8
        }

        // Hover: the tag of the drip under the pointer.
        var hovered: GooTag?
        if let p = pointer { hovered = frame.tags.first { $0.rect.contains(p) } }
        if let i = SceneClock.pinnedTag, i < frame.tags.count { hovered = frame.tags[i] }
        if hovered?.title != hoverTitle { hoverTitle = hovered?.title; hoverStart = t }

        return SceneState(stage: stage, big: big, exitingBig: exitingBig, lines: lines, light: light * up,
                          linksVisible: wantLinks, keptText: keptText, linkText: linkText, hovered: hovered,
                          spoken: spoken(h, bodyLines: bodyLines))
    }

    private func slotCount(prefix: String) -> Int { slots.keys.filter { $0.hasPrefix(prefix) }.count }

    private func line(_ key: String, _ text: String, font: Font, metrics: FaceMetrics, baseline: CGFloat, t: Double,
                      delay: Double, soft: Bool = false, strong: Bool = false, halo: Bool = false) -> LineState {
        var slot = slots[key] ?? (text: "", time: t, delay: delay, previous: nil, prevBaseline: baseline, baseline: baseline)
        if slot.text != text {
            slot.previous = slot.text.isEmpty ? nil : slot.text
            slot.prevBaseline = slot.baseline
            slot.text = text
            slot.time = t
            slot.delay = delay
        }
        slot.baseline = baseline
        slots[key] = slot
        return LineState(id: key, text: text, previous: slot.previous, font: font, metrics: metrics, baseline: baseline,
                         previousBaseline: slot.prevBaseline, time: slot.time, delay: slot.delay, soft: soft, strong: strong, halo: halo)
    }

    @MainActor
    private func headline(_ model: AppModel) -> Headline {
        switch model.phase {
        case .idle, .scanning:
            return Headline(mode: .looking, caption: "", sub: "", big: .word("Looking"), body: model.status)
        case .ready:
            if model.slopBytes > 0 {
                let f = ByteFigure(model.slopBytes)
                return Headline(mode: .slop, caption: "Agent slop on this Mac", sub: "", big: .bytes(figure: f.figure, unit: f.unit), figure: f, body: "")
            }
            let found = model.report.map { !$0.findings.isEmpty } ?? false
            let line = found
                ? "Everything I found is in use or cannot be proven rebuildable, so it all stays."
                : "I found nothing an agent left behind."
            return Headline(mode: .spotless, caption: "", sub: "", big: .word("Spotless."), body: line)
        case .clearing:
            let f = ByteFigure(model.clearTotal)
            return Headline(mode: .draining, caption: "Down the drain", sub: model.currentItem,
                            big: .bytes(figure: f.figure, unit: f.unit), figure: f, body: "")
        case .done:
            let freed = model.receipt?.freedBytes ?? model.clearedBytes
            let f = ByteFigure(freed)
            let said = model.receipt.map(Swamper.receiptLine) ?? ""
            return Headline(mode: .done, caption: freed > 0 ? "Back on your Mac" : "Nothing went down the drain", sub: "",
                            big: .bytes(figure: f.figure, unit: f.unit), figure: f, body: said)
        }
    }

    private func spoken(_ h: Headline, bodyLines: [String]) -> String {
        var parts: [String] = []
        if !h.caption.isEmpty { parts.append(h.caption) }
        switch h.big {
        case .bytes(let figure, let unit):
            let u = ["GB": "gigabytes", "MB": "megabytes", "KB": "kilobytes"][unit] ?? unit
            parts.append("\(figure) \(u)")
        case .word(let w): parts.append(w)
        }
        if !h.sub.isEmpty { parts.append(h.sub) }
        if !h.body.isEmpty { parts.append(h.body) }
        return parts.joined(separator: ". ")
    }
}

private extension BigState {
    var isWord: Bool { if case .word = content { return true }; return false }
}
