import Foundation
import SlopEngine

let usage = """
usage: slopbegone scan  [--root DIR]... [--no-global] [--json]
       slopbegone clear --yes [--root DIR]... [--no-global]

  --root DIR    look only in this folder (repeat for more). Skips shared caches and simulators.
  --no-global   skip shared caches and simulators
  --json        print the scan as JSON
"""

/// Anything not understood stops the run. A typo must never widen what gets cleared.
func stop(_ why: String) -> Never {
    FileHandle.standardError.write(Data((why + "\n\n" + usage + "\n").utf8))
    exit(64)
}

let args = Array(CommandLine.arguments.dropFirst())
if args.contains("--help") || args.contains("-h") { print(usage); exit(0) }
guard let command = args.first else { stop("Say scan or clear.") }
guard command == "scan" || command == "clear" else { stop("Unknown command: \(command)") }
var roots: [String] = []
var json = false, yes = false, noGlobal = false
var i = 1
while i < args.count {
    switch args[i] {
    case "--json" where command == "scan": json = true
    case "--yes" where command == "clear": yes = true
    case "--no-global": noGlobal = true
    case "--root":
        i += 1
        guard i < args.count, !args[i].isEmpty, !args[i].hasPrefix("--") else { stop("--root needs a folder.") }
        let path = URL(fileURLWithPath: (args[i] as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL.path
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { stop("No such folder: \(args[i])") }
        roots.append(path)
    default: stop("Unknown option: \(args[i])")
    }
    i += 1
}
let scanner = Scanner(roots: roots.isEmpty ? nil : roots, includeGlobal: roots.isEmpty && !noGlobal)
let err = FileHandle.standardError

@Sendable func say(_ s: String) { err.write(Data((s + "\n").utf8)) }

let report = scanner.scan(progress: { say("  \($0)...") })
if command == "scan" && json {
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
    FileHandle.standardOutput.write(try enc.encode(report))
    exit(0)
}
print("\nSlop found: \(Format.bytes(report.removableBytes)) in \(report.removable.count) items")
for f in report.removable {
    print("  \(Format.bytes(f.item.bytes).padding(toLength: 8, withPad: " ", startingAt: 0))  \(f.item.kind.label): \(f.item.path)")
}
print("\nKept safe: \(Format.bytes(report.keptBytes)) in \(report.kept.count) items")
var byReason: [String: (Int, Int64)] = [:]
for f in report.kept { let r = f.verdict.reason ?? ""; byReason[r, default: (0, 0)].0 += 1; byReason[r, default: (0, 0)].1 += f.item.bytes }
for (reason, (n, b)) in byReason.sorted(by: { $0.value.1 > $1.value.1 }) {
    print("  \(Format.bytes(b).padding(toLength: 8, withPad: " ", startingAt: 0))  \(n) x \(reason)")
}
print(String(format: "\nScan took %.1f s", report.finishedAt.timeIntervalSince(report.startedAt)))

if command == "clear" {
    guard yes else { print("\nNothing removed. Run again with --yes to clear the slop."); exit(0) }
    let receipt = Clearer().clear(report.findings, trigger: "command line", progress: { say("  \($0)") })
    let path = try? ReceiptStore().save(receipt)
    print("\nCleared \(Format.bytes(receipt.freedBytes)) in \(receipt.removed.count) items. \(receipt.failed.count) failed.")
    for f in receipt.failed { print("  FAILED \(f.path): \(f.note)") }
    if let path { print("Receipt: \(path.path)") }
}
