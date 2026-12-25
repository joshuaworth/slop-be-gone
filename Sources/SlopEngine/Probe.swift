import Darwin
import Foundation

/// Everything the engine asks the live system. Tests swap in a fake.
public protocol SystemProbe: Sendable {
    func agentSessions() -> [AgentSession]
    func runningBuildTool() -> String?
    /// Both of the above from one look at the system, and whether that look worked.
    func context() -> JudgeContext
    func simulators() -> [SlopItem]
    func freeBytes() -> Int64
    func diskUsage(_ path: String) -> Int64
}

extension SystemProbe {
    public func context() -> JudgeContext { JudgeContext(sessions: agentSessions(), buildTool: runningBuildTool()) }
}

public struct LiveProbe: SystemProbe {
    public static let agentProcessNames = ["claude", "codex", "Cursor", "Windsurf", "gemini", "aider", "opencode",
                                           "cursor-agent", "copilot", "goose", "qwen"]
    public static let buildProcessNames = ["xcodebuild", "swift-build", "swift-frontend", "cargo", "rustc",
                                           "ninja", "gradle", "ibtool", "actool", "make", "cmake", "go",
                                           "npm", "pnpm", "yarn", "bun", "uv", "pod", "pip", "pip3", "brew",
                                           "SWBBuildService", "XCBBuildService"]

    public init() {}

    public func agentSessions() -> [AgentSession] { context().sessions }
    public func runningBuildTool() -> String? { context().buildTool }

    /// Every process an agent started counts as the agent. Agents usually sit
    /// in one folder and run shells and builds in another, so the agent's own
    /// working folder alone misses where the work is happening. A running
    /// build tool claims the folder it builds in, whoever started it.
    public func context() -> JudgeContext {
        let ps = Shell.run("/bin/ps", ["-axo", "pid=,ppid=,comm="])
        let full = Shell.run("/bin/ps", ["-axo", "pid=,args="])
        guard ps.status == 0, full.status == 0 else { return JudgeContext(isBlind: true) }
        var args: [Int32: String] = [:]
        for line in full.out.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2, let pid = Int32(parts[0]) { args[pid] = String(parts[1]) }
        }
        var parent: [Int32: Int32] = [:], comm: [Int32: String] = [:]
        for line in ps.out.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]), let pp = Int32(parts[1]) else { continue }
            parent[pid] = pp; comm[pid] = Self.program(comm: String(parts[2]), args: args[pid] ?? "")
        }
        // ps always lists at least itself, so an empty table means the look failed.
        guard !parent.isEmpty else { return JudgeContext(isBlind: true) }
        var isBlind = false
        let sessions = Self.sessions(parent: parent, comm: comm) { pids in
            var out: [Int32: String] = [:]
            let named = Set((Self.agentProcessNames + Self.buildProcessNames).map { $0.lowercased() })
            for pid in pids {
                if let dir = Self.workingFolder(pid) { out[pid] = dir; continue }
                // Finished since the look is fine. Still running with a folder nobody can read is not.
                let isNamed = named.contains(((comm[pid] ?? "") as NSString).lastPathComponent.lowercased())
                if isNamed, kill(pid, 0) == 0 || errno == EPERM { isBlind = true }
            }
            return out
        }
        let running = Set(comm.filter { Self.isBusy($0.value, args: args[$0.key] ?? "") }.values.map { ($0 as NSString).lastPathComponent })
        return JudgeContext(sessions: sessions, buildTool: Self.buildProcessNames.first(where: running.contains), isBlind: isBlind,
                            places: Self.places(parent: parent, comm: comm) + Self.startupPlaces(home: NSHomeDirectory()))
    }

    /// Script package managers also run servers that stay up for days. Those hold their own
    /// folder, but only an install or a build should hold the shared caches.
    static func isBusy(_ program: String, args: String) -> Bool {
        guard ["npm", "pnpm", "yarn", "bun", "uv"].contains((program as NSString).lastPathComponent) else { return true }
        let words = args.split(separator: " ").dropFirst().prefix(4).map(String.init)
        if words.isEmpty { return true }     // plain "yarn" installs
        return !Set(words).isDisjoint(with: ["install", "i", "ci", "add", "update", "upgrade", "build", "sync", "remove", "pip"])
    }

    /// Where every running program sits, and which file it runs.
    static func places(parent: [Int32: Int32], comm: [Int32: String]) -> [Place] {
        // Not this program or the terminal it was started from.
        var own: Set<Int32> = [], p: Int32? = getpid()
        while let cur = p, cur > 1, own.insert(cur).inserted { p = parent[cur] }
        var out: Set<Place> = []
        for pid in parent.keys where !own.contains(pid) {
            let name = ((comm[pid] ?? "") as NSString).lastPathComponent
            let dir = workingFolder(pid)
            if let dir, dir != "/" { out.insert(Place(path: dir, program: name, isWorkingFolder: true)) }
            var buffer = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(pid, &buffer, 4096) > 0 { out.insert(Place(path: String(cString: buffer), program: name, isWorkingFolder: false)) }
            // "node /somewhere/app/server.js" works for that app wherever it was started.
            if let script = arguments(pid).dropFirst().first(where: { !$0.hasPrefix("-") }), script.hasPrefix("/"),
               FileManager.default.fileExists(atPath: script) {
                out.insert(Place(path: (script as NSString).deletingLastPathComponent, program: name, isWorkingFolder: true))
            }
        }
        return Array(out)
    }

    /// Programs set to start by themselves, which may not be running at this moment.
    static func startupPlaces(home: String, system: [String] = ["/Library/LaunchAgents", "/Library/LaunchDaemons"]) -> [Place] {
        var out: Set<Place> = []
        for folder in [(home as NSString).appendingPathComponent("Library/LaunchAgents")] + system {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where f.hasSuffix(".plist") {
                guard let data = FileManager.default.contents(atPath: (folder as NSString).appendingPathComponent(f)),
                      let job = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
                let name = "A startup item (\((f as NSString).deletingPathExtension))"
                let words = [job["Program"] as? String].compactMap { $0 } + (job["ProgramArguments"] as? [String] ?? [])
                // sh -c "cd /somewhere && ./run" hides its folder inside one argument.
                let hidden = words.filter { $0.contains(" ") }.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: " \"';&|()=<>\n\t")) }
                for path in hidden where path.hasPrefix("/") { out.insert(Place(path: path, program: name, isWorkingFolder: true)) }
                for path in words where path.hasPrefix("/") {
                    out.insert(Place(path: path, program: name, isWorkingFolder: false))
                    out.insert(Place(path: (path as NSString).deletingLastPathComponent, program: name, isWorkingFolder: true))
                }
                if let dir = job["WorkingDirectory"] as? String { out.insert(Place(path: dir, program: name, isWorkingFolder: true)) }
            }
        }
        return Array(out)
    }

    /// The exact arguments a program was started with, spaces and all.
    static func arguments(_ pid: Int32) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var raw = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &raw, &size, nil, 0) == 0, size > 4 else { return [] }
        // Layout: the count, the program's path, padding zeros, then each argument ending in a zero.
        let count = raw.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var i = 4
        while i < size, raw[i] != 0 { i += 1 }
        while i < size, raw[i] == 0 { i += 1 }
        var out: [String] = []
        while out.count < count, i < size {
            let end = raw[i..<size].firstIndex(of: 0) ?? size
            out.append(String(decoding: raw[i..<end], as: UTF8.self)); i = end + 1
        }
        return out
    }

    static func workingFolder(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// The tool a process really is. Many agents and package managers are scripts, so ps
    /// calls them "node" or "python"; Claude Code's program file is named after its version;
    /// Gradle is "java".
    static func program(comm: String, args: String) -> String {
        if comm.contains("/claude/versions/") { return "claude" }
        let base = (comm as NSString).lastPathComponent.lowercased()
        if base == "java" { return args.contains("org.gradle") ? "gradle" : comm }
        guard ["node", "bun", "deno", "ruby", "bash", "sh", "zsh"].contains(base) || base.hasPrefix("python") else { return comm }
        let known = Set((agentProcessNames + buildProcessNames).map { $0.lowercased() })
        // The script is the first thing after the interpreter that is not a flag.
        guard let script = args.split(separator: " ").dropFirst().first(where: { !$0.hasPrefix("-") }) else { return comm }
        let parts = script.lowercased().split(separator: "/").map { ($0 as Substring).replacingOccurrences(of: ".js", with: "").replacingOccurrences(of: ".mjs", with: "") }
        if let last = parts.last {
            let name = last.replacingOccurrences(of: "-cli", with: "")
            if known.contains(name) { return name }
        }
        // node .../node_modules/@google/gemini-cli/dist/index.js
        if let i = parts.lastIndex(of: "node_modules") {
            for p in parts[(i + 1)...].prefix(2) {
                let name = p.replacingOccurrences(of: "-cli", with: "").replacingOccurrences(of: "-code", with: "")
                if known.contains(name) { return name }
            }
        }
        return comm
    }

    static func sessions(parent: [Int32: Int32], comm: [Int32: String],
                         cwds: ([Int32]) -> [Int32: String]) -> [AgentSession] {
        let agents = Set(agentProcessNames.map { $0.lowercased() })
        let builds = Set(buildProcessNames)
        func base(_ pid: Int32) -> String { ((comm[pid] ?? "") as NSString).lastPathComponent }
        var owner: [Int32: String] = [:]
        for pid in parent.keys {
            // Walk up to the nearest agent ancestor.
            var p: Int32? = pid, hops = 0
            while let cur = p, cur > 1, hops < 64 {
                if agents.contains(base(cur).lowercased()) { owner[pid] = base(cur).lowercased(); break }
                p = parent[cur]; hops += 1
            }
            if owner[pid] == nil, builds.contains(base(pid)) { owner[pid] = base(pid) }
        }
        guard !owner.isEmpty else { return [] }
        let found = cwds(Array(owner.keys))
        var seen = Set<String>(), out: [AgentSession] = []
        for (pid, dir) in found.sorted(by: { $0.key < $1.key }) where dir != "/" {
            let agent = builds.contains(base(pid)) && owner[pid] == base(pid) ? base(pid) : owner[pid]!
            if seen.insert(agent + "|" + dir).inserted { out.append(AgentSession(agent: agent, pid: pid, cwd: dir)) }
        }
        return out
    }

    public func simulators() -> [SlopItem] {
        let types = Shell.run("/usr/bin/xcrun", ["simctl", "list", "devicetypes", "-j"])
        let devices = Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"])
        guard types.status == 0, devices.status == 0 else { return [] }
        return Simulators.parse(deviceTypesJSON: Data(types.out.utf8), devicesJSON: Data(devices.out.utf8))
    }

    public func freeBytes() -> Int64 {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let n = v?.volumeAvailableCapacityForImportantUsage, n > 0 { return n }
        return Int64(v?.volumeAvailableCapacity ?? 0)
    }

    /// Allocated size on disk, the number that actually comes back when it is removed.
    public func diskUsage(_ path: String) -> Int64 {
        let r = Shell.run("/usr/bin/du", ["-sk", path])
        guard let first = r.out.split(whereSeparator: { $0 == "\t" || $0 == " " }).first, let kb = Int64(first) else { return 0 }
        return kb * 1024
    }
}

public enum Simulators {
    struct DeviceType: Decodable { let identifier: String; let name: String }
    struct DeviceTypes: Decodable { let devicetypes: [DeviceType] }
    struct Device: Decodable {
        let udid: String; let name: String; let state: String
        let deviceTypeIdentifier: String?; let dataPath: String?; let isAvailable: Bool?
        let lastUsedAt: String?
    }
    struct Devices: Decodable { let devices: [String: [Device]] }

    /// A stock device is one whose name still equals its hardware type
    /// ("iPhone 17 Pro"). Anything renamed was named on purpose.
    public static func parse(deviceTypesJSON: Data, devicesJSON: Data) -> [SlopItem] {
        guard let types = try? JSONDecoder().decode(DeviceTypes.self, from: deviceTypesJSON),
              let devs = try? JSONDecoder().decode(Devices.self, from: devicesJSON) else { return [] }
        let stockName = Dictionary(types.devicetypes.map { ($0.identifier, $0.name) }, uniquingKeysWith: { a, _ in a })
        var items: [SlopItem] = []
        for (_, list) in devs.devices.sorted(by: { $0.key < $1.key }) {
            for d in list {
                guard let dataPath = d.dataPath else { continue }
                let state: SimState = d.state == "Shutdown" ? .shutdown : d.state == "Booted" ? .booted : .other
                let stock = d.deviceTypeIdentifier.flatMap { stockName[$0] } == d.name
                items.append(SlopItem(path: dataPath, kind: .simulator, udid: d.udid, simName: d.name,
                                      simState: state, simIsStock: stock,
                                      simLastBooted: d.lastUsedAt.flatMap { ISO8601DateFormatter().date(from: $0) }))
            }
        }
        return items
    }
}
