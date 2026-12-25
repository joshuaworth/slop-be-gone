import Foundation
import Testing
@testable import SlopEngine

/// Each test is a trap a list-based cleaner walked into on a real developer Mac.
@Suite struct SafetyRuleTests {

    func scan(_ fx: Fixture, _ probe: FakeProbe = FakeProbe()) -> ScanReport {
        Scanner(roots: [fx.home], rules: fx.rules, probe: probe, includeGlobal: false).scan()
    }

    func verdict(_ r: ScanReport, _ path: String) -> Verdict? {
        r.findings.first { SafetyRules.normalize($0.item.path) == SafetyRules.normalize(path) }?.verdict
    }

    @Test func ignoredBuildOutputIsRemovable() {
        let fx = Fixture()
        fx.repo("app", ignore: "build/\n", files: ["package.json": "{}"])
        fx.file("app/build/out.js", "compiled")
        fx.age("app")
        #expect(verdict(scan(fx), fx.path("app/build")) == .removable)
    }

    /// A build folder can hold the only symbols for every version that shipped.
    @Test func buildFolderHoldingShippedSymbolsIsKept() {
        let fx = Fixture()
        fx.repo("game/ios", ignore: "build/\n", files: ["Podfile": ""])
        fx.file("game/ios/build/dSYMs/41/App.app.dSYM/Contents/Info.plist")
        fx.file("game/ios/build/dd/obj.o")
        fx.age("game")
        let v = verdict(scan(fx), fx.path("game/ios/build"))
        #expect(v?.reason?.contains("shipped build") == true)
    }

    @Test(arguments: ["App.ipa", "App.xcarchive", "app-release.aab", "app-release.apk"])
    func everyShippedFormatIsKept(_ artifact: String) {
        let fx = Fixture()
        fx.repo("p", ignore: "build/\n", files: ["build.gradle": ""])
        fx.file("p/build/outputs/\(artifact)")
        fx.age("p")
        #expect(verdict(scan(fx), fx.path("p/build"))?.isRemovable == false)
    }

    /// Some projects commit build/ or dist/ because that is what the deploy serves.
    @Test func committedBuildFolderIsKept() {
        let fx = Fixture()
        fx.repo("site", files: ["package.json": "{}", "dist/index.html": "<html>"])
        fx.age("site")
        #expect(verdict(scan(fx), fx.path("site/dist")) == .kept("Committed to git, so it is part of the project."))
    }

    @Test func untrackedButNotIgnoredIsKept() {
        let fx = Fixture()
        fx.repo("lib", files: ["package.json": "{}"])
        fx.file("lib/build/hand-made-notes.txt")
        fx.age("lib")
        #expect(verdict(scan(fx), fx.path("lib/build")) == .kept("Git does not mark it as disposable."))
    }

    /// A folder called build with no build system beside it is just a folder.
    @Test func buildWithoutManifestIsKept() {
        let fx = Fixture()
        fx.file("Previews/refresh-variants/build/a.png")
        fx.age("Previews")
        #expect(verdict(scan(fx), fx.path("Previews/refresh-variants/build")) == .kept("Nothing beside it shows how to rebuild it."))
    }

    @Test func freshlyWrittenFolderIsKept() {
        let fx = Fixture()
        fx.repo("app", ignore: "build/\n", files: ["package.json": "{}"])
        fx.age("app")
        fx.file("app/build/now.js")   // written just now, as by a build in flight
        #expect(verdict(scan(fx), fx.path("app/build"))?.reason?.contains("last hour") == true)
    }

    /// Another agent can be halfway through a build in the next project over.
    @Test func projectAnAgentIsWorkingInIsKept() {
        let fx = Fixture()
        fx.repo("harbor", ignore: "build/\n", files: ["Package.swift": ""])
        fx.file("harbor/build/x.o")
        fx.dir("harbor/Sources/App")
        fx.age("harbor")
        let probe = FakeProbe(sessions: [AgentSession(agent: "codex", pid: 1, cwd: fx.path("harbor/Sources/App"))])
        #expect(verdict(scan(fx, probe), fx.path("harbor/build")) == .kept("Codex is working in this project right now."))
    }

    /// An agent sitting in the home folder must not freeze every project.
    @Test func agentInHomeFolderClaimsNothing() {
        let fx = Fixture()
        fx.repo("app", ignore: "build/\n", files: ["package.json": "{}"])
        fx.file("app/build/out.js")
        fx.age("app")
        let probe = FakeProbe(sessions: [AgentSession(agent: "claude", pid: 1, cwd: fx.home)])
        #expect(verdict(scan(fx, probe), fx.path("app/build")) == .removable)
    }

    @Test func protectedLocationsAreNeverRemovable() {
        let fx = Fixture()
        let rules = fx.rules
        for rel in ["Library/Developer/Xcode/Archives/2026-11-01/App.xcarchive", ".codex/sessions", "Pictures/Photos Library.photoslibrary"] {
            let item = SlopItem(path: fx.dir(rel), kind: .buildOutput)
            fx.age(rel)
            #expect(rules.judge(item, JudgeContext()) == .kept("Protected location. Never touched."))
        }
    }

    @Test func dependenciesOnlyGoFromIdleProjects() {
        let fx = Fixture()
        fx.repo("old", ignore: "node_modules/\n", files: ["package.json": "{}"], daysAgo: 90)
        fx.file("old/node_modules/left-pad/index.js")
        fx.repo("live", ignore: "node_modules/\n", files: ["package.json": "{}"], daysAgo: 2)
        fx.file("live/node_modules/left-pad/index.js")
        fx.age("old"); fx.age("live")
        let r = scan(fx)
        #expect(verdict(r, fx.path("old/node_modules")) == .removable)
        #expect(verdict(r, fx.path("live/node_modules"))?.reason?.contains("60 days") == true)
    }

    /// `target` and `Library` are everyday words; only the ones a build made count.
    @Test func ambiguousNamesNeedTheirBuildFile() {
        let fx = Fixture()
        fx.file("notes/target/plan.md")
        fx.file("unity-game/ProjectSettings/ProjectVersion.txt", "m_EditorVersion: 6000.0")
        fx.dir("unity-game/Assets")
        fx.file("unity-game/Library/ArtifactDB")
        fx.file("unity-game/.gitignore", "Library/\n")
        fx.git("unity-game", ["init", "-q"])
        fx.repo("rusty", ignore: "target/\n", files: ["Cargo.toml": "[package]"])
        fx.file("rusty/target/debug/app")
        fx.age("notes"); fx.age("unity-game"); fx.age("rusty")
        let r = scan(fx)
        #expect(verdict(r, fx.path("notes/target")) == nil)
        #expect(verdict(r, fx.path("unity-game/Library")) == .removable)
        #expect(verdict(r, fx.path("rusty/target")) == .removable)
    }

    @Test func cachesWaitWhileABuildRuns() {
        let fx = Fixture()
        let cache = fx.dir("Library/Caches/pip/http")
        fx.age("Library/Caches/pip")
        let item = SlopItem(path: (cache as NSString).deletingLastPathComponent, kind: .toolCache)
        #expect(fx.rules.judge(item, JudgeContext(buildTool: "xcodebuild")) == .kept("xcodebuild is running. Waiting until it finishes."))
        #expect(fx.rules.judge(item, JudgeContext()) == .removable)
    }

    /// If the process list cannot be read, a busy project looks idle.
    @Test func nothingGoesWhenRunningProgramsCannotBeSeen() {
        let fx = Fixture()
        fx.repo("app", ignore: "build/\n", files: ["package.json": "{}"])
        fx.file("app/build/out.js")
        fx.age("app")
        let item = SlopItem(path: fx.path("app/build"), kind: .buildOutput)
        #expect(fx.rules.judge(item, JudgeContext()) == .removable)
        #expect(fx.rules.judge(item, JudgeContext(isBlind: true)) == .kept("Could not see what is running, so nothing goes."))
    }

    @Test func aRepoGitCannotReadIsKept() {
        let fx = Fixture()
        fx.file("broken/.git", "gitdir: /nowhere")
        fx.file("broken/package.json", "{}")
        fx.file("broken/build/out.js")
        fx.age("broken")
        #expect(verdict(scan(fx), fx.path("broken/build")) == .kept("Git could not read this project."))
    }

    @Test func buildFolderWithoutGitIsKept() {
        let fx = Fixture()
        fx.file("loose/package.json", "{}")
        fx.file("loose/build/out.js")
        fx.age("loose")
        #expect(verdict(scan(fx), fx.path("loose/build")) == .kept("No git here to show it is not your own work."))
    }

    @Test(arguments: ["upload.jks", "AuthKey.p8", "cert.P12"])
    func signingKeysKeepTheBuildFolder(_ key: String) {
        let fx = Fixture()
        fx.repo("app", ignore: "build/\n", files: ["package.json": "{}"])
        fx.file("app/build/signing/\(key)")
        fx.age("app")
        #expect(verdict(scan(fx), fx.path("app/build")) == .kept("Holds a signing key or certificate (\(key))."))
    }

    @Test func anotherRepoInsideKeepsTheBuildFolder() {
        let fx = Fixture()
        fx.repo("app", ignore: "build/\n", files: ["package.json": "{}"])
        fx.repo("app/build/side-project", files: ["a.txt": "work"])
        fx.age("app")
        #expect(verdict(scan(fx), fx.path("app/build")) == .kept("Holds another git repo."))
    }

    /// Package managers clone repos and ship sample keys. An install brings those back.
    @Test func fetchedPackagesDoNotKeepTheBuildFolder() {
        let fx = Fixture()
        fx.repo("app", ignore: "build/\n", files: ["package.json": "{}"])
        fx.file("app/build/_deps/zlib/.git/HEAD")
        fx.file("app/build/_deps/zlib/test/sample.pem")
        fx.age("app")
        #expect(verdict(scan(fx), fx.path("app/build")) == .removable)
    }

    /// Repos outside the home folder count too, such as one on another drive.
    @Test func agentsOutsideHomeStillClaimTheirFolder() {
        #expect(SafetyRules.claimRoots(for: "/Volumes/none/code/app", home: "/Users/x") == ["/Volumes/none/code/app"])
        #expect(SafetyRules.claimRoots(for: "/Users/x", home: "/Users/x") == [])
        #expect(SafetyRules.claimRoots(for: "/Users", home: "/Users/x") == [])
        #expect(SafetyRules.claimRoots(for: "/", home: "/Users/x") == [])
    }

    /// ps shows many agents as the interpreter that runs them.
    @Test(arguments: [
        ("node", "node /opt/homebrew/bin/gemini --yolo", "gemini"),
        ("node", "node /usr/lib/node_modules/@google/gemini-cli/dist/index.js", "gemini"),
        ("/opt/homebrew/bin/python3.13", "python3.13 /Users/x/.local/bin/aider", "aider"),
        ("node", "node /usr/local/lib/node_modules/npm/bin/npm-cli.js install", "npm"),
        ("/usr/bin/java", "java -cp x org.gradle.launcher.daemon.bootstrap.GradleDaemon", "gradle"),
        ("/Users/x/.local/share/claude/versions/2.1.0", "claude", "claude"),
        ("node", "node server.js", "node"),
    ])
    func scriptsAreKnownByTheirRealName(_ comm: String, _ args: String, _ expected: String) {
        #expect(LiveProbe.program(comm: comm, args: args) == expected)
    }

    @Test func onlyInstallsAndBuildsHoldTheCaches() {
        #expect(LiveProbe.isBusy("npm", args: "npm install"))
        #expect(LiveProbe.isBusy("bun", args: "bun run build"))
        #expect(LiveProbe.isBusy("/opt/homebrew/bin/yarn", args: "yarn"))
        #expect(LiveProbe.isBusy("cargo", args: "cargo test"))
        #expect(!LiveProbe.isBusy("bun", args: "bun server.ts"))
        #expect(!LiveProbe.isBusy("npm", args: "npm exec some-server"))
    }

    @Test func theLiveLookWorksOnThisMac() {
        #expect(LiveProbe().context().isBlind == false)
    }
}
