import Foundation
import Darwin

// ── 空间构成拆解与「这是什么」语义解释 ──
//
// 为什么要有这一层：以前 MCP 只答「知识库里哪些缓存能删」（scan_disk，常常只占用户数据
// 的零头），而 360 GB 的大头只给一个壳目录名 + tier/unknown。用户真正先问的是
// 「这几十 G 到底是什么、谁产生的、里面装的是什么」，删不删是人看完之后再判断的。
//
// 本模块做两件事，并且刻意把两件事分开：
// 1. 单趟物理遍历一棵子树（口径与 dirSizeReport 完全一致：跳软链、跨卷、.Trash、
//    硬链接 dev+ino 去重、st_blocks×512 物理字节），顺手累计最多 maxDepth 层目录节点、
//    每个节点的扩展名构成、直接子项大小 Top 和最大几个文件，不二次扫盘。
// 2. 给每个位置解释「是什么」（what / origin / category），解释来源分两种：
//    知识库命中用词条英文译文（whatSource=knowledge_base）；知识库不认识时走结构画像
//    （App 包名/中文名归属、容器映射、device.plist 模拟器名、文件类型构成、子项构成），
//    whatSource=inferred_profile，tier 仍是 unknown，绝不把「不认识」说成「安全」。
//
// 注意：面向 agent 的字符串字面量一律英文（l10n 闸门只收中文 key，英文不写词表）。

// MARK: - 已安装 App 索引（bundle id、中文/英文文件名、token 匹配）

public struct InstalledAppInfo {
    public let bundleId: String
    public let name: String
    public let tokens: Set<String>

    public init(bundleId: String, name: String, tokens: Set<String>) {
        self.bundleId = bundleId
        self.name = name
        self.tokens = tokens
    }
}

public final class InstalledAppIndex {
    public let apps: [InstalledAppInfo]
    private let byBundleId: [String: InstalledAppInfo]
    private let tokenMap: [String: [InstalledAppInfo]]

    private static let _shared = InstalledAppIndex()
    public static var shared: InstalledAppIndex { _shared }

    private static let stopTokens: Set<String> = [
        "app", "mac", "macos", "desktop", "client", "data", "com", "net", "org", "io", "cn",
        "sh", "dev", "inc", "ltd", "llc", "studio", "team", "group", "support", "application",
        "folder", "files", "cache", "caches", "service", "helper", "agent", "cloud", "mobile",
    ]

    public static func tokens(of raw: String) -> Set<String> {
        let lowered = raw.lowercased()
        let parts = lowered.split(whereSeparator: { ch in
            guard let a = ch.asciiValue else { return false }
            let isDigit = a >= 48 && a <= 57
            let isLetter = (a >= 97 && a <= 122)
            return !(isDigit || isLetter)
        }).map(String.init)
        var out = Set<String>()
        for p in parts where p.count >= 4 && !stopTokens.contains(p) {
            out.insert(p)
        }
        // Non-ASCII names (e.g. CJK app names) are a single token too
        if raw.range(of: "\\p{Han}", options: .regularExpression) != nil {
            let hanTokens = raw.components(separatedBy: CharacterSet.alphanumerics.inverted)
            for t in hanTokens where t.count >= 2 { out.insert(t) }
        }
        return out
    }

    public init(searchDirs: [String]? = nil) {
        let fm = FileManager.default
        let home = homeDir()
        let dirs = searchDirs ?? [
            applicationsDir(), home.appendingPathComponent("Applications").path,
            "/Applications",
        ]
        var seenPath = Set<String>()
        var found: [InstalledAppInfo] = []
        for d in dirs {
            guard let kids = try? fm.contentsOfDirectory(atPath: d) else { continue }
            for k in kids.sorted() where k.hasSuffix(".app") {
                let full = (d as NSString).appendingPathComponent(k)
                guard seenPath.insert(full).inserted else { continue }
                let infoPath = (full as NSString).appendingPathComponent("Contents/Info.plist")
                guard let plist = NSDictionary(contentsOfFile: infoPath) as? [String: Any] else { continue }
                let bid = (plist["CFBundleIdentifier"] as? String) ?? ""
                let fileName = (k as NSString).deletingPathExtension
                var name = fileName
                if let disp = plist["CFBundleDisplayName"] as? String, !disp.isEmpty {
                    name = disp
                } else if let bn = plist["CFBundleName"] as? String, !bn.isEmpty, fileName.count < 3 {
                    name = bn
                }
                // Finder 显示名常与 .app 文件名不同；优先给容易认的名字
                var tk = Self.tokens(of: bid).union(Self.tokens(of: fileName))
                tk.formUnion(Self.tokens(of: name))
                found.append(InstalledAppInfo(bundleId: bid, name: name, tokens: tk))
            }
        }
        self.apps = found
        var map: [String: InstalledAppInfo] = [:]
        var tmap: [String: [InstalledAppInfo]] = [:]
        for a in found {
            let key = a.bundleId.lowercased()
            if !key.isEmpty { map[key] = a }
            for t in a.tokens {
                tmap[t, default: []].append(a)
            }
        }
        self.byBundleId = map
        self.tokenMap = tmap
    }

    public func lookup(bundleIdOrDir: String) -> InstalledAppInfo? {
        var id = bundleIdOrDir.lowercased()
        if id.hasPrefix("group.") { id = String(id.dropFirst(6)) }
        if let a = byBundleId[id] { return a }
        // Team-prefixed group container: HUAQ24HBR6.dev.orbstack -> drop 10-char team prefix
        let segs = id.split(separator: ".").map(String.init)
        if segs.count >= 3, segs[0].count == 10 {
            let rest = segs.dropFirst().joined(separator: ".")
            if let a = byBundleId[rest] { return a }
        }
        return nil
    }

    /// Match a folder name against installed apps by bundle id, app filename or distinctive tokens.
    /// Returns nil when ambiguous rather than guessing a wrong app.
    public func matchFolder(_ folder: String) -> InstalledAppInfo? {
        if let a = lookup(bundleIdOrDir: folder) { return a }
        let compactKey = folder.lowercased().replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
        if compactKey.count >= 4 {
            let direct = apps.filter { a in
                let n = a.name.lowercased().replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "-", with: "")
                return !n.isEmpty && (a.bundleId.isEmpty == false || n.count >= 4) && n == compactKey
            }
            if direct.count == 1 { return direct[0] }
            if direct.count > 1 {
                return direct.sorted { $0.bundleId < $1.bundleId }.first
            }
        }
        let ft = Self.tokens(of: folder)
        guard !ft.isEmpty else { return nil }
        var scores: [String: (Int, InstalledAppInfo)] = [:]
        for t in ft {
            for a in tokenMap[t] ?? [] {
                let key = a.bundleId.isEmpty ? a.name : a.bundleId
                scores[key] = ((scores[key]?.0 ?? 0) + 1, a)
            }
        }
        let ranked = scores.values.sorted { $0.0 > $1.0 }
        guard let best = ranked.first else { return nil }
        if ranked.count > 1 && ranked[1].0 == best.0 { return nil }  // tie -> ambiguous, do not guess
        return best.1
    }

    /// Walk path components from specific to general to find which installed app owns it.
    public func ownerApp(forPath path: String) -> InstalledAppInfo? {
        let comps = path.split(separator: "/").map(String.init)
        // Check container / application support / caches bundle-name segments first
        for i in 0..<comps.count {
            let seg = comps[i]
            if seg == "Containers" || seg == "Group Containers" || seg == "Application Support"
                || seg == "Caches" || seg == "Logs" {
                if i + 1 < comps.count {
                    if let a = matchFolder(comps[i + 1]) { return a }
                }
            }
        }
        // Only reverse-DNS bundle-id segments — never arbitrary user folder names
        // (matching generic ancestors like "Desktop" caused false ".desktop" app ownership).
        for seg in comps.reversed() where seg.contains(".") && !seg.hasSuffix(".app") {
            if let a = lookup(bundleIdOrDir: seg) { return a }
        }
        return nil
    }
}

// MARK: - 文件类型归类

public func extensionGroupName(for ext: String) -> String {
    switch ext.lowercased() {
    case "mp4", "mov", "m4v", "mkv", "avi", "ts", "m2ts", "flv", "webm", "qsv", "wmv":
        return "video files"
    case "mp3", "m4a", "wav", "flac", "aac", "ogg", "caf":
        return "audio files"
    case "jpg", "jpeg", "png", "heic", "webp", "gif", "raw", "dng", "tiff", "psd":
        return "image files"
    case "zip", "tgz", "gz", "tar", "bz2", "xz", "7z", "rar":
        return "archives"
    case "dmg", "pkg", "iso", "ipa", "apk", "aab":
        return "installers/disk images"
    case "sqlite", "sqlite3", "db", "parquet":
        return "databases"
    case "log":
        return "log files"
    case "safetensors", "ckpt", "pt", "pth", "gguf", "onnx":
        return "model weights"
    case "dylib", "so", "a", "dll":
        return "shared libraries"
    case "json", "jsonl", "csv", "xml", "plist", "yaml", "yml", "toml", "md", "txt", "swift", "py", "js":
        return "text/code/config"
    default:
        return ext.isEmpty ? "extension-less files" : "." + ext.lowercased()
    }
}

public func fileMixSummary(extBytes: [String: Int64], totalBytes: Int64) -> (summary: String?, top: [BreakdownFileType]) {
    guard totalBytes > 0, !extBytes.isEmpty else { return (nil, []) }
    var groups: [String: Int64] = [:]
    var groupBestExt: [String: (ext: String, bytes: Int64)] = [:]
    for (ext, b) in extBytes where b > 0 {
        let g = extensionGroupName(for: ext)
        groups[g, default: 0] += b
        let cleanExt = ext.isEmpty ? "(none)" : "." + ext.lowercased()
        if b > (groupBestExt[g]?.bytes ?? 0) {
            groupBestExt[g] = (cleanExt, b)
        }
    }
    let ranked = groups.sorted { $0.value > $1.value }
    let top5 = ranked.prefix(5).map { pair -> BreakdownFileType in
        let pct = Int((Double(pair.value) / Double(totalBytes) * 100.0).rounded())
        return BreakdownFileType(label: pair.key, bytes: pair.value, percent: pct,
                                 sampleExt: groupBestExt[pair.key]?.ext ?? "")
    }
    let top3 = ranked.prefix(3).map { pair -> String in
        let pct = Int((Double(pair.value) / Double(totalBytes) * 100.0).rounded())
        return "\(pair.key) \(pct)%"
    }
    guard !top3.isEmpty else { return (nil, top5) }
    return ("Main contents by size: " + top3.joined(separator: ", ") + ".", top5)
}

// MARK: - 语义画像结果

public struct SemanticInfo {
    public let what: String
    public let category: String
    public let origin: String?
    public let ifDeleted: String?

    public init(what: String, category: String, origin: String?, ifDeleted: String?) {
        self.what = what
        self.category = category
        self.origin = origin
        self.ifDeleted = ifDeleted
    }
}

public enum SpaceExplainer {

    private static let toolFolders: [String: (origin: String?, what: String, cat: String)] = [
        ".gradle": ("Gradle", "Gradle build tool data — dependency artifact caches, wrapper distributions and downloaded JDKs.", "developer_dependencies"),
        ".gemini": ("Gemini / Antigravity CLI", "Gemini CLI / Antigravity agent data — task history and rollback backups, sessions, caches and bundled runtimes.", "tool_data"),
        ".workbuddy": ("WorkBuddy", "WorkBuddy data — workspace sessions, conversation transcripts, binaries/runtimes, plugins and backups.", "tool_data"),
        ".zcode": ("ZCode", "ZCode data — CLI session databases, recorded model calls, preinstalled tools (pandoc/libreoffice) and caches.", "tool_data"),
        ".qoder": ("Qoder", "Qoder data — per-project agent conversation/session records, caches and extensions.", "session_history"),
        ".openclaw": ("OpenClaw", "OpenClaw runtime data — sessions, workspace state, caches and logs.", "tool_data"),
        ".codex": ("OpenAI Codex CLI", "Codex CLI data — session logs, history and local state.", "session_history"),
        ".claude": ("Claude Code", "Claude Code data — project transcripts, sessions, todos and local state.", "session_history"),
        ".cache": (nilOrigin, "General user cache directory (~/.cache) — downloaded packages, model caches and tool caches rebuilt on demand.", "cache"),
        ".npm": ("npm", "npm download cache (_cacache and logs) — package tarballs cached for faster installs.", "cache"),
        ".cargo": ("Rust Cargo", "Cargo package registry and git checkout caches for Rust crates.", "developer_dependencies"),
        ".rustup": ("Rust toolchain", "Rust toolchain and target standard libraries managed by rustup.", "developer_toolchain"),
        ".android": ("Android SDK", "Android developer data — virtual device images (AVD) and emulator files.", "simulator"),
        ".docker": ("Docker", "Docker client configuration and CLI plugins.", "developer_toolchain"),
        ".local": ("Local user tools", "User-local binaries, Python/uv tool installs and share data (~/.local).", "developer_toolchain"),
        ".hermes": ("Hermes", "Hermes agent runtime data — sessions, task state, caches and logs.", "tool_data"),
    ]
    private static let nilOrigin: String? = nil

    private static func isDirFlag(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func simulatorDeviceInfo(_ deviceDir: String) -> (name: String, state: String)? {
        let plistPath = (deviceDir as NSString).appendingPathComponent("device.plist")
        guard let plist = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
              let name = plist["name"] as? String else { return nil }
        let stateRaw = (plist["state"] as? NSNumber)?.intValue ?? 0
        let state: String
        switch stateRaw {
        case 1: state = "shutdown"
        case 3: state = "booted/running"
        default: state = "state \(stateRaw)"
        }
        return (name, state)
    }

    /// Resolve the device.plist name/state for a path inside CoreSimulator/Devices/<UDID>.
    public static func simulatorDeviceLabel(path: String) -> (name: String, state: String)? {
        guard let range = path.range(of: "CoreSimulator/Devices/") else { return nil }
        let after = String(path[range.upperBound...])
        guard let uuid = after.split(separator: "/").first.map(String.init), !uuid.isEmpty else { return nil }
        let deviceDirPath = String(path[..<range.upperBound]) + uuid
        return simulatorDeviceInfo(deviceDirPath)
    }

    private static func isProjectRoot(_ path: String) -> Bool {
        let fm = FileManager.default
        for marker in [".git", "package.json", "pubspec.yaml", "Package.swift", "Cargo.toml", "pyproject.toml"] {
            if fm.fileExists(atPath: (path as NSString).appendingPathComponent(marker)) { return true }
        }
        return false
    }

    /// Describe what a path IS (independent of whether it may be deleted).
    /// `childHints` = (name, bytes, isDir) of largest direct children when already measured.
    public static func quickExplain(path: String, isDir: Bool, bytes: Int64,
                                    childHints: [(name: String, bytes: Int64, isDir: Bool)]? = nil,
                                    extBytes: [String: Int64]? = nil,
                                    appIndex: InstalledAppIndex = .shared) -> SemanticInfo {
        let fm = FileManager.default
        let comps = path.split(separator: "/").map(String.init)
        let lastName = URL(fileURLWithPath: path).lastPathComponent
        let lowerLast = lastName.lowercased()
        let home = homePath()
        let mix = extBytes.flatMap { fileMixSummary(extBytes: $0, totalBytes: bytes).summary }

        func hintText() -> String? {
            guard let ch = childHints, !ch.isEmpty else { return nil }
            let big = ch.filter { $0.bytes > 0 }.prefix(3)
            guard !big.isEmpty else { return nil }
            let parts = big.map { "\($0.name)" + (bytes > 0 ? " (\(humanShort($0.bytes)))" : "") }
            return "Largest items inside: " + parts.joined(separator: ", ") + "."
        }

        func appendContext(_ base: String) -> String {
            var s = base
            if let mix { s += " " + mix }
            if let h = hintText() { s += " " + h }
            return s
        }

        // 1. Single files
        if !isDir {
            let ext = (lastName as NSString).pathExtension.lowercased()
            if lowerLast == "data.img.raw" || path.contains("dev.orbstack") && ext == "raw" {
                return SemanticInfo(
                    what: appendContext("OrbStack Linux VM disk image (raw format) — physical disk blocks used by the Linux virtual machine and its containers."),
                    category: "virtual_machine", origin: "OrbStack", ifDeleted: nil)
            }
            if ext == "raw" || ext == "img" {
                return SemanticInfo(what: appendContext("Disk image file (\(lastName))."), category: "disk_image", origin: nil, ifDeleted: nil)
            }
            let label = extensionGroupName(for: ext)
            return SemanticInfo(what: appendContext("File '\(lastName)' — \(label)."), category: "file", origin: nil, ifDeleted: nil)
        }

        // 2. Specific recognizable layouts
        if let range = path.range(of: "CoreSimulator/Devices/") {
            let after = String(path[range.upperBound...])
            let uuid = after.split(separator: "/").first.map(String.init) ?? after
            let deviceDirPath = String(path[..<range.upperBound]) + uuid
            if let info = simulatorDeviceInfo(deviceDirPath) {
                let isDeviceRoot = after == uuid
                if !uuid.isEmpty {
                    let prefix = isDeviceRoot ? "" : "Item inside iOS simulator device '\(info.name)' (\(info.state)): "
                    return SemanticInfo(
                        what: appendContext("\(prefix)virtual iPhone/iPad simulator '<\(info.name)>' (\(info.state)) — simulated device disk holding its OS data, installed apps and app data."),
                        category: "simulator", origin: "Xcode Simulator",
                        ifDeleted: isDeviceRoot ? "Deleting this device removes the simulator and all apps/data inside it; a blank simulator can be created again in Xcode." : nil)
                }
            }
        }

        if let cr = path.range(of: "/OrbStack/docker/containers/") {
            let after = String(path[cr.upperBound...])
            let cname = after.split(separator: "/").first.map(String.init) ?? lastName
            let isRoot = after == cname
            let detail = isRoot
                ? "Docker container data folder for container '\(cname)' (managed by OrbStack) — writable layer/logs mounted from that container."
                : "Internal folder '\(lastName)' inside Docker container '\(cname)' writable layer (managed by OrbStack)."
            return SemanticInfo(
                what: appendContext(detail),
                category: "container_data", origin: "Docker / OrbStack",
                ifDeleted: "Container's writable data/logs are removed; database or service data inside that container is lost unless backed up by volumes.")
        }
        if path.hasPrefix(home + "/.workbuddy/") {
            let rel = String(path.dropFirst((home + "/.workbuddy/").count))
            let top = rel.split(separator: "/").first.map(String.init) ?? ""
            if top == "workspace" {
                return SemanticInfo(what: appendContext("WorkBuddy agent workspace files — files and intermediate outputs created during agent tasks in this machine's WorkBuddy workspaces (not conversation transcripts)."),
                                    category: "tool_data", origin: "WorkBuddy", ifDeleted: nil)
            }
            if top == "binaries" {
                return SemanticInfo(what: appendContext("WorkBuddy downloaded tool runtimes — managed binaries/runtimes fetched by WorkBuddy; re-downloaded when needed by tools."),
                                    category: "developer_toolchain", origin: "WorkBuddy", ifDeleted: nil)
            }
            if top == "projects" {
                return SemanticInfo(what: appendContext("WorkBuddy project session records — transcripts/metadata (.jsonl) of past WorkBuddy conversations grouped by project directory. This is conversation history."),
                                    category: "session_history", origin: "WorkBuddy",
                                    ifDeleted: "Past WorkBuddy conversation transcripts are lost (history in the app for those sessions disappears); current files on disk are untouched.")
            }
        }

        if path == home + "/OrbStack" || path.hasPrefix(home + "/OrbStack/") {
            return SemanticInfo(
                what: appendContext("OrbStack user data folder — Docker data, container storage and VM support files for the OrbStack Linux/Docker environment."),
                category: "virtual_machine", origin: "OrbStack",
                ifDeleted: "Contains Docker images/containers/volumes managed by OrbStack; removing it directly can break containers. Prefer Docker/orb prune for unused data.")
        }

        if path == "/private" || path == "/private/var" || path == "/private/var/folders" {
            return SemanticInfo(
                what: appendContext("macOS private runtime storage — system temp files, per-user $TMPDIR (T), per-app caches (C), code-signature clones (X), logs and system databases under /private/var."),
                category: "system_temp", origin: "macOS", ifDeleted: nil)
        }

        if path.contains("dev.orbstack") || path.contains("/OrbStack/data") {
            return SemanticInfo(
                what: appendContext("OrbStack virtual machine storage — the Linux VM disk (data.img.raw) and related VM files; every Docker container, image and named volume lives inside."),
                category: "virtual_machine", origin: "OrbStack",
                ifDeleted: "Removing the VM disk destroys all Docker containers, images and volumes inside OrbStack. Reclaim unused images with Docker/orb prune commands instead of deleting this folder.")
        }

        // Inside an installed .app bundle: program internals, never user data.
        if let appComp = comps.last(where: { $0.hasSuffix(".app") }), path != "/" + comps.joined(separator: "/"),
           path.contains(appComp + "/") {
            return SemanticInfo(
                what: appendContext("Internal folder inside application bundle '\(appComp)' — program code, frameworks and bundled resources, not user data."),
                category: "app_bundle_internal", origin: String(appComp.dropLast(4)), ifDeleted: nil)
        }

        // /var/folders/<u>/<g>/{X,T,C} — explain the per-user macOS runtime subtrees explicitly.
        if let fIdx = comps.indices.first(where: { comps[$0] == "folders" && $0 > 0 && comps[$0 - 1] == "var" }),
           fIdx + 3 < comps.count {
            let kind = comps[fIdx + 3]
            let kindLevel = fIdx + 3
            if kind == "X" {
                if comps.count == kindLevel + 1 {
                    return SemanticInfo(
                        what: appendContext("macOS code-signature clone area (X) — temporary copies of app bundles created by macOS during code-signature verification (e.g. Chrome code_sign_clone); regenerated automatically by macOS."),
                        category: "system_temp", origin: "macOS", ifDeleted: nil)
                }
                let item = comps[kindLevel + 1]
                return SemanticInfo(
                    what: appendContext("Code-signature verification temp clone ('\(item)') under X — temporary app copy generated by macOS for signature checks; recreated on demand by macOS, not user data or browser profiles."),
                    category: "system_temp", origin: "macOS",
                    ifDeleted: "Temporary app clone is removed; macOS regenerates it next time verification runs. Does not touch the real app or its profiles.")
            }
            if kind == "T", comps.count > kindLevel + 1 {
                let item = comps[kindLevel + 1]
                return SemanticInfo(
                    what: appendContext("Per-user temporary workspace ($TMPDIR/T/\(item)) — temporary working files left by an app or task session; check whether that app or session is still running before removing."),
                    category: "system_temp", origin: item,
                    ifDeleted: "Removes temporary working files of that session; never delete T itself. Space for files still open by a running process is freed only after the process closes them.")
            }
            if kind == "C", comps.count > kindLevel + 1 {
                let item = comps[kindLevel + 1]
                return SemanticInfo(
                    what: appendContext("Per-user app/system cache folder (C/\(item)) — cached files stored by an app or macOS service under /var/folders, rebuilt on demand."),
                    category: "cache", origin: item,
                    ifDeleted: "Cached files are removed and regenerated or re-downloaded on next use.")
            }
        }

        // Agent task rollback backups: ~/.gemini/tasks/... (deep folders like user1/c_<hash> land here)
        if path == home + "/.gemini/tasks" || path.hasPrefix(home + "/.gemini/tasks/") {
            return SemanticInfo(
                what: appendContext("Gemini / Antigravity agent task snapshot or rollback backup (.gemini/tasks) — saved copy of a past task's workspace kept for restoring/reviewing that task. It often holds large copied media or project files; deleting it removes old task backups, not your current projects."),
                category: "task_backup", origin: "Gemini / Antigravity",
                ifDeleted: "Past task snapshots cannot be restored from DiskWise's Gemini backup feature; current project folders outside .gemini are untouched.")
        }

        // MobileAsset downloadable OS/system payloads (e.g. iOS Simulator runtime, Siri models)
        if path.contains("com_apple_MobileAsset_") || (lastName.hasSuffix(".asset") && path.contains("AssetsV2")) {
            if path.contains("iOSSimulatorRuntime") || path.contains("SimulatorRuntime") {
                return SemanticInfo(
                    what: appendContext("iOS Simulator OS runtime image — the iOS operating system image downloaded by Xcode/macOS to boot simulators (separate from individual simulator device data)."),
                    category: "simulator_runtime", origin: "Xcode / macOS",
                    ifDeleted: "Removes this iOS simulator OS runtime; simulators on that OS version can no longer boot until re-downloaded. Prefer managing runtimes via Xcode (Settings > Platforms) over manual deletion.")
            }
            let assetType = comps.first { $0.hasPrefix("com_apple_MobileAsset_") }
                .map { String($0.dropFirst("com_apple_MobileAsset_".count)).replacingOccurrences(of: "_", with: " ") }
            return SemanticInfo(
                what: appendContext("macOS downloadable system asset (MobileAsset)\(assetType.map { ": " + $0 } ?? "") — system payload managed by macOS softwareupdate/Xcode (voice models, dictionaries, docs or runtimes)."),
                category: "system_asset", origin: "macOS", ifDeleted: nil)
        }
        if path == "/Library/Updates" || path.hasPrefix("/Library/Updates/") {
            return SemanticInfo(
                what: appendContext("macOS software update downloads (/Library/Updates) — system update installer packages downloaded by macOS."),
                category: "system_update", origin: "macOS",
                ifDeleted: "Downloaded update installers are removed; macOS re-downloads them if an update is still pending.")
        }

        let owner = appIndex.ownerApp(forPath: path)

        // Logs and crash dumps
        if lowerLast == "crashpad" || path.contains("/Crashpad") {
            return SemanticInfo(what: appendContext("Crash dump reports (Crashpad) left by application crashes — diagnostic minidumps, not user documents."),
                                category: "crash_reports", origin: owner?.name,
                                ifDeleted: "Old crash dumps are removed; crash reporting still works and writes new dumps when future crashes happen.")
        }
        if lowerLast == "logdir" || lowerLast == "hcdn_log" || lowerLast == "logs" || lowerLast == "log" {
            let who = owner.map { "\($0.name)" } ?? "this application"
            return SemanticInfo(
                what: appendContext("Log files written by \(who) during playback, download or background service runs. These are diagnostic/CDN logs, not downloaded videos or user documents."),
                category: "logs", origin: owner?.name,
                ifDeleted: "Log files are deleted and fresh logs are created on the next run; close \(who) first if it is currently writing logs.")
        }

        // Caches
        if comps.contains("Caches") || path.hasPrefix(home + "/.cache/") || lowerLast == "caches" || lowerLast == "cache" {
            let who = owner.map { "\($0.name)" } ?? "applications/tools"
            return SemanticInfo(
                what: appendContext("Cache folder for \(who) — downloaded or generated files kept to avoid fetching or recomputing them next time."),
                category: "cache", origin: owner?.name,
                ifDeleted: "Cache contents are removed; apps rebuild or re-download what they need, so first launch/build can be slower.")
        }

        // Containers / Application Support / Group Containers
        for marker in ["Library/Containers/", "Library/Group Containers/", "Library/Application Support/"] {
            if let r = path.range(of: marker) {
                let rest = String(path[r.upperBound...])
                let segs = rest.split(separator: "/").map(String.init)
                let containerName = segs.first ?? lastName
                if segs.isEmpty {
                    // The container root itself (~/Library/Containers etc.)
                    let label = marker.contains("Containers") ? "Sandbox container directory" : "Per-app Application Support directory"
                    let scope = marker.contains("Containers")
                        ? "sandboxed application containers — each subfolder belongs to one app's sandbox and holds its files, settings and caches."
                        : "per-application support files and databases (profiles, databases, cached assets and app state)."
                    return SemanticInfo(
                        what: appendContext("\(label) — \(scope) Drill into a specific app subfolder rather than deleting this whole directory."),
                        category: "app_data_root", origin: nil, ifDeleted: nil)
                }
                let appName = owner?.name ?? containerName
                let specific = segs.count > 1 ? "Subfolder '\(segs.joined(separator: "/"))' inside" : ""
                return SemanticInfo(
                    what: appendContext("\(specific.isEmpty ? "" : specific + " ")data of \(appName) (\(containerName)) — \(appKindPhrase(containerName: containerName, isGroup: marker.contains("Group")))."),
                    category: "app_data", origin: appName,
                    ifDeleted: "Removing whole app folders deletes app settings/state and any data stored only here; removing only cache or log subfolders avoids touching settings and user files.")
            }
        }
        if lowerLast == "containers" || lowerLast == "group containers" || lowerLast == "application support" {
            let what = lowerLast == "containers"
                ? "Sandboxed app containers (~/Library/Containers) — each subfolder is one app's sandbox data directory."
                : lowerLast == "group containers"
                    ? "App group containers — shared data directories used by related apps and system extensions of the same vendor."
                    : "Application Support folder — databases, profiles, downloaded resources and settings saved by desktop apps."
            return SemanticInfo(what: appendContext(what), category: "app_data_root", origin: nil, ifDeleted: nil)
        }

        // Simulator / developer roots
        if lowerLast == "coresimulator" || path.contains("CoreSimulator/Devices") {
            return SemanticInfo(
                what: appendContext("Xcode iOS Simulator devices — full virtual device disks including installed apps, sim settings and per-device downloaded assets. Use 'xcrun simctl delete <UDID>' for specific shutdown devices you no longer use."),
                category: "simulator", origin: "Xcode Simulator",
                ifDeleted: "Deletes simulator devices and everything installed inside them. Running/booted simulators and devices you still test on should be kept.")
        }
        if lowerLast == "developer" && path.hasSuffix("/Library/Developer") {
            return SemanticInfo(what: appendContext("Apple developer support data — mostly Xcode iOS Simulator devices and Xcode caches/derived data."),
                                category: "developer_tools", origin: "Xcode", ifDeleted: nil)
        }

        // App bundles and /Applications
        if lastName.hasSuffix(".app") {
            return SemanticInfo(
                what: appendContext("Installed application bundle '\(lastName)' — the program itself (binaries and bundled resources)."),
                category: "application", origin: String(lastName.dropLast(4)),
                ifDeleted: "Uninstalls the application so it no longer launches. Its settings and user data in ~/Library remain unless removed separately.")
        }
        if path == applicationsDir() || path == "/Applications" {
            return SemanticInfo(what: appendContext("Installed applications (.app bundles). Uninstalling an app removes the program; app data in ~/Library is separate."),
                                category: "apps_root", origin: nil, ifDeleted: nil)
        }

        // Homebrew / package prefixes
        if path.hasPrefix("/opt/homebrew/Cellar/") {
            let after = String(path.dropFirst("/opt/homebrew/Cellar/".count))
            let formula = after.split(separator: "/").first.map(String.init) ?? lastName
            return SemanticInfo(
                what: appendContext("Homebrew formula '\(formula)' — versioned package files installed by brew under Cellar; managed by Homebrew (brew list / brew uninstall)."),
                category: "package_manager", origin: "Homebrew",
                ifDeleted: "Removing formula files manually breaks brew bookkeeping; use brew uninstall <formula> if this package is no longer needed.")
        }
        if path == "/opt" || path.hasPrefix("/opt/homebrew") {
            let detail = path == "/opt" ? "Third-party software installed outside macOS system paths, mostly Homebrew under /opt/homebrew."
                : "Homebrew prefix (/opt/homebrew) — Cellar formulas, shared SDKs (Flutter, Android command-line tools and system images) and service data/logs under var/."
            return SemanticInfo(what: appendContext(detail), category: "package_manager", origin: "Homebrew", ifDeleted: nil)
        }

        // Standard home folders and ~/Library root
        if path == home + "/Library" {
            return SemanticInfo(what: appendContext("macOS user Library — per-app data and sandbox containers, caches, simulators, preferences and developer support files. Mix of personal app state and rebuildable caches; drill into its subfolders below."),
                                category: "library_root", origin: nil, ifDeleted: nil)
        }
        let homeKind: [String: (String, String)] = [
            home + "/Desktop": ("user_files", "Desktop items — personal folders, videos, documents and projects saved on the Desktop."),
            home + "/Downloads": ("user_files", "Downloads — files saved from browsers, chats or installers (disk images, archives, documents and media)."),
            home + "/Movies": ("media_or_docs", "Movies/media folder — video files and editing projects/media libraries."),
            home + "/Documents": ("user_files", "Documents folder — personal documents and files saved by apps."),
            home + "/Pictures": ("media_or_docs", "Pictures folder — photos and image libraries."),
        ]
        if let hit = homeKind[path] {
            return SemanticInfo(what: appendContext(hit.1 + " Only the user can judge whether each item is still needed."),
                                category: hit.0, origin: nil, ifDeleted: nil)
        }

        // Build outputs and dependency dirs inside source projects (regenerable by rebuild/install)
        let buildNames: Set<String> = ["build", ".build", "node_modules", ".venv", "deriveddata", "pods"]
        if buildNames.contains(lowerLast) || comps.contains("node_modules") || path.contains("/.venv/") || path.contains("/build/") {
            var probe = URL(fileURLWithPath: path).deletingLastPathComponent().path
            var projRoot: String? = nil
            for _ in 0..<6 {
                if isProjectRoot(probe) { projRoot = probe; break }
                let parent = URL(fileURLWithPath: probe).deletingLastPathComponent().path
                if parent == probe { break }
                probe = parent
            }
            if projRoot != nil || lowerLast == "node_modules" || lowerLast == ".venv" {
                let isDep = lowerLast == "node_modules" || lowerLast == ".venv" || path.contains("node_modules") || path.contains("/.venv/")
                let projName = projRoot.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "source project"
                return SemanticInfo(
                    what: appendContext("\(isDep ? "Dependency environment folder" : "Build output folder") ('\(lastName)') of source project '\(projName)' — \(isDep ? "downloaded packages and virtual-environment files installed by package managers" : "intermediate build artifacts, compiled binaries and libraries generated by build tools"); regenerated by reinstalling dependencies or rebuilding."),
                    category: isDep ? "developer_dependencies" : "build_output", origin: projName,
                    ifDeleted: "Regenerable via package install / build for that project; deleting is disruptive only if the project is currently building or cannot fetch dependencies offline.")
            }
        }

        // Well-known hidden tool folders (~/.gradle, ~/.gemini, ...), applied to their subtrees too
        for key in toolFolders.keys.sorted() {
            let toolPrefix = home + "/" + key
            guard path == toolPrefix || path.hasPrefix(toolPrefix + "/"), let hit = toolFolders[key] else { continue }
            let isRoot = path == toolPrefix
            let subNote = isRoot ? "" : " This subfolder is part of \(hit.origin ?? "that tool")'s data (\(key)/\(lastName))."
            return SemanticInfo(what: appendContext(hit.what + subNote),
                                category: hit.cat, origin: hit.origin,
                                ifDeleted: hit.cat == "cache" ? "Cached downloads are re-fetched on demand next time." : nil)
        }

        // Source projects
        if isProjectRoot(path) {
            return SemanticInfo(
                what: appendContext("Source code project folder ('\(lastName)') — contains source files and version-control history. Its build outputs and dependency folders are regenerable; the source itself is user work."),
                category: "project", origin: "source project",
                ifDeleted: "Deleting the whole project removes source code and local changes too; clean only its build/ dependency subfolders if you only want space back.")
        }

        // System-ish containers and general fallback
        if path.hasPrefix("/System/") || path == "/Library" || path.hasPrefix("/private/var/") || path.hasPrefix("/var/folders/") {
            if path.contains("/var/folders/") {
                return SemanticInfo(what: appendContext("Per-user system temporary or cache storage (/var/folders) — \(lastName) holds per-app caches, temp items or code-signature clones."),
                                    category: "system_temp", origin: owner?.name, ifDeleted: nil)
            }
            return SemanticInfo(what: appendContext("System or system-service directory ('\(lastName)') — managed by macOS services."),
                                category: "system", origin: nil, ifDeleted: nil)
        }

        // Generic folder fallback: still concrete because of child hints + file mix
        let immediateKids: [String] = childHints != nil ? [] : Array(((try? fm.contentsOfDirectory(atPath: path)) ?? []).prefix(8))
        var what = "Folder '\(lastName)'"
        if let owner { what += " (associated with \(owner.name))" }
        what += "."
        if immediateKids.isEmpty == false {
            what += " Contains: " + immediateKids.joined(separator: ", ") + "."
        }
        return SemanticInfo(what: appendContext(what), category: "folder",
                            origin: owner?.name, ifDeleted: nil)
    }

    private static func appKindPhrase(containerName: String, isGroup: Bool) -> String {
        if isGroup { return "shared app-group files (databases, downloads or shared app state)" }
        if containerName.hasPrefix("com.apple.") { return "Apple system app data, caches and settings" }
        return "settings, local databases, caches and downloaded content"
    }

    public static func humanShort(_ b: Int64) -> String {
        let gb = Double(b) / 1_000_000_000.0
        if gb >= 1.0 { return String(format: "%.2f GB", gb) }
        return String(format: "%.0f MB", Double(b) / 1_000_000.0)
    }
}

// MARK: - 拆解树输出类型

public struct BreakdownFileType: Encodable {
    public let label: String
    public let bytes: Int64
    public let percent: Int
    public let sampleExt: String

    enum CodingKeys: String, CodingKey {
        case label, bytes, percent
        case sampleExt = "sample_ext"
    }

    public init(label: String, bytes: Int64, percent: Int, sampleExt: String) {
        self.label = label
        self.bytes = bytes
        self.percent = percent
        self.sampleExt = sampleExt
    }
}

public struct BreakdownChildSummary: Encodable {
    public let name: String
    public let bytes: Int64

    public init(name: String, bytes: Int64) {
        self.name = name
        self.bytes = bytes
    }
}

public struct SpaceBreakdownNode: Encodable {
    public let path: String
    public let name: String
    public let bytes: Int64
    public let logicalBytes: Int64
    public let files: Int
    public let isDir: Bool
    public let partial: Bool
    public let category: String
    public let origin: String?
    public let what: String
    public let whatSource: String
    public let tier: String
    public let agentMayTrash: Bool
    public let humanMayTrash: Bool
    public let refusal: String?
    public let ifDeleted: String?
    public let topContents: [BreakdownChildSummary]
    public let topFileTypes: [BreakdownFileType]
    public let largestFiles: [String]
    public let childrenListedBytes: Int64
    public let remainingTopItems: [BreakdownChildSummary]
    public let privateBytes: Int64
    public let reclaimBytes: Int64
    public let sharedCloneBytes: Int64
    public let children: [SpaceBreakdownNode]

    enum CodingKeys: String, CodingKey {
        case path, name, bytes, files, partial, category, origin, what, tier, refusal, children
        case logicalBytes = "logical_bytes"
        case isDir = "is_dir"
        case whatSource = "what_source"
        case agentMayTrash = "agent_may_trash"
        case humanMayTrash = "human_may_trash"
        case ifDeleted = "if_deleted"
        case topContents = "top_contents"
        case topFileTypes = "top_file_types"
        case largestFiles = "largest_files"
        case childrenListedBytes = "children_listed_bytes"
        case remainingTopItems = "remaining_top_items"
        case privateBytes = "private_bytes"
        case reclaimBytes = "reclaim_bytes"
        case sharedCloneBytes = "shared_clone_bytes"
    }
}

public struct SpaceBreakdownLocationResult {
    public let scan: DirScan
    public let node: SpaceBreakdownNode
}

// MARK: - 单趟遍历器

public enum SpaceBreakdown {

    private final class NodeAcc {
        let path: String
        let parentPath: String?
        let depth: Int
        let isDir: Bool
        var bytes: Int64 = 0
        var logical: Int64 = 0
        var files: Int = 0
        var partial: Bool = false
        var extBytes: [String: Int64] = [:]
        var childBytes: [String: Int64] = [:]
        var bigFiles: [PathFileEntry] = []
        var pool = CloneSpacePool()  // accumulated for this node's whole subtree during the single walk

        init(path: String, parentPath: String?, depth: Int, isDir: Bool = true) {
            self.path = path
            self.parentPath = parentPath
            self.depth = depth
            self.isDir = isDir
        }
    }

    private static func insertBig(_ entry: PathFileEntry, into list: inout [PathFileEntry]) {
        if list.count < 5 {
            list.append(entry)
            list.sort { $0.bytes > $1.bytes }
            return
        }
        if entry.bytes <= list[list.count - 1].bytes { return }
        list.append(entry)
        list.sort { $0.bytes > $1.bytes }
        list.removeLast()
    }

    /// Scan one top-level location ONCE, producing exact DirScan totals (identical rules to
    /// dirSizeReport: skip .Trash at every level, skip symlinks and other mounted devices,
    /// deduplicate hard links by dev+ino) plus a non-overlapping breakdown tree.
    public static func scanLocation(path: String, maxDepth: Int = 6,
                                    childMinBytes: Int64 = 400_000_000,
                                    maxChildrenPerNode: Int = 16,
                                    index: VerdictIndex = .shared,
                                    appIndex: InstalledAppIndex = .shared) -> SpaceBreakdownLocationResult {
        let rootPath = URL(fileURLWithPath: path).standardizedFileURL.path
        let fm = FileManager.default
        let depthLimit = max(0, min(7, maxDepth))
        var rootST = stat()
        guard stat(rootPath, &rootST) == 0 else {
            let emptyNode = SpaceBreakdownNode(
                path: rootPath, name: URL(fileURLWithPath: rootPath).lastPathComponent,
                bytes: 0, logicalBytes: 0, files: 0, isDir: false, partial: false,
                category: "missing", origin: nil, what: "Path does not exist or cannot be read.",
                whatSource: "inferred_profile", tier: "unknown",
                agentMayTrash: false, humanMayTrash: false, refusal: "not_found",
                ifDeleted: nil, topContents: [], topFileTypes: [], largestFiles: [],
                childrenListedBytes: 0, remainingTopItems: [],
                privateBytes: 0, reclaimBytes: 0, sharedCloneBytes: 0, children: [])
            return SpaceBreakdownLocationResult(scan: DirScan(), node: emptyNode)
        }
        let rootIsDir = (rootST.st_mode & S_IFMT) == S_IFDIR
        let rootDev = deviceOf(URL(fileURLWithPath: rootPath))
        let rootAcc = NodeAcc(path: rootPath, parentPath: nil, depth: 0, isDir: rootIsDir)
        var allNodes: [String: NodeAcc] = [rootPath: rootAcc]

        var fdaPaths = Set<String>()
        var adminPaths = Set<String>()
        var symlinksSkipped = 0
        var crossVolumeSkipped = 0
        var seenHardLinks = Set<String>()
        var newestSec: Int = 0

        struct Frame {
            let path: String
            let depth: Int
            let chain: [NodeAcc]
        }

        func recordFile(item: BulkDirItem, fullPath: String, chain: [NodeAcc]) {
            let phys = item.bytes
            let logi = item.logicalBytes
            let mtime = item.mtimeSec
            if mtime > newestSec { newestSec = mtime }
            let ext = (fullPath as NSString).pathExtension
            // Only build PathFileEntry when at least one ancestor's Top5 can actually take it.
            var needBig = false
            for node in chain where node.bigFiles.count < 5 || phys > node.bigFiles[node.bigFiles.count - 1].bytes {
                needBig = true
                break
            }
            let entry = needBig ? PathFileEntry(path: fullPath, bytes: phys, logicalBytes: logi,
                                                modifiedDays: 0, createdDays: 0) : nil

            // Direct-child summary keys for each tracked ancestor in chain
            let prefixLen = rootPath.hasSuffix("/") ? rootPath.count : rootPath.count + 1
            let rel = String(fullPath.dropFirst(prefixLen))
            let parts = rel.split(separator: "/", maxSplits: depthLimit + 1, omittingEmptySubsequences: true)

            for n in chain { n.pool.addFile(privBytes: phys, allocBytes: phys, info: item.physInfo) }
            for (idx, node) in chain.enumerated() {
                node.bytes += phys
                node.logical += logi
                node.files += 1
                node.extBytes[ext, default: 0] += phys
                if let entry, node.bigFiles.count < 5 || phys > node.bigFiles[node.bigFiles.count - 1].bytes {
                    insertBig(entry, into: &node.bigFiles)
                }
                if idx < parts.count {
                    let ck = String(parts[idx])
                    node.childBytes[ck, default: 0] += phys
                }
            }
        }

        if rootIsDir {
            var stack: [Frame] = [Frame(path: rootPath, depth: 0, chain: [rootAcc])]
            while let frame = stack.popLast() {
                var openErr: Int32 = 0
                guard let items = bulkReadDir(atPath: frame.path, outErr: &openErr) else {
                    switch openErr {
                    case EPERM:
                        fdaPaths.insert(frame.path)
                        for n in frame.chain { n.partial = true }
                    case EACCES:
                        adminPaths.insert(frame.path)
                        for n in frame.chain { n.partial = true }
                    default: break
                    }
                    continue
                }
                for item in items {
                    if item.name == ".Trash" { continue }
                    let p = (frame.path as NSString).appendingPathComponent(item.name)
                    if item.kind == .symlink { symlinksSkipped += 1; continue }
                    if item.kind == .dir {
                        if let d = rootDev, item.dev != d { crossVolumeSkipped += 1; continue }
                        let subDepth = frame.depth + 1
                        var newChain = frame.chain
                        if subDepth <= depthLimit {
                            let childAcc = NodeAcc(path: p, parentPath: frame.path, depth: subDepth)
                            allNodes[p] = childAcc
                            newChain.append(childAcc)
                        }
                        stack.append(Frame(path: p, depth: subDepth, chain: newChain))
                        continue
                    }
                    guard item.kind == .file else { continue }
                    if item.nlink > 1 {
                        let key = "\(item.dev)-\(item.ino)"
                        if seenHardLinks.contains(key) { continue }
                        seenHardLinks.insert(key)
                    }
                    recordFile(item: item, fullPath: p, chain: frame.chain)
                }
            }
        } else {
            let ri = BulkDirItem(name: URL(fileURLWithPath: rootPath).lastPathComponent, kind: .file, dev: rootST.st_dev,
                                  ino: UInt64(rootST.st_ino), nlink: Int(rootST.st_nlink),
                                  bytes: Int64(rootST.st_blocks) * 512, logicalBytes: Int64(rootST.st_size),
                                  mtimeSec: Int(rootST.st_mtimespec.tv_sec),
                                  physInfo: physicalAllocInfo(atPath: rootPath) ?? PhysicalAllocInfo(allocBytes: Int64(rootST.st_blocks)*512, privateBytes: Int64(rootST.st_blocks)*512, cloneId: 0, refCount: 1))
            recordFile(item: ri, fullPath: rootPath, chain: [rootAcc])
        }

        var childrenOf: [String: [NodeAcc]] = [:]
        for (p, n) in allNodes where p != rootPath {
            if let pp = n.parentPath { childrenOf[pp, default: []].append(n) }
        }

        func thresholdForChild(depth: Int) -> Int64 {
            childMinBytes
        }

        func isAtomicUnitPath(_ p: String) -> Bool {
            if p.hasSuffix(".app") || p.hasSuffix(".asset") || p.hasSuffix("/.gemini/tasks") { return true }
            if let r = p.range(of: "CoreSimulator/Devices/") {
                let after = p[r.upperBound...]
                if !after.isEmpty && !after.contains("/") { return true }  // UDID root
            }
            if let r = p.range(of: "/OrbStack/docker/containers/") {
                let after = p[r.upperBound...]
                if !after.isEmpty && !after.contains("/") { return true }  // container root
            }
            return false
        }

        // Structural pass-through directories with no cleanup tier of their own collapse so the
        // tree shows decision-level items (specific simulator, log folder, clone folder) directly.
        let splicableCats: Set<String> = ["folder", "system_temp"]
        let genericWrapperNames: Set<String> = ["Data", "Documents"]
        func isWrapperToSplice(_ n: SpaceBreakdownNode) -> Bool {
            guard n.tier == VerdictTier.unknown.rawValue,
                  splicableCats.contains(n.category) || genericWrapperNames.contains(n.name),
                  !n.children.isEmpty, n.bytes > 0 else { return false }
            let parentName = URL(fileURLWithPath: n.path).deletingLastPathComponent().lastPathComponent
            if parentName == "Containers" || parentName == "Group Containers" || parentName == "Application Support" {
                return false
            }
            return Double(n.childrenListedBytes) / Double(n.bytes) >= 0.6
        }

        func buildNode(_ acc: NodeAcc) -> SpaceBreakdownNode {
            let rawKids = (childrenOf[acc.path] ?? []).filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
            let minB = thresholdForChild(depth: acc.depth + 1)
            let chosen = (depthLimit > acc.depth && !isAtomicUnitPath(acc.path))
                ? Array(rawKids.filter { $0.bytes >= minB }.prefix(maxChildrenPerNode)) : []
            var builtChildren: [SpaceBreakdownNode] = []
            for k in chosen {
                let node = buildNode(k)
                if isWrapperToSplice(node) {
                    builtChildren.append(contentsOf: node.children)
                } else {
                    builtChildren.append(node)
                }
            }
            builtChildren.sort { $0.bytes > $1.bytes }
            let listed = builtChildren.reduce(Int64(0)) { $0 + $1.bytes }

            let topContents = acc.childBytes.sorted { $0.value > $1.value }.prefix(4)
                .map { BreakdownChildSummary(name: $0.key, bytes: $0.value) }
            // Direct child names not kept as standalone child nodes (smaller than minB or past maxChildrenPerNode),
            // so a merged remainder can name its biggest pieces.
            let chosenNames = Set(chosen.map { URL(fileURLWithPath: $0.path).lastPathComponent })
            let remainingTopItems: [BreakdownChildSummary] = acc.childBytes
                .filter { !chosenNames.contains($0.key) }
                .sorted { $0.value > $1.value }
                .prefix(5)
                .map { BreakdownChildSummary(name: $0.key, bytes: $0.value) }
            let mixResult = fileMixSummary(extBytes: acc.extBytes, totalBytes: acc.bytes)
            let childHints: [(name: String, bytes: Int64, isDir: Bool)] = acc.childBytes.sorted { $0.value > $1.value }
                .prefix(3).map { ($0.key, $0.value, true) }

            let semantic = SpaceExplainer.quickExplain(
                path: acc.path, isDir: acc.isDir,
                bytes: acc.bytes, childHints: childHints,
                extBytes: acc.extBytes, appIndex: appIndex)
            let check = agentPipeline(acc.path, index: index)
            let item = agentItem(check, bytes: acc.bytes)

            let what: String
            let whatSource: String
            if item.whatSource == "knowledge_base+device_plist" {
                what = item.what ?? semantic.what
                whatSource = item.whatSource ?? "knowledge_base"
            } else if check.entry != nil && item.tier != VerdictTier.unknown.rawValue {
                var base = item.what ?? semantic.what
                if !check.exact, let h = topContents.first, acc.bytes > 0,
                   Double(h.bytes) / Double(acc.bytes) > 0.5 {
                    base += " Mostly inside \(h.name) (\(SpaceExplainer.humanShort(h.bytes)))."
                } else if let mix = mixResult.summary {
                    base += " " + mix
                }
                what = base
                whatSource = "knowledge_base"
            } else {
                what = semantic.what
                whatSource = "inferred_profile"
            }

            let reclaimBytes = acc.pool.reclaimableBytes(grossBytes: acc.bytes)
            let nodeOut = SpaceBreakdownNode(
                path: acc.path, name: URL(fileURLWithPath: acc.path).lastPathComponent,
                bytes: acc.bytes, logicalBytes: max(acc.logical, acc.bytes), files: acc.files,
                isDir: acc.isDir, partial: acc.partial || builtChildren.contains(where: { $0.partial }),
                category: semantic.category, origin: semantic.origin ?? item.name,
                what: what, whatSource: whatSource,
                tier: item.tier, agentMayTrash: item.agentMayTrash,
                humanMayTrash: item.humanMayTrash, refusal: item.refusal?.rawValue,
                ifDeleted: item.ifDeleted ?? semantic.ifDeleted,
                topContents: topContents, topFileTypes: mixResult.top,
                largestFiles: acc.bigFiles.map { $0.path },
                childrenListedBytes: listed, remainingTopItems: remainingTopItems,
                privateBytes: acc.pool.privSum, reclaimBytes: reclaimBytes,
                sharedCloneBytes: max(0, acc.bytes - reclaimBytes), children: builtChildren)
            return nodeOut
        }

        let scan = DirScan(bytes: rootAcc.bytes, logicalBytes: rootAcc.logical, files: rootAcc.files,
                           newest: newestSec > 0 ? Date(timeIntervalSince1970: TimeInterval(newestSec)) : nil,
                           needFullDiskAccess: Array(fdaPaths).sorted(),
                           needAdmin: Array(adminPaths).sorted(),
                           symlinksSkipped: symlinksSkipped, crossVolumeSkipped: crossVolumeSkipped)
        return SpaceBreakdownLocationResult(scan: scan, node: buildNode(rootAcc))
    }
}
