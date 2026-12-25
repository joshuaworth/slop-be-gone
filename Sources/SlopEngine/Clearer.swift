import Foundation

public struct Receipt: Codable, Sendable {
    public struct Line: Codable, Sendable {
        public let path: String
        public let kind: SlopKind
        public let name: String
        public let bytes: Int64
        public let note: String
    }
    public let id: String
    public let trigger: String
    public let at: Date
    public let removed: [Line]
    public let kept: [Line]
    public let failed: [Line]
    public let freeBefore: Int64
    public let freeAfter: Int64
    public var freedBytes: Int64 { removed.reduce(0) { $0 + $1.bytes } }
}

/// Removes what the scan marked removable. Every item is judged again at the
/// moment of removal, because an agent may have started work in the minutes
/// since the scan.
public struct Clearer: Sendable {
    public var rules: SafetyRules
    public var probe: SystemProbe

    public init(rules: SafetyRules = SafetyRules(), probe: SystemProbe = LiveProbe()) {
        self.rules = rules; self.probe = probe
    }

    /// `onItem` fires after each removable item is handled, with whether it was removed.
    public func clear(_ findings: [Finding], trigger: String = "button",
                      progress: (@Sendable (String) -> Void)? = nil,
                      onItem: (@Sendable (Receipt.Line, Bool) -> Void)? = nil) -> Receipt {
        let freeBefore = probe.freeBytes()
        var ctx = probe.context()
        var removed: [Receipt.Line] = [], kept: [Receipt.Line] = [], failed: [Receipt.Line] = []

        for f in findings {
            func line(_ note: String) -> Receipt.Line {
                Receipt.Line(path: f.item.path, kind: f.item.kind, name: f.item.displayName, bytes: f.item.bytes, note: note)
            }
            guard f.verdict.isRemovable else { kept.append(line(f.verdict.reason ?? "Kept")); continue }
            var fresh = f.item
            // A long clear outlives its first look around, so look again as it goes.
            if Date().timeIntervalSince(ctx.now) > 2 { ctx = probe.context() }
            if fresh.kind == .simulator {
                guard let live = probe.simulators().first(where: { $0.udid == fresh.udid }) else {
                    kept.append(line("It is gone already.")); onItem?(line("It is gone already."), false); continue
                }
                fresh = live; fresh.bytes = f.item.bytes
            }
            let now = rules.judge(fresh, ctx)
            if case .kept(let why) = now { kept.append(line(why)); onItem?(line(why), false); continue }
            progress?("Clearing \(f.item.displayName)")
            if let error = remove(fresh) { failed.append(line(error)); onItem?(line(error), false) }
            else { removed.append(line(f.item.kind.label)); onItem?(line(f.item.kind.label), true) }
        }

        return Receipt(id: UUID().uuidString, trigger: trigger, at: Date(), removed: removed, kept: kept,
                       failed: failed, freeBefore: freeBefore, freeAfter: probe.freeBytes())
    }

    /// Returns an error message, or nil on success.
    func remove(_ item: SlopItem) -> String? {
        switch item.kind {
        case .simulator:
            guard let udid = item.udid else { return "No device id." }
            let r = Shell.run("/usr/bin/xcrun", ["simctl", "erase", udid])
            return r.status == 0 ? nil : "The simulator would not reset."
        case .worktree:
            // `git worktree remove` without --force refuses anything unclean,
            // a last line of defence behind the rules. The branch stays.
            guard let common = Git.output(item.path, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) else {
                return "Git could not find the main repo."
            }
            let main = (common as NSString).deletingLastPathComponent
            let r = Git.run(main, ["worktree", "remove", item.path])
            return r.status == 0 ? nil : "Git refused to remove the checkout."
        default:
            guard Tree.isRealFolder(item.path) else { return "It is gone, or it is only a link." }
            do { try FileManager.default.removeItem(atPath: item.path); return nil }
            catch { return "Could not remove it: \(error.localizedDescription)" }
        }
    }
}

public struct ReceiptStore: Sendable {
    public let dir: URL

    public init(dir: URL? = nil) {
        self.dir = dir ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Slop Be Gone/Receipts", isDirectory: true)
    }

    @discardableResult
    public func save(_ r: Receipt) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        let url = dir.appendingPathComponent("\(f.string(from: r.at).replacingOccurrences(of: ":", with: "-"))-\(r.id.prefix(8)).json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(r).write(to: url, options: .atomic)
        return url
    }

    public func all() -> [Receipt] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? dec.decode(Receipt.self, from: Data(contentsOf: $0)) }
            .sorted { $0.at > $1.at }
    }
}
