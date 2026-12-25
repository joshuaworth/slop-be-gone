import Foundation
import Testing
@testable import SlopEngine

/// Ship scripts can pile up a numbered folder of symbols for every build. Old
/// ones may go once every upload carries its symbols to Apple; the newest three stay.
@Suite struct SymbolHistoryTests {
    func project(_ fx: Fixture, builds: ClosedRange<Int>, uploadSymbols: Bool?, extra: [Int: String] = [:]) {
        fx.repo("game", ignore: "build/\n", files: ["Cargo.toml": "[package]", "platforms/ios/project.yml": ""])
        if let up = uploadSymbols {
            fx.file("game/platforms/ios/ExportOptions.plist", """
            <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict><key>method</key><string>app-store-connect</string>
            <key>uploadSymbols</key><\(up ? "true" : "false")/></dict></plist>
            """)
        }
        for b in builds { fx.file("game/platforms/ios/build/dSYMs/\(b)/Game.app.dSYM/Contents/Info.plist") }
        for (b, f) in extra { fx.file("game/platforms/ios/build/dSYMs/\(b)/\(f)") }
        fx.file("game/platforms/ios/build/Game.xcarchive/Info.plist")
        fx.age("game")
    }

    func verdicts(_ fx: Fixture) -> [Int: Verdict] {
        let r = Scanner(roots: [fx.home], rules: fx.rules, probe: FakeProbe(), includeGlobal: false).scan()
        var out: [Int: Verdict] = [:]
        for f in r.findings where f.item.kind == .oldSymbols { out[Int((f.item.path as NSString).lastPathComponent)!] = f.verdict }
        return out
    }

    @Test func olderBuildsGoNewestThreeStay() {
        let fx = Fixture()
        project(fx, builds: 15...20, uploadSymbols: true)
        let v = verdicts(fx)
        #expect(v[15] == .removable && v[16] == .removable && v[17] == .removable)
        for b in 18...20 { #expect(v[b] == .kept("One of the 3 newest builds. Kept to read their crash reports.")) }
        // The archive itself is still never touched.
        #expect(FileManager.default.fileExists(atPath: fx.path("game/platforms/ios/build/Game.xcarchive")))
    }

    @Test(arguments: [nil, false] as [Bool?])
    func withoutUploadProofEverythingStays(_ upload: Bool?) {
        let fx = Fixture()
        project(fx, builds: 1...6, uploadSymbols: upload)
        let v = verdicts(fx)
        #expect(v.count == 6)
        #expect(!v.values.contains(.removable))
        #expect(v[1]?.reason?.contains("Nothing shows these symbols were uploaded") == true)
    }

    @Test func aFolderHoldingMoreThanSymbolsStays() {
        let fx = Fixture()
        project(fx, builds: 1...5, uploadSymbols: true, extra: [1: "Game.ipa"])
        let v = verdicts(fx)
        #expect(v[1] == .kept("Holds more than crash symbols."))
        #expect(v[2] == .removable)
    }

    @Test func committedSymbolsStay() {
        let fx = Fixture()
        project(fx, builds: 1...5, uploadSymbols: true)
        fx.git("game", ["add", "-f", "platforms/ios/build/dSYMs/1"])
        fx.git("game", ["commit", "-qm", "keep symbols"], daysAgo: 100)
        fx.age("game")
        #expect(verdicts(fx)[1] == .kept("Committed to git, so it is part of the project."))
    }

    @Test func clearingRemovesOnlyTheOldSets() {
        let fx = Fixture()
        project(fx, builds: 1...5, uploadSymbols: true)
        let r = Scanner(roots: [fx.home], rules: fx.rules, probe: FakeProbe(), includeGlobal: false).scan()
        let receipt = Clearer(rules: fx.rules, probe: FakeProbe()).clear(r.findings)
        #expect(receipt.removed.count == 2)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: fx.path("game/platforms/ios/build/dSYMs"))) ?? []
        #expect(Set(left) == ["3", "4", "5"])
    }
}
