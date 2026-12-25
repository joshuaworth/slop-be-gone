import Foundation
import Testing
@testable import SlopEngine

@Suite struct SimulatorTests {
    let types = """
    {"devicetypes":[{"identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17","name":"iPhone 17"},
                    {"identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro","name":"iPhone 17 Pro"}]}
    """
    let devices = """
    {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[
      {"udid":"A","name":"iPhone 17","state":"Shutdown","lastUsedAt":"2026-01-05T10:00:00Z","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17","dataPath":"/tmp/A","isAvailable":true},
      {"udid":"B","name":"Signed In iPhone","state":"Shutdown","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro","dataPath":"/tmp/B","isAvailable":true},
      {"udid":"C","name":"iPhone 17 Pro","state":"Booted","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro","dataPath":"/tmp/C","isAvailable":true},
      {"udid":"D","name":"iPhone 17","state":"Shutdown","lastUsedAt":"2026-05-30T10:00:00Z","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17","dataPath":"/tmp/D","isAvailable":true},
      {"udid":"E","name":"iPhone 17","state":"Shutdown","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17","dataPath":"/tmp/E","isAvailable":true}
    ]}}
    """

    /// `simctl erase all` once wiped ten named devices that held signed-in test accounts.
    @Test func onlyLongIdleStockDevicesAreRemovable() {
        let sims = Simulators.parse(deviceTypesJSON: Data(types.utf8), devicesJSON: Data(devices.utf8))
        let rules = SafetyRules(home: NSHomeDirectory())
        let now = ISO8601DateFormatter().date(from: "2026-06-01T10:00:00Z")!
        let v = Dictionary(uniqueKeysWithValues: sims.map { ($0.udid!, rules.judge($0, JudgeContext(now: now))) })
        #expect(v["A"] == .removable)
        #expect(v["B"] == .kept("Named on purpose, so it may hold a test account."))
        #expect(v["C"] == .kept("Running right now."))
        #expect(v["D"] == .kept("Used in the last 30 days."))
        #expect(v["E"] == .kept("No record of when it was last used."))
    }
}

@Suite struct WorktreeTests {
    func makeWorktree(_ fx: Fixture, name: String, idleDays: Double) -> String {
        fx.repo("repo", ignore: "build/\n", files: ["package.json": "{}"], daysAgo: idleDays)
        fx.git("repo", ["worktree", "add", "-q", fx.path(name), "-b", "agent-\(name)"])
        fx.file("\(name)/build/out.js")
        fx.age(name, days: idleDays)
        fx.age("repo/.git/worktrees/\(name)", days: idleDays)
        fx.age("repo/.git/logs", days: idleDays)
        return fx.path(name)
    }

    func scan(_ fx: Fixture) -> ScanReport {
        Scanner(roots: [fx.home], rules: fx.rules, probe: FakeProbe(), includeGlobal: false).scan()
    }

    @Test func idleCleanWorktreeGoesWholeAndItsBranchSurvives() throws {
        let fx = Fixture()
        let wt = makeWorktree(fx, name: "wt-idle", idleDays: 10)
        let r = scan(fx)
        let f = try #require(r.findings.first { $0.item.kind == .worktree })
        #expect(f.verdict == .removable)
        // Its build/ is inside it, so it must not be counted a second time.
        #expect(!r.findings.contains { $0.item.path.hasPrefix(wt + "/") })

        let receipt = Clearer(rules: fx.rules, probe: FakeProbe()).clear(r.findings)
        #expect(receipt.failed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: wt))
        #expect(fx.git("repo", ["rev-parse", "--verify", "-q", "agent-wt-idle"]) == 0)
    }

    @Test func worktreeWithUncommittedWorkIsKept() {
        let fx = Fixture()
        let wt = makeWorktree(fx, name: "wt-dirty", idleDays: 10)
        fx.file("wt-dirty/package.json", "{\"edited\":true}")
        fx.age("wt-dirty", days: 10)
        let v = scan(fx).findings.first { SafetyRules.normalize($0.item.path) == SafetyRules.normalize(wt) }?.verdict
        #expect(v == .kept("Has changes that are not committed."))
    }

    @Test func recentlyUsedWorktreeIsKept() {
        let fx = Fixture()
        let wt = makeWorktree(fx, name: "wt-recent", idleDays: 1)
        let v = scan(fx).findings.first { SafetyRules.normalize($0.item.path) == SafetyRules.normalize(wt) }?.verdict
        #expect(v == .kept("Used in the last 3 days."))
    }
}

@Suite struct ClearerTests {
    /// The scan can be minutes old. An agent that starts work in the meantime wins.
    @Test func itemsAreJudgedAgainAtTheMomentOfRemoval() {
        let fx = Fixture()
        fx.repo("app", ignore: "build/\n", files: ["package.json": "{}"])
        fx.file("app/build/out.js")
        fx.age("app")
        let report = Scanner(roots: [fx.home], rules: fx.rules, probe: FakeProbe(), includeGlobal: false).scan()
        #expect(report.removable.count == 1)

        let busy = FakeProbe(sessions: [AgentSession(agent: "claude", pid: 9, cwd: fx.path("app"))])
        let receipt = Clearer(rules: fx.rules, probe: busy).clear(report.findings)
        #expect(receipt.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fx.path("app/build/out.js")))

        let done = Clearer(rules: fx.rules, probe: FakeProbe()).clear(report.findings)
        #expect(done.removed.count == 1)
        #expect(!FileManager.default.fileExists(atPath: fx.path("app/build")))
        #expect(FileManager.default.fileExists(atPath: fx.path("app/package.json")))
    }

    @Test func receiptsRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("receipts-\(UUID().uuidString.prefix(6))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ReceiptStore(dir: dir)
        let r = Receipt(id: "abc", trigger: "button", at: Date(),
                        removed: [.init(path: "/x/build", kind: .buildOutput, name: "x/build", bytes: 5_000_000_000, note: "Build output")],
                        kept: [], failed: [], freeBefore: 1, freeAfter: 2)
        try store.save(r)
        #expect(store.all().first?.freedBytes == 5_000_000_000)
    }
}

@Suite struct WorktreeIgnoredFileTests {
    /// A real worktree held local config files that git ignored.
    /// `git worktree remove` would have deleted them with the folder.
    @Test(arguments: [".env", "capacitor.config.json", "GoogleService-Info.plist"])
    func ignoredLocalFilesKeepTheWorktree(_ secret: String) {
        let fx = Fixture()
        fx.repo("repo", ignore: "build/\n\(secret)\n", files: ["package.json": "{}"], daysAgo: 10)
        fx.git("repo", ["worktree", "add", "-q", fx.path("wt"), "-b", "agent-wt"])
        fx.file("wt/\(secret)", "KEY=1")
        fx.file("wt/build/out.js")
        fx.age("wt", days: 10); fx.age("repo/.git", days: 10)
        let r = Scanner(roots: [fx.home], rules: fx.rules, probe: FakeProbe(), includeGlobal: false).scan()
        let v = r.findings.first { $0.item.kind == .worktree }?.verdict
        #expect(v == .kept("Holds files git ignores that a build cannot remake (\(secret))."))
    }
}

@Suite struct AgentProcessTreeTests {
    /// Agents often sit in the home folder while their shells and builds run in the project.
    @Test func childrenOfAnAgentClaimTheirFolders() {
        let parent: [Int32: Int32] = [10: 1, 11: 10, 12: 11, 20: 1, 30: 1]
        let comm: [Int32: String] = [10: "/Users/x/.local/bin/claude", 11: "/bin/zsh", 12: "/usr/bin/xcodebuild",
                                     20: "/bin/zsh", 30: "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild"]
        let cwd: [Int32: String] = [10: "/Users/x", 11: "/Users/x/harbor/Sources", 12: "/Users/x/harbor/ios",
                                    20: "/Users/x/other", 30: "/Users/x/manual-build"]
        let s = LiveProbe.sessions(parent: parent, comm: comm) { pids in cwd.filter { pids.contains($0.key) } }
        let dirs = Dictionary(s.map { ($0.cwd, $0.agent) }, uniquingKeysWith: { a, _ in a })
        #expect(dirs["/Users/x/harbor/Sources"] == "claude")
        #expect(dirs["/Users/x/harbor/ios"] == "claude")
        #expect(dirs["/Users/x/manual-build"] == "xcodebuild")
        #expect(dirs["/Users/x/other"] == nil)   // a shell no agent started claims nothing
    }
}
