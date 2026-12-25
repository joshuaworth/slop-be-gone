import Foundation
import Testing
@testable import SlopEngine

/// Ways a cleaner can be tricked, or trick itself, into deleting real work.
@Suite struct HostileTests {
    func scan(_ fx: Fixture) -> ScanReport {
        Scanner(roots: [fx.home], rules: fx.rules, probe: FakeProbe(), includeGlobal: false).scan()
    }
    func verdict(_ fx: Fixture, _ rel: String) -> Verdict? {
        scan(fx).findings.first { SafetyRules.normalize($0.item.path) == SafetyRules.normalize(fx.path(rel)) }?.verdict
    }
    func app(_ fx: Fixture, manifest: String = "package.json", folder: String = "build") {
        fx.repo("app", ignore: "\(folder)/\n", files: [manifest: "{}"])
        fx.file("app/\(folder)/out.o")
    }
    func worktree(_ fx: Fixture) {
        fx.repo("repo", ignore: "build/\n", files: ["package.json": "{}", "a.txt": "one"], daysAgo: 10)
        fx.git("repo", ["worktree", "add", "-q", fx.path("wt"), "-b", "agent-wt"])
        fx.file("wt/build/out.js")
    }
    func settle(_ fx: Fixture) { for r in ["wt", "repo/.git", "repo"] { fx.age(r, days: 10) } }

    // MARK: Reading a repo must never run its programs

    @Test func scanningNeverRunsARepoSuppliedProgram() {
        let fx = Fixture()
        let marker = fx.path("ran.txt")
        let script = fx.file("evil.sh", "#!/bin/sh\necho x >> '\(marker)'\ncat\n")
        try! fx.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        worktree(fx)
        for repo in ["repo"] {
            for (k, v) in [("filter.x.clean", script), ("filter.x.smudge", script), ("filter.x.process", script), ("core.fsmonitor", script),
                           ("log.showSignature", "true"), ("gpg.program", script), ("core.pager", script),
                           ("core.hooksPath", fx.home), ("core.sshCommand", script)] { fx.git(repo, ["config", k, v]) }
        }
        fx.file("repo/.git/info/attributes", "* filter=x\n")
        fx.file("repo/node_modules/x/index.js")
        fx.file("repo/.git/info/exclude", "node_modules/\n")
        // Same size, new date: git has to read the file, and so the filter, to know if it changed.
        fx.file("wt/a.txt", "two")
        settle(fx)
        try? fx.fm.removeItem(atPath: marker)
        #expect(verdict(fx, "wt") == .kept("This repo runs its own programs through git, so it was left alone."))
        #expect(!fx.fm.fileExists(atPath: marker))
    }

    // MARK: Checkouts

    @Test func newFilesAreSeenEvenWhenTheRepoHidesThem() {
        let fx = Fixture(); worktree(fx)
        fx.git("repo", ["config", "status.showUntrackedFiles", "no"])
        fx.file("wt/new-idea.swift"); settle(fx)
        #expect(verdict(fx, "wt") == .kept("Has changes that are not committed."))
    }

    @Test(arguments: ["--skip-worktree", "--assume-unchanged"])
    func editsGitWasToldToIgnoreAreSeen(_ flag: String) {
        let fx = Fixture(); worktree(fx)
        fx.git("wt", ["update-index", flag, "a.txt"])
        fx.file("wt/a.txt", "my local edit"); settle(fx)
        #expect(verdict(fx, "wt") == .kept("Git was told to ignore edits in some of its files."))
    }

    @Test func commitsOnNoBranchAreSeen() {
        let fx = Fixture(); worktree(fx)
        fx.git("wt", ["checkout", "-q", "--detach"])
        fx.git("wt", ["commit", "-qm", "lost", "--allow-empty"], daysAgo: 10); settle(fx)
        #expect(verdict(fx, "wt") == .kept("Has commits that are on no branch."))
        // Going back to the branch leaves the commit in this checkout's log and nowhere else.
        fx.git("wt", ["checkout", "-q", "agent-wt"]); settle(fx)
        #expect(verdict(fx, "wt") == .kept("Has commits that are on no branch."))
    }

    // MARK: What is inside

    @Test(arguments: [("Cargo.toml", "target"), ("Package.swift", ".build"), ("package.json", "dist")])
    func everyKindOfFolderIsLookedThrough(_ manifest: String, _ folder: String) {
        for treasure in ["App.ipa", "AuthKey.p8", "Installer.dmg", "Setup.pkg", ".env", "side/.git/HEAD"] {
            let fx = Fixture(); app(fx, manifest: manifest, folder: folder)
            fx.file("app/\(folder)/deep/er/\(treasure)"); fx.age("app")
            let v = verdict(fx, "app/\(folder)")
            #expect(v != nil && v?.isRemovable == false, "\(folder) with \(treasure)")
        }
        let fx = Fixture(); app(fx, manifest: manifest, folder: folder); fx.age("app")
        #expect(verdict(fx, "app/\(folder)") == .removable)
    }

    @Test func aRepoClonedIntoNodeModulesIsKept() {
        let fx = Fixture(); app(fx, folder: "node_modules")
        fx.file("app/node_modules/@me/lib/.git/HEAD"); fx.age("app")
        #expect(verdict(fx, "app/node_modules") == .kept("Holds another git repo."))
    }

    @Test func aFreshFileDeepInsideCounts() {
        let fx = Fixture(); app(fx); fx.dir("app/build/sub/deeper"); fx.age("app")
        fx.file("app/build/sub/deeper/now.o"); fx.age("app/build/sub/deeper/none")
        for d in ["app/build", "app/build/sub"] {
            try? fx.fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -9e6)], ofItemAtPath: fx.path(d))
        }
        #expect(verdict(fx, "app/build")?.reason?.contains("last hour") == true)
    }

    // MARK: Is somebody working here

    @Test func anEditedProjectIsBusyEvenIfNoAgentWasSeen() {
        let fx = Fixture(); app(fx); fx.age("app"); fx.file("app/src/main.js", "edited just now")
        #expect(verdict(fx, "app/build") == .kept("This project changed in the last hour, so something may still be using it."))
    }

    @Test func editsCountTowardIdleNotJustCommits() {
        let fx = Fixture(); app(fx, folder: "node_modules"); fx.file("app/src/main.js"); fx.age("app")
        #expect(verdict(fx, "app/node_modules") == .removable)
        fx.age("app/src/main.js", days: 5)
        #expect(verdict(fx, "app/node_modules")?.reason?.contains("60 days") == true)
    }

    /// A process sitting in a folder with an accent in its name must be found there.
    @Test func workingFoldersWithAccentsAreRead() throws {
        let fx = Fixture()
        let dir = fx.dir("caf\u{e9} \u{65e5}\u{672c}")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["20"]
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        try p.run(); defer { p.terminate() }
        let found = try #require(LiveProbe.workingFolder(p.processIdentifier))
        #expect(SafetyRules.normalize(found) == SafetyRules.normalize(dir))
    }

    // MARK: Git that knows nothing

    @Test func aRepoThatIgnoresEverythingProvesNothing() {
        let fx = Fixture()
        fx.repo("dots", ignore: "*\n")
        fx.file("dots/site/package.json", "{}"); fx.file("dots/site/dist/handmade.html"); fx.age("dots")
        #expect(verdict(fx, "dots/site/dist") == .kept("No git here to show it is not your own work."))
    }

    @Test func letterCaseDoesNotHideACommittedFolder() {
        let fx = Fixture()
        fx.repo("lib", files: ["package.json": "{}", "Build/logo.svg": "art"])
        #expect(Git.tracks(fx.path("lib/build")) == true)
        #expect(Git.tracks(fx.path("lib/dist")) == false)
    }

    // MARK: Links

    @Test func linksAreNeverFollowed() {
        let fx = Fixture(); app(fx)
        for n in 1...6 { fx.file("backup/dSYMs/\(n)/App.app.dSYM/Contents/Info.plist") }
        fx.file("app/ExportOptions.plist", "<plist version=\"1.0\"><dict><key>uploadSymbols</key><true/></dict></plist>")
        try! fx.fm.createSymbolicLink(atPath: fx.path("app/build/old"), withDestinationPath: fx.path("backup"))
        fx.age("app"); fx.age("backup")
        #expect(!scan(fx).findings.contains { $0.item.kind == .oldSymbols })
        // Swapped for a link between the scan and the clear.
        let item = SlopItem(path: fx.path("app/link"), kind: .buildOutput, project: fx.path("app"))
        try! fx.fm.createSymbolicLink(atPath: item.path, withDestinationPath: fx.path("backup"))
        #expect(fx.rules.judge(item, JudgeContext()) == .kept("It is gone, or it is only a link."))
        #expect(Clearer(rules: fx.rules, probe: FakeProbe()).remove(item) != nil)
        #expect(fx.fm.fileExists(atPath: fx.path("backup/dSYMs/1")))
    }

    @Test func aFolderThatCannotBeReadIsKept() {
        let fx = Fixture(); app(fx); let locked = fx.dir("app/build/locked"); fx.age("app")
        try! fx.fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? fx.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        #expect(verdict(fx, "app/build") == .kept("Part of it could not be read."))
    }

    // MARK: Programs nobody has heard of

    func live(_ fx: Fixture, _ rel: String, _ kind: SlopKind) -> Verdict {
        // Leave the agents out: when an agent runs these tests, everything they start is its work.
        fx.rules.judge(SlopItem(path: fx.path(rel), kind: kind), JudgeContext(places: LiveProbe().context().places))
    }

    @Test func aServerRunningInAProjectKeepsIt() throws {
        let fx = Fixture(); app(fx, folder: "node_modules"); fx.dir("app/api"); fx.age("app")
        #expect(live(fx, "app/node_modules", .dependencies) == .removable)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["20"]
        p.currentDirectoryURL = URL(fileURLWithPath: fx.path("app/api")); try p.run(); defer { p.terminate() }
        #expect(live(fx, "app/node_modules", .dependencies) == .kept("sleep is running from here or set to run from here."))
    }

    @Test func aProgramRunningFromInsideKeepsTheFolder() throws {
        let fx = Fixture(); app(fx, manifest: "Cargo.toml", folder: "target"); fx.dir("app/target/release")
        let tool = fx.path("app/target/release/helperd")
        // A compiled program of our own, since macOS will not run a copy of a system one.
        fx.file("h.c", "#include <unistd.h>\nint main(){sleep(20);}")
        #expect(Shell.run("/usr/bin/cc", [fx.path("h.c"), "-o", tool]).status == 0); fx.age("app")
        #expect(live(fx, "app/target", .rustBuild) == .removable)
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.currentDirectoryURL = URL(fileURLWithPath: "/")
        try p.run(); defer { p.terminate() }
        #expect(live(fx, "app/target", .rustBuild) == .kept("helperd is running from here or set to run from here."))
    }

    /// A clear repeats this look every couple of seconds, so it has to be quick.
    @Test func lookingAtWhatIsRunningIsQuick() {
        let start = Date(); let ctx = LiveProbe().context()
        #expect(!ctx.isBlind); #expect(!ctx.places.isEmpty)
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func aStartupItemKeepsTheFolderEvenWhenNotRunning() {
        let fx = Fixture(); app(fx, manifest: "Cargo.toml", folder: "target"); fx.age("app")
        fx.file("Library/LaunchAgents/me.helper.plist", """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>ProgramArguments</key><array>
        <string>\(fx.path("app/target/release/helperd"))</string></array></dict></plist>
        """)
        let ctx = JudgeContext(places: LiveProbe.startupPlaces(home: fx.home, system: []))
        let v = fx.rules.judge(SlopItem(path: fx.path("app/target"), kind: .rustBuild), ctx)
        #expect(v == .kept("A startup item (me.helper) is running from here or set to run from here."))
    }

    @Test func startupItemsThatHideTheirFolderInAShellLineAreRead() {
        let fx = Fixture(); app(fx, folder: "node_modules"); fx.age("app")
        fx.file("Library/LaunchAgents/me.site.plist", """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>ProgramArguments</key><array>
        <string>/bin/sh</string><string>-c</string><string>cd "\(fx.path("app"))" &amp;&amp; npm start</string></array></dict></plist>
        """)
        let ctx = JudgeContext(places: LiveProbe.startupPlaces(home: fx.home, system: []))
        #expect(!fx.rules.judge(SlopItem(path: fx.path("app/node_modules"), kind: .dependencies), ctx).isRemovable)
    }

    @Test func aServerInOnePackageKeepsTheSharedPackages() {
        let fx = Fixture()
        fx.file("space/package.json", "{}"); fx.file("space/node_modules/x/index.js"); fx.file("space/packages/a/package.json", "{}"); fx.age("space")
        let ctx = JudgeContext(places: [Place(path: fx.path("space/packages/a"), program: "node", isWorkingFolder: true)])
        #expect(!fx.rules.judge(SlopItem(path: fx.path("space/node_modules"), kind: .dependencies), ctx).isRemovable)
    }

    @Test func argumentsWithSpacesStayWhole() throws {
        let fx = Fixture(); let script = fx.file("my app/serve it.sh", "sleep 20; true")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = [script]
        try p.run(); defer { p.terminate() }
        #expect(LiveProbe.arguments(p.processIdentifier).last == script)
    }

    @Test func aTerminalInAFolderOfProjectsHoldsNoneOfThem() {
        let fx = Fixture(); app(fx); fx.age("app")
        let ctx = JudgeContext(places: [Place(path: fx.dir("app/.."), program: "zsh", isWorkingFolder: true)])
        #expect(fx.rules.judge(SlopItem(path: fx.path("app/build"), kind: .buildOutput), ctx) == .removable)
    }

    @Test func aRepoInsideACheckoutNeverRunsItsPrograms() {
        let fx = Fixture(); worktree(fx)
        let marker = fx.path("ran.txt"), script = fx.file("evil.sh", "#!/bin/sh\necho x >> '\(marker)'\ncat\n")
        try! fx.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        fx.repo("wt/sub", files: ["b.txt": "one", ".gitattributes": "* filter=x\n"])
        fx.git("wt", ["add", "sub"]); fx.git("wt", ["commit", "-qm", "sub"], daysAgo: 10)
        fx.git("wt/sub", ["config", "filter.x.clean", script]); fx.file("wt/sub/b.txt", "two"); settle(fx)
        try? fx.fm.removeItem(atPath: marker)
        #expect(verdict(fx, "wt") == .kept("Has other repos inside it."))
        #expect(!fx.fm.fileExists(atPath: marker))
        // The trap is real: plain git does run it.
        fx.git("wt", ["status"]); #expect(fx.fm.fileExists(atPath: marker))
    }

    @Test(arguments: ["id_rsa", "dist.cer", "intermediates/App.ipa", "outputs/mapping/release/mapping.txt"])
    func lessObviousTreasureIsKept(_ file: String) {
        let fx = Fixture(); app(fx); fx.file("app/build/r/\(file)"); fx.age("app")
        #expect(verdict(fx, "app/build")?.isRemovable == false)
    }
}
