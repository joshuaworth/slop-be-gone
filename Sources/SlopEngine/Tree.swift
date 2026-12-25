import Darwin
import Foundation

/// Walks a folder without following links and without leaving its disk.
enum Tree {
    struct Entry {
        let path: String
        let name: String
        let level: Int
        let isFolder: Bool
        /// True on the way back out of a folder.
        let isLeaving: Bool
        let modified: Date
        let device: dev_t
    }
    enum Step { case go, skip, stop }

    /// Returns false when any part could not be read.
    static func walk(_ root: String, _ visit: (Entry) -> Step) -> Bool {
        guard let copy = strdup(root) else { return false }
        defer { free(copy) }
        var paths: [UnsafeMutablePointer<CChar>?] = [copy, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return false }
        defer { fts_close(fts) }
        errno = 0
        while let e = fts_read(fts) {
            let info = Int32(e.pointee.fts_info)
            if info == FTS_DNR || info == FTS_ERR || info == FTS_NS || info == FTS_DC { return false }
            guard let st = e.pointee.fts_statp?.pointee else { return false }
            let path = String(cString: e.pointee.fts_path)
            let entry = Entry(path: path, name: (path as NSString).lastPathComponent, level: Int(e.pointee.fts_level),
                              isFolder: info == FTS_D || info == FTS_DP, isLeaving: info == FTS_DP,
                              modified: Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec)), device: st.st_dev)
            switch visit(entry) {
            case .go: break
            case .skip: fts_set(fts, e, FTS_SKIP)
            case .stop: return true
            }
            errno = 0
        }
        return errno == 0
    }

    /// A real folder, not a link to one.
    static func isRealFolder(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    /// Has anything a person or an agent would edit changed since `cutoff`? Nil when that cannot be told.
    static func sourceChanged(in root: String, since cutoff: Date) -> Bool? {
        var changed = false, seen = 0
        let ok = walk(root) { e in
            if e.isLeaving || e.level == 0 { return .go }
            if e.name == ".DS_Store" { return .go }
            if e.isFolder { return e.name == ".git" || SafetyRules.regenerableNames.contains(e.name) ? .skip : .go }
            seen += 1
            if e.modified > cutoff { changed = true; return .stop }
            return seen > 500_000 ? .stop : .go
        }
        if changed { return true }
        return ok && seen <= 500_000 ? false : nil
    }
}

/// Looks through everything that is about to go, for what a rebuild cannot give back: the
/// exact build that shipped, the symbols that decode its crashes, keys, and other people's work.
enum Contents {
    static let shipped = [".xcarchive", ".ipa", ".aab", ".dsym.zip", ".dmg", ".pkg"]
    static let shippedFolders: Set<String> = ["dSYMs", "releases", "archives"]
    static let keys = [".jks", ".keystore", ".p12", ".pfx", ".p8", ".pem", ".key", ".mobileprovision", ".provisionprofile", ".cer", ".crt",
                       "id_rsa", "id_ed25519", "id_ecdsa"]
    /// Every build for a device carries these copies; they are not the originals.
    static let harmlessKeys: Set<String> = ["embedded.mobileprovision", "embedded.provisionprofile", "cacert.pem"]

    /// Folders a package manager or compiler fills by itself. Packages ship sample keys and
    /// their own repos, and an install brings those back.
    static func isFetched(_ name: String, _ kind: SlopKind, level: Int) -> Bool {
        switch name {
        case "node_modules", "Pods", "_deps", "SourcePackages", "PackageCache": return true
        case "checkouts", "repositories": return kind == .swiftBuild || kind == .xcodeDerivedData
        case "out": return kind == .rustBuild && level >= 4      // target/debug/build/<crate>/out
        default: return false
        }
    }

    /// Why this folder must stay, or nil when nothing in it stands in the way.
    static func reasonToKeep(_ root: String, kind: SlopKind, changedSince cutoff: Date, recent: String) -> String? {
        var why: String?, device: dev_t?
        var fetchedAt: Int?, productsAt: Int?, halfwayAt: Int?
        let ok = Tree.walk(root) { e in
            if e.isLeaving {
                if fetchedAt == e.level { fetchedAt = nil }
                if productsAt == e.level { productsAt = nil }
                if halfwayAt == e.level { halfwayAt = nil }
                return .go
            }
            if let d = device, d != e.device { why = "Another disk is mounted inside it."; return .stop }
            device = e.device
            if e.modified > cutoff { why = recent; return .stop }
            if e.level == 0 { return .go }

            switch kind {
            case .toolCache, .worktree, .oldSymbols, .simulator: return .go
            case .dependencies:
                // node_modules/x/.git or node_modules/@scope/x/.git: somebody cloned a package here to work on it.
                if e.name == ".git", e.level <= 3 { why = "Holds another git repo."; return .stop }
                return .go
            default: break
            }

            if fetchedAt != nil { return .go }
            let low = e.name.lowercased()
            if e.isFolder {
                if isFetched(e.name, kind, level: e.level) { fetchedAt = e.level; return .go }
                if halfwayAt == nil, low == "intermediates" || low == "intermediates.noindex" { halfwayAt = e.level }
                if productsAt == nil, low == "products" || low.hasPrefix("debug") || low.hasSuffix("simulator") { productsAt = e.level }
            }
            if e.name == ".git" { why = "Holds another git repo."; return .stop }
            if !harmlessKeys.contains(low), keys.contains(where: low.hasSuffix) {
                why = "Holds a signing key or certificate (\(e.name))."; return .stop
            }
            if low == ".env" || (low.hasPrefix(".env.") && ![".env.example", ".env.sample", ".env.template"].contains(low)) {
                why = "Holds local settings (\(e.name))."; return .stop
            }
            // Halfway files of a build: finished packages still count in there, loose parts do not.
            if halfwayAt != nil {
                if shipped.contains(where: low.hasSuffix) { why = "Holds a shipped build or crash symbols (\(e.name))."; return .stop }
                return .go
            }
            // Swift and Xcode make fresh symbols for everyday builds; elsewhere they may belong to a shipped one.
            let everydaySymbols = kind == .swiftBuild || kind == .xcodeDerivedData
            if shipped.contains(where: low.hasSuffix)
                || (low.hasSuffix(".dsym") && !everydaySymbols)
                || (low.hasSuffix(".app") && productsAt == nil && kind != .xcodeDerivedData)
                || low == "mapping.txt"       // decodes the crashes of a shipped Android build
                || (low.hasSuffix(".apk") && low.contains("release"))
                || (kind == .buildOutput && e.isFolder && shippedFolders.contains(e.name)) {
                why = "Holds a shipped build or crash symbols (\(e.name))."; return .stop
            }
            return .go
        }
        return why ?? (ok ? nil : "Part of it could not be read.")
    }
}
