import Foundation
import SwiftUI
import SlopEngine

/// Launch arguments, for development and screenshots. A normal launch has none.
///   --demo heavy|typical|light|clean   fake scan results; nothing on disk is read or removed
///   --auto-clear SECONDS               press Clear the slop by itself this long after the scan ends
///   --auto-ledger SECONDS              open the receipt by itself this long after launch
///   --menu-preview                     show the menu bar panel and icon in a normal window
///   --scheme light|dark                force the look
///   --scan-seconds N  --clear-seconds N   how long the fake scan and clear take
struct LaunchOptions {
    var demo: String?
    var autoClear: Double?
    var autoLedger: Double?
    var scheme: ColorScheme?
    var scanSeconds = 1.6
    var clearSeconds = 4.0
    /// --goo-fixture: draw GooFrame.fixture instead of the simulation. --goo-debug: flat overlay of the frame.
    var gooFixture = false
    var gooDebug = false
    var menuPreview = false

    init(_ args: [String] = []) {
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        demo = value("--demo")
        gooFixture = args.contains("--goo-fixture")
        gooDebug = args.contains("--goo-debug")
        menuPreview = args.contains("--menu-preview")
        autoClear = value("--auto-clear").flatMap(Double.init)
        autoLedger = value("--auto-ledger").flatMap(Double.init)
        if let s = value("--scheme") { scheme = s == "dark" ? .dark : .light }
        if let s = value("--scan-seconds").flatMap(Double.init) { scanSeconds = s }
        if let s = value("--clear-seconds").flatMap(Double.init) { clearSeconds = s }
    }
}

enum Demo {
    static func findings(_ scenario: String) -> [Finding] {
        let gb: Int64 = 1_000_000_000, mb: Int64 = 1_000_000
        func go(_ path: String, _ kind: SlopKind, _ bytes: Int64) -> Finding {
            Finding(item: SlopItem(path: "/Users/you/Code/" + path, kind: kind, bytes: bytes), verdict: .removable)
        }
        func keep(_ path: String, _ kind: SlopKind, _ bytes: Int64, _ why: String) -> Finding {
            Finding(item: SlopItem(path: "/Users/you/Code/" + path, kind: kind, bytes: bytes), verdict: .kept(why))
        }
        let kept: [Finding] = [
            keep("harbor/build", .buildOutput, 8_400 * mb, "Holds a shipped build or crash symbols (releases)."),
            keep("lantern/build", .buildOutput, 4_100 * mb, "Holds a shipped build or crash symbols (releases)."),
            keep("fieldbook/build", .buildOutput, 2_400 * mb, "Holds a shipped build or crash symbols (releases)."),
            keep("tidewater/node_modules", .dependencies, 4_800 * mb, "Has changes that are not committed."),
            keep("ridgeline/.build", .swiftBuild, 1_600 * mb, "Has changes that are not committed."),
            keep("core/target", .rustBuild, 5_100 * mb, "An agent is working in this project right now."),
            keep("signal/build", .buildOutput, 778 * mb, "An agent is working in this project right now."),
            keep("ledger/node_modules", .dependencies, 620 * mb, "Used in the last 60 days."),
        ]
        let slop: [Finding]
        switch scenario {
        case "clean": slop = []
        case "light": slop = [go("pocket/build", .buildOutput, 210 * mb), go("pocket/.build", .swiftBuild, 96 * mb)]
        case "heavy":
            slop = [
                go("atlas/target", .rustBuild, 14 * gb), go("orchard/Library", .unityLibrary, 11 * gb),
                go("DerivedData/Harbor-abc", .xcodeDerivedData, 9 * gb), go("quarry/node_modules", .dependencies, 6_200 * mb),
                go("npm-cache", .toolCache, 5_400 * mb), go("iPhone 16 Pro", .simulator, 4_800 * mb),
                go("gradle-cache", .toolCache, 3_900 * mb), go("atlas/.codex/worktrees/fix-login", .worktree, 2_700 * mb),
                go("harbor/build/dSYMs/31", .oldSymbols, 1_800 * mb), go("harbor/build/dSYMs/30", .oldSymbols, 1_750 * mb),
                go("meadow/build", .buildOutput, 1_200 * mb), go("meadow/node_modules", .dependencies, 940 * mb),
                go("iPad Air", .simulator, 880 * mb), go("pebble/dist", .buildOutput, 420 * mb),
                go("pebble/.next", .buildOutput, 380 * mb), go("thistle/build", .buildOutput, 260 * mb),
                go("thistle/.build", .swiftBuild, 190 * mb), go("wren/target", .rustBuild, 150 * mb),
            ]
        default:
            slop = [
                go("atlas/target", .rustBuild, 5_800 * mb), go("meadow/build", .buildOutput, 944 * mb),
                go("pebble/build", .buildOutput, 472 * mb), go("thistle/build", .buildOutput, 236 * mb),
                go("quarry/node_modules", .dependencies, 114 * mb), go("wren/node_modules", .dependencies, 16 * mb),
            ]
        }
        return slop + kept
    }

    /// ScanReport and Receipt have no public initialisers, so demo data goes through their Codable form.
    static func report(_ scenario: String) -> ScanReport {
        let now = Date().timeIntervalSinceReferenceDate
        let enc = JSONEncoder()
        let list = try! JSONSerialization.jsonObject(with: enc.encode(findings(scenario)))
        let obj: [String: Any] = ["startedAt": now - 2, "finishedAt": now, "findings": list]
        return try! JSONDecoder().decode(ScanReport.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    static func receipt(for report: ScanReport) -> Receipt {
        func line(_ f: Finding) -> [String: Any] {
            ["path": f.item.path, "kind": f.item.kind.rawValue, "name": f.item.displayName,
             "bytes": f.item.bytes, "note": f.verdict.reason ?? f.item.kind.explanation]
        }
        let obj: [String: Any] = [
            "id": "demo", "trigger": "button", "at": Date().timeIntervalSinceReferenceDate,
            "removed": report.removable.map(line), "kept": report.kept.map(line), "failed": [],
            "freeBefore": 181_000_000_000, "freeAfter": 181_000_000_000 + report.removableBytes,
        ]
        return try! JSONDecoder().decode(Receipt.self, from: JSONSerialization.data(withJSONObject: obj))
    }
}

extension AppModel {
    func demoScan(_ scenario: String) {
        let seconds = options.scanSeconds
        Task { @MainActor in
            let steps = ["Looking for agent sessions", "Walking your projects", "Checking what git tracks", "Measuring"]
            for s in steps {
                status = s
                try? await Task.sleep(for: .seconds(seconds / Double(steps.count)))
            }
            report = Demo.report(scenario)
            phase = .ready
            generation += 1
        }
        if let d = options.autoLedger, report == nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(d))
                showLedger = true
            }
        }
        if let d = options.autoClear, report == nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds + d))
                clear()
            }
        }
    }

    /// Plays a clear without removing anything: items "go" one by one over clearSeconds.
    func demoClear(_ report: ScanReport) {
        let items = report.removable.sorted { $0.item.bytes > $1.item.bytes }
        let seconds = options.clearSeconds
        Task { @MainActor in
            for f in items {
                currentItem = f.item.displayName
                try? await Task.sleep(for: .seconds(seconds / Double(max(1, items.count))))
                clearedBytes += f.item.bytes
            }
            receipt = Demo.receipt(for: report)
            currentItem = ""
            phase = .done
        }
    }
}
