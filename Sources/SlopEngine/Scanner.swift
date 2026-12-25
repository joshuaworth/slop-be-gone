import Foundation

/// Finds candidate leftovers, sizes them, and runs every one through the rules.
public struct Scanner: Sendable {
    public var roots: [String]
    public var rules: SafetyRules
    public var probe: SystemProbe
    public var includeGlobal: Bool
    public var maxDepth = 12

    public init(roots: [String]? = nil, rules: SafetyRules = SafetyRules(), probe: SystemProbe = LiveProbe(),
                includeGlobal: Bool = true) {
        self.rules = rules
        self.probe = probe
        self.includeGlobal = includeGlobal
        self.roots = roots ?? Scanner.defaultRoots(home: rules.home)
    }

    /// Every visible folder in home except the ones that hold media, apps or system data.
    public static func defaultRoots(home: String) -> [String] {
        let skip: Set<String> = ["Library", "Pictures", "Music", "Movies", "Applications", "Public", "Sites"]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        return names.filter { !$0.hasPrefix(".") && !skip.contains($0) }
            .map { (home as NSString).appendingPathComponent($0) }
            .filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0, isDirectory: &d) && d.boolValue }
            .sorted()
    }

    public func globalCandidates() -> [SlopItem] {
        let h = rules.home as NSString
        let caches = [".npm/_cacache", ".gradle/caches", "Library/Caches/pip", "Library/Caches/CocoaPods",
                      "Library/Caches/org.swift.swiftpm", "Library/Caches/pnpm", "Library/Caches/Homebrew",
                      "Library/Caches/typescript", "Library/Caches/Yarn", "Library/Caches/go-build",
                      "Library/Caches/ms-playwright-go", "Library/pnpm/store"]
        var items = caches.map { h.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { SlopItem(path: $0, kind: .toolCache) }
        let dd = h.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dd)) ?? [] where !name.hasPrefix(".") && name != "ModuleCache.noindex" {
            items.append(SlopItem(path: (dd as NSString).appendingPathComponent(name), kind: .xcodeDerivedData))
        }
        return items
    }

    /// Walk the roots for project build folders and stray worktrees.
    public func projectCandidates() -> [SlopItem] {
        var items: [SlopItem] = []
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        for root in roots where !rules.isInsideProtected(root) {
            guard let walker = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys,
                                             options: [.skipsPackageDescendants], errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in walker {
                let v = try? url.resourceValues(forKeys: Set(keys))
                if v?.isSymbolicLink == true { walker.skipDescendants(); continue }
                let name = url.lastPathComponent
                if name == ".git" {
                    // A .git *file* marks a worktree (gitdir: .../worktrees/x) or a submodule.
                    if v?.isDirectory == false, let s = try? String(contentsOf: url, encoding: .utf8), s.contains("/worktrees/") {
                        items.append(SlopItem(path: url.deletingLastPathComponent().path, kind: .worktree))
                    }
                    walker.skipDescendants(); continue
                }
                guard v?.isDirectory == true else { continue }
                if walker.level > maxDepth || rules.isInsideProtected(url.path) { walker.skipDescendants(); continue }
                if name == ".Trash" { walker.skipDescendants(); continue }
                if let kind = Scanner.kind(forFolder: name, parent: url.deletingLastPathComponent().path) {
                    let parent = url.deletingLastPathComponent().path
                    items.append(SlopItem(path: url.path, kind: kind, project: parent))
                    if kind == .buildOutput {
                        // The folder itself is kept when it holds shipped builds,
                        // but older per-build crash symbols inside it can still go.
                        items += SymbolHistory.candidates(in: url.path).map { SlopItem(path: $0, kind: .oldSymbols, project: parent) }
                    }
                    walker.skipDescendants()
                }
            }
        }
        return items
    }

    /// Which folder names are candidates. `target` and `Library` are common
    /// words, so they only count when the build file that makes them sits beside them.
    static func kind(forFolder name: String, parent: String) -> SlopKind? {
        switch name {
        case "node_modules": return .dependencies
        case "build", "dist", ".next", "DerivedData", ".gradle": return .buildOutput
        case ".build": return Manifest.proves(.swiftBuild, name: name, in: parent) ? .swiftBuild : nil
        case "target": return Manifest.proves(.rustBuild, name: name, in: parent) ? .rustBuild : nil
        case "Library": return Manifest.proves(.unityLibrary, name: name, in: parent) ? .unityLibrary : nil
        default: return nil
        }
    }

    public func currentContext() -> JudgeContext {
        probe.context()
    }

    public func scan(progress: (@Sendable (String) -> Void)? = nil) -> ScanReport {
        let started = Date()
        progress?("Looking for agent sessions")
        let ctx = currentContext()
        progress?("Walking your project folders")
        var items = projectCandidates()
        if includeGlobal {
            items += globalCandidates()
            progress?("Checking simulators")
            items += probe.simulators()
        }
        progress?("Checking \(items.count) items against the safety rules")
        let rules = self.rules, probe = self.probe
        let findings = ConcurrentMap.map(items) { item -> Finding in
            var item = item
            item.bytes = probe.diskUsage(item.path)
            return Finding(item: item, verdict: rules.judge(item, ctx))
        }
        return ScanReport(startedAt: started, finishedAt: Date(), findings: Scanner.dedupe(findings))
    }

    /// A removable worktree takes everything inside it along, so its children
    /// would be counted twice. Drop them.
    static func dedupe(_ findings: [Finding]) -> [Finding] {
        let goingWhole = findings.filter { $0.item.kind == .worktree && $0.verdict.isRemovable }.map { $0.item.path + "/" }
        return findings
            .filter { f in !goingWhole.contains { f.item.path.hasPrefix($0) } }
            .filter { $0.item.bytes > 0 || $0.item.kind == .worktree }
            .sorted { $0.item.bytes > $1.item.bytes }
    }
}

enum ConcurrentMap {
    static func map<T, U>(_ input: [T], _ transform: (T) -> U) -> [U] {
        var out = [U?](repeating: nil, count: input.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: input.count) { i in
            let r = transform(input[i])
            lock.lock(); out[i] = r; lock.unlock()
        }
        return out.map { $0! }
    }
}
