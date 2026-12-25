import Foundation
import Observation
import SlopEngine

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable { case idle, scanning, ready, clearing, done }

    var phase: Phase = .idle
    var status = ""
    var report: ScanReport?
    var receipt: Receipt?
    /// Bytes removed so far during a clear, for the count.
    var clearedBytes: Int64 = 0
    var currentItem = ""
    /// Bumps every time the slop on screen should be reloaded.
    var generation = 0
    /// The receipt paper is showing.
    var showLedger = false
    /// Bytes this clear set out to remove, fixed when the clear starts.
    var clearTotal: Int64 = 0
    /// How far the clear has really got, 0...1. The squeegee follows this.
    var clearFraction: Double { clearTotal > 0 ? min(1, Double(clearedBytes) / Double(clearTotal)) : 0 }
    let options: LaunchOptions

    init(options: LaunchOptions = .init()) { self.options = options }

    var slopBytes: Int64 { report?.removableBytes ?? 0 }
    var keptBytes: Int64 { report?.keptBytes ?? 0 }
    /// What can go, biggest first. The goo is drawn from this.
    var gooItems: [GooItem] {
        (report?.removable ?? []).sorted { $0.item.bytes > $1.item.bytes }
            .map { GooItem(name: $0.item.displayName, bytes: $0.item.bytes, kind: $0.item.kind) }
    }

    func scan() {
        guard phase != .scanning, phase != .clearing else { return }
        phase = .scanning
        status = "Looking for agent sessions"
        if let demo = options.demo { demoScan(demo); return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let report = Scanner().scan { msg in
                Task { @MainActor in self?.status = msg }
            }
            await MainActor.run {
                guard let self else { return }
                self.report = report
                self.phase = .ready
                self.generation += 1
            }
        }
    }

    func clear() {
        guard phase == .ready, let report, !report.removable.isEmpty else { return }
        phase = .clearing
        clearedBytes = 0
        clearTotal = report.removableBytes
        receipt = nil
        // Demo mode never touches the disk.
        if options.demo != nil { demoClear(report); return }
        let findings = report.findings
        Task.detached(priority: .userInitiated) { [weak self] in
            let receipt = Clearer().clear(findings, trigger: "button", progress: { msg in
                Task { @MainActor in self?.currentItem = msg }
            }, onItem: { line, removed in
                guard removed else { return }
                Task { @MainActor in self?.clearedBytes += line.bytes }
            })
            try? ReceiptStore().save(receipt)
            await MainActor.run {
                guard let self else { return }
                self.receipt = receipt
                self.clearedBytes = receipt.freedBytes
                self.currentItem = ""
                self.phase = .done
            }
        }
    }

    /// After a clear, look again so the window shows the Mac as it is now.
    func scanAgain() {
        receipt = nil
        showLedger = false
        phase = .idle
        scan()
    }
}

/// Everything Swamper says. Plain words, no dashes.
enum Swamper {
    static func receiptLine(_ r: Receipt) -> String {
        guard !r.removed.isEmpty else {
            return r.kept.isEmpty ? "Nothing to mop. The floor was already clean."
                                  : "Everything turned out to be in use when I got there, so I left it all alone."
        }
        var counts: [SlopKind: (n: Int, bytes: Int64)] = [:]
        for l in r.removed { counts[l.kind, default: (0, 0)].n += 1; counts[l.kind]!.bytes += l.bytes }
        // Biggest first, with a fixed order for ties so the sentence never changes between frames.
        let parts = counts.sorted { ($0.value.bytes, $0.key.rawValue) > ($1.value.bytes, $1.key.rawValue) }
            .prefix(3).map { kind, c in phrase(kind, c.n) }
        var s = "Mopped up \(Format.bytes(r.freedBytes)): \(list(counts.count > 3 ? parts + ["more"] : parts))."
        if !r.failed.isEmpty { s += " \(r.failed.count) would not budge, so I left them." }
        s += " Nothing on the kept list was touched."
        return s
    }

    static func phrase(_ kind: SlopKind, _ n: Int) -> String {
        let one: String, many: String
        switch kind {
        case .buildOutput: (one, many) = ("a build folder", "build folders")
        case .dependencies: (one, many) = ("an old package install", "old package installs")
        case .rustBuild: (one, many) = ("a compiled build", "compiled builds")
        case .swiftBuild: (one, many) = ("a Swift build", "Swift builds")
        case .unityLibrary: (one, many) = ("a Unity cache", "Unity caches")
        case .xcodeDerivedData: (one, many) = ("an Xcode build cache", "Xcode build caches")
        case .toolCache: (one, many) = ("a download cache", "download caches")
        case .simulator: (one, many) = ("a stock simulator", "stock simulators")
        case .worktree: (one, many) = ("an abandoned checkout", "abandoned checkouts")
        case .oldSymbols: (one, many) = ("an old set of crash symbols", "old sets of crash symbols")
        }
        return n == 1 ? one : "\(n) \(many)"
    }

    static func list(_ parts: [String]) -> String {
        switch parts.count {
        case 0: return ""
        case 1: return parts[0]
        case 2: return "\(parts[0]) and \(parts[1])"
        default: return parts.dropLast().joined(separator: ", ") + ", and " + parts.last!
        }
    }

    /// Kept reasons fold into a few families for the glass jars.
    static func family(of reason: String) -> String {
        let r = reason.lowercased()
        if r.contains("shipped") || r.contains("crash") || r.contains("apple has") || r.contains("newest builds") { return "Shipped builds" }
        if r.contains("working") || r.contains("running") || r.contains("building") || r.contains("last hour") || r.contains("in the middle") || r.contains("waiting") { return "In use right now" }
        if r.contains("test account") { return "Test devices" }
        if r.contains("not committed") || r.contains("no branch") || r.contains("ignores") { return "Unsaved work" }
        if r.contains("committed") { return "Part of a project" }
        if r.contains("days") { return "Recently used" }
        return "Not provably rebuildable"
    }
}
