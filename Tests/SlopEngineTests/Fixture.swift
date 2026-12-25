import Foundation
@testable import SlopEngine

/// A throwaway fake home folder with real git repos in it. Removed on deinit.
final class Fixture {
    let home: String
    let fm = FileManager.default

    init() {
        let base = fm.temporaryDirectory.appendingPathComponent("slopbegone-test-\(UUID().uuidString.prefix(8))")
        home = SafetyRules.normalize(base.appendingPathComponent("home").path)
        try! fm.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    deinit { try? fm.removeItem(atPath: (home as NSString).deletingLastPathComponent) }

    func path(_ rel: String) -> String { (home as NSString).appendingPathComponent(rel) }

    @discardableResult
    func dir(_ rel: String) -> String {
        let p = path(rel); try! fm.createDirectory(atPath: p, withIntermediateDirectories: true); return p
    }

    @discardableResult
    func file(_ rel: String, _ body: String = "x") -> String {
        let p = path(rel)
        try! fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! body.write(toFile: p, atomically: true, encoding: .utf8)
        return p
    }

    /// Backdate a path (and everything under it) so the "changed in the last hour" rule does not fire.
    func age(_ rel: String, days: Double = 100) {
        let p = path(rel)
        let when = Date().addingTimeInterval(-days * 86400)
        var all = [p]
        if let e = fm.enumerator(atPath: p) { for case let sub as String in e { all.append((p as NSString).appendingPathComponent(sub)) } }
        for x in all.reversed() { try? fm.setAttributes([.modificationDate: when], ofItemAtPath: x) }
    }

    @discardableResult
    func git(_ rel: String, _ args: [String], daysAgo: Double? = nil) -> Int32 {
        var env = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"]
        if let d = daysAgo {
            let stamp = "\(Int(Date().addingTimeInterval(-d * 86400).timeIntervalSince1970)) +0000"
            env["GIT_AUTHOR_DATE"] = stamp; env["GIT_COMMITTER_DATE"] = stamp
        }
        return Shell.run("/usr/bin/git", ["-C", path(rel), "-c", "user.name=t", "-c", "user.email=t@t",
                                          "-c", "init.defaultBranch=main"] + args, env: env).status
    }

    /// A repo with one commit `daysAgo` days old.
    func repo(_ rel: String, ignore: String = "", files: [String: String] = [:], daysAgo: Double = 100) {
        dir(rel)
        git(rel, ["init", "-q"])
        if !ignore.isEmpty { file("\(rel)/.gitignore", ignore) }
        for (f, b) in files { file("\(rel)/\(f)", b) }
        git(rel, ["add", "-A"])
        git(rel, ["commit", "-qm", "init", "--allow-empty"], daysAgo: daysAgo)
    }

    var rules: SafetyRules { SafetyRules(home: home) }
}

struct FakeProbe: SystemProbe {
    var sessions: [AgentSession] = []
    var buildTool: String? = nil
    var sims: [SlopItem] = []
    func agentSessions() -> [AgentSession] { sessions }
    func runningBuildTool() -> String? { buildTool }
    func simulators() -> [SlopItem] { sims }
    func freeBytes() -> Int64 { 0 }
    func diskUsage(_ path: String) -> Int64 { LiveProbe().diskUsage(path) }
}
