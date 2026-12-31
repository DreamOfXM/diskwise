import Foundation

#if canImport(Darwin)
import Darwin
#endif

// ── 任意路径只读探查：下钻一层、最大文件、近期新增 ──
//
// 为什么单趟遍历算完所有指标：以前回答「最近两周涨的 80G 在哪」时，disk_overview
// 只能给到 ~/Library 这一级总数，agent 只能自己写脚本把整棵树再扫两三遍。
// PathExplorer 在一趟 lstat 里顺手记下每个文件的物理块、创建时间（st_birthtime）
// 与修改时间（st_mtime），一次得出子目录排行、Top 大文件和三个时间窗的新增量。
// 只量不删：删除仍走 plan_cleanup / execute_cleanup。

public struct PathChildEntry: Encodable {
    public let path: String
    public let name: String
    /// 整棵子树的物理占用（st_blocks × 512）；若是文件则为该文件大小
    public let bytes: Int64
    public let logicalBytes: Int64
    public let files: Int
    public let isDir: Bool
    /// 这棵子树里存在权限读不到（EPERM/EACCES）的目录——bytes 只是下限
    public let unreadable: Bool
    /// 内容语义：这项是什么（知识库词条或结构画像；与能不能删分开）
    public let what: String?
    public let category: String?
    /// 知识库四档：safe | redo | risky | unknown（unknown 只表示知识库没收录，不代表能删或不能删）
    public let tier: String?

    public init(path: String, name: String, bytes: Int64, logicalBytes: Int64,
                files: Int, isDir: Bool, unreadable: Bool,
                what: String? = nil, category: String? = nil, tier: String? = nil) {
        self.path = path
        self.name = name
        self.bytes = bytes
        self.logicalBytes = logicalBytes
        self.files = files
        self.isDir = isDir
        self.unreadable = unreadable
        self.what = what
        self.category = category
        self.tier = tier
    }
}

public struct PathFileEntry: Encodable {
    public let path: String
    public let bytes: Int64
    public let logicalBytes: Int64
    public let modifiedDays: Int
    public let createdDays: Int

    public init(path: String, bytes: Int64, logicalBytes: Int64,
                modifiedDays: Int, createdDays: Int) {
        self.path = path
        self.bytes = bytes
        self.logicalBytes = logicalBytes
        self.modifiedDays = modifiedDays
        self.createdDays = createdDays
    }
}

public struct PathGrowthEntry: Encodable {
    public let path: String
    public let createdBytes: Int64
    public let createdFiles: Int

    public init(path: String, createdBytes: Int64, createdFiles: Int) {
        self.path = path
        self.createdBytes = createdBytes
        self.createdFiles = createdFiles
    }
}

public struct PathScanReport: Encodable {
    public let path: String
    public let exists: Bool
    public let isDir: Bool
    public let bytes: Int64
    public let logicalBytes: Int64
    public let files: Int
    /// 存在权限受阻目录时为 true，bytes 为下限
    public let partial: Bool
    public let needFullDiskAccessPaths: [String]
    public let needAdminPaths: [String]
    public let skippedSymlinks: Int
    public let skippedVolumes: Int
    public let children: [PathChildEntry]
    public let largestFiles: [PathFileEntry]
    /// 按文件创建时间（birthtime）统计的近 N 天新落盘物理字节：回答「最近多了多少」
    public let created7dBytes: Int64
    public let created14dBytes: Int64
    public let created30dBytes: Int64
    /// 按文件修改时间（mtime）统计的近 N 天写入物理字节（含老文件被改写）
    public let modified7dBytes: Int64
    public let modified14dBytes: Int64
    public let modified30dBytes: Int64
    public let topCreated7d: [PathGrowthEntry]
    public let topCreated14d: [PathGrowthEntry]
    public let topCreated30d: [PathGrowthEntry]
    public let notes: [String]

    enum CodingKeys: String, CodingKey {
        case path, exists, isDir, bytes, files, partial, children, notes
        case logicalBytes = "logical_bytes"
        case needFullDiskAccessPaths = "need_full_disk_access_paths"
        case needAdminPaths = "need_admin_paths"
        case skippedSymlinks = "skipped_symlinks"
        case skippedVolumes = "skipped_volumes"
        case largestFiles = "largest_files"
        case created7dBytes = "created_7d_bytes"
        case created14dBytes = "created_14d_bytes"
        case created30dBytes = "created_30d_bytes"
        case modified7dBytes = "modified_7d_bytes"
        case modified14dBytes = "modified_14d_bytes"
        case modified30dBytes = "modified_30d_bytes"
        case topCreated7d = "top_created_7d"
        case topCreated14d = "top_created_14d"
        case topCreated30d = "top_created_30d"
    }

    public init(path: String, exists: Bool, isDir: Bool, bytes: Int64, logicalBytes: Int64,
                files: Int, partial: Bool, needFullDiskAccessPaths: [String],
                needAdminPaths: [String], skippedSymlinks: Int, skippedVolumes: Int,
                children: [PathChildEntry], largestFiles: [PathFileEntry],
                created7dBytes: Int64, created14dBytes: Int64, created30dBytes: Int64,
                modified7dBytes: Int64, modified14dBytes: Int64, modified30dBytes: Int64,
                topCreated7d: [PathGrowthEntry], topCreated14d: [PathGrowthEntry],
                topCreated30d: [PathGrowthEntry], notes: [String]) {
        self.path = path
        self.exists = exists
        self.isDir = isDir
        self.bytes = bytes
        self.logicalBytes = logicalBytes
        self.files = files
        self.partial = partial
        self.needFullDiskAccessPaths = needFullDiskAccessPaths
        self.needAdminPaths = needAdminPaths
        self.skippedSymlinks = skippedSymlinks
        self.skippedVolumes = skippedVolumes
        self.children = children
        self.largestFiles = largestFiles
        self.created7dBytes = created7dBytes
        self.created14dBytes = created14dBytes
        self.created30dBytes = created30dBytes
        self.modified7dBytes = modified7dBytes
        self.modified14dBytes = modified14dBytes
        self.modified30dBytes = modified30dBytes
        self.topCreated7d = topCreated7d
        self.topCreated14d = topCreated14d
        self.topCreated30d = topCreated30d
        self.notes = notes
    }
}

public enum PathExplorer {

    private struct ChildAcc {
        var bytes: Int64 = 0
        var logical: Int64 = 0
        var files: Int = 0
        var isDir = true
        var unreadable = false
        var extBytes: [String: Int64] = [:]
    }

    /// 只读扫描任意文件或目录。不跨卷、不跟随符号链接、跳过根下一层的 `.Trash`。
    public static func scan(path raw: String, topFilesLimit: Int = 20) -> PathScanReport {
        let path = URL(fileURLWithPath: expandHome(raw)).standardizedFileURL.path
        let rootURL = URL(fileURLWithPath: path)
        let fm = FileManager.default
        var rootST = stat()
        guard lstat(path, &rootST) == 0 else {
            return PathScanReport(
                path: path, exists: false, isDir: false, bytes: 0, logicalBytes: 0,
                files: 0, partial: false, needFullDiskAccessPaths: [], needAdminPaths: [],
                skippedSymlinks: 0, skippedVolumes: 0, children: [], largestFiles: [],
                created7dBytes: 0, created14dBytes: 0, created30dBytes: 0,
                modified7dBytes: 0, modified14dBytes: 0, modified30dBytes: 0,
                topCreated7d: [], topCreated14d: [], topCreated30d: [],
                notes: ["Path does not exist."])
        }
        let rootIsDir = (rootST.st_mode & S_IFMT) == S_IFDIR
        let rootDev = deviceOf(rootURL)
        let now = time(nil)

        var totalBytes: Int64 = 0
        var totalLogical: Int64 = 0
        var totalFiles = 0
        var skippedLinks = 0
        var skippedVols = 0
        var fdaPaths = Set<String>()
        var adminPaths = Set<String>()
        var childAcc: [String: ChildAcc] = [:]
        var hardLinkSeen = Set<String>()
        var bigFiles: [PathFileEntry] = []
        let maxKeep = max(0, topFilesLimit)
        let keepCap = max(maxKeep * 4, 40)

        var c7: Int64 = 0, c14: Int64 = 0, c30: Int64 = 0
        var m7: Int64 = 0, m14: Int64 = 0, m30: Int64 = 0
        var c7ByChild: [String: Int64] = [:], c7Files: [String: Int] = [:]
        var c14ByChild: [String: Int64] = [:], c14Files: [String: Int] = [:]
        var c30ByChild: [String: Int64] = [:], c30Files: [String: Int] = [:]

        // 文件归属的一级子项 key：根目录下第一级目录（或顶层散文件本身）
        func childKey(for filePath: String) -> String {
            guard rootIsDir else { return path }
            if filePath == path { return path }
            let prefixLen = path.hasSuffix("/") ? path.count : path.count + 1
            let rest = String(filePath.dropFirst(prefixLen))
            guard let slash = rest.firstIndex(of: "/") else { return path + "/" + rest }
            return path + "/" + String(rest[..<slash])
        }

        // 先登记一级子项本身（空目录、权限受阻目录也要出现在 children 里）
        if rootIsDir, let topKids = try? fm.contentsOfDirectory(atPath: path) {
            for k in topKids where k != ".Trash" {
                let ck = path + "/" + k
                var st = stat()
                var isDir = true
                if lstat(ck, &st) == 0 { isDir = (st.st_mode & S_IFMT) == S_IFDIR }
                var acc = childAcc[ck] ?? ChildAcc()
                acc.isDir = isDir
                childAcc[ck] = acc
            }
        }

        func record(filePath: String, st: stat) {
            let phys = Int64(st.st_blocks) * 512
            let logi = Int64(st.st_size)
            totalBytes += phys
            totalLogical += logi
            totalFiles += 1

            let ck = childKey(for: filePath)
            var acc = childAcc[ck] ?? ChildAcc()
            acc.bytes += phys
            acc.logical += logi
            acc.files += 1
            let ext = (filePath as NSString).pathExtension
            acc.extBytes[ext, default: 0] += phys
            childAcc[ck] = acc

            let mt = st.st_mtimespec.tv_sec
            let bt = st.st_birthtimespec.tv_sec
            let ageM = now - mt
            let ageC = now - bt
            if ageM <= 7 * 86400 { m7 += phys }
            if ageM <= 14 * 86400 { m14 += phys }
            if ageM <= 30 * 86400 { m30 += phys }
            if ageC <= 7 * 86400 {
                c7 += phys
                c7ByChild[ck, default: 0] += phys
                c7Files[ck, default: 0] += 1
            }
            if ageC <= 14 * 86400 {
                c14 += phys
                c14ByChild[ck, default: 0] += phys
                c14Files[ck, default: 0] += 1
            }
            if ageC <= 30 * 86400 {
                c30 += phys
                c30ByChild[ck, default: 0] += phys
                c30Files[ck, default: 0] += 1
            }

            if maxKeep > 0 {
                bigFiles.append(PathFileEntry(path: filePath, bytes: phys, logicalBytes: logi,
                                             modifiedDays: max(0, Int(ageM / 86400)),
                                             createdDays: max(0, Int(ageC / 86400))))
                if bigFiles.count >= keepCap {
                    bigFiles.sort { $0.bytes > $1.bytes }
                    bigFiles.removeLast(bigFiles.count - maxKeep)
                }
            }
        }

        func markChildUnreadable(_ dir: String) {
            let ck = childKey(for: dir)
            var acc = childAcc[ck] ?? ChildAcc()
            acc.unreadable = true
            childAcc[ck] = acc
        }

        if rootIsDir {
            var stack = [path]
            while let dir = stack.popLast() {
                guard let items = try? fm.contentsOfDirectory(atPath: dir) else {
                    switch probeErrno(dir) {
                    case EPERM:
                        fdaPaths.insert(dir)
                        markChildUnreadable(dir)
                    case EACCES:
                        adminPaths.insert(dir)
                        markChildUnreadable(dir)
                    default: break
                    }
                    continue
                }
                for name in items {
                    if name == ".Trash" && dir == path { continue }
                    let p = (dir as NSString).appendingPathComponent(name)
                    var st = stat()
                    if lstat(p, &st) != 0 { continue }
                    let mode = st.st_mode & S_IFMT
                    if mode == S_IFLNK { skippedLinks += 1; continue }
                    if mode == S_IFDIR {
                        if let d = rootDev, st.st_dev != d { skippedVols += 1; continue }
                        stack.append(p)
                        continue
                    }
                    if mode != S_IFREG { continue }
                    if st.st_nlink > 1 {
                        let key = "\(st.st_dev)-\(st.st_ino)"
                        if hardLinkSeen.contains(key) { continue }
                        hardLinkSeen.insert(key)
                    }
                    record(filePath: p, st: st)
                }
            }
        } else if (rootST.st_mode & S_IFMT) == S_IFREG {
            record(filePath: path, st: rootST)
        }

        func growthList(_ map: [String: Int64], _ fmap: [String: Int]) -> [PathGrowthEntry] {
            map.map { PathGrowthEntry(path: $0.key, createdBytes: $0.value, createdFiles: fmap[$0.key] ?? 0) }
                .sorted { $0.createdBytes > $1.createdBytes }
        }

        let vindex = VerdictIndex.shared
        var children: [PathChildEntry] = childAcc.map { ck, a in
            var what: String? = nil
            var cat: String? = nil
            if a.isDir && a.bytes >= 50_000_000 {
                let sem = SpaceExplainer.quickExplain(path: ck, isDir: true, bytes: a.bytes, extBytes: a.extBytes)
                what = sem.what
                cat = sem.category
            } else if !a.isDir {
                let ext = (ck as NSString).pathExtension
                what = "\((ck as NSString).lastPathComponent) (\(extensionGroupName(for: ext)))"
            }
            return PathChildEntry(path: ck, name: URL(fileURLWithPath: ck).lastPathComponent,
                                  bytes: a.bytes, logicalBytes: max(a.logical, a.bytes),
                                  files: a.files, isDir: a.isDir, unreadable: a.unreadable,
                                  what: what, category: cat,
                                  tier: vindex.verdict(for: ck).tier.rawValue)
        }
        children.sort { $0.bytes > $1.bytes }
        bigFiles.sort { $0.bytes > $1.bytes }
        if bigFiles.count > maxKeep { bigFiles = Array(bigFiles.prefix(maxKeep)) }

        let partial = !fdaPaths.isEmpty || !adminPaths.isEmpty
        let notes: [String] = [
            "bytes are PHYSICAL bytes on disk (st_blocks x 512), matching what deletion can free.",
            "created_*_bytes use APFS file creation time (birthtime): they measure files NEWLY written in this window, "
                + "answering 'what grew recently'. modified_*_bytes use mtime and also count old files rewritten.",
            "Top-level symlinks, other mounted volumes and the top-level .Trash are skipped (same rule as whole-disk scan).",
            "Use child paths from children[] for further drill-down scans with scan_path, or explain_path to judge removability.",
        ]
        return PathScanReport(
            path: path, exists: true, isDir: rootIsDir,
            bytes: totalBytes, logicalBytes: max(totalLogical, totalBytes), files: totalFiles,
            partial: partial,
            needFullDiskAccessPaths: fdaPaths.sorted(), needAdminPaths: adminPaths.sorted(),
            skippedSymlinks: skippedLinks, skippedVolumes: skippedVols,
            children: children, largestFiles: bigFiles,
            created7dBytes: c7, created14dBytes: c14, created30dBytes: c30,
            modified7dBytes: m7, modified14dBytes: m14, modified30dBytes: m30,
            topCreated7d: growthList(c7ByChild, c7Files),
            topCreated14d: growthList(c14ByChild, c14Files),
            topCreated30d: growthList(c30ByChild, c30Files),
            notes: notes)
    }
}
