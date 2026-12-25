import Foundation

/// A folder or file that some program, of any kind, is using.
public struct Place: Sendable, Hashable {
    public var path: String
    public var program: String
    /// True when the program works in this folder, so the project around it is in use as well.
    /// False when it is only a file being run.
    public var isWorkingFolder: Bool

    public init(path: String, program: String, isWorkingFolder: Bool) {
        self.path = path; self.program = program; self.isWorkingFolder = isWorkingFolder
    }
}

/// Remembers which project each folder belongs to, for as long as one look lasts.
final class ProjectCache: @unchecked Sendable {
    private let lock = NSLock()
    private var known: [String: [String]] = [:]
    func roots(_ key: String, _ find: () -> [String]) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if let r = known[key] { return r }
        let r = find(); known[key] = r; return r
    }
}

/// What the rules need to know about the machine at the moment of judging.
public struct JudgeContext: Sendable {
    public var sessions: [AgentSession]
    public var places: [Place] = []
    let cache = ProjectCache()
    /// A build tool that is running right now, if any.
    public var buildTool: String?
    public var now: Date
    /// True when the list of running programs could not be read. Nothing may go then.
    public var isBlind: Bool

    public init(sessions: [AgentSession] = [], buildTool: String? = nil, now: Date = Date(), isBlind: Bool = false,
                places: [Place] = []) {
        self.places = places; self.sessions = sessions; self.buildTool = buildTool; self.now = now; self.isBlind = isBlind
    }
}

/// The fixed safety rules. Every item passes through `judge` before anything
/// can remove it, and again right before removal. When a rule cannot get an
/// answer, the item stays.
///
/// Most rules come from a real near miss on a developer's Mac: shipped dSYMs
/// inside build/, committed build folders, simulators holding test accounts,
/// and projects another agent was building in.
public struct SafetyRules: Sendable {
    public let home: String
    public var protectedPaths: [String]
    public var activeMinutes: Double = 60
    public var idleDependencyDays: Double = 60
    public var idleWorktreeDays: Double = 3
    public var idleSimulatorDays: Double = 30
    public var keepNewestSymbols = 3

    public init(home: String = NSHomeDirectory(), extraProtected: [String] = []) {
        self.home = home
        self.protectedPaths = (SafetyRules.defaultProtected(home: home) + extraProtected).map(SafetyRules.normalize)
    }

    public static func defaultProtected(home: String) -> [String] {
        [
            "Library/Developer/Xcode/Archives",       // dSYMs for shipped builds
            "Library/Android/sdk/system-images",      // 10 GB re-download per emulator
            "Library/Mobile Documents",               // iCloud Drive
            "Library/Keychains",
            "Pictures", "Music", "Movies",
            ".ssh", ".gnupg", ".appstoreconnect", ".private_keys",
            ".aws", ".kube", ".docker", ".config", ".local",
            "Library/Application Support", "Library/Mail", "Library/Messages",
            ".vscode", ".vscode-insiders", ".vscode-oss", ".windsurf",   // editor extensions live there
            ".codex", ".claude", ".cursor", ".gemini", // agent chat history and settings
        ].map { (home as NSString).appendingPathComponent($0) }
    }

    // MARK: Judging

    public func judge(_ item: SlopItem, _ ctx: JudgeContext) -> Verdict {
        if ctx.isBlind { return .kept("Could not see what is running, so nothing goes.") }
        if item.kind == .simulator { return judgeSimulator(item, ctx) }

        guard Tree.isRealFolder(item.path) else { return .kept("It is gone, or it is only a link.") }
        if let project = item.project, !Self.normalize(item.path).hasPrefix(Self.normalize(project) + "/") {
            return .kept("It leads outside its project.")
        }
        if isProtected(item.path) { return .kept("Protected location. Never touched.") }
        if let s = claimingSession(item.path, ctx) {
            if LiveProbe.buildProcessNames.contains(s.agent) { return .kept("\(s.agent) is building this project right now.") }
            return .kept("\(prettyAgent(s.agent)) is working in this project right now.")
        }

        if let who = programUsing(item.path, ctx) { return .kept("\(who) is running from here or set to run from here.") }

        let verdict: Verdict
        switch item.kind {
        case .toolCache, .xcodeDerivedData:
            if let tool = ctx.buildTool { return .kept("\(prettyTool(tool)) is running. Waiting until it finishes.") }
            verdict = .removable
        case .worktree: verdict = judgeWorktree(item, ctx)
        case .oldSymbols: verdict = SymbolHistory.judge(item.path, keepNewest: keepNewestSymbols)
        default: verdict = judgeProjectFolder(item, ctx)
        }
        guard verdict.isRemovable else { return verdict }

        // Last, because it reads everything inside.
        let why = Contents.reasonToKeep(item.path, kind: item.kind, changedSince: ctx.now.addingTimeInterval(-activeMinutes * 60),
                                        recent: "Changed in the last hour, so something may still be using it.")
        return why.map { .kept($0) } ?? .removable
    }

    func judgeProjectFolder(_ item: SlopItem, _ ctx: JudgeContext) -> Verdict {
        let parent = (item.path as NSString).deletingLastPathComponent
        guard Manifest.proves(item.kind, name: (item.path as NSString).lastPathComponent, in: parent) else {
            return .kept("Nothing beside it shows how to rebuild it.")
        }
        var repo = Git.repo(at: parent)
        // A repo that ignores everything here, as some dotfiles repos do, says nothing about this folder.
        if repo == .readable, Git.ignores((parent as NSString).appendingPathComponent("slop-be-gone-probe.txt")) { repo = .none }
        switch repo {
        case .unreadable:
            return .kept("Git could not read this project.")
        case .none:
            // Tools own names like node_modules and target. People make folders called build and dist too.
            if ["build", "dist"].contains((item.path as NSString).lastPathComponent) {
                return .kept("No git here to show it is not your own work.")
            }
        case .readable:
            guard let tracked = Git.tracks(item.path) else { return .kept("Git could not read this project.") }
            if tracked { return .kept("Committed to git, so it is part of the project.") }
            if !Git.ignores(item.path) { return .kept("Git does not mark it as disposable.") }
        }
        // Not every agent can be seen by name, but every agent changes files.
        let project = projectRoot(parent)
        switch Tree.sourceChanged(in: project, since: ctx.now.addingTimeInterval(-activeMinutes * 60)) {
        case nil: return .kept("Could not tell when this project was last used.")
        case true?: return .kept("This project changed in the last hour, so something may still be using it.")
        case false?: break
        }
        if item.kind == .dependencies {
            let cutoff = ctx.now.addingTimeInterval(-idleDependencyDays * 86400)
            let committed = repo == .readable ? Git.lastCommitDate(parent) ?? .distantPast : .distantPast
            if committed > cutoff || Tree.sourceChanged(in: project, since: cutoff) != false {
                return .kept("Project used in the last \(Int(idleDependencyDays)) days. You would have to reinstall.")
            }
        }
        return .removable
    }

    /// The whole repo when there is one, so work in a sibling package counts too. Never home or above.
    func projectRoot(_ parent: String) -> String {
        guard let top = Git.toplevel(parent).map(Self.normalize) else { return parent }
        let h = Self.normalize(home), p = Self.normalize(parent)
        if top == h || h.hasPrefix(top + "/") || top == "/" { return parent }
        return p == top || p.hasPrefix(top + "/") ? top : parent
    }

    func judgeWorktree(_ item: SlopItem, _ ctx: JudgeContext) -> Verdict {
        // A repo can name programs for git to run on its files. Asking about changes would start them.
        guard Git.runsNoFilters(item.path) else { return .kept("This repo runs its own programs through git, so it was left alone.") }
        guard let gitDir = Git.output(item.path, ["rev-parse", "--absolute-git-dir"]),
              let top = Git.toplevel(item.path), Self.normalize(top) == Self.normalize(item.path),
              let files = Git.nulList(item.path, ["ls-files", "-v", "-s", "-z"]) else {
            return .kept("Git could not read this checkout.")
        }
        // Before asking about changes: git would step into those repos and obey their settings.
        if files.contains(where: { $0.dropFirst(2).hasPrefix("160000") }) { return .kept("Has other repos inside it.") }
        guard
              // Naming the mode matters: a repo can be set to keep quiet about new files.
              let status = Git.nulList(item.path, ["status", "--porcelain", "-z", "--ignored", "--untracked-files=normal",
                                                      "--ignore-submodules=all"]) else {
            return .kept("Git could not read this checkout.")
        }
        for state in ["rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG"]
        where FileManager.default.fileExists(atPath: (gitDir as NSString).appendingPathComponent(state)) {
            return .kept("Is in the middle of a merge or rebase.")
        }
        if status.contains(where: { !$0.hasPrefix("!! ") }) { return .kept("Has changes that are not committed.") }
        // Each entry reads "H 100644 <hash> 0<tab>path". S and lowercase letters mean git was told
        // not to look at that file, so an edit in it would not show up above.
        for f in files {
            guard let tab = f.firstIndex(of: "\t"), let flag = f.first else { return .kept("Git could not read this checkout.") }
            let path = (item.path as NSString).appendingPathComponent(String(f[f.index(after: tab)...]))
            if flag == "S" || flag.isLowercase, FileManager.default.fileExists(atPath: path) {
                return .kept("Git was told to ignore edits in some of its files.")
            }
        }
        // Removing a worktree deletes the files git ignores too. Those are
        // often local settings or keys (.env, config files), which no build
        // can bring back. Only known build output may go with the folder.
        for entry in status {
            let rel = String(entry.dropFirst(3))
            let trimmed = rel.hasSuffix("/") ? String(rel.dropLast()) : rel
            let name = (trimmed as NSString).lastPathComponent
            guard Self.regenerableIgnored(name) else { return .kept("Holds files git ignores that a build cannot remake (\(name)).") }
            if let why = Contents.reasonToKeep((item.path as NSString).appendingPathComponent(trimmed), kind: Self.kindOfIgnored(name),
                                               changedSince: .distantFuture, recent: "") { return .kept(why) }
        }
        // Commits that sit on no branch would be lost with the folder, even ones it only remembers visiting.
        guard Git.everyCommitIsOnABranch(item.path, gitDir: gitDir) else { return .kept("Has commits that are on no branch.") }

        let cutoff = ctx.now.addingTimeInterval(-idleWorktreeDays * 86400)
        let used = "Used in the last \(Int(idleWorktreeDays)) days."
        if let commit = Git.lastCommitDate(item.path), commit > cutoff { return .kept(used) }
        if let reflog = mtime((gitDir as NSString).appendingPathComponent("logs/HEAD")), reflog > cutoff { return .kept(used) }
        if let why = Contents.reasonToKeep(item.path, kind: .worktree, changedSince: cutoff, recent: used) { return .kept(why) }
        return .removable
    }

    static let regenerableNames: Set<String> = ["node_modules", "build", "dist", ".next", "target", ".build", "DerivedData",
                                                 ".gradle", "Pods", ".DS_Store", ".turbo", ".cache", ".parcel-cache",
                                                 "coverage", "xcuserdata", ".swiftpm", "__pycache__", ".pytest_cache",
                                                 ".venv", "venv", ".expo"]

    static func kindOfIgnored(_ name: String) -> SlopKind {
        switch name {
        case "node_modules", "Pods", ".venv", "venv": return .dependencies
        case "target": return .rustBuild
        case ".build", ".swiftpm": return .swiftBuild
        default: return .buildOutput
        }
    }

    static func regenerableIgnored(_ name: String) -> Bool {
        regenerableNames.contains(name) || name.hasSuffix(".log") || name.hasSuffix(".pyc") || name.hasSuffix(".tsbuildinfo")
    }

    func judgeSimulator(_ item: SlopItem, _ ctx: JudgeContext) -> Verdict {
        if item.simState != .shutdown { return .kept("Running right now.") }
        if item.simIsStock != true { return .kept("Named on purpose, so it may hold a test account.") }
        // People test in default simulators too, and their logins live there.
        guard let last = item.simLastBooted else { return .kept("No record of when it was last used.") }
        if ctx.now.timeIntervalSince(last) < idleSimulatorDays * 86400 { return .kept("Used in the last \(Int(idleSimulatorDays)) days.") }
        if let tool = ctx.buildTool { return .kept("\(prettyTool(tool)) is running. Waiting until it finishes.") }
        return .removable
    }

    // MARK: Helpers

    /// True when removing `path` would take a protected location with it:
    /// the path is protected, sits inside one, or contains one.
    public func isProtected(_ path: String) -> Bool {
        let p = Self.normalize(path)
        return isInsideProtected(p) || protectedPaths.contains { $0.hasPrefix(p + "/") }
    }

    /// True when the path is a protected location or sits inside one. The
    /// walker uses this; it must still enter home, which contains them all.
    public func isInsideProtected(_ path: String) -> Bool {
        let p = Self.normalize(path)
        return protectedPaths.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    /// The session whose project overlaps this path. A session sitting in the
    /// home folder or above claims nothing, or every agent would freeze the whole disk.
    func claimingSession(_ path: String, _ ctx: JudgeContext) -> AgentSession? {
        let p = Self.normalize(path)
        for s in ctx.sessions {
            for root in ctx.cache.roots("agent " + s.cwd, { Self.claimRoots(for: s.cwd, home: home) }) {
                if p == root || p.hasPrefix(root + "/") || root.hasPrefix(p + "/") { return s }
            }
        }
        return nil
    }

    /// Any program at all: a server, a background helper, a terminal somebody left open.
    func programUsing(_ path: String, _ ctx: JudgeContext) -> String? {
        let p = Self.normalize(path)
        for place in ctx.places {
            let here = ctx.cache.roots("place " + place.path) { [Self.normalize(place.path)] }[0]
            if here == p || here.hasPrefix(p + "/") { return place.program }
            guard place.isWorkingFolder else { continue }
            // A folder that only holds projects, such as ~/code, says nothing about any one of them.
            let projects = ctx.cache.roots("project " + place.path) {
                projectsAround(here)
            }
            if projects.contains(where: { p.hasPrefix($0 + "/") || p == $0 }) { return place.program }
        }
        return nil
    }

    /// The repo around a folder, and every project around it, since packages share a workspace. Never home or above.
    func projectsAround(_ folder: String) -> [String] {
        let h = Self.normalize(home)
        var found: [String] = [], cur = folder
        while cur != "/", cur != h, !h.hasPrefix(cur + "/") {
            let isRepo = FileManager.default.fileExists(atPath: (cur as NSString).appendingPathComponent(".git"))
            if isRepo || Manifest.isProject(cur) { found.append(cur) }
            if isRepo { break }
            cur = (cur as NSString).deletingLastPathComponent
        }
        return found
    }

    /// The folder it sits in, and the whole repo around it.
    static func claimRoots(for cwd: String, home: String) -> [String] {
        let h = normalize(home)
        func tooWide(_ p: String) -> Bool { p == h || p == "/" || h.hasPrefix(p + "/") }
        let c = normalize(cwd)
        if tooWide(c) { return [] }
        let top = Git.toplevel(c).map(normalize)
        return [c] + (top.map { tooWide($0) || $0 == c ? [] : [$0] } ?? [])
    }

    func mtime(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    static func normalize(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    func prettyTool(_ name: String) -> String { name.hasSuffix("BuildService") ? "Xcode" : name }

    func prettyAgent(_ name: String) -> String {
        switch name.lowercased() {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "cursor": return "Cursor"
        case "windsurf": return "Windsurf"
        case "gemini": return "Gemini CLI"
        case "aider": return "Aider"
        case "opencode": return "opencode"
        case "cursor-agent": return "Cursor"
        case "copilot": return "Copilot CLI"
        case "goose": return "Goose"
        case "qwen": return "Qwen Code"
        default: return name
        }
    }
}

/// The file that proves a folder can be rebuilt. No proof, no removal.
enum Manifest {
    static let projectFiles = ["package.json", "Cargo.toml", "Package.swift", "Podfile", "build.gradle",
                               "build.gradle.kts", "settings.gradle", "settings.gradle.kts", "CMakeLists.txt",
                               "pyproject.toml", "setup.py", "pubspec.yaml", "pom.xml", "project.godot",
                               "Makefile", "go.mod", "angular.json", "vite.config.ts", "vite.config.js"]
    static let projectExtensions = ["xcodeproj", "xcworkspace", "csproj", "sln"]

    static func isProject(_ dir: String) -> Bool { proves(.buildOutput, name: "", in: dir) }

    static func proves(_ kind: SlopKind, name: String, in dir: String) -> Bool {
        let fm = FileManager.default
        func has(_ f: String) -> Bool { fm.fileExists(atPath: (dir as NSString).appendingPathComponent(f)) }
        switch kind {
        case .dependencies: return has("package.json")
        case .rustBuild: return has("Cargo.toml") || has("pom.xml")
        case .swiftBuild: return has("Package.swift")
        case .unityLibrary: return has("ProjectSettings/ProjectVersion.txt") && has("Assets")
        default:
            if projectFiles.contains(where: has) { return true }
            if has("ProjectSettings/ProjectVersion.txt") { return true }
            let entries = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
            return entries.contains { projectExtensions.contains(($0 as NSString).pathExtension) }
        }
    }
}

/// Ship scripts often save each build's crash symbols in a numbered folder
/// and never clean up. Every set decodes
/// crashes from exactly one build, so the newest few always stay. An older
/// set may go only when the project is set to send its symbols with each
/// upload: its export settings say `uploadSymbols` is true.
public enum SymbolHistory {
    static let skipDirs: Set<String> = ["intermediates", "Intermediates.noindex", "node_modules"]

    /// Numbered build folders inside a dSYMs folder, newest first.
    static func builds(in dsyms: String) -> [Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dsyms)) ?? []
        return names.compactMap { Int($0) }.sorted(by: >)
    }

    /// Every numbered build folder under a dSYMs folder in `buildDir`, at most 3 levels down.
    static func candidates(in buildDir: String) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        var frontier = [(buildDir, 0)]
        while let (dir, depth) = frontier.popLast() {
            guard depth <= 3, let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for n in names {
                let full = (dir as NSString).appendingPathComponent(n)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue, Tree.isRealFolder(full), !n.hasSuffix(".xcarchive"),
                      !n.hasSuffix(".dSYM"), !skipDirs.contains(n) else { continue }
                if n == "dSYMs" {
                    let nums = builds(in: full)
                    if nums.count > 1 { out += nums.map { (full as NSString).appendingPathComponent(String($0)) } }
                } else {
                    frontier.append((full, depth + 1))
                }
            }
        }
        return out
    }

    static func judge(_ path: String, keepNewest: Int) -> Verdict {
        let dsyms = (path as NSString).deletingLastPathComponent
        guard let mine = Int((path as NSString).lastPathComponent) else { return .kept("Not a numbered build folder.") }
        let all = builds(in: dsyms)
        if let rank = all.firstIndex(of: mine), rank < keepNewest {
            return .kept("One of the \(keepNewest) newest builds. Kept to read their crash reports.")
        }
        // Only symbol bundles may be inside. Anything else (an .ipa, notes) means it is not just symbols.
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(atPath: path)) ?? []
        if entries.isEmpty || entries.contains(where: { !$0.hasSuffix(".dSYM") && $0 != ".DS_Store" }) {
            return .kept("Holds more than crash symbols.")
        }
        let repo = Git.repo(at: dsyms)
        if repo == .unreadable { return .kept("Git could not read this project.") }
        if repo == .readable, Git.tracks(path) != false { return .kept("Committed to git, so it is part of the project.") }
        guard uploadProof(near: dsyms) else {
            return .kept("Nothing shows these symbols were uploaded. Turn on uploadSymbols when exporting.")
        }
        return .removable
    }

    /// Looks for ExportOptions*.plist with uploadSymbols = true in the
    /// project: from the dSYMs folder up to the repo root (or 5 levels),
    /// checking each folder and its scripts/ and platform subfolders.
    static func uploadProof(near dir: String) -> Bool {
        let fm = FileManager.default
        let stop = Git.toplevel(dir)
        var cur = dir
        for _ in 0..<6 {
            var places = [cur]
            for sub in (try? fm.contentsOfDirectory(atPath: cur)) ?? [] {
                let full = (cur as NSString).appendingPathComponent(sub)
                var d: ObjCBool = false
                if fm.fileExists(atPath: full, isDirectory: &d), d.boolValue, !sub.hasPrefix("."),
                   !skipDirs.contains(sub), sub != "build" { places.append(full) }
            }
            for place in places {
                for f in (try? fm.contentsOfDirectory(atPath: place)) ?? [] where f.hasPrefix("ExportOptions") && f.hasSuffix(".plist") {
                    let url = URL(fileURLWithPath: (place as NSString).appendingPathComponent(f))
                    if let data = try? Data(contentsOf: url),
                       let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                       plist["uploadSymbols"] as? Bool == true { return true }
                }
            }
            if let stop, SafetyRules.normalize(cur) == SafetyRules.normalize(stop) { break }
            let up = (cur as NSString).deletingLastPathComponent
            if up == cur { break }
            cur = up
        }
        return false
    }
}
