import Foundation

/// What kind of leftover an item is. Drives which rules apply and how it is removed.
public enum SlopKind: String, Codable, Sendable, CaseIterable {
    case buildOutput        // build/, dist/, .next/, DerivedData/, .gradle/ inside a project
    case dependencies       // node_modules/
    case rustBuild          // target/ beside Cargo.toml or pom.xml
    case swiftBuild         // .build/ beside Package.swift
    case unityLibrary       // Library/ beside Unity ProjectSettings
    case xcodeDerivedData   // ~/Library/Developer/Xcode/DerivedData/<project>
    case toolCache          // npm, Gradle, pip, CocoaPods, SwiftPM, Homebrew...
    case simulator          // an iOS/watchOS/tvOS/visionOS simulator's data
    case worktree           // a git worktree an agent made and left
    case oldSymbols         // crash symbols for an older build, saved per build number

    public var label: String {
        switch self {
        case .buildOutput: return "Build output"
        case .dependencies: return "Installed packages"
        case .rustBuild: return "Compiled build"
        case .swiftBuild: return "Swift build"
        case .unityLibrary: return "Unity cache"
        case .xcodeDerivedData: return "Xcode build cache"
        case .toolCache: return "Download cache"
        case .simulator: return "Simulator"
        case .worktree: return "Extra checkout"
        case .oldSymbols: return "Old crash symbols"
        }
    }

    /// One plain sentence: what it is and how it comes back.
    public var explanation: String {
        switch self {
        case .buildOutput: return "Files a build tool made from your code. The next build makes them again."
        case .dependencies: return "Packages downloaded for a project you have not touched in a while. One install brings them back."
        case .rustBuild: return "Compiled output from Rust or Java builds. The next build makes it again."
        case .swiftBuild: return "Compiled output from Swift Package Manager. The next build makes it again."
        case .unityLibrary: return "Unity's import cache. Unity rebuilds it the next time you open the project."
        case .xcodeDerivedData: return "Xcode's saved build steps for one project. Xcode remakes them on the next build."
        case .toolCache: return "Copies of downloads a tool keeps in case it needs them again. It downloads them again when needed."
        case .simulator: return "Apps and data on a stock simulator nobody has started in a month. It resets to a fresh device; test runs reinstall the app."
        case .worktree: return "A second checkout of a repo that an agent made. Its branch and commits stay; only the folder goes."
        case .oldSymbols: return "Crash symbols for an older build. This project is set to send a copy with each upload, and the newest builds keep theirs here."
        }
    }
}

public enum SimState: String, Codable, Sendable { case shutdown, booted, other }

public struct SlopItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String { udid.map { "sim:\($0)" } ?? path }
    public let path: String
    public let kind: SlopKind
    public var bytes: Int64
    /// Folder holding the project's manifest, when there is one.
    public var project: String?
    /// Simulator only.
    public var udid: String?
    public var simName: String?
    public var simState: SimState?
    public var simIsStock: Bool?
    public var simLastBooted: Date?

    public init(path: String, kind: SlopKind, bytes: Int64 = 0, project: String? = nil,
                udid: String? = nil, simName: String? = nil, simState: SimState? = nil, simIsStock: Bool? = nil,
                simLastBooted: Date? = nil) {
        self.path = path; self.kind = kind; self.bytes = bytes; self.project = project
        self.udid = udid; self.simName = simName; self.simState = simState; self.simIsStock = simIsStock; self.simLastBooted = simLastBooted
    }

    public var displayName: String {
        if let simName { return simName }
        // Name the project, not just the folder: "Harbor/android/app/build"
        // says where it is, "app/build" does not. Generic parents get skipped.
        let parts = URL(fileURLWithPath: path).pathComponents
        let generic: Set<String> = ["app", "android", "ios", "platforms", "apps", "clients", "web", "packages",
                                    "backend", "crates", "outputs", "worktrees", ".codex", ".claude", ".worktrees", "src"]
        var out = [parts.last ?? path]
        var i = parts.count - 2
        while i > 0 {
            out.insert(parts[i], at: 0)
            if !generic.contains(parts[i].lowercased()) { break }
            i -= 1
        }
        return out.joined(separator: "/")
    }
}

public enum Verdict: Codable, Sendable, Hashable {
    case removable
    case kept(String)

    public var isRemovable: Bool { if case .removable = self { return true }; return false }
    public var reason: String? { if case .kept(let r) = self { return r }; return nil }
}

public struct Finding: Codable, Sendable, Hashable, Identifiable {
    public var id: String { item.id }
    public var item: SlopItem
    public var verdict: Verdict
    public init(item: SlopItem, verdict: Verdict) { self.item = item; self.verdict = verdict }
}

public struct ScanReport: Codable, Sendable {
    public let startedAt: Date
    public let finishedAt: Date
    public let findings: [Finding]
    public var removable: [Finding] { findings.filter { $0.verdict.isRemovable } }
    public var kept: [Finding] { findings.filter { !$0.verdict.isRemovable } }
    public var removableBytes: Int64 { removable.reduce(0) { $0 + $1.item.bytes } }
    public var keptBytes: Int64 { kept.reduce(0) { $0 + $1.item.bytes } }
}

/// A running coding agent and the folder it is working in.
public struct AgentSession: Codable, Sendable, Hashable {
    public let agent: String
    public let pid: Int32
    public let cwd: String
    public init(agent: String, pid: Int32, cwd: String) { self.agent = agent; self.pid = pid; self.cwd = cwd }
}

public enum Format {
    public static func bytes(_ n: Int64) -> String {
        let gb = Double(n) / 1_000_000_000
        if gb >= 10 { return String(format: "%.0f GB", gb) }
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        let mb = Double(n) / 1_000_000
        if mb >= 1 { return String(format: "%.0f MB", mb) }
        return "\(n / 1000) KB"
    }
}
