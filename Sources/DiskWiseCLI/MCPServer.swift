import DiskCleanerCore
import Foundation
import AppKit

// MCP server（stdio）：按行分帧的 JSON-RPC 2.0，不引第三方库。
//
// 协议面刻意做窄：initialize / notifications/initialized / tools/list /
// tools/call / ping，其余带 id 的方法回 -32601——未知方法在 MCP 里几乎总是
// 客户端版本差异，明确报错比静默成功安全。
//
// stdout 只写协议帧（调试一律 stderr），业务错误（被拒/过期/超限）用
// isError: true 的**结果**返回而不是 JSON-RPC error：模型要看的是原因码与
// 下一步指引，不是传输层的报错。

// 整盘账：跟「知识库里能删的位置」是两回事。
// scan_disk 只答「哪些缓存可以清」，落在 500 GB 的盘上往往只有几十 GB；
// 拿它当「磁盘空间都去哪了」的答案就会漏掉九成。disk_overview 才答后者：
// 量家目录顶层 + 系统根，给出量到多少、剩多少没量到，以及每块 APFS 卷各占多少。
// 只量不删——删除仍走 plan_cleanup/trash 那条受限的路。
struct WholeDiskLocation: Encodable {
    let path: String
    let name: String
    /// 真占盘（st_blocks×512）。判断「这块能腾多少」只认它。
    let bytes: Int64
    /// 文件大小相加。与 bytes 差一个量级就是稀疏文件——别按它算可清量。
    let logicalBytes: Int64
    /// physical / logical。远小于 1 说明这块里全是「号称很大、实际只占一点」的文件。
    let sparseRatio: Double
    let files: Int
    let unreadable: Bool
    let needFullDiskAccess: Int
    let needAdmin: Int
    /// 这块是什么（user_data / system / developer / app_support / media …）。
    let kind: String
    /// 这一块大致该怎么看：has_removable | review | keep。
    /// 是**粗判**，只按名字和所属位置；逐条建议在 scan_unused 里。
    let recommend: String
    /// 这块里最近一次文件改动距今多少天。-1 = 拿不到。
    ///
    /// 顶层目录几乎总是 0（总有某个文件今天被写过），所以它**不是**「这块还在用」的证据，
    /// 只是「最近有人碰过里面某个文件」。判断新旧请用 scan_unused 的 stale_days。
    let newestFileDays: Int
    /// 因是软链/跨卷而没算进来的条目数——解释「为什么比 Finder 少」。
    let skippedLinks: Int
    let skippedVolumes: Int

    enum CodingKeys: String, CodingKey {
        case path, name, bytes, files, unreadable, kind, recommend
        case logicalBytes = "logical_bytes"
        case sparseRatio = "sparse_ratio"
        case needFullDiskAccess = "need_full_disk_access"
        case needAdmin = "need_admin"
        case newestFileDays = "newest_file_days"
        case skippedLinks = "skipped_symlinks"
        case skippedVolumes = "skipped_volumes"
    }
}

/// 授权状态：哪些目录因为权限读不到、当前有没有「完全磁盘访问」。
/// macOS 不允许程序自己给自己授权，所以这个结构自带 next_step——
/// 告诉调用方（Agent 或人）去哪勾、勾完怎么让新权限生效。
struct AccessStatus: Encodable {
    let hasFullDiskAccess: Bool
    let needFullDiskAccessDirs: Int
    let needAdminDirs: Int
    let settingsURL: String
    let nextStep: String
    /// 本次扫描结果是否因权限而不完整——为 true 时调用方必须把「哪里没扫到」转告用户
    let partial: Bool
    /// 权限受阻的具体目录路径示例（最多 100 条）；总数见 unreadablePathCount
    let unreadablePaths: [String]
    let unreadablePathCount: Int
    /// 本次扫描是否自动为你打开了系统授权设置页
    let settingsOpened: Bool
    /// 是否发起了授权请求（含之前已打开过而跳过重复弹窗的情况）
    let authRequested: Bool

    enum CodingKeys: String, CodingKey {
        case hasFullDiskAccess = "has_full_disk_access"
        case needFullDiskAccessDirs = "need_full_disk_access_dirs"
        case needAdminDirs = "need_admin_dirs"
        case settingsURL = "settings_url"
        case nextStep = "next_step"
        case partial
        case unreadablePaths = "unreadable_paths"
        case unreadablePathCount = "unreadable_path_count"
        case settingsOpened = "settings_opened"
        case authRequested = "auth_requested"
    }

    var isBlocked: Bool { needFullDiskAccessDirs > 0 || needAdminDirs > 0 }
}

/// 整盘账里的一块：有名字、有字节、说明它是什么、能不能删。
/// 要求：所有 bucket 加起来 == used_physical，一块都不许是「没量到」的黑洞。
struct WholeDiskBucket: Encodable {
    let name: String
    let bytes: Int64
    let kind: String        // user_data | system_volume | apfs_internal
    let removable: Bool     // 这个工具能不能动它
    let explanation: String

    enum CodingKeys: String, CodingKey {
        case name, bytes, kind, removable, explanation
    }
}

struct WholeDiskOverview: Encodable {
    let scope: String
    let volume: [String: Int64]
    let apfsVolumes: [String: Int64]
    let coverage: [String: Int64]
    let locations: [WholeDiskLocation]
    /// 闭合账：每块都有归属，总和 == used_physical
    let buckets: [WholeDiskBucket]
    /// 用户数据大头的不重叠拆解树：每个节点带「是什么（what）」与独立的可删性评级（tier）。
    let breakdown: [SpaceBreakdownNode]
    let breakdownSummary: [String: Int64]
    /// 权限读不到的目录 + 授权入口。不是「盘上有黑洞」，是「去哪把这段量回来」。
    let access: AccessStatus
    let notes: [String]

    enum CodingKeys: String, CodingKey {
        case scope, volume, coverage, locations, buckets, access, notes, breakdown
        case apfsVolumes = "apfs_volumes"
        case breakdownSummary = "breakdown_summary"
    }
}

/// 文本树贪心展开用的包装：优先把空间最大的折叠分支展开，让有限行数都落在真正的大头上。
private final class BreakdownRenderBox {
    let node: SpaceBreakdownNode
    var kids: [BreakdownRenderBox]?
    init(_ node: SpaceBreakdownNode) { self.node = node }
}

enum MCPServer {

    /// 客户端在 initialize 里自报的名字（clientInfo.name），落进操作日志回答
    /// 「这次是谁干的」。没 initialize 就直接调、或没报名字的，记 "mcp"。
    static var clientName = "mcp"

    static func run() async {
        let stdin = FileHandle.standardInput
        var buffer = Data()
        // 同步逐块读 + 手动按 \n 分帧：readabilityHandler 的回调不保证行完整，
        // 而每条消息必须独占一行（MCP stdio 规范，正文不得内嵌换行）
        while true {
            let chunk = stdin.availableData
            if chunk.isEmpty { break }   // EOF：客户端走了，跟着退
            buffer.append(chunk)
            while let idx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<idx]
                buffer = Data(buffer[buffer.index(after: idx)...])
                let line = String(data: lineData, encoding: .utf8) ?? ""
                if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    await handle(line: line)
                }
            }
        }
    }

    // MARK: - 帧处理

    static func handle(line: String) async {
        guard let req = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            reply(id: nil, error: (code: -32700, message: "Parse error"))
            return
        }
        let id = req["id"]
        let method = req["method"] as? String ?? ""
        // 通知（无 id）不回包——回了客户端只会当协议错误
        guard id != nil else { return }
        let params = req["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            let supported = ["2025-06-18", "2025-03-26", "2024-11-05"]
            let version = (requested != nil && supported.contains(requested!)) ? requested! : "2025-06-18"
            // 自报名字记下来：execute 时随操作落日志（来源标注见 clientName）
            if let info = params["clientInfo"] as? [String: Any],
               let name = info["name"] as? String, !name.isEmpty {
                clientName = name
            }
            reply(id: id, result: [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "diskwise", "version": cliVersion()],
                "instructions": "DiskWise has four different views, do not confuse them. "
                    + "disk_overview answers 'where did my disk space go' by measuring top-level locations "
                    + "across the whole volume (read-only), with every byte closed into named buckets. "
                    + "scan_disk answers 'what can be safely removed' for locations the cleanup "
                    + "knowledge base knows — its total is NOT the disk's used space. "
                    + "scan_project_assets finds regenerable assets INSIDE projects (model weights, "
                    + "node_modules, .venv, build outputs, old benchmarks) that the whitelist misses. "
                    + "scan_unused finds the rest of what people stop needing — apps nobody opened, old "
                    + "session history, backups, duplicate tool versions, installers, stale projects — and "
                    + "rates each one safe / review / keep / blocked with the reason. "
                    + "For 'why is my disk full' call disk_overview; for 'what can I get rid of' call "
                    + "scan_unused AND scan_disk AND scan_project_assets, then present the combined "
                    + "recommendation. Never report an item as deletable unless its recommend is 'safe' "
                    + "or 'review' — 'blocked' items need a human action, and 'keep' items must stay. "
                    + "Every scan reports permission gaps in access: when unreadable folders are hit, "
                    + "scans automatically open Full Disk Access settings (unless request_access=false) "
                    + "AND list the exact unreadable paths — you MUST relay those unscanned paths to the user, "
                    + "never present partial numbers as complete. After enabling Full Disk Access (for DiskWise "
                    + "and the host client app if applicable), the MCP server MUST be restarted before re-scanning. "
                    + "Use scan_path to inspect ANY arbitrary folder: children ranked by size, largest files, "
                    + "and bytes newly created in 7/14/30 days. "
                    + "Use explain_path, plan_cleanup, then execute_cleanup (Trash only, undoable) to remove items. "
                    + "execute_cleanup moves items to Trash — space is only reclaimed AFTER the Trash is emptied. "
                    + "Always show the plan summary and get consent before execute_cleanup. For paths refused "
                    + "as unknown_to_knowledge_base that the user explicitly approved, call plan_cleanup with "
                    + "user_approved=true so cleanup stays inside DiskWise's audited, undoable pipeline.",
            ])
        case "notifications/initialized", "initialized":
            // 到这里说明它带了 id（不合规但无害）：按通知处理，不回包
            break
        case "ping":
            reply(id: id, result: [:])
        case "tools/list":
            reply(id: id, result: ["tools": tools()])
        case "tools/call":
            guard let name = params["name"] as? String else {
                reply(id: id, error: (code: -32602, message: "Invalid params: missing tool name"))
                return
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let (payload, isError) = await dispatch(name: name, arguments: arguments)
            var result: [String: Any] = [
                "content": [["type": "text", "text": payload.text]],
                "structuredContent": payload.structured,
            ]
            if isError { result["isError"] = true }
            reply(id: id, result: result)
        default:
            reply(id: id, error: (code: -32601, message: "Method not found: \(method)"))
        }
    }

    static func reply(id: Any?, result: [String: Any]) {
        var msg: [String: Any] = ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result]
        if id == nil { msg.removeValue(forKey: "id") }
        write(msg)
    }

    static func reply(id: Any?, error: (code: Int, message: String)) {
        var envelope: [String: Any] = ["jsonrpc": "2.0", "error": [
            "code": error.code, "message": error.message,
        ]]
        if let id { envelope["id"] = id } else { envelope["id"] = NSNull() }
        write(envelope)
    }

    static func write(_ msg: [String: Any]) {
        let opt: JSONSerialization.WritingOptions = [.sortedKeys]
        guard let data = try? JSONSerialization.data(withJSONObject: msg, options: opt) else { return }
        var out = data
        out.append(0x0A)   // 一行一帧，不带内嵌换行
        FileHandle.standardOutput.write(out)
    }

    // MARK: - 工具表

    static func tools() -> [[String: Any]] {
        let readOnly = ["readOnlyHint": true] as [String: Any]
        func tool(_ name: String, _ desc: String, props: [String: Any], required: [String],
                  annotations: [String: Any] = [:]) -> [String: Any] {
            [
                "name": name,
                "description": desc,
                "inputSchema": ["type": "object", "properties": props, "required": required],
                "annotations": annotations.isEmpty ? readOnly : annotations,
            ]
        }
        let pathProp = ["type": "string",
                        "description": "Absolute path; ~ and $HOME are expanded"] as [String: Any]
        let reqAccessProp: [String: Any] = [
            "type": "boolean",
            "description": "Default true: when unreadable (Full Disk Access-blocked) folders are encountered "
                + "during the scan, automatically open System Settings › Full Disk Access to request the grant "
                + "(at most once per 10 minutes per process so repeated tool calls do not spam windows). "
                + "Either way, results always state explicitly which paths could NOT be scanned. "
                + "Set false only if the user asked not to open settings windows.",
        ]
        let forceAccessProp: [String: Any] = [
            "type": "boolean",
            "description": "Default false. With request_access=true, bypass the 10-minute anti-spam cooldown and "
                + "open the Full Disk Access settings page again right now.",
        ]
        return [
            tool("disk_overview",
                 "WHERE SPACE GOES (disclosure-first): measure the whole volume and return a closed "
                 + "accounting PLUS a non-overlapping breakdown tree (breakdown[]) of the big user-data "
                 + "folders. Every node tells WHAT it is and who created it (what, origin, category, "
                 + "file-type mix and largest contents) SEPARATELY from removal cost (tier, agent_may_trash). "
                 + "Always present the big breakdown items to the user so they can judge what is no longer "
                 + "needed — do NOT substitute scan_disk's cache list for the 100s-of-GB user-data picture. "
                 + "Also reports APFS volume split and unreadable paths (auto-requests Full Disk Access). "
                 + "Drill further with scan_path, or call scan_disk for the cache whitelist only.",
                 props: [
                     "request_access": reqAccessProp,
                     "force_request_access": forceAccessProp,
                     "include_breakdown": ["type": "boolean", "description": "Default true. Set false for a faster totals-only overview without drilling into big subfolders."] as [String: Any],
                     "breakdown_min_bytes": ["type": "integer", "description": "Minimum physical bytes for a top-level folder to be included in breakdown (default 500000000 = 500 MB)."] as [String: Any],
                     "drill_min_bytes": ["type": "integer", "description": "Minimum physical bytes for a child branch to be listed as a breakdown child (default 400000000 = 400 MB; anything not listed is shown in an explicit remainder leaf row with its largest item names)."] as [String: Any],
                     "breakdown_depth": ["type": "integer", "description": "Max breakdown tree depth below each top-level location (default 6, max 7; .app bundles are never expanded internally)."] as [String: Any],
                 ], required: []),
            tool("scan_path",
                 "SCAN ANY PATH (read-only, works outside the cleanup whitelist): measure ANY file or folder "
                 + "you give it — /opt, /usr/local, ~/Library/Containers, a project's subfolder, anything. "
                 + "In ONE pass it returns: (1) immediate children ranked by physical size (subtrees summed, "
                 + "no double counting); (2) largest files anywhere inside (top_files, default 20); "
                 + "(3) bytes NEWLY CREATED in the last 7/14/30 days (APFS birthtime — answers 'what grew "
                 + "recently', plus which child folders grew most); (4) bytes modified in 7/14/30 days. "
                 + "Use it to drill down from disk_overview locations (e.g. '~/Library' -> Containers -> "
                 + "com.iqiyi.player) instead of writing your own script. Always carries access: unreadable "
                 + "directories are reported explicitly and trigger an access request by default.",
                 props: [
                     "path": pathProp,
                     "limit": ["type": "integer", "description": "Max child entries listed in text (default 40; structured has all children above threshold)"],
                     "top_files": ["type": "integer", "description": "How many of the largest files to report (default 20; 0 disables)"],
                     "request_access": reqAccessProp,
                     "force_request_access": forceAccessProp,
                 ], required: ["path"]),
            tool("open_access_settings",
                 "Opens System Settings › Privacy & Security › Full Disk Access so the user can "
                 + "grant access to protected folders. macOS forbids an app granting itself access — "
                 + "a human must toggle it. If this MCP was launched by a client app (e.g. WorkBuddy), "
                 + "macOS may attribute TCC permission to that client process, so enable Full Disk Access "
                 + "for BOTH DiskWise and the host client app. After enabling, this MCP server must be "
                 + "QUIT AND REOPENED before the grant takes effect. Opens a settings window; touches nothing on disk.",
                 props: [:], required: [],
                 annotations: ["readOnlyHint": false, "openWorldHint": true]),
            tool("scan_disk",
                 "CLEANUP LIST ONLY — NOT a whole-disk accounting. Lists cache/developer locations "
                 + "the knowledge base knows how to remove, plus signature-discovered engine caches. "
                 + "Its total is far smaller than used disk space by design; use disk_overview for "
                 + "where space goes (and scan_path to inspect any arbitrary folder). Read-only. "
                 + "Always reports permission gaps in access (and requests access by default when blocked).",
                 props: [
                     "category": ["type": "string", "enum": ["all", "dev", "ai_models", "apps"]] as [String: Any],
                     "min_bytes": ["type": "integer", "description": "Minimum size in bytes (decimal), e.g. 100000000"] as [String: Any],
                     "request_access": reqAccessProp,
                     "force_request_access": forceAccessProp,
                 ], required: []),
            tool("scan_project_assets",
                 "REGENERABLE ASSETS HIDDEN INSIDE PROJECTS — the piece scan_disk CANNOT see. "
                 + "Scans project folders for downloaded/generated things that are safe to remove "
                 + "because they can be fetched or rebuilt: model weights (HuggingFace hubs, "
                 + ".safetensors/.ckpt), dependency installs (node_modules, .venv, .m2, Pods), "
                 + "build outputs (dist, build, .build, target, .next), bytecode caches and old "
                 + "benchmark/evidence records. Hard links are deduplicated by inode so shared "
                 + "model blocks are counted once. Each asset has size, staleness (days untouched), "
                 + "kind and how to restore. THIS IS THE RIGHT TOOL for 'stale/expired junk that "
                 + "isn't a cache' and often finds far more than scan_disk. Read-only; pass the "
                 + "reported paths to plan_cleanup to actually free space. Optional: roots (array "
                 + "of absolute dirs; default = home top-level, excluding Library), min_bytes "
                 + "(default 100000000), stale_days (e.g. 90 to show only untouched-for-90-days).",
                 props: [
                     "roots": ["type": "array", "items": ["type": "string"],
                               "description": "Absolute directories to scan; default home top-level"] as [String: Any],
                     "min_bytes": ["type": "integer", "description": "Minimum asset size in bytes (decimal), default 100000000"] as [String: Any],
                     "stale_days": ["type": "integer", "description": "Only assets untouched for at least this many days; default 0 (all)"] as [String: Any],
                     "request_access": reqAccessProp,
                     "force_request_access": forceAccessProp,
                 ], required: []),
            tool("scan_unused",
                 "WHAT YOU PROBABLY NO LONGER NEED — the layer the other tools miss. Finds "
                 + "installed apps nobody opened for months, old session/conversation history, "
                 + "backup and snapshot folders, duplicate versions of the same tool (pipx, "
                 + "homebrew Cellar), installers/disk images that were never deleted, and stale "
                 + "project folders. Every item carries a verdict: safe (delete, lose nothing), "
                 + "review (probably unused but holds data — a human should look), keep, or "
                 + "blocked with a reason (needs_admin | sip | readonly_volume | in_use | "
                 + "functional_dependency) plus what a person can do instead. Sizes are physical "
                 + "bytes; logical_bytes and sparse items are flagged so you never promise space "
                 + "that will not be freed. Staleness always states its basis: file_mtime | "
                 + "container_date | last_used_date (snapshots are judged by the container, never "
                 + "by the old timestamps inside). RECOMMENDATIONS ONLY — it deletes nothing. "
                 + "Pair with disk_overview (where space goes) and scan_disk (caches) for the "
                 + "full picture; this is the right tool for 'is there anything useless left?'.",
                 props: [
                     "roots": ["type": "array", "items": ["type": "string"],
                               "description": "Absolute dirs to inspect instead of the default home top level"] as [String: Any],
                     "min_bytes": ["type": "integer", "description": "Minimum item size in bytes (decimal), default 200000000"] as [String: Any],
                     "stale_days": ["type": "integer", "description": "How long 'unused' means, default 90 days"] as [String: Any],
                     "request_access": reqAccessProp,
                     "force_request_access": forceAccessProp,
                 ], required: []),
            tool("explain_path",
                 "Explain one path: what it is, what happens if deleted, how to restore, and whether the "
                 + "agent may trash it (refusal codes tell you why not). Read-only.",
                 props: ["path": pathProp], required: ["path"]),
            tool("plan_cleanup",
                 "Draw up a cleanup plan for the given paths. Touches NOTHING — returns plan_id, per-item "
                 + "sizes/tiers and refusals. ALWAYS show the summary to the user and get explicit consent "
                 + "before calling execute_cleanup. Plans expire after 10 minutes; re-plan if expired. "
                 + "If paths are refused as unknown_to_knowledge_base / not_a_known_location but the user "
                 + "HAS explicitly approved cleaning them, re-call with user_approved=true so it goes "
                 + "through DiskWise's audited/undoable Trash pipeline instead of external shell tools.",
                 props: [
                     "paths": ["type": "array", "items": ["type": "string"]] as [String: Any],
                     "user_approved": ["type": "boolean", "description":
                         "Default false (agent-safe strict mode). Set true ONLY after the user explicitly "
                         + "confirmed THIS cleanup in conversation. Equivalent to --i-am-human: allows "
                         + "unknown_to_knowledge_base and sub-paths of known locations, and $TMPDIR "
                         + "(/var/folders/.../T/) sub-items (refused with needs_human_approval in strict mode); "
                         + "still refuses risky/may_lose_data, protected roots (including T itself), symlinks and system dirs."] as [String: Any],
                 ],
                 required: ["paths"]),
            tool("execute_cleanup",
                 "Execute a plan by id: moves the planned items to the Trash (the ONLY removal path — "
                 + "nothing is ever permanently deleted) and records an undoable operation. IMPORTANT: "
                 + "moving to Trash does NOT free disk space — total_bytes is the size moved, not space "
                 + "reclaimed. The user must empty the Trash (in Finder) to actually free it. Every item "
                 + "is re-validated at execution time. Permission failures return reason=permission_denied "
                 + "with next_step; container failures include suggested_subpaths to retry.",
                 props: ["plan_id": ["type": "string"] as [String: Any]],
                 required: ["plan_id"],
                 annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false,
                               "openWorldHint": false] as [String: Any]),
            tool("undo_cleanup",
                 "Restore every item of an operation (or the latest one) from the Trash to its original "
                 + "place. Items already gone from the Trash are reported, not treated as failures.",
                 props: ["operation_id": ["type": "string"] as [String: Any]], required: [],
                 annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false,
                               "openWorldHint": false] as [String: Any]),
            tool("cleanup_history",
                 "List recent operations with their items and whether they were undone. Read-only.",
                 props: ["limit": ["type": "integer"] as [String: Any]], required: []),
            tool("diag_coverage",
                 "Diagnostics coverage: run the bounded category discovery (crash-dump structures under "
                 + "app data, .ips/.hang/.panic report folders) and report hits plus every observed "
                 + "location the app cannot touch (outside_allowed, blacklisted_system_dir, "
                 + "unknown_class). Read-only; deletion is not offered here.",
                 props: [:], required: []),
            tool("diag_velocity",
                 "Growth velocity per crash-dump entry: compares the latest scan snapshot with the "
                 + "previous one (>= 10 min apart). tier 'fast' means a burst (red badge in the app), "
                 + "'growth' means accumulated volume over a long gap. Read-only.",
                 props: [:], required: []),
            tool("diag_probe",
                 "Content attribution for one crash-dump directory: reads the first 64 KB of up to 5 "
                 + "sample .dmp files to tell which process wrote them. Origin fingerprints are ALWAYS "
                 + "redacted in output. Requires the local 'content probe' switch to be enabled in the "
                 + "app's settings; refuses otherwise. Read-only.",
                 props: ["path": pathProp], required: ["path"]),
        ]
    }

    // MARK: - 分发

    struct ToolOut {
        let text: String
        let structured: [String: Any]
    }

    /// 整盘扫描：把 App 总览页那套「每个顶层目录单独量」的口径搬到 CLI。
    /// 并发只开 6 路——跟 Core 的 dirLevel 一样，多了会跟主流程抢线程；
    /// 而且这里每个目标都是一整棵子树，并发太高只会把磁盘 IO 打满。
    static func wholeDiskOverview(requestAccess: Bool = true,
                                  forceRequestAccess: Bool = false,
                                  includeBreakdown: Bool = true,
                                  breakdownMinBytes: Int64 = 500_000_000,
                                  drillMinBytes: Int64 = 400_000_000,
                                  breakdownDepth: Int = 6) async -> WholeDiskOverview {
        let scope = ScanScope.effective
        let home = homePath()
        var targets: [(name: String, path: String)] = []
        var seen = Set<String>()
        func add(_ name: String, _ path: String) {
            guard seen.insert(URL(fileURLWithPath: path).standardizedFileURL.path).inserted else { return }
            targets.append((name, path))
        }
        // 家目录顶层逐个量，而不是把整个 ~ 当一处——整棵量完只有一个总数，
        // 回答不了「哪个目录吃掉了空间」。废纸篓不进账（它在废纸篓弧上另算）。
        if let kids = try? FileManager.default.contentsOfDirectory(atPath: home) {
            for k in kids.sorted() where k != ".Trash" {
                let p = (home as NSString).appendingPathComponent(k)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
                    add("~/\(k)", p)
                }
            }
        }
        add("/Applications", applicationsDir())
        if scope == .disk {
            for r in systemScanRoots() where r.lastPathComponent != "Applications" {
                let name: String
                if homeIsDemo {
                    let h = homePath()
                    name = r.path.hasPrefix(h + "/") ? String(r.path.dropFirst(h.count)) : r.path
                } else {
                    name = r.path
                }
                add(name, r.path)
            }
        }

        // 预热 App 索引（后面 6 路并发遍历都会查它）
        _ = InstalledAppIndex.shared
        var reports: [(name: String, path: String, scan: DirScan)] = []
        var breakdownNodesByPath: [String: SpaceBreakdownNode] = [:]
        var i = 0
        while i < targets.count {
            let wave = Array(targets[i..<min(i + 6, targets.count)])
            i += wave.count
            let batch = await withTaskGroup(of: (String, String, SpaceBreakdownLocationResult).self) { group in
                for t in wave {
                    group.addTask {
                        let r = SpaceBreakdown.scanLocation(
                            path: t.path, maxDepth: includeBreakdown ? breakdownDepth : 0,
                            childMinBytes: drillMinBytes)
                        return (t.name, t.path, r)
                    }
                }
                var out: [(String, String, SpaceBreakdownLocationResult)] = []
                for await r in group { out.append(r) }
                return out
            }
            for b in batch {
                reports.append((b.0, b.1, b.2.scan))
                breakdownNodesByPath[b.1] = b.2.node
            }
        }
        let now = Date()
        let locations = reports.map { r -> WholeDiskLocation in
            let view = AdviceScanner.quickView(name: r.name, path: r.path)
            let logical = max(r.scan.logicalBytes, r.scan.bytes)
            let ratio = logical > 0 ? Double(r.scan.bytes) / Double(logical) : 1
            let stale = r.scan.newest.map { max(0, Int(now.timeIntervalSince($0) / 86400)) } ?? -1
            return WholeDiskLocation(path: r.path, name: r.name, bytes: r.scan.bytes,
                                     logicalBytes: r.scan.logicalBytes,
                                     sparseRatio: (ratio * 1000).rounded() / 1000,
                                     files: r.scan.files,
                                     unreadable: !r.scan.needFullDiskAccess.isEmpty || !r.scan.needAdmin.isEmpty,
                                     needFullDiskAccess: r.scan.needFullDiskAccess.count,
                                     needAdmin: r.scan.needAdmin.count,
                                     kind: view.kind, recommend: view.recommend,
                                     newestFileDays: stale,
                                     skippedLinks: r.scan.symlinksSkipped,
                                     skippedVolumes: r.scan.crossVolumeSkipped)
        }.sorted { $0.bytes > $1.bytes }
        let covered = locations.reduce(Int64(0)) { $0 + $1.bytes }

        let usage = volumeUsage()
        let split = usage.flatMap { volumeSplit(diskUsed: $0.usedPhysical) }
        let usedPhysical = usage?.usedPhysical ?? 0
        var volume: [String: Int64] = [:]
        if let u = usage {
            volume = ["total": u.total, "free": u.free, "purgeable": u.purgeable,
                      "available": u.available, "used": u.used, "used_physical": u.usedPhysical]
        }
        var apfs: [String: Int64] = [:]
        if let s = split {
            apfs = ["data_volume": s.dataVolume, "sealed_system": s.sealedSystem,
                    "virtual_memory": s.virtualMemory, "boot_and_recovery": s.bootAndRecovery,
                    "unattributed": s.unattributed]
        }
        // 闭合账：整块盘已用的每一字节都归到一块有名字、标明能不能删的桶里，
        // 所有桶加起来 == usedPhysical，不再留「没量到」这种说不清的黑洞。
        //
        // 账的推法（拿不到 APFS 分卷账时降级到最下面一支）：
        //   用户数据(扫到的目录) + data 卷内部块 + 密封系统卷 + VM 卷
        //   + 引导/恢复/更新卷 + 容器其余卷与元数据 = 整块盘已用
        // 其中「data 卷内部块」= data 卷报的占用 − 逐目录扫到的和。这部分是克隆块、
        // 稀疏文件、快照保留块和文件系统元数据：它们占物理块，但不对应任何可见文件，
        // du / Finder / 本工具都列不出具体文件，只能作为系统结构整体报一个名字。
        var buckets: [WholeDiskBucket] = []
        // APFS clonefile copies share physical extents but are counted in full per file by st_blocks.
        // When the gross per-directory sum exceeds what the data volume can physically hold after
        // fixed system volumes, the excess is double-counted clone sharing — never book it as removable user data.
        var cloneOvercount: Int64 = 0
        var userBookBytes = covered
        if let s = split, usedPhysical > 0 {
            let fixedSystem = s.sealedSystem + s.virtualMemory + s.bootAndRecovery
            let maxUserBook = max(0, usedPhysical - fixedSystem)
            if covered > maxUserBook {
                cloneOvercount = covered - maxUserBook
                userBookBytes = maxUserBook
            }
            let dataInternal = max(0, s.dataVolume - userBookBytes)
            let userExplain = cloneOvercount > 0
                ? "Book estimate of user-data share AFTER capping out clone-shared double counting (gross per-file sum is larger by \(SpaceExplainer.humanShort(cloneOvercount))). Locations[] and breakdown[] sizes are per-file gross sums and include shared clone blocks, so deleting one clone can free much less than its listed size."
                : "Files under home folders and shared roots, including some system-owned folders such as /Applications and /private. Do NOT delete this whole bucket. Present the non-overlapping breakdown[] big items to the user with their 'what' explanation so they can judge what they no longer need; scan_disk is only the small cache-whitelist subset."
            buckets.append(WholeDiskBucket(
                name: "User data (scanned)", bytes: userBookBytes, kind: "user_data", removable: true,
                explanation: userExplain))
            buckets.append(WholeDiskBucket(
                name: "Data volume internals", bytes: dataInternal, kind: "apfs_internal", removable: false,
                explanation: "Physical blocks on the data volume that no directory scan could name. Two very different things land here: (a) clones, sparse files, snapshot-held blocks and filesystem metadata, which really are undeletable; and (b) any system cache the scan could not read without root — most often /System/Volumes/Data/.Spotlight-V100, seen at 47 GB on one machine where the normal size is 2-5 GB. If this bucket is unusually large, check the caches with `sudo du -shx /System/Volumes/Data/.Spotlight-V100` BEFORE concluding it is all system structure: that single index was the largest reclaimable item on the whole disk."))
            buckets.append(WholeDiskBucket(
                name: "Sealed system volume", bytes: s.sealedSystem, kind: "system_volume", removable: false,
                explanation: "Read-only macOS system, SIP protected. Cannot be deleted."))
            buckets.append(WholeDiskBucket(
                name: "VM volume", bytes: s.virtualMemory, kind: "system_volume", removable: false,
                explanation: "Swap files and hibernation image. System-managed, cannot be deleted."))
            buckets.append(WholeDiskBucket(
                name: "Boot / Recovery / Update", bytes: s.bootAndRecovery, kind: "system_volume", removable: false,
                explanation: "Preboot, Recovery and Update volumes that boot and restore macOS. Cannot be deleted."))
            // 余下的：容器里别的角色卷（xarts、iSCPreboot 等）和容器级记账。
            // 用整块盘已用减掉前面所有块，保证与前五块严格闭合。
            let otherVolumes = max(0, usedPhysical - userBookBytes - dataInternal
                - s.sealedSystem - s.virtualMemory - s.bootAndRecovery)
            buckets.append(WholeDiskBucket(
                name: "Other APFS volumes & metadata", bytes: otherVolumes, kind: "apfs_internal", removable: false,
                explanation: "Remaining APFS volumes (xarts, iSCPreboot, etc.) and container bookkeeping. System-managed, cannot be deleted."))
        } else {
            // 拿不到分卷账：仍不黑洞，整块归到一块有名字的桶里
            let ub = min(covered, usedPhysical)
            cloneOvercount = covered - ub
            userBookBytes = ub
            buckets.append(WholeDiskBucket(
                name: "User data (scanned)", bytes: userBookBytes, kind: "user_data", removable: true,
                explanation: "Files under home folders and shared roots. Present breakdown[] to the user to explain what the big folders are; scan_disk is only the cache-whitelist subset."))
            buckets.append(WholeDiskBucket(
                name: "Outside scan scope", bytes: max(0, usedPhysical - userBookBytes),
                kind: "system_volume", removable: false,
                explanation: "System volumes and on-disk structures outside the scan roots; APFS per-volume split unavailable on this machine."))
        }

        let breakdownRoots: [SpaceBreakdownNode] = includeBreakdown
            ? locations.compactMap { breakdownNodesByPath[$0.path] }.filter { $0.bytes >= breakdownMinBytes }.sorted { $0.bytes > $1.bytes }
            : []
        let breakdownRootsBytes = breakdownRoots.reduce(Int64(0)) { $0 + $1.bytes }
        var notes: [String] = [
            "CLOSED ACCOUNTING: buckets[] sum to used_physical — every byte of used space has a named bucket. coverage splits the total into measured_user_data (walked by the scanner) and system_side (volumes, VM and unnamed blocks); system_side is NOT a hole, it is the floor.",
            "Buckets with removable=false are system or filesystem structures: they are reported so you can see why the disk is full, but this tool will never delete them.",
            "DISCLOSURE FIRST: breakdown[] explains WHAT the big user-data chunks are (origin, contents, plain-English what) with tier/agent_may_trash kept separate. When the user asks 'what is taking up my disk', show breakdown big items and let the user decide what they no longer need — do NOT reduce the answer to scan_disk's cache whitelist.",
            "To see ONLY known cleanup caches, call scan_disk — it is a subset, not a whole-disk breakdown.",
            "IMPORTANT: scan_disk misses regenerable assets INSIDE projects (model weights, node_modules, .venv, build outputs) — often the biggest removable space on a dev machine. ALWAYS also call scan_project_assets for a complete cleanup picture; it deduplicates hard-linked model blocks and reports staleness.",
        ]
        let fdaPaths = Array(Set(reports.flatMap { $0.scan.needFullDiskAccess })).sorted()
        let adminPaths = Array(Set(reports.flatMap { $0.scan.needAdmin })).sorted()
        let access = makeAccessStatus(fdaPaths: fdaPaths, adminPaths: adminPaths,
                                      requestAccess: requestAccess, forceRequest: forceRequestAccess)
        if access.isBlocked {
            notes.append("\(access.needFullDiskAccessDirs) directory(ies) need Full Disk Access and "
                + "\(access.needAdminDirs) need admin/root; their sizes are lower bounds. "
                + "access.partial is true and access.unreadable_paths lists the unscanned locations. "
                + "Sizes here are undercounts until access is granted — see access.next_step.")
        }
        if split == nil {
            notes.append("APFS per-volume split unavailable on this machine; system space is one combined bucket.")
        }
        if cloneOvercount > 0 {
            notes.append("APFS CLONE SHARING WARNING: summing st_blocks per file gives \(covered) bytes across top-level folders, which exceeds the physical space available after system volumes by \(cloneOvercount) bytes (gross double-counted clone extents, e.g. code_sign_clone or agent task snapshots). Buckets are capped to stay closed; individual item sizes in locations[]/breakdown[] remain gross file sums and deleting clones may reclaim much less.")
        }
        let accounted = buckets.reduce(Int64(0)) { $0 + $1.bytes }
        // 这里的键只描述「体积怎么分」。早先叫 unmeasured，读起来像「没量到」，
        // 实际含义是「不在用户数据里的那部分」（系统卷 + VM + 无名块）——实测被
        // 理解成「还有几十 G 是黑洞」，而那个数其实就是系统地基。计数也别塞进来：
        // 顶层本来就有 locations[] 和 buckets[] 两个数组，长度自己数得出来。
        let coverage: [String: Int64] = [
            "measured_user_data": covered,
            "gross_directory_sum": covered,
            "user_data_book_bytes": userBookBytes,
            "clone_shared_overcount": cloneOvercount,
            "system_side": max(0, usedPhysical - covered),
            "used_physical": usedPhysical,
            "accounted": accounted,
        ]
        let breakdownSummary: [String: Int64] = [
            "roots_count": Int64(breakdownRoots.count),
            "roots_bytes": breakdownRootsBytes,
            "root_min_bytes": breakdownMinBytes,
            "drill_min_bytes": drillMinBytes,
            "measured_user_data": covered,
        ]
        return WholeDiskOverview(scope: scope.rawValue, volume: volume, apfsVolumes: apfs,
                                 coverage: coverage, locations: locations, buckets: buckets,
                                 breakdown: breakdownRoots, breakdownSummary: breakdownSummary,
                                 access: access, notes: notes)
    }

    /// 系统设置的「完全磁盘访问」页。跟 App 里的「去授权」按钮同一个地址。
    /// macOS 不允许程序自己给自己授权，只能把人送到这一页亲自勾。
    static let fullDiskAccessSettingsURL =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    /// 打开授权页。NSWorkspace.open 在 CLI 里也能唤起系统设置；返回值说明有没有真的递出去。
    @discardableResult
    static func openFullDiskAccessSettings() -> Bool {
        guard let url = URL(string: fullDiskAccessSettingsURL) else { return false }
        return NSWorkspace.shared.open(url)
    }

    /// 进程内最近一次自动打开授权页的时间：防止 agent 一轮连调 5 个扫描工具连弹 5 个设置窗口。
    static var lastAutoAccessSettingsAt: Date? = nil
    static let autoAccessCooldownSeconds: TimeInterval = 600

    /// 根据扫描中实际碰到的权限受阻路径构造 AccessStatus，并按需当场请求授权（打开 FDA 设置页）。
    /// 读不到的目录没有字节数，只报准确的路径与个数，绝不编体积。
    static func makeAccessStatus(fdaPaths rawFDA: [String], adminPaths rawAdmin: [String],
                                 requestAccess: Bool = true,
                                 forceRequest: Bool = false) -> AccessStatus {
        let fdaList = Array(Set(rawFDA)).sorted()
        let adminList = Array(Set(rawAdmin)).sorted()
        let fda = fdaList.count
        let admin = adminList.count
        let granted = fullDiskAccessGranted()
        let allPaths = Array(Set(fdaList + adminList)).sorted()
        var settingsOpened = false
        var authRequested = false
        var promptNote = ""

        if fda > 0 {
            if requestAccess {
                authRequested = true
                let now = Date()
                let cooledOut: Bool
                if forceRequest {
                    cooledOut = false
                } else if let last = lastAutoAccessSettingsAt {
                    cooledOut = now.timeIntervalSince(last) < autoAccessCooldownSeconds
                } else {
                    cooledOut = false
                }
                if cooledOut {
                    promptNote = "Settings page was already opened earlier in this MCP session (within 10 min), "
                        + "so it was not opened again. Pass force_request_access=true (or call open_access_settings) to open it again now. "
                } else {
                    settingsOpened = openFullDiskAccessSettings()
                    if settingsOpened { lastAutoAccessSettingsAt = Date() }
                    promptNote = settingsOpened
                        ? "ACTION TAKEN: opened System Settings › Privacy & Security › Full Disk Access for the user. "
                        : "Attempted to open System Settings › Full Disk Access but could not bring it up from this process. "
                }
            } else {
                promptNote = "Auto-open of settings is disabled (request_access=false). "
            }
        }

        var step: String
        if fda == 0 && admin == 0 {
            step = "No permission blockers — all scanned directories were readable."
        } else {
            var parts: [String] = [promptNote]
            if fda > 0 {
                if granted {
                    parts.append("Full Disk Access is already ON for DiskWise, yet \(fda) folder(s) are still unreadable. "
                        + "Either this MCP process has not restarted since the grant, or macOS attributes TCC permission "
                        + "to the host app that launched this MCP (e.g. WorkBuddy). Enable Full Disk Access for BOTH "
                        + "DiskWise and that host app, then QUIT AND REOPEN this MCP server and re-run the scan.")
                } else {
                    parts.append("Tell the user to turn on Full Disk Access for DiskWise in the opened settings page "
                        + "(if launched via a client app like WorkBuddy, ALSO enable it for that client app — macOS may "
                        + "attribute permission to the host). Then QUIT AND REOPEN this MCP server (macOS grants TCC "
                        + "only to newly launched processes) and re-run the scan.")
                }
            }
            if admin > 0 {
                parts.append("The \(admin) admin/root-only folder(s) CANNOT be unlocked by Full Disk Access alone "
                    + "(they are owned by root/another user). Do NOT claim to have measured them. To measure them, "
                    + "ask the user to run `sudo du -shx \"<path>\"` in a terminal, or leave them listed as unmeasured.")
            }
            step = parts.joined(separator: " ")
        }
        return AccessStatus(hasFullDiskAccess: granted, needFullDiskAccessDirs: fda,
                            needAdminDirs: admin, settingsURL: fullDiskAccessSettingsURL,
                            nextStep: step, partial: fda > 0 || admin > 0,
                            unreadablePaths: Array(allPaths.prefix(100)),
                            unreadablePathCount: allPaths.count,
                            settingsOpened: settingsOpened, authRequested: authRequested)
    }

    /// 把一组混合的权限受阻路径按当前探测结果分成 EPERM（需 FDA）与 EACCES（需管理员）两组。
    static func classifyBlockedPaths(_ paths: [String]) -> (fda: [String], admin: [String]) {
        var fda: [String] = [], admin: [String] = []
        for p in Set(paths) {
            let err = probeErrno(p)
            if err == EACCES { admin.append(p) } else { fda.append(p) }
        }
        return (fda.sorted(), admin.sorted())
    }

    /// 所有扫描工具文本开头的统一权限提示块：必须让人一眼看见「哪些没扫到」，不能只藏在 JSON 里。
    static func accessWarningLines(_ a: AccessStatus, extraUnreadableTargets: [String] = []) -> [String] {
        guard a.isBlocked || !extraUnreadableTargets.isEmpty else {
            return ["Access check: all scanned directories were readable (Full Disk Access granted: \(a.hasFullDiskAccess))."]
        }
        var lines: [String] = []
        lines.append("⚠ INCOMPLETE RESULT — SOME LOCATIONS COULD NOT BE SCANNED:")
        if a.needFullDiskAccessDirs > 0 || a.needAdminDirs > 0 {
            lines.append("  \(a.needFullDiskAccessDirs) director(ies) blocked by Full Disk Access, "
                + "\(a.needAdminDirs) need admin/root. Full Disk Access granted on this process: \(a.hasFullDiskAccess).")
        }
        if !extraUnreadableTargets.isEmpty {
            lines.append("  Known cleanup locations skipped entirely due to unreadability (\(extraUnreadableTargets.count)): "
                + extraUnreadableTargets.prefix(10).joined(separator: ", "))
        }
        let shown = Array(a.unreadablePaths.prefix(20))
        if !shown.isEmpty {
            lines.append("  Unscanned paths (first \(shown.count) of \(a.unreadablePathCount); structured access.unreadable_paths holds up to 100, scan_path report.need_full_disk_access_paths / need_admin_paths hold all):")
            for p in shown { lines.append("    · \(p)") }
        }
        lines.append("  Sizes/entries below are LOWER BOUNDS — they do NOT include those unreadable paths.")
        lines.append("  " + a.nextStep)
        lines.append("")
        return lines
    }

    static func dispatch(name: String, arguments: [String: Any]) async -> (ToolOut, Bool) {
        switch name {
        case "scan_project_assets":
            let roots = arguments["roots"] as? [String]
            let minBytes = (arguments["min_bytes"] as? NSNumber)?.int64Value ?? 100_000_000
            let staleDays = (arguments["stale_days"] as? NSNumber)?.intValue ?? 0
            let report = RegenAssetScanner.scan(roots: roots, minBytes: minBytes, staleDays: staleDays)
            let blocked = classifyBlockedPaths(report.unreadablePaths)
            let access = makeAccessStatus(fdaPaths: blocked.fda, adminPaths: blocked.admin,
                                          requestAccess: argBool(arguments, "request_access", default: true),
                                          forceRequest: argBool(arguments, "force_request_access", default: false))
            var lines = accessWarningLines(access)
            lines.append("REGENERABLE PROJECT ASSETS (invisible to scan_disk's cache whitelist): "
                + "\(report.assetCount) non-overlapping asset roots, \(human(report.totalBytes)) physical bytes total.")
            if report.assets.isEmpty {
                lines.append("None found at or above the size threshold. Try a smaller min_bytes.")
            } else {
                lines.append("")
                lines.append("SIZE (physical)  AGE     KIND           PATH  (roots do NOT overlap)")
                for a in report.assets.prefix(40) {
                    lines.append("  \(human(a.bytes).padding(toLength: 14, withPad: " ", startingAt: 0))  \(String(a.staleDays).padding(toLength: 4, withPad: " ", startingAt: 0))d  "
                        + "\(a.kind.padding(toLength: 14, withPad: " ", startingAt: 0)) \(a.path)")
                }
                if report.assets.count > 40 { lines.append("  ... and \(report.assets.count - 40) more (see structured.report.assets)") }
            }
            lines.append("")
            lines.append("Deleting these does NOT touch source code — they are re-downloaded/rebuilt. "
                + "Many are not in the cache knowledge base: show the user which ones you want to clean, "
                + "and after they explicitly agree call plan_cleanup with those paths and user_approved=true. "
                + "Do not delete only snapshots of a hard-linked hub; pass whole roots. "
                + "Tip: pass stale_days (e.g. 30) to skip build folders just rebuilt today.")
            return (ToolOut(text: lines.joined(separator: "\n"),
                            structured: ["report": structify(report), "access": structify(access)]), false)

        case "scan_unused":
            let roots = arguments["roots"] as? [String]
            let minBytes = (arguments["min_bytes"] as? NSNumber)?.int64Value ?? 200_000_000
            let staleDays = (arguments["stale_days"] as? NSNumber)?.intValue ?? 90
            let report = await AdviceScanner.scan(roots: roots, minBytes: minBytes,
                                                  staleDays: staleDays)
            let blocked = classifyBlockedPaths(report.unreadablePaths)
            let access = makeAccessStatus(fdaPaths: blocked.fda, adminPaths: blocked.admin,
                                          requestAccess: argBool(arguments, "request_access", default: true),
                                          forceRequest: argBool(arguments, "force_request_access", default: false))
            let t = report.totals
            var lines = accessWarningLines(access)
            lines.append("UNUSED CANDIDATES — recommendations only, nothing was deleted.")
            lines.append("Delete now (lose nothing): \(human(t["safe_now_bytes"] ?? 0)) · "
                + "Look first (holds data): \(human(t["review_bytes"] ?? 0)) · "
                + "Blocked: \(human(t["blocked_bytes"] ?? 0)) · "
                + "Still in use: \(human(t["keep_bytes"] ?? 0))")
            // 按分档分组：同一档里的条目才可比。混在一起排，最大的那条会盖掉
            // 「这条其实不能删」这件事。
            let groups: [(String, String)] = [
                ("safe", "DELETE NOW — nothing is lost"),
                ("review", "LOOK BEFORE DELETING — these hold data, not just cache"),
                ("blocked", "BLOCKED — cannot be removed (reason + what a person can do)"),
                ("keep", "KEEP — still in use, new, or last-open unknown (e.g. apps with only file_mtime)"),
            ]
            for (verdict, title) in groups {
                let rows = report.items.filter { $0.recommend == verdict }
                guard !rows.isEmpty else { continue }
                lines.append("")
                lines.append("\(title):")
                for i in rows.prefix(20) {
                    let age: String
                    if i.staleDays < 0 {
                        age = "? (basis unknown)"
                    } else if i.staleBasis == "last_used_date" {
                        age = "\(i.staleDays)d [last_used]"
                    } else if i.kind == "unused_app" {
                        age = "\(i.staleDays)d [\(i.staleBasis): install/update age, NOT last-open]"
                    } else {
                        age = "\(i.staleDays)d [\(i.staleBasis)]"
                    }
                    let sparse = i.logicalBytes > 0 && i.physicalBytes * 2 < i.logicalBytes
                        ? " (sparse: reports \(human(i.logicalBytes)))" : ""
                    lines.append("  \(human(i.physicalBytes))  \(age)  \(i.kind)  \(i.path)\(sparse)")
                    if verdict == "blocked" {
                        lines.append("      why: \(i.blockedReason) — \(i.userAction ?? "")")
                    }
                }
                if rows.count > 20 { lines.append("  ... and \(rows.count - 20) more (see structured.report.items)") }
            }
            lines.append("")
            lines.append("Next steps:")
            for a in report.topActions { lines.append("  · \(a)") }
            lines.append("")
            lines.append("Never call an app 'unused for Nd' unless its age basis is last_used_date — "
                + "file_mtime only measures when its bundle was last installed/updated. "
                + "Use plan_cleanup with the paths you decide on (user_approved=true after explicit "
                + "user consent for non-knowledge-base paths); this tool never deletes.")
            return (ToolOut(text: lines.joined(separator: "\n"),
                            structured: ["report": structify(report), "access": structify(access)]), false)

        case "open_access_settings":
            let opened = openFullDiskAccessSettings()
            if opened { lastAutoAccessSettingsAt = Date() }
            let text = opened
                ? "Opened System Settings › Privacy & Security › Full Disk Access. "
                    + "Turn on DiskWise AND — if this MCP is launched by a client app such as WorkBuddy — "
                    + "turn on Full Disk Access for that client app too (macOS may attribute TCC permission "
                    + "to the host process). Then QUIT AND REOPEN this MCP server so the grant reaches a "
                    + "fresh process, then re-run the scan."
                : "Could not open System Settings from this process. Open it manually: "
                    + "\(fullDiskAccessSettingsURL) — turn on DiskWise (and the host client app if applicable), "
                    + "restart this MCP server, and re-run the scan."
            return (ToolOut(text: text, structured: [
                "opened": opened,
                "settings_url": fullDiskAccessSettingsURL,
                "next_step": "Enable Full Disk Access for DiskWise (and the host client app if applicable), then quit and reopen the MCP server and re-run.",
            ]), !opened)

        case "disk_overview":
            let breakdownMinB = (arguments["breakdown_min_bytes"] as? NSNumber)?.int64Value ?? 500_000_000
            let drillMinB = (arguments["drill_min_bytes"] as? NSNumber)?.int64Value ?? 400_000_000
            let bdDepth = (arguments["breakdown_depth"] as? NSNumber)?.intValue ?? 6
            let o = await wholeDiskOverview(
                requestAccess: argBool(arguments, "request_access", default: true),
                forceRequestAccess: argBool(arguments, "force_request_access", default: false),
                includeBreakdown: argBool(arguments, "include_breakdown", default: true),
                breakdownMinBytes: max(0, breakdownMinB),
                drillMinBytes: max(0, drillMinB),
                breakdownDepth: max(0, min(7, bdDepth)))
            let cov = o.coverage
            let used: Int64 = cov["used_physical"] ?? 0
            let accounted: Int64 = cov["accounted"] ?? 0
            var lines: [String] = accessWarningLines(o.access)
            lines.append("Whole-disk accounting (scope \(o.scope)): \(human(used)) physically used. "
                + "All measured bytes accounted for in \(o.buckets.count) buckets (sum = \(human(accounted)); "
                + "user-data sizes are lower bounds if access.partial is true).")
            lines.append("")
            let cloneOver = cov["clone_shared_overcount"] ?? 0
            if cloneOver > 0 {
                lines.append("CLONE SHARING NOTICE: per-folder file sizes add up to \(human(cov["gross_directory_sum"] ?? 0)) on paper, which double-counts \(human(cloneOver)) of APFS clone-shared blocks (e.g. Chrome code_sign_clone / agent snapshots). Real volume physical usage is \(human(used)); deleting one clone may free far less than its listed size.")
            }
            lines.append("WHERE THE SPACE GOES (closed accounting):")
            for b in o.buckets {
                let pct: Int = used > 0 ? Int((Double(b.bytes) / Double(used)) * 100.0) : 0
                let yesNo = b.removable ? "MIXED USER DATA — broken down below, NOT all junk" : "SYSTEM — never delete"
                lines.append("  \(human(b.bytes))  \(pct)%  [\(yesNo)]  \(b.name)")
            }
            lines.append("")

            if !o.breakdown.isEmpty {
                lines.append("SPACE BREAKDOWN — WHAT THE BIG CHUNKS ACTUALLY ARE (main size = REAL PHYSICAL BYTES FREED ON DELETE after emptying Trash, APFS clone-aware; non-overlapping; what explains content, tier is separate):")
                let roots = o.breakdown.map { BreakdownRenderBox($0) }
                var pool: [BreakdownRenderBox] = roots.filter { !$0.node.children.isEmpty }
                var estCount = roots.count
                let lineBudget = 180
                while estCount < lineBudget {
                    let expandable = pool.filter { $0.kids == nil }
                    guard let best = expandable.max(by: { $0.node.bytes < $1.node.bytes }) else { break }
                    best.kids = best.node.children.map { BreakdownRenderBox($0) }
                    for k in best.kids! where !k.node.children.isEmpty { pool.append(k) }
                    estCount += best.kids!.count
                }
                func renderBox(_ box: BreakdownRenderBox, depth: Int) {
                    let n = box.node
                    let indent = String(repeating: "  ", count: depth + 1)
                    var tail = "[\(n.category), tier=\(n.tier)"
                    if n.agentMayTrash { tail += ", agent-trashable" }
                    tail += "]"
                    var whatShort = n.what
                    if whatShort.count > 135 { whatShort = String(whatShort.prefix(135)) + "…" }
                    func gb2(_ v: Int64) -> String {
                        v >= 1_000_000_000 ? String(format: "%.2f GB", Double(v) / 1e9) : human(v)
                    }
                    var line = "\(indent)\(gb2(n.reclaimBytes)) · \(n.path)"
                    let grossNote = n.sharedCloneBytes >= 100_000_000
                        ? " (gross \(gb2(n.bytes)), ~\(gb2(n.sharedCloneBytes)) clone-shared with other refs NOT freed by deleting)" : ""
                    // Collapse 1:1 wrapper chains that carry the same tier (e.g. logdir -> hcdn_log)
                    let redundantSingleKid = box.kids.flatMap { ks in
                        n.agentMayTrash && ks.count == 1 && ks[0].node.bytes * 10 >= n.bytes * 9
                            && ks[0].node.tier == n.tier ? ks : nil
                    }
                    if let boxKids = box.kids, !boxKids.isEmpty, redundantSingleKid == nil {
                        line += " [\(n.category), reclaim subtotal\(grossNote)]"
                        lines.append(line)
                        for k in boxKids { renderBox(k, depth: depth + 1) }
                        // Close the tree's RECLAIMABLE budget with an explicit leaf row so leaf sums match.
                        let listedReclaim = boxKids.reduce(Int64(0)) { $0 + $1.node.reclaimBytes }
                        let remReclaim = max(0, n.reclaimBytes - listedReclaim)
                        if remReclaim > 0 {
                            let childIndent = String(repeating: "  ", count: depth + 2)
                            var remLine = "\(childIndent)\(gb2(remReclaim)) · \(n.path)/* [unlisted smaller items, reclaimable"
                            if !n.remainingTopItems.isEmpty {
                                let names = n.remainingTopItems.prefix(4).map { "\($0.name) (\(human($0.bytes)) gross)" }.joined(separator: ", ")
                                remLine += ", largest gross: \(names)"
                            }
                            remLine += "]"
                            lines.append(remLine)
                        }
                    } else {
                        lines.append("\(line)\(grossNote) — \(whatShort) \(tail)")
                    }
                }
                for r in roots { renderBox(r, depth: 0) }
                let rootsBytes = o.breakdownSummary["roots_bytes"] ?? 0
                let unlisted = max(0, (cov["measured_user_data"] ?? 0) - rootsBytes)
                if unlisted > 0 {
                    let bdPaths = Set(o.breakdown.map { $0.path })
                    let smallLocs = o.locations.filter { !bdPaths.contains($0.path) }.sorted { $0.bytes > $1.bytes }
                    let preview = smallLocs.prefix(4).map { "\($0.name) (\(human($0.bytes)))" }.joined(separator: ", ")
                    lines.append("  \(String(format: "%.2f GB", Double(unlisted) / 1e9)) · \(smallLocs.count) smaller top-level locations below threshold — \(preview) [unlisted top-level]")
                }
                lines.append("Breakdown roots above cover gross \(human(rootsBytes)) across \(o.breakdown.count) top-level folders; remaining \(human(unlisted)) sits in \(o.locations.count - o.breakdown.count) smaller top-level locations (all listed in structured locations[]).")
                lines.append("Size rule: every main number above is real reclaimable physical space on delete (gross shown in parentheses where clones share blocks); unlisted smaller-part rows close each expanded node in the same unit. The final smaller top-level row is a nominal-size approximation for tiny <\(human(o.breakdownSummary["root_min_bytes"] ?? 0)) folders.")
            } else if !o.locations.isEmpty {
                lines.append("TOP USER-DATA LOCATIONS (full list in structured locations[]):")
                for l in o.locations.prefix(20) {
                    lines.append("  \(human(l.bytes)) · \(l.path) [\(l.kind)/\(l.recommend)]")
                }
            }
            lines.append("")
            lines.append("HOW TO PRESENT THIS TO THE USER (disclosure rule):")
            lines.append("  1. Show the big items from SPACE BREAKDOWN and explain in plain words WHAT each is (who created it, what is inside).")
            lines.append("  2. Let the user judge what is no longer needed — tier is only the cleanup cost label (safe = rebuildable cache, redo = re-download, risky = data loss if deleted, unknown = not in KB).")
            lines.append("  3. Caches / regenerable items are ONE subset: supplement with scan_disk, scan_project_assets and scan_unused, but NEVER replace the breakdown with only those lists.")
            lines.append("System buckets are accounting only and are never deleted.")
            // 扫不到就必须当场给出口，不能只说「读不全」。这是调用方（Agent）最容易
            // 漏掉、也是用户最容易以为「盘上有黑洞」的地方。
            if o.access.isBlocked {
                lines.append("")
                lines.append("REMINDER: \(o.access.needFullDiskAccessDirs) dir(s) need Full Disk Access and "
                    + "\(o.access.needAdminDirs) need admin/root — these were NOT measured and are excluded "
                    + "from the numbers above (listed in access.unreadable_paths). Tell the user explicitly.")
            }
            return (ToolOut(text: lines.joined(separator: "\n"),
                            structured: ["overview": structify(o), "access": structify(o.access)]), false)

        case "scan_path":
            guard let rawPath = arguments["path"] as? String, !rawPath.isEmpty else {
                return (ToolOut(text: "scan_path requires a non-empty 'path'", structured: ["error": "invalid_params"]), true)
            }
            let limit = max(1, (arguments["limit"] as? NSNumber)?.intValue ?? 40)
            let topFiles = max(0, (arguments["top_files"] as? NSNumber)?.intValue ?? 20)
            let report = PathExplorer.scan(path: rawPath, topFilesLimit: topFiles)
            let access = makeAccessStatus(fdaPaths: report.needFullDiskAccessPaths,
                                          adminPaths: report.needAdminPaths,
                                          requestAccess: argBool(arguments, "request_access", default: true),
                                          forceRequest: argBool(arguments, "force_request_access", default: false))
            var lines = accessWarningLines(access)
            if !report.exists {
                lines.append("Path does not exist: \(report.path)")
                return (ToolOut(text: lines.joined(separator: "\n"),
                                structured: ["report": structify(report), "access": structify(access)]), true)
            }
            lines.append("SCAN RESULT for \(report.path): \(human(report.bytes)) physical bytes"
                + " (\(human(report.logicalBytes)) logical) · \(report.files) files"
                + (report.partial ? " · PARTIAL (see unreadable paths above)" : ""))
            lines.append("")

            // 近期增长（最能回答「最近 80G 涨在哪」）
            lines.append("NEWLY CREATED (APFS birthtime, physical bytes):")
            lines.append("  last 7d: \(human(report.created7dBytes)) · last 14d: \(human(report.created14dBytes)) · last 30d: \(human(report.created30dBytes))")
            lines.append("  (for comparison, by last-modified time incl. rewrites: 7d \(human(report.modified7dBytes)) · 14d \(human(report.modified14dBytes)) · 30d \(human(report.modified30dBytes)))")
            for (title, list) in [("Top locations by NEW bytes in 7d", report.topCreated7d),
                                  ("Top locations by NEW bytes in 14d", report.topCreated14d),
                                  ("Top locations by NEW bytes in 30d", report.topCreated30d)] {
                let nonZero = list.filter { $0.createdBytes > 0 }
                if !nonZero.isEmpty {
                    lines.append("  \(title):")
                    for g in nonZero.prefix(10) {
                        lines.append("    +\(human(g.createdBytes)) (\(g.createdFiles) files)  \(g.path)")
                    }
                }
            }

            lines.append("")
            lines.append("DIRECT CHILDREN (ranked by physical size, non-overlapping; showing \(min(limit, report.children.count)) of \(report.children.count)):")
            for c in report.children.prefix(limit) {
                let kindTag = c.isDir ? "dir " : "file"
                let un = c.unreadable ? " [partially unreadable — lower bound]" : ""
                let tierTag = c.tier.map { " [tier=\($0)]" } ?? ""
                var whatShort = c.what ?? ""
                if whatShort.count > 100 { whatShort = String(whatShort.prefix(100)) + "…" }
                let whatTail = whatShort.isEmpty ? "" : " — \(whatShort)"
                lines.append("  \(human(c.bytes).padding(toLength: 10, withPad: " ", startingAt: 0))  \(kindTag)  \(c.path)\(un)\(tierTag)\(whatTail)")
            }
            if report.children.isEmpty && !report.isDir {
                lines.append("  (target is a single file)")
            }

            if !report.largestFiles.isEmpty {
                lines.append("")
                lines.append("LARGEST FILES inside this folder (\(report.largestFiles.count)):")
                for f in report.largestFiles {
                    lines.append("  \(human(f.bytes).padding(toLength: 10, withPad: " ", startingAt: 0))  modified \(f.modifiedDays)d ago · created \(f.createdDays)d ago  \(f.path)")
                }
            }
            lines.append("")
            lines.append("Drill into any child with scan_path; check removability with explain_path; "
                + "clean with plan_cleanup -> execute_cleanup (then empty Trash to free space).")
            return (ToolOut(text: lines.joined(separator: "\n"),
                            structured: ["report": structify(report), "access": structify(access)]), false)

        case "scan_disk":
            let category = (arguments["category"] as? String).flatMap(AgentCategory.init(rawValue:)) ?? .all
            let minBytes = (arguments["min_bytes"] as? NSNumber)?.int64Value ?? 0
            let summary = await agentScanReport(category: category, minBytes: minBytes)
            let items = summary.items
            let access = makeAccessStatus(fdaPaths: summary.needFullDiskAccessPaths,
                                          adminPaths: summary.needAdminPaths,
                                          requestAccess: argBool(arguments, "request_access", default: true),
                                          forceRequest: argBool(arguments, "force_request_access", default: false))
            let trashable = items.filter(\.agentMayTrash)
            let total = contentsUnionSize(trashable.map { ($0.path, $0.bytes) })
            let accessLines = accessWarningLines(access, extraUnreadableTargets: summary.unreadableTargets)
            var text = accessLines.joined(separator: "\n")
            if !accessLines.isEmpty { text += "\n" }
            text += "CLEANUP LIST ONLY — locations the knowledge base knows how to remove, "
                + "NOT a whole-disk accounting (use disk_overview breakdown for where the big space goes).\n"
                + "\(items.count) known locations found; agent may trash \(trashable.count) "
                + "of them (\(human(total)) nominal total, nested paths counted once). "
                + "Use plan_cleanup with chosen paths. Full structured list in items[]."
            let measuredTrashable = trashable.filter { $0.reclaimBytes != nil }
            let cloneWater = measuredTrashable.reduce(Int64(0)) { $0 + ($1.sharedCloneBytes ?? 0) }
            if cloneWater > 100_000_000 {
                text += "\nCLONE SHARING WARNING: among measured large items, ~\(human(cloneWater)) of listed size is clone-shared blocks still referenced elsewhere — deleting them frees far less than their nominal size. See per-item reclaim notes and item.reclaim_bytes."
            }
            for it in items.prefix(60) {
                text += "\n  \(human(it.bytes).padding(toLength: 10, withPad: " ", startingAt: 0))  [\(it.tier)\(it.agentMayTrash ? " / agent-trashable" : "")]  \(it.path)"
                if let rb = it.reclaimBytes, it.bytes - rb > 100_000_000 {
                    text += "  [NOTE: only ~\(human(rb)) actually freed on delete (\(human(it.bytes - rb)) shared clone blocks)]"
                }
            }
            if items.count > 60 {
                text += "\n  … and \(items.count - 60) more in structured items[]"
            }
            return (ToolOut(text: text, structured: [
                "items": structifyArray(items),
                "access": structify(access),
                "unreadable_targets": summary.unreadableTargets,
            ]), false)

        case "explain_path":
            guard let path = arguments["path"] as? String, !path.isEmpty else {
                return (ToolOut(text: "explain_path requires a non-empty 'path'",
                                structured: ["error": "invalid_params"]), true)
            }
            let item = await agentExplain(path: path)
            var text = "\(item.path) · nominal \(human(item.bytes)) · tier \(item.tier)"
            if let rb = item.reclaimBytes {
                text += "\nReal physical space freed on delete (after emptying Trash): ~\(human(rb)) (APFS clone-aware)"
                if item.bytes - rb > 50_000_000 {
                    text += " — \(human(item.bytes - rb)) of the nominal size is clone-shared blocks referenced by other files, which will NOT be freed on delete"
                }
            }
            if let n = item.name { text += "\nName: \(n)" }
            if let w = item.what { text += "\nWhat: \(w)" }
            if let ws = item.whatSource { text += " [what_source=\(ws)]" }
            if let d = item.ifDeleted { text += "\nIf deleted: \(d)" }
            if let r = item.howToRestore { text += "\nRestore: \(r)" }
            text += "\nagent may trash: \(item.agentMayTrash ? "yes" : "NO (\(item.refusal?.rawValue ?? "?"))")"
            if item.tier == VerdictTier.unknown.rawValue {
                text += "\nNote: tier unknown means not in the cleanup whitelist — NOT proof it is junk or safe. Use 'What' and 'Largest/structure' to explain to the user and let them decide."
            }
            return (ToolOut(text: text, structured: structify(item)), false)

        case "plan_cleanup":
            let paths = arguments["paths"] as? [String] ?? []
            let userApproved = argBool(arguments, "user_approved", default: false)
            guard !paths.isEmpty else {
                return (ToolOut(text: "plan_cleanup requires a non-empty 'paths' array",
                                structured: ["error": "invalid_params"]), true)
            }
            do {
                let plan = try await agentPlan(paths: paths, humanOverride: userApproved)
                var text = "Plan \(plan.planId) created — valid ~10 min"
                    + (userApproved ? " (user_approved=true)" : "") + ".\n"
                text += "\(plan.items.count) item(s), \(human(plan.totalBytes)) nominal size to move to the Trash"
                    + " — estimated real physical space freed after emptying Trash: ~\(human(plan.estimatedReclaimBytes)) (APFS clone-aware, non-overlapping)."
                    + " NOTE: space is NOT reclaimed by moving to Trash; it is only freed after the Trash is emptied."
                if plan.totalBytes - plan.estimatedReclaimBytes > 100_000_000 {
                    text += " WARNING: ~\(human(plan.totalBytes - plan.estimatedReclaimBytes)) of the nominal size consists of clone-shared blocks that stay referenced by other files (e.g. running Chrome); do NOT tell the user deleting this plan will free \(human(plan.totalBytes))."
                }
                if !plan.refused.isEmpty {
                    text += "\n\(plan.refused.count) refused:\n"
                    text += plan.refused.map { item -> String in
                        var s = "  \(item.path) — \(item.refusal?.rawValue ?? "?")"
                        if !userApproved, item.humanMayTrash,
                           item.refusal == .unknownToKnowledgeBase || item.refusal == .notAKnownLocation
                            || item.refusal == .needsHumanApproval {
                            s += " (if the user explicitly approves, re-run plan_cleanup with user_approved=true)"
                        }
                        return s
                    }.joined(separator: "\n")
                }
                text += "\nShow this summary to the user and get consent, then execute_cleanup "
                    + "with plan_id \(plan.planId). After it succeeds, remind the user to empty the Trash to reclaim space."
                // 部分被拒不等于整次计划失败：调用方看 text 与 structured 自己判断
                return (ToolOut(text: text, structured: structify(plan)), false)
            } catch let e as AgentAPIError {
                if case .invalidPath = e {
                    // 全部被拒时 agentPlan 会抛 invalidPath，不能只剩一句「没有可删的」：
                    // 逐项解释拒绝原因，并告诉 agent 哪些能靠 user_approved=true 放行。
                    var refused: [AgentItem] = []
                    for raw in paths {
                        let item = await agentExplain(path: raw)
                        if !item.agentMayTrash { refused.append(item) }
                    }
                    var text = "Plan NOT created: none of the \(paths.count) path(s) are eligible to move to the Trash.\n"
                    for item in refused {
                        var s = "  \(item.path) — \(item.refusal?.rawValue ?? "?")"
                        if !userApproved, item.humanMayTrash,
                           item.refusal == .unknownToKnowledgeBase || item.refusal == .notAKnownLocation
                            || item.refusal == .needsHumanApproval {
                            s += " (if the user explicitly approves, re-run plan_cleanup with user_approved=true)"
                        }
                        text += "\n" + s
                    }
                    let itemsDict: [[String: Any]] = refused.map { r in
                        ["path": r.path, "bytes": r.bytes, "tier": r.tier,
                         "refusal": r.refusal?.rawValue ?? "",
                         "human_may_trash": r.humanMayTrash] as [String: Any]
                    }
                    return (ToolOut(text: text,
                                    structured: ["error": e.description, "refused": itemsDict]), true)
                }
                return (agentErrorOut(e), true)
            } catch {
                return (ToolOut(text: "plan failed: \(error.localizedDescription)",
                                structured: ["error": "plan_failed"]), true)
            }

        case "execute_cleanup":
            guard let planId = arguments["plan_id"] as? String, !planId.isEmpty else {
                return (ToolOut(text: "execute_cleanup requires a non-empty 'plan_id'",
                                structured: ["error": "invalid_params"]), true)
            }
            do {
                let result = try agentExecute(planId: planId, client: clientName)
                var text: String
                if result.trashed.isEmpty {
                    text = "Moved 0 items to the Trash — NOTHING was moved and NO space was freed."
                } else {
                    text = "Moved \(result.trashed.count) item(s), \(human(result.totalBytes)) to the Trash. "
                        + "SPACE NOT FREED YET: the items still occupy disk in the Trash. Space is only reclaimed "
                        + "after the user empties the Trash (via Finder › Empty Trash). Tell the user this clearly."
                }
                if !result.failed.isEmpty {
                    text += "\nRefused/failed items (\(result.failed.count)):"
                    for f in result.failed {
                        text += "\n  \(f.path) — \(f.reason)"
                        if let d = f.detail, !d.isEmpty { text += "\n      detail: \(d)" }
                        if let ns = f.nextStep, !ns.isEmpty { text += "\n      next_step: \(ns)" }
                        if let subs = f.suggestedSubpaths, !subs.isEmpty {
                            text += "\n      suggested_subpaths (can be planned separately to skip unreadable items): "
                            text += subs.prefix(8).joined(separator: ", ")
                            if subs.count > 8 { text += " ... (\(subs.count) total, see structured failed[].suggested_subpaths)" }
                        }
                    }
                }
                text += "\nUndo anytime before emptying Trash with undo_cleanup"
                    + (result.operationId.isEmpty ? "" : " (operation_id \(result.operationId))") + "."
                var structured = structify(result)
                structured["space_reclaimed_now"] = false
                structured["reclaim_note"] = "Items are in the Trash, not yet deleted. Empty the Trash via Finder to free space."
                // 有搬走一部分属于「部分成功」，不再用 isError 把它打成整体失败
                let hardFailure = result.trashed.isEmpty && !result.failed.isEmpty
                return (ToolOut(text: text, structured: structured), hardFailure)
            } catch let e as AgentAPIError {
                return (agentErrorOut(e), true)
            } catch {
                return (ToolOut(text: "execute failed: \(error.localizedDescription)",
                                structured: ["error": "execute_failed"]), true)
            }

        case "undo_cleanup":
            let opId = arguments["operation_id"] as? String
            do {
                let statuses = try agentUndo(operationId: opId)
                let restored = statuses.filter { $0.status == "restored" }.count
                let text = "Restored \(restored)/\(statuses.count) item(s) to their original places."
                    + statuses.filter { $0.status != "restored" }
                        .map { "\n  \($0.path) — \($0.status)" }.joined()
                return (ToolOut(text: text, structured: structify(statuses)),
                        statuses.contains { $0.status == "failed" })
            } catch let e as AgentAPIError {
                return (agentErrorOut(e), true)
            } catch {
                return (ToolOut(text: "undo failed: \(error.localizedDescription)",
                                structured: ["error": "undo_failed"]), true)
            }

        case "cleanup_history":
            let limit = (arguments["limit"] as? NSNumber)?.intValue ?? 20
            let ops = agentHistory(limit: limit)
            let text = ops.isEmpty
                ? "No operations yet."
                : "\(ops.count) operation(s), oldest first:\n"
                    + ops.map { op -> String in
                        let bytes = op.items.reduce(Int64(0)) { $0 + $1.bytes }
                        return "  \(op.id) · \(op.client ?? "unknown") · \(op.items.count) item(s) · \(human(bytes))"
                            + (op.undoneAt == nil ? "" : " · undone")
                    }.joined(separator: "\n")
            return (ToolOut(text: text, structured: structify(ops)), false)

        case "diag_coverage":
            let home = homeDir()
            let report = await discoverDiagnosticCategories(home: home)
            let roots = [
                home.appendingPathComponent("Library/Application Support").path,
                home.appendingPathComponent("Library/Logs/DiagnosticReports").path,
                "/Library/Logs/DiagnosticReports",
            ]
            let hits: [[String: Any]] = report.hits.map {
                ["path": $0.path, "host": $0.host ?? NSNull(), "bytes": $0.bytes,
                 "files": $0.files, "deletable": $0.deletable] as [String: Any]
            }
            let observed: [[String: Any]] = report.observation.map {
                ["path": $0.path, "reason": $0.reason.rawValue,
                 "bytes": $0.bytes ?? NSNull(), "files": $0.files ?? NSNull()] as [String: Any]
            }
            let structured: [String: Any] = ["scanned_roots": roots, "hits": hits,
                                             "observed_not_deletable": observed]
            let text = hits.isEmpty
                ? "No crash-dump structures found; \(observed.count) observed (read-only) location(s)."
                : "\(hits.count) crash-dump hit(s):\n"
                    + hits.map { "  \($0["path"] ?? "") · \(human($0["bytes"] as? Int64 ?? 0)) · \($0["files"] ?? 0) files" }
                        .joined(separator: "\n")
                    + "\nObserved (cannot delete): \(observed.count)."
            return (ToolOut(text: text, structured: structured), false)

        case "diag_velocity":
            let home = homeDir()
            let report = await discoverDiagnosticCategories(home: home)
            let store = SnapshotStore(path: SnapshotStore.defaultPath())
            var entries: [[String: Any]] = []
            for hit in report.hits {
                guard let pair = store.latestTwo(entryKey: hit.path) else { continue }
                let v = VelocityReport.compute(current: pair.current, baseline: pair.baseline)
                entries.append(["path": hit.path,
                                "delta_files": v.deltaFiles,
                                "delta_bytes": v.deltaBytes,
                                "interval_sec": Int(v.intervalSeconds),
                                "files_per_minute": Int(v.filesPerMinute),
                                "tier": v.tier == .red ? "fast" : (v.tier == .yellow ? "growth" : "none")]
                               as [String: Any])
            }
            let flagged = entries.filter { ($0["tier"] as? String) != "none" }
            let text = flagged.isEmpty
                ? "No growth flagged. \(entries.count) entries have a comparable baseline."
                : "\(flagged.count) growing entries:\n"
                    + flagged.map { "  \($0["path"] ?? "") · +\($0["delta_files"] ?? 0) files · \(human($0["delta_bytes"] as? Int64 ?? 0)) · \($0["tier"] ?? "")" }
                        .joined(separator: "\n")
            return (ToolOut(text: text, structured: ["entries": entries]), false)

        case "diag_probe":
            guard let raw = arguments["path"] as? String else {
                return (ToolOut(text: "Invalid params: missing path.",
                                structured: ["error": "invalid_params"]), true)
            }
            guard diagnosticProbeEnabled() else {
                return (ToolOut(text: "Content probe is disabled locally. Enable it in the app "
                    + "(Settings → Diagnostics), or ask the user to. Refusing to read file contents.",
                                structured: ["error": "probe_disabled"]), true)
            }
            let expanded = URL(fileURLWithPath: expandHome(raw))
            let spec = CategoryRule.crashDumps.safeDeleteSpec
            let dirs = spec?.cleanTargets(under: expanded) ?? [expanded]
            let samples = probeSampleFiles(under: dirs)
            let probe = CrashpadProbe()
            let outcome = resolveAttribution(directoryOwner: CrashpadMatcher.host(of: expanded),
                                             results: samples.map { probe.probe($0) })
            let structured: [String: Any] = [
                "path": expanded.path,
                "probed": outcome.probed,
                "samples": outcome.samples,
                "directory_owner": outcome.directoryOwner ?? NSNull(),
                "content_owner": outcome.contentOwner ?? NSNull(),
                "mixed": outcome.mixed,
                "cross_attribution": outcome.crossAttribution,
                "origin_hints_redacted": outcome.redactedHints,   // 永远脱敏，无本地例外
            ]
            let text = outcome.probed
                ? "directory: \(outcome.directoryOwner ?? "?") · content: \(outcome.contentOwner ?? "?")"
                  + (outcome.mixed ? " · MIXED" : (outcome.crossAttribution ? " · CROSS" : ""))
                  + " · samples: \(outcome.samples)"
                : "Not probed (no readable minidumps)."
            return (ToolOut(text: text, structured: structured), false)

        default:
            return (ToolOut(text: "Unknown tool: \(name)", structured: ["error": "unknown_tool"]), true)
        }
    }

    /// AgentAPIError -> 给模型的文案：必须自带下一步（plan_expired 是长对话常态）
    static func agentErrorOut(_ e: AgentAPIError) -> ToolOut {
        let msg: String
        switch e {
        case .planExpired: msg = "Plan expired (valid 10 min). Call plan_cleanup again for a fresh plan."
        case .planNotFound: msg = "No such plan. Call plan_cleanup to create one."
        case .planTooLarge(let items, let bytes):
            msg = "Plan too large: \(items) items / \(human(bytes)) (limits: 200 items / 200 GB). Plan fewer paths."
        case .invalidPath: msg = "No trashable path in the request."
        case .noUndoableOperation: msg = "Nothing to undo."
        }
        return ToolOut(text: msg, structured: ["error": e.description])
    }

    // MARK: - 结构化输出

    /// Encodable -> JSONSerialization 可写回的任意 JSON（structuredContent 用）。
    /// 编码/转换失败绝不静默返回空字典（那会让 agent 以为「没有数据」）：返回显式 error 字段并写 stderr。
    static func structify<T: Encodable>(_ value: T) -> [String: Any] {
        do {
            let data = try JSONEncoder.agentAPI.encode(value)
            if let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
            logStructifyError("encoded JSON is not a dictionary for \(T.self)")
            return ["error": "structured_encoding_failed", "detail": "encoded JSON is not a dictionary"]
        } catch {
            logStructifyError("\(error)")
            return ["error": "structured_encoding_failed", "detail": "\(error)"]
        }
    }

    static func structify<T: Encodable>(_ value: [T]) -> [String: Any] {
        ["items": structifyArray(value)]
    }

    static func structifyArray<T: Encodable>(_ value: [T]) -> [[String: Any]] {
        do {
            let data = try JSONEncoder.agentAPI.encode(value)
            return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        } catch {
            logStructifyError("\(error)")
            return [["error": "structured_encoding_failed", "detail": "\(error)"]]
        }
    }

    private static func logStructifyError(_ msg: String) {
        if let data = "DiskWise MCP structured encoding failed: \(msg)\n".data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }

    static func argBool(_ args: [String: Any], _ key: String, default def: Bool) -> Bool {
        (args[key] as? NSNumber)?.boolValue ?? def
    }
}

/// 与 main.swift 的 versionString 同源（MCP serverInfo 用）
func cliVersion() -> String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
}
