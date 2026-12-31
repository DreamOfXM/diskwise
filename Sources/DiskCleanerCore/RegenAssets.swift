import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// 项目内可再生资产：模型权重、依赖目录、构建产物、字节码缓存、历史跑分。
///
/// 为什么单独做这一类：scan_disk 的白名单只认固定缓存路径（~/.cache、~/Library/Caches），
/// 看不到项目内部的 node_modules / .venv / 模型权重 / dist 这些。它们不是缓存，
/// 但同样能重新获取或重建——删了不丢源代码，代价是下次要重新下载或编译。
/// 在一台开发机上这类东西常常比系统缓存大得多，却从来没进过任何清理清单。
///
/// 只读扫描。硬链接按 inode 去重（HuggingFace 的 snapshots/blobs 是硬链接，
/// 不去重会把 9 GB 报成 26 GB）。聚合到「可删除的资产根」，Agent 拿到路径就能
/// 直接 plan_cleanup——只删 snapshots 这类链接是不释放空间的，必须删整个 hub。
public struct RegenAsset: Encodable {
    public let path: String
    public let name: String
    /// 物理占用（st_blocks × 512）：删除后能腾出的真实空间
    public let bytes: Int64
    /// 文件逻辑大小相加（st_size）：与 bytes 差距大说明有稀疏文件
    public let logicalBytes: Int64
    public let kind: String       // model_weights | dependency | build_output | bytecode_cache | history
    public let staleDays: Int
    public let freshness: String  // recent | weeks_old | stale | very_stale
    public let restore: String    // 删了以后怎么恢复
    public let note: String

    enum CodingKeys: String, CodingKey {
        case path, name, bytes, kind, restore, note
        case logicalBytes = "logical_bytes"
        case staleDays = "stale_days"
        case freshness
    }

    public init(path: String, name: String, bytes: Int64, logicalBytes: Int64, kind: String,
                staleDays: Int, freshness: String, restore: String, note: String) {
        self.path = path
        self.name = name
        self.bytes = bytes
        self.logicalBytes = logicalBytes
        self.kind = kind
        self.staleDays = staleDays
        self.freshness = freshness
        self.restore = restore
        self.note = note
    }
}

public struct RegenAssetsReport: Encodable {
    public let roots: [String]
    public let assets: [RegenAsset]
    public let totalBytes: Int64
    public let assetCount: Int
    public let notes: [String]
    /// 遍历中因权限（EPERM/EACCES）没能进去的目录路径——不再被 enumerator 静默吞掉
    public let unreadablePaths: [String]

    enum CodingKeys: String, CodingKey {
        case roots, assets, notes
        case totalBytes = "total_bytes"
        case assetCount = "asset_count"
        case unreadablePaths = "unreadable_paths"
    }
}

public enum RegenAssetScanner {

    /// 资产根的名字。文件路径往上找到第一个命中的目录，就把整块归到它名下。
    private static let rootNames: Set<String> = [
        "node_modules", ".pnpm-store", ".venv", "venv", "site-packages",
        ".m2", ".gradle", "Pods", "Carthage", "__pycache__",
        "dist", "build", ".build", "target", "out", ".next", ".nuxt",
        ".svelte-kit", "DerivedData", ".benchmarks", "checkpoints", "weights", "hub",
    ]

    /// 独立的模型权重文件（不在任何资产根里时，按文件自身当资产）。
    private static let modelExts: Set<String> = ["safetensors", "ckpt", "pth", "onnx", "gguf", "bin"]

    private struct Acc {
        var bytes: Int64 = 0        // 物理占用（st_blocks * 512）
        var logicalBytes: Int64 = 0 // 文件逻辑大小（st_size）
        var newest: time_t = 0
        var files = 0
        var kind = "build_output"
        var restore = "Rebuild with the project's build command."
        var note = "Generated output; safe to delete."
    }

    /// 这些顶层目录不是代码项目：虚拟机磁盘、媒体、下载、用户数据——遍历它们既慢又找不到
    /// 可再生资产（OrbStack 是几十 GB 的虚拟磁盘，进去递归会拖死扫描）。
    private static let skipTopLevel: Set<String> = [
        "Library", "Applications", "Movies", "Music", "Pictures", "Public",
        "Downloads", "Documents", "Desktop", "OrbStack", "QbotBackups",
        "Parallels", "VirtualBox", ".Trash",
    ]

    /// 默认扫家目录顶层的项目目录 + Desktop 直接子目录（代码通常在 Desktop 下）。
    /// 跳过隐藏目录、媒体/虚拟机/下载这类非项目大块。调用方可传 roots 精确覆盖。
    static func defaultRoots(home: String = NSHomeDirectory()) -> [String] {
        let fm = FileManager.default
        func dirs(in dir: String, skip: Set<String>) -> [String] {
            guard let kids = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
            return kids.compactMap { k in
                guard !k.hasPrefix("."), !skip.contains(k) else { return nil }
                let p = (dir as NSString).appendingPathComponent(k)
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: p, isDirectory: &isDir) && isDir.boolValue ? p : nil
            }
        }
        var out = dirs(in: home, skip: skipTopLevel)
        // Desktop 本身在 skip 里（避免整棵当一处递归两遍），但它的直接子目录是项目所在
        out += dirs(in: (home as NSString).appendingPathComponent("Desktop"), skip: [])
        return out
    }

    /// 单个根的局部结果，并发扫描后在主线程合并去重。
    private struct Partial {
        var seen = Set<String>()       // dev+inode，硬链接只算一次
        var groups: [String: Acc] = [:]
        var unreadable = Set<String>()
    }

    private static func scanOne(root: String) -> Partial {
        var p = Partial()
        let fm = FileManager.default
        var stack = [root]
        while let dir = stack.popLast() {
            guard let kids = try? fm.contentsOfDirectory(atPath: dir) else {
                let err = probeErrno(dir)
                if err == EPERM || err == EACCES { p.unreadable.insert(dir) }
                continue
            }
            for k in kids {
                let full = (dir as NSString).appendingPathComponent(k)
                // 符号链接不跟随（与 dirSizeReport 一致）：既不数别人的字节，也不进别人的资产根
                var st = stat()
                guard lstat(full, &st) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFLNK { continue }
                if mode == S_IFDIR {
                    stack.append(full)
                    continue
                }
                // 第一道闸：字符串层面先判断是不是资产
                guard let g = assetRoot(for: full) else { continue }
                let key = "\(st.st_dev)-\(st.st_ino)"
                if p.seen.contains(key) { continue }
                p.seen.insert(key)

                var a = p.groups[g] ?? Acc()
                a.bytes += Int64(st.st_blocks) * 512
                a.logicalBytes += Int64(st.st_size)
                a.files += 1
                if st.st_mtimespec.tv_sec > a.newest { a.newest = st.st_mtimespec.tv_sec }
                let c = classify(root: g, file: full)
                a.kind = c.kind; a.restore = c.restore; a.note = c.note
                p.groups[g] = a
            }
        }
        return p
    }

    public static func scan(roots: [String]? = nil, minBytes: Int64 = 100_000_000,
                            staleDays: Int = 0) -> RegenAssetsReport {
        // 调用方传入的根本身若有嵌套（如同时传 ~/proj 和 ~/proj/sub），先去掉被包含的根，
        // 否则同一批文件会在不同 Partial 里各算一遍。
        let scanRoots = dropNested(roots ?? defaultRoots())
        let now = time(nil)
        var groups: [String: Acc] = [:]
        var unreadable = Set<String>()
        var i = 0
        while i < scanRoots.count {
            let wave = Array(scanRoots[i..<min(i + 6, scanRoots.count)])
            i += wave.count
            var partials = Array(repeating: Partial(), count: wave.count)
            DispatchQueue.concurrentPerform(iterations: wave.count) { idx in
                partials[idx] = scanOne(root: wave[idx])
            }
            for part in partials {
                for (g, a) in part.groups {
                    var merged = groups[g] ?? Acc()
                    merged.bytes += a.bytes
                    merged.logicalBytes += a.logicalBytes
                    merged.files += a.files
                    if a.newest > merged.newest { merged.newest = a.newest }
                    merged.kind = a.kind; merged.restore = a.restore; merged.note = a.note
                    groups[g] = merged
                }
                unreadable.formUnion(part.unreadable)
            }
        }

        // 把所有细分资产组归并到**最外层**资产根（如 `app/build` 与 `app/build/out` 统一归 `app/build`）：
        // 每个文件的字节恰好落在唯一的归并根里，既不重复加总，也不会因为滤掉子组而漏字节。
        let allRoots = Array(groups.keys)
        let outerRoots = dropNested(allRoots)
        var mergedOuter: [String: Acc] = [:]
        for r in allRoots {
            guard let owner = outerRoots.first(where: { r == $0 || r.hasPrefix($0 + "/") }),
                  let a = groups[r] else { continue }
            var m = mergedOuter[owner] ?? Acc()
            m.bytes += a.bytes
            m.logicalBytes += a.logicalBytes
            m.files += a.files
            if a.newest > m.newest { m.newest = a.newest }
            if m.kind == "build_output" || a.kind != "build_output" {
                m.kind = a.kind; m.restore = a.restore; m.note = a.note
            }
            mergedOuter[owner] = m
        }

        let assets: [RegenAsset] = mergedOuter.compactMap { path, a in
            guard a.bytes >= minBytes else { return nil }
            let age = a.newest > 0 ? max(0, Int((now - a.newest) / 86400)) : 0
            guard age >= staleDays else { return nil }
            let fresh: String
            if age < 7 { fresh = "recent" }
            else if age < 30 { fresh = "weeks_old" }
            else if age < 90 { fresh = "stale" }
            else { fresh = "very_stale" }
            return RegenAsset(path: path,
                              name: (path as NSString).lastPathComponent,
                              bytes: a.bytes, logicalBytes: a.logicalBytes, kind: a.kind,
                              staleDays: age, freshness: fresh,
                              restore: a.restore, note: a.note)
        }.sorted { $0.bytes > $1.bytes }

        let total = assets.reduce(Int64(0)) { $0 + $1.bytes }
        let notes = [
            "REGENERABLE ASSETS — not system caches. These were downloaded or generated for projects "
                + "(model weights, dependencies, build outputs). Deleting them does NOT remove source "
                + "code or your own files; it only means re-downloading or rebuilding later.",
            "Hard links are deduplicated by inode and nested asset roots are merged into their outermost "
                + "root: items in assets[] never overlap, so total_bytes is an exact sum. "
                + "bytes = physical space on disk (st_blocks x 512); logical_bytes = file sizes.",
            "Only the reported paths are safe to pass to plan_cleanup. Many of these paths are not in the "
                + "cache knowledge base and will be refused as unknown_to_knowledge_base unless "
                + "the user approves: after showing the list and getting explicit consent, call "
                + "plan_cleanup with user_approved=true.",
            "Read-only. Freshness is based on the newest file in each asset; 'very_stale' means nothing "
                + "inside was touched in over 90 days.",
        ]
        return RegenAssetsReport(roots: scanRoots, assets: assets, totalBytes: total,
                                 assetCount: assets.count, notes: notes,
                                 unreadablePaths: unreadable.sorted())
    }

    /// 从文件路径往上找可删除的资产根。HuggingFace 布局特殊处理：
    /// blobs/ 和 models--*/snapshots/ 共用硬链接，必须整体归到 hf/hub，
    /// 否则只删 snapshots 不放空间。
    private static func assetRoot(for path: String) -> String? {
        // 快速短路：路径里没有任何资产关键词就直接返回，避免几十万次 split 分配
        var hit = path.contains("/hf/hub/")
        if !hit {
            for name in rootNames where path.contains("/\(name)/") { hit = true; break }
        }
        if !hit {
            let low = (path as NSString).pathExtension.lowercased()
            hit = modelExts.contains(low)
        }
        guard hit else { return nil }
        if let r = hubRoot(for: path) { return r }
        let comps = path.split(separator: "/").map(String.init)
        if let ext = comps.last?.split(separator: ".").last?.lowercased(),
           modelExts.contains(ext), comps.count >= 2 {
            // 独立的权重文件：先按所属构建根归，若不在任何构建根里再归父目录
            if let g = deepestRootDir(comps: comps) { return g }
            return "/" + comps.dropLast().joined(separator: "/")
        }
        return deepestRootDir(comps: comps)
    }

    /// 从深到浅找资产根：避免上层容器目录（如 `~/out`、`~/build-src`）被误认成资产根、把源码吞进来。
    /// 末端子目录（如 `.../build/.../out`）若被单独命中，会在 scan 的 outerRoots 归并阶段并进 `.../build`。
    private static func deepestRootDir(comps: [String]) -> String? {
        guard comps.count >= 2 else { return nil }
        for i in stride(from: comps.count - 2, through: 1, by: -1) where rootNames.contains(comps[i]) {
            return "/" + comps[0...i].joined(separator: "/")
        }
        return nil
    }

    private static func hubRoot(for path: String) -> String? {
        let marker = "/hf/hub/"
        guard let range = path.range(of: marker, options: .backwards) else { return nil }
        let upto = path.index(range.lowerBound, offsetBy: "/hf/hub".count)
        return String(path[..<upto])
    }

    /// 这个资产是什么、删了怎么恢复。判定按「最具体的线索优先」。
    private static func classify(root: String, file: String) -> (kind: String, restore: String, note: String) {
        let low = file.lowercased()
        if low.contains("/hf/hub/") || low.contains("models--") {
            return ("model_weights",
                    "Re-download the model (e.g. huggingface-cli pull or re-run the setup script).",
                    "Model weights. Delete the whole hf/hub directory — snapshots and blobs are hard-linked.")
        }
        let isWeightFile = low.hasSuffix(".safetensors") || low.hasSuffix(".ckpt")
            || low.hasSuffix(".pth") || low.hasSuffix(".onnx") || low.hasSuffix(".gguf")
        if isWeightFile || low.contains("/weights/") || low.contains("/checkpoints/") {
            return ("model_weights", "Re-download or re-export the model weights.",
                    "Model weights; regenerable but may take time/bandwidth to fetch again.")
        }
        if low.contains("/node_modules/") || low.contains(".pnpm-store") {
            return ("dependency", "Run npm/pnpm install again.",
                    "Installed JavaScript dependencies; fully regenerable from the lockfile.")
        }
        if low.contains("/.venv/") || low.contains("/venv/") || low.contains("site-packages") {
            return ("dependency", "Recreate the virtual environment and install requirements.",
                    "Python virtual environment; fully regenerable.")
        }
        if low.contains("/.m2/") || low.contains("/.gradle/") || low.contains("/pods/") || low.contains("/carthage/") {
            return ("dependency", "Re-resolve dependencies with the project's package manager.",
                    "Downloaded dependency cache; fully regenerable.")
        }
        if low.contains("__pycache__") {
            return ("bytecode_cache", "Regenerated automatically on next run.",
                    "Python bytecode cache; safe to delete anytime.")
        }
        if low.contains(".benchmarks") || low.contains("/evidence/") {
            return ("history", "Historical records — deleting loses the old results, not source code.",
                    "Past benchmark/evidence output; check before deleting if you cite these.")
        }
        if low.contains("/.build/") || low.contains("deriveddata") || low.contains("/.next/")
            || low.contains("/.nuxt/") || low.contains(".svelte-kit") || low.contains("tsbuildinfo")
            || low.contains("/target/") || low.contains("/dist/") || low.contains("/build/") || low.contains("/out/") {
            return ("build_output", "Rebuild with the project's build command.",
                    "Build output; regenerable from source.")
        }
        return ("build_output", "Rebuild or re-download as appropriate.",
                "Generated asset; verify the project still needs it before deleting.")
    }
}
