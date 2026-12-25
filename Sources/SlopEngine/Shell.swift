import Foundation

/// Runs a command and captures stdout. Never throws; a launch failure reads as status -1.
enum Shell {
    struct Result { let status: Int32; let out: String }

    static func run(_ exe: String, _ args: [String], cwd: String? = nil,
                    env: [String: String] = [:]) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        // Settings left in the environment, such as GIT_DIR inside a git hook, would point git at another repo.
        // The language is fixed so file names in any script come back whole.
        p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            .merging(["LC_ALL": "en_US.UTF-8"]) { _, new in new }.merging(env) { _, new in new }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return Result(status: -1, out: "") }
        // Drain before waiting so a large output can never fill the pipe and deadlock.
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, out: String(decoding: data, as: UTF8.self))
    }
}

/// Git, read-only except for `worktree remove`. GIT_OPTIONAL_LOCKS=0 stops
/// `status` from rewriting the index, which would change the very
/// timestamps the idle checks read.
public enum Git {
    static let exe = "/usr/bin/git"
    static let env = ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0",
                      "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none"]   // never go online for missing files

    static func run(_ dir: String, _ args: [String]) -> Shell.Result {
        // A repo's own config can name programs for git to run. Reading a repo must never start one.
        let safe = ["core.fsmonitor=false", "core.hooksPath=/dev/null", "core.untrackedCache=false", "core.pager=cat",
                    "log.showSignature=false", "gpg.program=/usr/bin/false", "gpg.ssh.program=/usr/bin/false",
                    "gpg.x509.program=/usr/bin/false"].flatMap { ["-c", $0] }
        return Shell.run(exe, safe + ["-C", dir] + args, env: env)
    }

    static func output(_ dir: String, _ args: [String]) -> String? {
        let r = run(dir, args)
        return r.status == 0 ? r.out.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    /// Top of the repo containing `dir`, or nil outside a repo.
    public static func toplevel(_ dir: String) -> String? {
        guard let top = output(dir, ["rev-parse", "--show-toplevel"]), !top.isEmpty else { return nil }
        return URL(fileURLWithPath: top).resolvingSymlinksInPath().path
    }

    /// "No repo" and "a repo git cannot read" look the same from `toplevel`, and they must not:
    /// the second means nothing here can be proven, so nothing here may go.
    enum Repo { case none, readable, unreadable }

    static func repo(at dir: String) -> Repo {
        if toplevel(dir) != nil { return .readable }
        var cur = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
        while true {
            if FileManager.default.fileExists(atPath: (cur as NSString).appendingPathComponent(".git")) { return .unreadable }
            let up = (cur as NSString).deletingLastPathComponent
            if up == cur { return .none }
            cur = up
        }
    }

    /// Does git track anything at or under this path?
    /// Nil when git could not say. Letter case is ignored, because most Mac disks ignore it.
    static func tracks(_ path: String) -> Bool? {
        let url = URL(fileURLWithPath: path)
        let r = run(url.deletingLastPathComponent().path, ["ls-files", "--", ":(icase)" + url.lastPathComponent])
        guard r.status == 0 else { return nil }
        return !r.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Has the repo been told this path is regenerable output?
    static func ignores(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        return run(url.deletingLastPathComponent().path, ["check-ignore", "-q", "--", url.lastPathComponent]).status == 0
    }

    /// Output split on NUL, so any file name survives. Nil when git failed.
    static func nulList(_ dir: String, _ args: [String]) -> [String]? {
        let r = run(dir, args)
        return r.status == 0 ? r.out.split(separator: "\0").map(String.init) : nil
    }

    /// False when the repo's own settings name a filter program, or when that cannot be told.
    /// Filters in the person's own settings, such as large file support, are theirs and fine.
    static func runsNoFilters(_ dir: String) -> Bool {
        let r = run(dir, ["config", "--show-scope", "--name-only", "--get-regexp", "^filter\\..*\\.(clean|smudge|process)$"])
        if r.status == 1 { return true }     // none anywhere
        guard r.status == 0 else { return false }
        return !r.out.split(separator: "\n").contains { !$0.hasPrefix("global\t") && !$0.hasPrefix("system\t") }
    }

    /// Checks HEAD and every commit this checkout's own log remembers.
    static func everyCommitIsOnABranch(_ dir: String, gitDir: String) -> Bool {
        guard let head = output(dir, ["rev-parse", "HEAD"]) else { return false }
        var commits: Set<String> = [head]
        let log = (gitDir as NSString).appendingPathComponent("logs/HEAD")
        if FileManager.default.fileExists(atPath: log) {
            guard let data = FileManager.default.contents(atPath: log) else { return false }
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                commits.formUnion(line.split(separator: " ").prefix(2).map(String.init))
            }
        }
        commits = commits.filter { $0.count >= 40 && $0.allSatisfy(\.isHexDigit) && $0.contains { $0 != "0" } }
        guard commits.count < 2000 else { return false }
        let r = run(dir, ["rev-list", "--max-count=1", "--ignore-missing"] + commits.sorted() + ["--not", "--branches", "--tags", "--remotes"])
        return r.status == 0 && r.out.isEmpty
    }

    static func lastCommitDate(_ dir: String) -> Date? {
        guard let s = output(dir, ["log", "-1", "--no-show-signature", "--format=%ct"]), let t = TimeInterval(s) else { return nil }
        return Date(timeIntervalSince1970: t)
    }
}
