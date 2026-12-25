import SwiftUI
import AppKit
import SlopEngine

// The receipt.
// A strip of warm paper that prints up out of the sill in short line feeds, torn along the top.
// Before a clear it lists what goes and what stays, from `model.report`. After a clear it is
// the real receipt from `model.receipt`, and a rubber stamp comes down on it.
// It draws only the paper: the scene places it and dims the glass behind it.

struct LedgerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let content = ReceiptContent.make(report: model.report, receipt: model.receipt)
        PaperCap(width: Paper.width, fraction: 0.86) {
            PrintedPaper(content: content, reduceMotion: reduceMotion, dark: scheme == .dark) {
                model.showLedger = false
            }
        }
        // A new receipt is a new strip of paper: it prints again and gets its own stamp.
        .id(content.id)
    }
}

// MARK: - Measures

enum Paper {
    static let width: CGFloat = 460
    static let gutter: CGFloat = 32
    static let toothDepth: CGFloat = 5
    /// How long the printer takes to feed the whole strip out, and in how many line feeds.
    static let printSeconds = 0.7
    static let printSteps = 13.0
    /// The stamp hits the paper this long after the strip has finished printing.
    static let stampDelay = 0.0
    static let stampFall = 0.15
    static let keptPreview = 3
}

/// Sizes the paper: its natural height, but never more than `fraction` of the height offered.
private struct PaperCap: SwiftUI.Layout {
    var width: CGFloat
    var fraction: CGFloat

    private func cap(_ p: ProposedViewSize) -> CGFloat {
        guard let h = p.height, h.isFinite, h > 0 else { return 760 }
        return h * fraction
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let s = subviews.first else { return .zero }
        let maxH = cap(proposal)
        let size = s.sizeThatFits(ProposedViewSize(width: width, height: maxH))
        return CGSize(width: width, height: min(size.height, maxH))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

// MARK: - What the paper says

struct ReceiptLine: Identifiable {
    let id: String
    let name: String
    let path: String
    let bytes: Int64
    /// Shown under the line when the group's lines have different reasons.
    let note: String?
}

struct ReceiptGroup: Identifiable {
    let id: String
    let title: String
    /// One plain sentence for the whole group, when there is one.
    let blurb: String?
    let lines: [ReceiptLine]
    var bytes: Int64 { lines.reduce(0) { $0 + $1.bytes } }
}

struct ReceiptContent {
    enum Mode { case before, after, waiting }
    var id: String
    var mode: Mode
    var date: Date
    var going: [ReceiptGroup] = []
    var goingBytes: Int64 = 0
    var goingCount = 0
    var stuck: [ReceiptLine] = []
    var kept: [ReceiptGroup] = []
    var keptBytes: Int64 = 0
    var keptCount = 0
    var freeBefore: Int64 = 0
    var freeAfter: Int64 = 0

    static func make(report: ScanReport?, receipt: Receipt?) -> ReceiptContent {
        if let r = receipt {
            var c = ReceiptContent(id: "receipt-\(r.id)", mode: .after, date: r.at)
            c.going = goingGroups(r.removed.map { ($0.kind, line($0, note: nil)) })
            c.goingBytes = r.freedBytes
            c.goingCount = r.removed.count
            c.stuck = r.failed.sorted { $0.bytes > $1.bytes }.map { line($0, note: $0.note) }
            c.kept = keptGroups(r.kept.map { ($0.note, line($0, note: nil)) })
            c.keptBytes = r.kept.reduce(0) { $0 + $1.bytes }
            c.keptCount = r.kept.count
            c.freeBefore = r.freeBefore
            c.freeAfter = r.freeAfter
            return c
        }
        guard let rep = report else { return ReceiptContent(id: "waiting", mode: .waiting, date: Date()) }
        var c = ReceiptContent(id: "report-\(rep.finishedAt.timeIntervalSinceReferenceDate)", mode: .before, date: rep.finishedAt)
        c.going = goingGroups(rep.removable.map { ($0.item.kind, line($0.item)) })
        c.goingBytes = rep.removableBytes
        c.goingCount = rep.removable.count
        c.kept = keptGroups(rep.kept.map { ($0.verdict.reason ?? "Kept", line($0.item)) })
        c.keptBytes = rep.keptBytes
        c.keptCount = rep.kept.count
        return c
    }

    private static func line(_ i: SlopItem) -> ReceiptLine {
        ReceiptLine(id: i.id, name: i.displayName, path: i.path, bytes: i.bytes, note: nil)
    }
    private static func line(_ l: Receipt.Line, note: String?) -> ReceiptLine {
        ReceiptLine(id: l.path + l.name, name: l.name, path: l.path, bytes: l.bytes, note: note)
    }

    /// What goes, by the family people think in, biggest family first.
    private static func goingGroups(_ items: [(SlopKind, ReceiptLine)]) -> [ReceiptGroup] {
        var order: [String] = []
        var byFamily: [String: [(SlopKind, ReceiptLine)]] = [:]
        for it in items {
            let f = Palette.family(it.0)
            if byFamily[f] == nil { order.append(f) }
            byFamily[f, default: []].append(it)
        }
        return order.map { f in
            let members = byFamily[f]!
            let lines = members.map(\.1).sorted { $0.bytes > $1.bytes }
            return ReceiptGroup(id: "go-" + f, title: f, blurb: blurb(family: f, kinds: Set(members.map(\.0))), lines: lines)
        }
        .sorted { $0.bytes > $1.bytes }
    }

    /// What stays, by why it stays. One reason for the group when the lines agree, else one under each line.
    private static func keptGroups(_ items: [(String, ReceiptLine)]) -> [ReceiptGroup] {
        var order: [String] = []
        var byFamily: [String: [(String, ReceiptLine)]] = [:]
        for it in items {
            let f = Swamper.family(of: it.0)
            if byFamily[f] == nil { order.append(f) }
            byFamily[f, default: []].append(it)
        }
        return order.map { f in
            let members = byFamily[f]!.sorted { $0.1.bytes > $1.1.bytes }
            let reasons = Set(members.map { tidy($0.0) })
            if reasons.count == 1 {
                return ReceiptGroup(id: "keep-" + f, title: f, blurb: reasons.first, lines: members.map(\.1))
            }
            let lines = members.map { ReceiptLine(id: $0.1.id, name: $0.1.name, path: $0.1.path, bytes: $0.1.bytes, note: tidy($0.0)) }
            return ReceiptGroup(id: "keep-" + f, title: f, blurb: nil, lines: lines)
        }
        .sorted { $0.bytes > $1.bytes }
    }

    private static func tidy(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return t }
        return ".!?".contains(last) ? t : t + "."
    }

    /// One plain sentence per family: what it is and how it comes back.
    static func blurb(family: String, kinds: Set<SlopKind>) -> String {
        switch family {
        case "Build leftovers":
            return kinds.count == 1 && kinds.first != .xcodeDerivedData && kinds.first != .unityLibrary
                ? kinds.first!.explanation
                : "Files your build tools made from your code. The next build makes them again."
        case "Old package installs":
            return "Packages downloaded for projects you have not touched in a while. One install brings them back."
        case "Download caches":
            return "Copies of downloads a tool keeps in case it needs them again. It downloads them again when needed."
        case "Stock simulators":
            return "Apps and data on stock simulators. Each goes back to a fresh device, and the next test run installs the app again."
        case "Abandoned checkouts":
            return "Extra copies of a project that an agent made and left. The branch and its commits stay. Only the folder goes."
        case "Old crash symbols":
            return "Crash symbols for older builds. These projects are set to send a copy with each upload, and your newest builds keep theirs."
        default:
            return kinds.first?.explanation ?? ""
        }
    }
}

// MARK: - The paper and its motion

private struct PrintedPaper: View {
    let content: ReceiptContent
    let reduceMotion: Bool
    let dark: Bool
    let close: () -> Void

    @State private var start = Date()
    @State private var settled = false
    /// Which kept groups show all their lines. Shared by both layouts below so it survives a switch.
    @State private var open: Set<String> = []

    private var stampAt: Double? {
        content.mode == .after && content.goingBytes > 0 ? Paper.printSeconds + Paper.stampDelay + Paper.stampFall : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                ReceiptBody(content: content, start: start, stampAt: stampAt, still: reduceMotion || settled, open: $open)
                ScrollView(.vertical) {
                    ReceiptBody(content: content, start: start, stampAt: stampAt, still: reduceMotion || settled, open: $open)
                }
                .scrollIndicators(.automatic)
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 18)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 22)
                    }
                }
            }
            footer
        }
        .frame(width: Paper.width)
        .clipShape(TornEdge(depth: Paper.toothDepth))
        .background { PaperSurface(dark: dark) }
        .environment(\.colorScheme, .light)
        .modifier(PrintFeed(start: start, stampAt: stampAt, still: reduceMotion || settled))
        // The printer slot: paper below the bottom edge has not come out yet.
        .mask { Rectangle().padding(.top, -600).padding(.horizontal, -120) }
        .onAppear {
            start = Date()
            guard !reduceMotion else { return }
            let end = (stampAt ?? Paper.printSeconds) + 1.0
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(end))
                settled = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(content.mode == .after ? "Receipt for the clear" : "What goes and what stays")
    }

    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: 22) {
            if content.mode == .after {
                PaperLink(title: "Show in Finder", spoken: "Show the receipts folder in Finder") { revealReceipts() }
            }
            Spacer(minLength: 0)
            PaperLink(title: "Close", spoken: "Close the receipt", action: close)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, Paper.gutter)
        .padding(.top, 10)
        .padding(.bottom, 20)
    }

    private func revealReceipts() {
        let fm = FileManager.default
        let dir = ReceiptStore().dir
        if fm.fileExists(atPath: dir.path) { NSWorkspace.shared.open(dir); return }
        var url = dir
        while !fm.fileExists(atPath: url.path), url.pathComponents.count > 1 { url = url.deletingLastPathComponent() }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// Feeds the strip up out of the slot in short steps, then takes the thump when the stamp lands.
private struct PrintFeed: ViewModifier {
    let start: Date
    let stampAt: Double?
    let still: Bool

    func body(content: Content) -> some View {
        if still {
            content
        } else {
            TimelineView(.animation) { tl in
                let t = tl.date.timeIntervalSince(start)
                let p = Self.progress(t)
                let thump = Self.thump(t, at: stampAt)
                content
                    .visualEffect { c, proxy in
                        c.offset(y: (1 - p) * (proxy.size.height + 12) + thump)
                    }
            }
        }
    }

    /// A receipt printer moves paper in line feeds: a quick push, a short rest, again.
    static func progress(_ t: Double) -> Double {
        let lead = 0.06
        let t = t - lead
        if t <= 0 { return 0 }
        let d = Paper.printSeconds - lead
        if t >= d { return 1 }
        let n = Paper.printSteps
        let s = d / n
        let i = floor(t / s)
        let f = min(1, (t - i * s) / (s * 0.58))
        let e = 1 - pow(1 - f, 3)
        return min(1, (i + e) / n)
    }

    /// The paper gives under the stamp, then springs back.
    static func thump(_ t: Double, at hit: Double?) -> CGFloat {
        guard let hit else { return 0 }
        let dt = t - hit
        guard dt >= 0, dt < 0.6 else { return 0 }
        return CGFloat(4.5 * exp(-dt * 11) * cos(dt * 34))
    }
}

/// Warm paper with fibres, a little light from the upper right, curled edges and a soft shadow.
private struct PaperSurface: View {
    let dark: Bool
    var body: some View {
        let shape = TornEdge(depth: Paper.toothDepth)
        ZStack {
            shape.fill(Palette.paper)
            Image(decorative: Textures.grain, scale: 2)
                .resizable(resizingMode: .tile)
                .clipShape(shape)
            // Warmer toward the bottom, where the paper is closest to the printer.
            shape.fill(LinearGradient(colors: [Color.white.opacity(0.35), .clear, Color(red: 0.86, green: 0.76, blue: 0.58).opacity(0.16)],
                                      startPoint: .topTrailing, endPoint: .bottomLeading))
            // A strip of paper is never quite flat: its edges curl away from the light.
            shape.fill(LinearGradient(stops: [
                .init(color: Color(red: 0.35, green: 0.28, blue: 0.18).opacity(0.10), location: 0),
                .init(color: .clear, location: 0.07),
                .init(color: .clear, location: 0.9),
                .init(color: Color(red: 0.35, green: 0.28, blue: 0.18).opacity(0.13), location: 1),
            ], startPoint: .leading, endPoint: .trailing))
        }
        .compositingGroup()
        .shadow(color: .black.opacity(dark ? 0.6 : 0.22), radius: dark ? 30 : 24, y: 14)
        .shadow(color: .black.opacity(dark ? 0.4 : 0.14), radius: 1.5, y: 1)
    }
}

/// The top edge is torn against the printer's serrated bar: uneven little teeth.
struct TornEdge: Shape {
    var depth: CGFloat
    var tooth: CGFloat = 9

    func path(in r: CGRect) -> Path {
        var p = Path()
        let n = max(1, Int((r.width / tooth).rounded()))
        let w = r.width / CGFloat(n)
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + depth))
        for i in 0..<n {
            let x0 = r.minX + CGFloat(i) * w
            let j = Self.jitter(i)
            p.addLine(to: CGPoint(x: x0 + w * (0.42 + 0.16 * j), y: r.minY + depth * 0.35 * Self.jitter(i + 97)))
            p.addLine(to: CGPoint(x: x0 + w, y: r.minY + depth * (0.75 + 0.25 * Self.jitter(i + 31))))
        }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }

    static func jitter(_ i: Int) -> CGFloat {
        var x = (UInt64(truncatingIfNeeded: i) &* 0x9E3779B97F4A7C15) ^ 0xD1B54A32D192ED03
        x = (x ^ (x >> 31)) &* 0xBF58476D1CE4E5B9
        x ^= x >> 29
        return CGFloat(x % 1000) / 1000
    }
}

// MARK: - Type on the paper

private enum Ink {
    static let full = Palette.paperInk
    static let soft = Palette.paperInk.opacity(0.64)
    static let faint = Palette.paperInk.opacity(0.36)
}

private struct ReceiptBody: View {
    let content: ReceiptContent
    let start: Date
    let stampAt: Double?
    let still: Bool
    @Binding var open: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            switch content.mode {
            case .waiting:
                Text("Still looking. The list prints as soon as the look is done.")
                    .font(Typo.text(14)).foregroundStyle(Ink.soft)
                    .padding(.top, 26).padding(.bottom, 10)
            case .before:
                beforeClear
            case .after:
                afterClear
            }
        }
        .padding(.horizontal, Paper.gutter)
        .padding(.top, 30)
        .padding(.bottom, 6)
        .frame(width: Paper.width, alignment: .leading)
    }

    // The masthead.
    private var header: some View {
        VStack(spacing: 8) {
            Text("Slop Be Gone")
                .font(Typo.display(40))
                .foregroundStyle(Ink.full)
            Text(content.mode == .after ? "What went and what stayed" : "What goes and what stays")
                .font(Typo.text(14, .medium))
                .foregroundStyle(Ink.soft)
            Text(content.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                 + "    " + content.date.formatted(.dateTime.hour().minute()))
                .font(Typo.mono(12.5))
                .foregroundStyle(Ink.soft)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: Before a clear

    @ViewBuilder private var beforeClear: some View {
        Rule().padding(.top, 20)
        SectionHead(title: "Going down the drain", count: content.goingCount)
        if content.going.isEmpty {
            Text("Nothing. Everything found is in use or cannot be proven rebuildable, so it all stays.")
                .font(Typo.text(14)).foregroundStyle(Ink.soft)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        } else {
            ForEach(content.going) { g in GroupBlock(group: g, preview: nil, open: $open) }
            Total(label: "Subtotal", bytes: content.goingBytes).padding(.top, 18)
        }

        if !content.kept.isEmpty {
            Rule().padding(.top, 26)
            SectionHead(title: "Kept safe", count: content.keptCount)
            ForEach(content.kept) { g in GroupBlock(group: g, preview: Paper.keptPreview, open: $open) }
            Total(label: "Total kept", bytes: content.keptBytes).padding(.top, 18)
        }

        Rule().padding(.top, 26)
        Text("Every item is checked again right before it goes.")
            .font(Typo.text(13.5, .medium))
            .foregroundStyle(Ink.soft)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 16)
            .padding(.bottom, 8)
    }

    // MARK: After a clear

    @ViewBuilder private var afterClear: some View {
        // The figure and the stamp share the top of the strip, where a stamp would go.
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Freed")
                    .font(Typo.text(15, .semibold))
                    .foregroundStyle(Ink.soft)
                Text(Format.bytes(content.goingBytes))
                    .font(Typo.display(56))
                    .foregroundStyle(Ink.full)
            }
            .padding(.top, 22)
            .accessibilityElement(children: .combine)
            if let stampAt {
                RubberStamp(freed: content.goingBytes, start: start, hit: stampAt, still: still)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 16)
                    .padding(.trailing, 4)
            }
        }
        VStack(spacing: 9) {
            LeaderLine(name: "Free space before", figure: Format.bytes(content.freeBefore))
            LeaderLine(name: "Free space now", figure: Format.bytes(content.freeAfter), strong: true)
        }
        .padding(.top, 16)

        Rule().padding(.top, 22)
        SectionHead(title: content.going.isEmpty ? "Nothing went" : "Went down the drain", count: content.goingCount)
        if content.going.isEmpty {
            Text("Everything turned out to be in use when the clear got to it, so it was all left alone.")
                .font(Typo.text(14)).foregroundStyle(Ink.soft)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        } else {
            ForEach(content.going) { g in GroupBlock(group: g, preview: nil, open: $open) }
            Total(label: "Subtotal", bytes: content.goingBytes).padding(.top, 18)
        }

        if !content.stuck.isEmpty {
            Rule().padding(.top, 26)
            SectionHead(title: "Would not budge", count: content.stuck.count)
            Text("These were meant to go but could not be removed. They are still where they were.")
                .font(Typo.text(13)).foregroundStyle(Ink.soft)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 9) {
                ForEach(content.stuck) { l in LineRow(line: l) }
            }
            .padding(.top, 12)
            Total(label: "Left in place", bytes: content.stuck.reduce(0) { $0 + $1.bytes }).padding(.top, 18)
        }

        if !content.kept.isEmpty {
            Rule().padding(.top, 26)
            SectionHead(title: "Kept safe", count: content.keptCount)
            ForEach(content.kept) { g in GroupBlock(group: g, preview: Paper.keptPreview, open: $open) }
            Total(label: "Total kept", bytes: content.keptBytes).padding(.top, 18)
        }

        Rule().padding(.top, 26)
        Text("Nothing on the kept list was touched.")
            .font(Typo.text(13.5, .medium))
            .foregroundStyle(Ink.soft)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 16)
            .padding(.bottom, 8)
    }
}

private struct SectionHead: View {
    let title: String
    let count: Int
    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            Text(title)
                .font(Typo.display(27))
                .foregroundStyle(Ink.full)
            Spacer(minLength: 12)
            Text(count == 1 ? "1 item" : "\(count) items")
                .font(Typo.mono(12.5))
                .foregroundStyle(Ink.soft)
        }
        .padding(.top, 18)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct GroupBlock: View {
    let group: ReceiptGroup
    /// Show only this many lines until the reader asks for the rest. Nil shows them all.
    let preview: Int?
    @Binding var open: Set<String>

    var body: some View {
        let isOpen = open.contains(group.id)
        let shown = (preview == nil || isOpen) ? group.lines : Array(group.lines.prefix(preview!))
        let hidden = group.lines.count - shown.count
        VStack(alignment: .leading, spacing: 0) {
            Text(group.title)
                .font(Typo.text(15.5, .semibold))
                .foregroundStyle(Ink.full)
                .accessibilityAddTraits(.isHeader)
            if let blurb = group.blurb, !blurb.isEmpty {
                Text(blurb)
                    .font(Typo.text(12.5))
                    .foregroundStyle(Ink.soft)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(shown) { l in LineRow(line: l) }
            }
            .padding(.top, 11)
            if let preview, group.lines.count > preview {
                Button {
                    withAnimation(Motion.settle) {
                        if isOpen { open.remove(group.id) } else { open.insert(group.id) }
                    }
                } label: {
                    Text(isOpen ? "Show fewer" : "and \(hidden) more, \(Format.bytes(group.lines.dropFirst(preview).reduce(0) { $0 + $1.bytes }))")
                        .font(Typo.text(13, .semibold))
                        .underline()
                        .foregroundStyle(Ink.full)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 5)
                .accessibilityLabel(isOpen ? "Show fewer in \(group.title)" : "Show \(hidden) more in \(group.title)")
            }
        }
        .padding(.top, 18)
    }
}

private struct LineRow: View {
    let line: ReceiptLine
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            LeaderLine(name: line.name, figure: Format.bytes(line.bytes))
            if let note = line.note {
                Text(note)
                    .font(Typo.text(12))
                    .foregroundStyle(Ink.soft)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 70)
            }
        }
        .help(line.path)
        .accessibilityElement(children: .combine)
    }
}

/// A name, dots to the right edge, and the figure in a mono column.
private struct LeaderLine: View {
    let name: String
    let figure: String
    var strong = false

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 6) {
            Text(name)
                .font(Typo.text(13.5, strong ? .semibold : .regular))
                .foregroundStyle(Ink.full)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            DotLeader()
                .frame(minWidth: 18, maxWidth: .infinity)
                .frame(height: 3)
                .alignmentGuide(.lastTextBaseline) { d in d[.bottom] }
                .accessibilityHidden(true)
            Text(figure)
                .font(Typo.mono(13, strong ? .semibold : .regular))
                .foregroundStyle(Ink.full)
                .frame(minWidth: 62, alignment: .trailing)
        }
    }
}

private struct DotLeader: View {
    var body: some View {
        Canvas { ctx, size in
            // Laid from the right so every row's dots end the same distance from its figure.
            let step: CGFloat = 4.5, d: CGFloat = 1.5
            var x = size.width - d
            while x >= 0 {
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: size.height - d - 0.5, width: d, height: d)), with: .color(Ink.faint))
                x -= step
            }
        }
    }
}

private struct Total: View {
    let label: String
    let bytes: Int64
    var body: some View {
        VStack(spacing: 8) {
            Rule(double: true)
            HStack(alignment: .lastTextBaseline) {
                Text(label)
                    .font(Typo.text(15, .semibold))
                    .foregroundStyle(Ink.full)
                Spacer(minLength: 12)
                Text(Format.bytes(bytes))
                    .font(Typo.mono(15.5, .bold))
                    .foregroundStyle(Ink.full)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// A printed rule: dashes, or a double line above a total.
private struct Rule: View {
    var double = false
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: 0, y: 0.5)); p.addLine(to: CGPoint(x: size.width, y: 0.5))
            if double {
                var q = Path()
                q.move(to: CGPoint(x: 0, y: 3.5)); q.addLine(to: CGPoint(x: size.width, y: 3.5))
                ctx.stroke(p, with: .color(Ink.faint), lineWidth: 1)
                ctx.stroke(q, with: .color(Ink.faint), lineWidth: 1)
            } else {
                ctx.stroke(p, with: .color(Ink.faint), style: StrokeStyle(lineWidth: 1, dash: [4, 3.5]))
            }
        }
        .frame(height: double ? 4 : 1)
        .accessibilityHidden(true)
    }
}

/// A text link on paper: underlined ink, darker when the pointer is on it.
private struct PaperLink: View {
    let title: String
    let spoken: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typo.text(14.5, .semibold))
                .underline(true, color: hover ? Ink.full : Ink.faint)
                .foregroundStyle(hover ? Ink.full : Ink.full.opacity(0.82))
                .padding(.vertical, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(spoken)
    }
}

// MARK: - The stamp

/// A rubber stamp: its shadow drops toward the paper, it hits, and leaves uneven ink.
private struct RubberStamp: View {
    let freed: Int64
    let start: Date
    let hit: Double
    let still: Bool

    var body: some View {
        Group {
            if still {
                face(ink: 1, squash: 1, blur: 0, shadow: 0, shadowScale: 1)
            } else {
                TimelineView(.animation) { tl in
                    let dt = tl.date.timeIntervalSince(start) - hit
                    let s = Self.state(dt)
                    face(ink: s.ink, squash: s.squash, blur: s.blur, shadow: s.shadow, shadowScale: s.shadowScale)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stamped gone, \(Format.bytes(freed)) freed")
    }

    struct S { var ink = 0.0, squash = 1.0, blur = 0.0, shadow = 0.0, shadowScale = 1.0 }

    static func state(_ dt: Double) -> S {
        var s = S()
        if dt < -Paper.stampFall { return s }
        if dt < 0 {
            // Falling: gravity, so it speeds up as it comes.
            let a = (dt + Paper.stampFall) / Paper.stampFall
            let k = a * a
            s.shadow = 0.30 * k
            s.shadowScale = 1.55 - 0.55 * k
            s.blur = 0
            return s
        }
        s.ink = min(1, dt / 0.035)
        s.squash = 1 + 0.07 * exp(-dt * 16)
        s.blur = 1.4 * exp(-dt * 12)
        s.shadow = 0.30 * exp(-dt * 30)
        s.shadowScale = 1
        return s
    }

    private var plate: some View {
        Text("GONE")
            .font(Typo.display(56))
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .padding(.bottom, 10)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(lineWidth: 5))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(lineWidth: 1.6).padding(8))
    }

    @ViewBuilder
    private func face(ink: Double, squash: Double, blur: Double, shadow: Double, shadowScale: Double) -> some View {
        ZStack {
            // The stamp itself, coming down: only its shadow is seen.
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black)
                .frame(width: 170, height: 84)
                .blur(radius: 6 + 12 * (shadowScale - 1) / 0.55)
                .scaleEffect(shadowScale)
                .opacity(shadow)
                .offset(x: 10 * (shadowScale - 1), y: 14 * (shadowScale - 1))
            // A faint bleed where ink soaked into the fibres.
            plate
                .foregroundStyle(Palette.stamp.opacity(0.22))
                .blur(radius: 1.2)
                .mask(inkMask(seedShift: 37))
                .opacity(ink)
            // The ink: worn rubber and uneven pressure leave it patchy, heavier toward one corner.
            plate
                .foregroundStyle(Palette.stamp)
                .mask(inkMask(seedShift: 0))
                .mask(LinearGradient(colors: [.black, .black.opacity(0.62)], startPoint: .bottomLeading, endPoint: .topTrailing))
                .blur(radius: blur)
                .opacity(0.86 * ink)
        }
        .scaleEffect(squash)
        .rotationEffect(.degrees(-8))
        .blendMode(.multiply)
        .allowsHitTesting(false)
    }

    private func inkMask(seedShift: CGFloat) -> some View {
        Image(decorative: Textures.ink, scale: 2)
            .resizable(resizingMode: .tile)
            .offset(x: -seedShift, y: -seedShift * 0.6)
            .padding(-60)
    }
}

// MARK: - Textures, made once

enum Textures {
    /// Paper fibres: faint warm flecks and a few darker specks. Tiles seamlessly.
    static let grain: CGImage = make(size: 192, seed: 11) { rng, _, _ in
        var a = pow(rng.unit(), 3) * 0.075
        if rng.unit() > 0.9965 { a += 0.16 }
        return (0.42, 0.34, 0.22, a)
    }

    /// Ink coverage for the stamp: mostly solid, with worn patches and pinholes. Tiles seamlessly.
    static let ink: CGImage = {
        let n = 240
        var rng = Rng(seed: 5)
        // Two octaves of smooth noise: broad pressure patches and finer wear in the rubber.
        func octave(_ cell: Int) -> (Int, Int) -> Double {
            let g = n / cell
            var lattice = [Double](repeating: 0, count: g * g)
            for i in lattice.indices { lattice[i] = rng.unit() }
            func lat(_ x: Int, _ y: Int) -> Double { lattice[((y % g + g) % g) * g + ((x % g + g) % g)] }
            func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
            return { x, y in
                let fx = Double(x) / Double(cell), fy = Double(y) / Double(cell)
                let ix = Int(fx), iy = Int(fy)
                let tx = smooth(fx - Double(ix)), ty = smooth(fy - Double(iy))
                let a = lat(ix, iy) + (lat(ix + 1, iy) - lat(ix, iy)) * tx
                let b = lat(ix, iy + 1) + (lat(ix + 1, iy + 1) - lat(ix, iy + 1)) * tx
                return a + (b - a) * ty
            }
        }
        let broad = octave(40), fine = octave(6)
        return make(size: n, seed: 9) { rng, x, y in
            let v = broad(x, y) * 0.55 + fine(x, y) * 0.35 + rng.unit() * 0.10
            let t = max(0, min(1, (v - 0.22) / 0.26))
            var alpha = 0.18 + 0.82 * t * t * (3 - 2 * t)
            if rng.unit() > 0.988 { alpha *= 0.15 }
            return (1, 1, 1, alpha)
        }
    }()

    struct Rng {
        var state: UInt64
        init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
        mutating func unit() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Double(z >> 11) / Double(1 << 53)
        }
    }

    static func make(size n: Int, seed: UInt64, _ pixel: (inout Rng, Int, Int) -> (Double, Double, Double, Double)) -> CGImage {
        var rng = Rng(seed: seed)
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let (r, g, b, a) = pixel(&rng, x, y)
                let i = (y * n + x) * 4
                let ac = max(0, min(1, a))
                bytes[i] = UInt8(max(0, min(255, r * ac * 255)))
                bytes[i + 1] = UInt8(max(0, min(255, g * ac * 255)))
                bytes[i + 2] = UInt8(max(0, min(255, b * ac * 255)))
                bytes[i + 3] = UInt8(ac * 255)
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}
