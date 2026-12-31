import Foundation
import Darwin

/// APFS clone-aware physical space measurement.
///
/// On APFS, `clonefile(2)` copies share physical extents but each file's `st_blocks` reports the
/// full nominal allocation. Deleting one clone therefore frees 0 bytes while other references exist.
/// `du`, Finder and `st_blocks`-sum scanners over-report such folders (e.g. Chrome's
/// `X/com.google.Chrome.code_sign_clone` shows ~28 GB gross but only ~4 MB of exclusive blocks).
///
/// Public `getattrlist` with `FSOPT_ATTR_CMN_EXTENDED` exposes:
///   - `ATTR_CMNEXT_PRIVATESIZE`: bytes allocated exclusively to this file (refcnt-1 extents only)
///   - `ATTR_CMNEXT_CLONEID`: shared clone group identifier
///   - `ATTR_CMNEXT_CLONE_REFCNT`: number of file references to that clone group
/// For a directory tree, the bytes actually freed by deleting the whole tree equal:
///   sum(private_bytes) + sum(shared group blocks whose ALL references live inside this tree).
public struct PhysicalAllocInfo {
    public let allocBytes: Int64
    public let privateBytes: Int64
    public let cloneId: UInt64
    public let refCount: Int

    /// Effective exclusive bytes (guard against special system files where refCount/priv are 0).
    public func effectivePrivate(fallback: Int64) -> Int64 {
        if refCount <= 1 {
            return privateBytes > 0 ? privateBytes : fallback
        }
        return max(0, min(privateBytes, fallback))
    }
}

// Constants from <sys/attr.h> (some CMNEXT values are not always bridged into Swift's Darwin module).
private let kAttrCmnReturnedAttrs: UInt32 = 0x8000_0000
private let kAttrFileAllocSize: UInt32 = 0x0000_0004
private let kAttrCmnextPrivateSize: UInt32 = 0x0000_0008
private let kAttrCmnextCloneID: UInt32 = 0x0000_0100
private let kAttrCmnextCloneRefCnt: UInt32 = 0x0000_1000
private let kFSOptAttrCmnExtended: UInt32 = 0x0000_0020
private let kFSOptNoFollow: UInt32 = 0x0000_0001

public func physicalAllocInfo(atPath path: String) -> PhysicalAllocInfo? {
    var al = attrlist()
    al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    al.commonattr = kAttrCmnReturnedAttrs
    al.fileattr = kAttrFileAllocSize
    al.forkattr = kAttrCmnextPrivateSize | kAttrCmnextCloneID | kAttrCmnextCloneRefCnt

    var buf = [UInt8](repeating: 0, count: 256)
    let r = getattrlist(path, &al, &buf, buf.count, UInt32(kFSOptAttrCmnExtended | kFSOptNoFollow))
    guard r == 0 else { return nil }

    let raw = buf
    func u32(_ off: Int) -> UInt32 {
        return UInt32(raw[off]) | (UInt32(raw[off + 1]) << 8) | (UInt32(raw[off + 2]) << 16) | (UInt32(raw[off + 3]) << 24)
    }
    func u64(_ off: Int) -> UInt64 {
        return UInt64(u32(off)) | (UInt64(u32(off + 4)) << 32)
    }

    let totalLen = Int(u32(0))
    guard totalLen >= 24, totalLen <= raw.count else { return nil }
    // Returned bitmaps at [4..24]: common, vol, dir, file, fork
    let bFile = u32(16)
    let bFork = u32(20)
    var off = 24

    var alloc: UInt64 = 0
    // Walk file attributes in ascending bit order; we only expect ALLOCSIZE (0x4).
    if bFile != kAttrFileAllocSize {
        // Unexpected extra file attrs: bail out safely rather than misread offsets.
        return nil
    }
    alloc = u64(off); off += 8

    var priv: UInt64 = 0
    var cid: UInt64 = 0
    var rc: UInt32 = 0
    if bFork & kAttrCmnextPrivateSize != 0 {
        guard off + 8 <= totalLen else { return nil }
        priv = u64(off); off += 8
    }
    if bFork & kAttrCmnextCloneID != 0 {
        guard off + 8 <= totalLen else { return nil }
        cid = u64(off); off += 8
    }
    if bFork & kAttrCmnextCloneRefCnt != 0 {
        guard off + 4 <= totalLen else { return nil }
        rc = u32(off); off += 4
    }
    return PhysicalAllocInfo(allocBytes: Int64(alloc), privateBytes: Int64(priv),
                             cloneId: cid, refCount: Int(rc))
}

/// A mergeable accumulator of exclusive bytes and clone-group memberships over a set of files.
struct CloneSpacePool {
    struct Group {
        var count: Int          // distinct files (hard links already deduplicated by caller)
        var minAlloc: Int64     // conservative shared-block estimate
        var expectedRef: Int    // max reference count reported by group members
    }

    var privSum: Int64 = 0
    var groups: [UInt64: Group] = [:]

    init() {}

    /// Record one regular file already deduplicated for hard links.
    mutating func addFile(privBytes: Int64, allocBytes: Int64, info: PhysicalAllocInfo?) {
        let p = info?.effectivePrivate(fallback: privBytes) ?? privBytes
        privSum += max(0, p)
        guard let info, info.refCount >= 2, info.cloneId != 0 else { return }
        let alloc = info.allocBytes > 0 ? info.allocBytes : allocBytes
        if var g = groups[info.cloneId] {
            g.count += 1
            g.minAlloc = min(g.minAlloc, alloc)
            g.expectedRef = max(g.expectedRef, info.refCount)
            groups[info.cloneId] = g
        } else {
            groups[info.cloneId] = Group(count: 1, minAlloc: alloc, expectedRef: info.refCount)
        }
    }

    mutating func merge(_ other: CloneSpacePool) {
        privSum += other.privSum
        for (cid, g) in other.groups {
            if var mine = groups[cid] {
                mine.count += g.count
                mine.minAlloc = min(mine.minAlloc, g.minAlloc)
                mine.expectedRef = max(mine.expectedRef, g.expectedRef)
                groups[cid] = mine
            } else {
                groups[cid] = g
            }
        }
    }

    /// Physical bytes expected to be freed if ALL files represented by this pool are deleted.
    /// Clamped to `grossBytes` so callers never see reclaimable > nominal size.
    func reclaimableBytes(grossBytes: Int64) -> Int64 {
        var sharedComplete: Int64 = 0
        for (_, g) in groups where g.expectedRef > 0 && g.count >= g.expectedRef {
            sharedComplete += g.minAlloc
        }
        return max(0, min(grossBytes, privSum + sharedComplete))
    }
}

public struct ReclaimEstimate {
    public let grossBytes: Int64        // nominal st_blocks*512 sum (what legacy scanners report)
    public let privateBytes: Int64      // sum of per-file exclusive bytes
    public let reclaimBytes: Int64      // estimated real physical bytes freed by deleting the whole path
    public let sharedCloneBytes: Int64  // grossBytes - reclaimBytes (water not freed on delete)
}

/// One directory entry returned by APFS bulk attribute reading (no per-file lstat needed on fast path).
public struct BulkDirItem {
    public enum Kind { case file, dir, symlink, other }
    public let name: String
    public let kind: Kind
    public let dev: Int32
    public let ino: UInt64
    public let nlink: Int
    public let bytes: Int64          // physical allocated bytes (st_blocks*512 equivalent)
    public let logicalBytes: Int64
    public let mtimeSec: Int
    public let physInfo: PhysicalAllocInfo
}

/// Read directory entries in pages via `getattrlistbulk`, fetching physical/private/clone attributes
/// in ONE syscall batch instead of per-file lstat + getattrlist. Returns nil on open failure (sets outErr).
private func strStartValid(_ start: Int, _ len: Int, _ count: Int) -> Bool {
    len > 0 && start >= 0 && start + len <= count && len < 4096
}
private func hash(nameBytes b: [UInt8]) -> UInt64 {
    var h: UInt64 = 1469598103934665603
    for x in b { h = (h ^ UInt64(x)) &* 1099511628211 }
    return h
}

public func bulkReadDir(atPath path: String, outErr: UnsafeMutablePointer<Int32>? = nil) -> [BulkDirItem]? {
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else {
        outErr?.pointee = errno
        return nil
    }
    defer { close(fd) }

    var al = attrlist()
    al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    al.commonattr = 0x0000_0001 /*NAME*/ | 0x0000_0002 /*DEVID*/ | 0x0000_0008 /*OBJTYPE*/
        | 0x0000_0400 /*MODTIME*/ | 0x0200_0000 /*FILEID*/ | kAttrCmnReturnedAttrs
    al.fileattr = 0x0000_0001 /*LINKCOUNT*/ | kAttrFileAllocSize | 0x0000_0200 /*DATALENGTH*/
    al.forkattr = kAttrCmnextPrivateSize | kAttrCmnextCloneID | kAttrCmnextCloneRefCnt

    var buf = [UInt8](repeating: 0, count: 65_536)
    var result: [BulkDirItem] = []

    func r32(_ base: Int) -> UInt32 {
        UInt32(buf[base]) | (UInt32(buf[base + 1]) << 8)
            | (UInt32(buf[base + 2]) << 16) | (UInt32(buf[base + 3]) << 24)
    }
    func r64(_ base: Int) -> UInt64 {
        UInt64(r32(base)) | (UInt64(r32(base + 4)) << 32)
    }

    var lastBatchSignature: String = ""
    var pageGuard = 0
    while true {
        pageGuard += 1
        if pageGuard > 200_000 { break }  // absolute runaway guard (~100M+ entries in one folder)
        let n = getattrlistbulk(fd, &al, &buf, buf.count, 0)
        if n <= 0 { break }
        // Guard against filesystems that return the same page without advancing the fd cursor.
        var sigFirst: UInt64 = UInt64(r32(0)) << 32
        var offProbe = 24
        if r32(4) & 0x1 != 0 {
            let doff = Int(Int32(bitPattern: r32(offProbe)))
            let dlen = Int(r32(offProbe + 4))
            if strStartValid(offProbe + doff, dlen, buf.count) {
                var sb = Array(buf[(offProbe+doff)..<(offProbe+doff+dlen)])
                if let nul = sb.firstIndex(of: 0) { sb = Array(sb[..<nul]) }
                sigFirst = hash(nameBytes: sb)
            }
        }
        let batchSig = "\(n):\(sigFirst):\(Int(buf.count)):\(r32(16)):\(r32(20))"
        if batchSig == lastBatchSignature && n > 0 {
            break
        }
        lastBatchSignature = batchSig
        var ptr = 0
        for _ in 0..<n {
            guard ptr + 24 <= buf.count else { break }
            let len = Int(r32(ptr))
            if len < 24 || ptr + len > buf.count { break }
            let bc = r32(ptr + 4)
            let bf = r32(ptr + 16)
            let bfk = r32(ptr + 20)
            var off = ptr + 24

            var name = ""
            if bc & 0x1 != 0 {
                let doff = Int(Int32(bitPattern: r32(off)))
                let dlen = Int(r32(off + 4))
                let strStart = off + doff
                if dlen > 0, strStart >= 0, strStart + dlen <= buf.count, dlen < 4096 {
                    var slice = buf[strStart..<(strStart + dlen)]
                    if let nul = slice.firstIndex(of: 0) { slice = slice[..<nul] }
                    name = String(decoding: slice, as: UTF8.self)
                }
                off += 8
            }
            var dev: Int32 = 0
            var otype: UInt32 = 0
            var mtime: Int = 0
            var ino: UInt64 = 0
            if bc & 0x2 != 0 { dev = Int32(bitPattern: r32(off)); off += 4 }
            if bc & 0x8 != 0 { otype = r32(off); off += 4 }
            if bc & 0x400 != 0 { mtime = Int(Int64(bitPattern: r64(off))); off += 16 }
            if bc & 0x0200_0000 != 0 { ino = r64(off); off += 8 }

            var nlink = 1
            var alloc: Int64 = 0
            var dlen: Int64 = 0
            var priv: Int64 = 0
            var cid: UInt64 = 0
            var rc: Int = 1
            if bf & 0x1 != 0 { nlink = Int(r32(off)); off += 4 }
            if bf & kAttrFileAllocSize != 0 { alloc = Int64(bitPattern: r64(off)); off += 8 }
            if bf & 0x200 != 0 { dlen = Int64(bitPattern: r64(off)); off += 8 }
            if bfk & kAttrCmnextPrivateSize != 0 { priv = Int64(bitPattern: r64(off)); off += 8 }
            if bfk & kAttrCmnextCloneID != 0 { cid = r64(off); off += 8 }
            if bfk & kAttrCmnextCloneRefCnt != 0 { rc = Int(r32(off)); off += 4 }

            if name == "." || name == ".." {
                ptr += (len + 7) & ~7
                continue
            }

            let fullPath = path == "/" ? "/" + name : path + "/" + name
            let kind: BulkDirItem.Kind
            var useBytes = alloc
            var useLogi = dlen
            var useMtime = mtime
            var useDev = dev
            var useIno = ino
            var useNlink = nlink
            var info = PhysicalAllocInfo(allocBytes: alloc, privateBytes: priv, cloneId: cid, refCount: rc)

            switch otype {
            case 1 where bf & kAttrFileAllocSize != 0:  // regular file with alloc present
                kind = .file
            case 2:
                kind = .dir
            case 5:
                kind = .symlink
            default:
                // Fallback to lstat for unusual types or unexpected packed layout
                var st = stat()
                if lstat(fullPath, &st) != 0 {
                    ptr += (len + 7) & ~7
                    continue
                }
                let m = st.st_mode & S_IFMT
                if m == S_IFDIR { kind = .dir }
                else if m == S_IFLNK { kind = .symlink }
                else if m == S_IFREG { kind = .file }
                else { kind = .other }
                useBytes = Int64(st.st_blocks) * 512
                useLogi = Int64(st.st_size)
                useMtime = Int(st.st_mtimespec.tv_sec)
                useDev = st.st_dev
                useIno = UInt64(st.st_ino)
                useNlink = Int(st.st_nlink)
                if kind == .file {
                    info = physicalAllocInfo(atPath: fullPath) ?? info
                }
            }

            if kind == .file && bf & kAttrFileAllocSize == 0 {
                var st = stat()
                if lstat(fullPath, &st) == 0 {
                    useBytes = Int64(st.st_blocks) * 512
                    useLogi = Int64(st.st_size)
                    useIno = UInt64(st.st_ino)
                    useNlink = Int(st.st_nlink)
                    info = physicalAllocInfo(atPath: fullPath) ?? info
                }
            }

            result.append(BulkDirItem(name: name, kind: kind, dev: useDev, ino: useIno,
                                      nlink: useNlink, bytes: max(0, useBytes), logicalBytes: max(0, useLogi),
                                      mtimeSec: useMtime, physInfo: info))
            ptr += (len + 7) & ~7
        }
    }
    return result
}

public func measureReclaimEstimate(atPath path: String) -> ReclaimEstimate {
    let rootPath = URL(fileURLWithPath: path).standardizedFileURL.path
    var rootST = stat()
    guard stat(rootPath, &rootST) == 0 else {
        return ReclaimEstimate(grossBytes: 0, privateBytes: 0, reclaimBytes: 0, sharedCloneBytes: 0)
    }
    let rootDev = rootST.st_dev
    var pool = CloneSpacePool()
    var gross: Int64 = 0
    var seenInodes = Set<String>()

    func handleItem(_ item: BulkDirItem) {
        gross += item.bytes
        if item.nlink > 1 {
            let key = "\(item.dev):\(item.ino)"
            if seenInodes.contains(key) { return }
            seenInodes.insert(key)
        }
        pool.addFile(privBytes: item.bytes, allocBytes: item.bytes, info: item.physInfo)
    }

    if (rootST.st_mode & S_IFMT) == S_IFDIR {
        var stack: [String] = [rootPath]
        while let dir = stack.popLast() {
            guard let items = bulkReadDir(atPath: dir) else { continue }
            for item in items where item.name != ".Trash" {
                switch item.kind {
                case .dir:
                    if item.dev != rootDev { continue }
                    stack.append(dir == "/" ? "/" + item.name : "\(dir)/\(item.name)")
                case .file:
                    handleItem(item)
                case .symlink, .other:
                    continue
                }
            }
        }
    } else if (rootST.st_mode & S_IFMT) == S_IFREG {
        gross = Int64(rootST.st_blocks) * 512
        pool.addFile(privBytes: gross, allocBytes: gross, info: physicalAllocInfo(atPath: rootPath))
    }

    let reclaim = pool.reclaimableBytes(grossBytes: gross)
    return ReclaimEstimate(grossBytes: gross, privateBytes: pool.privSum,
                           reclaimBytes: reclaim, sharedCloneBytes: max(0, gross - reclaim))
}
