import Darwin
import DiskCleanerCore
import Foundation

// 自检：知识库 / 路径展开 / 通配 / 移废纸篓+撤销 / 保护规则 / 占盘统计。
// 全部在 /tmp 里做，不碰用户数据。任一失败打印 FAIL 并以非零退出。
setvbuf(stdout, nil, _IONBF, 0)
var failures = 0

func check(_ cond: Bool, _ msg: String) {
    if cond {
        print("PASS  \(msg)")
    } else {
        print("FAIL  \(msg)")
        failures += 1
    }
}

// 1. 知识库（swift run 时 cwd 就是包根目录；直跑二进制时找 exe 旁边）
let _cands = [
    "Sources/DiskCleaner/Resources/safety_db.json",
    URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        .appendingPathComponent("safety_db.json").path,
]
let _dbURL = _cands.compactMap { p -> URL? in
    FileManager.default.fileExists(atPath: p) ? URL(fileURLWithPath: p) : nil
}.first
let entries = loadSafetyEntries(from: _dbURL)
check(entries.count > 20, "知识库条目 \(entries.count) > 20")
check(entries.contains { $0.name == "npm 缓存目录" }, "知识库含 npm 缓存目录")

// 1.5 品牌标：safety_db 里每个 `icon` 都要有对应的图，否则那一格静默退回通用文件夹，
//     而「退回通用文件夹」正是这一档要消灭的东西——拼错 slug 是不会有人发现的。
let _brandDir = "Sources/DiskCleaner/Resources/BrandIcons"
let brandSlugs = Set(entries.compactMap { $0.icon })
let shippedSlugs = Set(
    (try? FileManager.default.contentsOfDirectory(atPath: _brandDir))?.compactMap { f in
        f.hasSuffix("@2x.png") || !f.hasSuffix(".png") ? nil : String(f.dropLast(4))
    } ?? [])
for slug in brandSlugs.subtracting(shippedSlugs).sorted() {
    check(false, "品牌标 \(slug) 在库里没有对应的 PNG")
}
check(!brandSlugs.isEmpty && brandSlugs.isSubset(of: shippedSlugs),
      "库里声明的 \(brandSlugs.count) 个品牌标全部有图（打包 \(shippedSlugs.count) 个）")

// 2. 路径可移植展开（用 homePath() 而不是 NSHomeDirectory()：沙盒会改写后者）
let home = homePath()
check(expandHome("~/.npm") == home + "/.npm", "展开 ~")
check(expandHome("$HOME/.npm") == home + "/.npm", "展开 $HOME")
check(expandHome("/Users/别人/Library/Caches") == home + "/Library/Caches", "改写别人的 /Users 前缀")
check(expandHome("/Applications/X.app") == "/Applications/X.app", "系统路径不动")

// 2.2 沙盒家目录层（回归：Foundation 的家目录在沙盒里指向 App 容器，
//     拿它当扫描根不报错，只会扫一个空壳然后报「你机器上几乎没东西」）
check(!HomeAccess.runsSandboxed, "自检跑在非沙盒环境")
check(!HomeAccess.needsGrant, "非沙盒不该拦授权")
check(!realHomeDir().path.contains("/Library/Containers/"), "真实家目录没被改写成容器路径")
check(homeDir() == realHomeDir(), "未授权时 homeDir 落回真实家目录，不是容器")
// 范围只剩一档、且由「扫不扫得动」决定：沙盒里整盘扫不动，就不能拿它当默认，
// 而非沙盒只看用户区等于把大半块盘排除在承诺之外。界面上没有这个开关了。
check(ScanScope.effective == .disk, "非沙盒走整盘：界面上没有开关，默认就得是能扫到的那一档")
check(!HomeAccess.runsSandboxed || ScanScope.effective == .user,
      "沙盒下不把「整盘」当默认（点了也扫不动）")
setenv("DISKWISE_HOME_SHIM", "/tmp/diskwise-selftest-home", 1)
check(homeDir().path == "/tmp/diskwise-selftest-home", "假家目录开关仍然优先")
unsetenv("DISKWISE_HOME_SHIM")
check(!HomeAccess.grant(URL(fileURLWithPath: "/tmp/diskwise-没有这个目录-\(getpid())")),
      "指向不存在的目录不能算授权成功")
// 注：「没经授权面板就不该拿到访问权」这条在非沙盒里量不出来——
// startAccessingSecurityScopedResource() 对没进沙盒的进程永远返回 true。

// 2.5 容量格式化：十进制，跟访达「显示简介」和「关于本机」同口径
// （回归：以前按 1024 算数却标 GB，同一块盘比系统界面少报 7%，494.4 GB 显示成 460.4 GB）
check(human(500) == "500 B", "500 B")
check(human(1500) == "1.5 KB", "1500 → 1.5 KB")
check(human(6_200_000_000) == "6.2 GB", "6.2e9 → 6.2 GB 而不是 TB")
check(human(2 * 1024 * 1024) == "2.1 MB", "2MiB → 2.1 MB（十进制）")
check(human(494_384_795_648) == "494.4 GB", "500GB 盘按系统口径显示 494.4 GB")

// 2.6 演示盘容量：假家目录一定自带容量。少带 DISKWISE_DEMO_USAGE 时读真盘，
// 会把「一棵演示树 + 一台真机的已用」画进同一个环形——那数字看着就是工具扫不动盘。
// 兜底数还必须跟 make_demo_home.sh 那棵树相配：已用 80 GB，量得到约 64 GB。
setenv("DISKWISE_HOME_SHIM", "/tmp/diskwise-selftest-home", 1)
unsetenv("DISKWISE_DEMO_USAGE")
check(volumeUsage()?.total == 96 * GB, "假家目录没带钉容量时用兜底数，不读真盘")
check(volumeUsage()?.used == 80 * GB, "兜底容量的已用只有 80 GB：演示树撑得起，没量到的那块不会虚高成几百 G")
setenv("DISKWISE_DEMO_USAGE", "128:12", 1)
check(volumeUsage()?.free == 12 * GB, "DISKWISE_DEMO_USAGE 按十进制生效")
unsetenv("DISKWISE_HOME_SHIM")
unsetenv("DISKWISE_DEMO_USAGE")

// 3. 通配展开（临时目录里建两个账号目录）
let fm = FileManager.default
let gbase = fm.temporaryDirectory.appendingPathComponent("dctest-\(UUID().uuidString)")
let ga = gbase.appendingPathComponent("acc1_data")
let gb = gbase.appendingPathComponent("acc2_data")
try! fm.createDirectory(at: ga, withIntermediateDirectories: true)
try! fm.createDirectory(at: gb, withIntermediateDirectories: true)
let hits = Set(globExpand(gbase.path + "/*_data").map { $0.path })
check(hits == Set([ga.path, gb.path]), "通配 * 命中两个目录")
check(globExpand(gbase.path + "/nope-*").isEmpty, "不存在的通配返回空（UI 不显示）")
try? fm.removeItem(at: gbase)

// 4. 保护规则
check(isProtected(URL(fileURLWithPath: home)), "家目录本体受保护")
check(isProtected(URL(fileURLWithPath: home + "/Library")), "~/Library 受保护")
check(!isProtected(URL(fileURLWithPath: home + "/Library/Caches/pip")), "缓存子目录可操作")
do {
    _ = try trashItem(URL(fileURLWithPath: home + "/Documents"))
    check(false, "整体删 Documents 应被拦")
} catch let e as TrashError {
    check(e.reasonKey == "系统保护路径，不能整体删除", "整体删 Documents 被拦：\(e.reasonKey)")
} catch {
    check(false, "整体删 Documents 被拦：\(error.localizedDescription)")
}

// 4b. 可删范围：整盘扫描会把系统区摆上列表，但那些位置不是这个按钮的活儿
check(isDeletable(homeDir().appendingPathComponent("Documents/x.iso")), "家目录里的文件可删")
check(isDeletable(URL(fileURLWithPath: applicationsDir()).appendingPathComponent("Foo.app")),
      "装 App 的目录可删")
check(!isDeletable(URL(fileURLWithPath: "/Library/Developer/Xcode/DerivedData")), "系统区不可删")
check(!isDeletable(URL(fileURLWithPath: "/opt/homebrew/lib/libfoo.dylib")), "Homebrew 目录不可删")

// 4b-1. 家目录之外唯一放行的两处：两个共享临时区。
//       `/tmp` 与 `/var/tmp` 都是指向 `/private` 的软链，而 `standardizedFileURL` **不解析软链**
//       ——同一个位置会以 `/tmp/x` 与 `/private/tmp/x` 两种写法同时出现（从 `/` 钻进去走前者，
//       整盘扫 `/private` 走后者）。少认一种，同一份东西换个入口就一会儿能删、一会儿只能看。
check(isDeletable(URL(fileURLWithPath: "/tmp/dw-junk/x.bin")), "临时区里的文件可删")
check(isDeletable(URL(fileURLWithPath: "/private/tmp/dw-junk/x.bin")),
      "临时区的另一种写法也认——软链不解析，两种前缀都在")
check(isDeletable(URL(fileURLWithPath: "/var/tmp/dw-junk/x.bin")), "/var/tmp 同样放行")
// 放行的是「里面的东西」，不是这两个目录本身：搬走 `/tmp` 等于端掉整个系统的临时空间。
check(!isDeletable(URL(fileURLWithPath: "/tmp")), "临时目录本体不可删")
check(!isDeletable(URL(fileURLWithPath: "/var/tmp")), "/var/tmp 本体同样不可删")
check(isProtected(URL(fileURLWithPath: "/tmp")), "临时目录本体另进受保护集，两道闸都拦得住")
// 边界另一侧：`$TMPDIR` 那一片名字里也有「临时」，但它归系统管，**不**放行。
// 这条是防止日后「顺手再划大一点」把范围挪到别处去。
check(!isDeletable(URL(fileURLWithPath: "/private/var/folders/ab/cdef/T")) &&
      isDeletable(URL(fileURLWithPath: "/private/var/folders/ab/cdef/T/x.bin")) &&
      isUserTempSubitem(URL(fileURLWithPath: "/private/var/folders/ab/cdef/T/x.bin")),
      "$TMPDIR T 目录本体仍不可删，T 子项纳入 humanOverride 管辖范围（严格模式由 needs_human_approval 拦截）")
do {
    _ = try trashItem(URL(fileURLWithPath: "/Library/Caches"))
    check(false, "删系统区应被拦")
} catch let e as TrashError {
    check(e.reasonKey == "超出允许范围（仅限家目录、/Applications 与 /tmp、/var/tmp）",
          "系统区被拦：\(e.reasonKey)")
}

// 4c. 访达回执的分诊：清空失败时界面要说出「哪一种失败 + 下一步」，
//     所以错误号必须落到不同的案上——-1743 是系统没放行，-128 是他自己点了取消
check(finderError(number: -1743, message: "").reasonKey == "没有控制访达的权限",
      "-1743 归成「没放行自动化」")
check(finderError(number: -128, message: "User canceled.").reasonKey == "访达的确认被取消了",
      "-128 归成「被取消」，不当故障报")
// -600 实测来自沙盒版：发往访达的事件被系统掐掉，访达压根没收到，
// 说成「访达拒绝执行」是把责任推给了访达。
check(finderError(number: -600, message: "Application isn’t running.").reasonKey == "指令没能送到访达",
      "-600 归成「没送到访达」，不冤枉访达拒绝")
check(finderError(number: -609, message: "").reasonKey == "指令没能送到访达",
      "-609（目标连接已断）同案")
check(finderError(number: -10010, message: "err").reasonKey == "访达拒绝执行",
      "其它错误号仍算访达拒绝")
check(finderError(number: -1743, message: "Not authorized").detail.contains("-1743"),
      "详情里留着错误号，远程排查才问得出来")

// 4d. 扫描范围根：用户区 = 家目录 + /Applications；整盘再加系统白名单，
//     但绝不爬密封系统卷与挂载点（那会把外置盘和时间机器备份盘算进我们的账）
let userRoots = scanRoots(scope: .user)
check(userRoots.contains(homeDir()), "用户区根含家目录")
check(userRoots.contains(URL(fileURLWithPath: applicationsDir(), isDirectory: true)),
      "用户区根含 /Applications（总览页算它，扫描页不能漏）")
let diskRoots = scanRoots(scope: .disk)
check(diskRoots.first == homeDir(), "整盘根的第一项仍是家目录")
check(diskRoots.count > userRoots.count, "整盘根比用户区多（实得 \(diskRoots.count) 项）")
check(!diskRoots.contains { $0.path == "/System" || $0.path == "/Volumes"
                              || $0.path.hasPrefix("/Volumes/") },
      "整盘根不含密封系统卷与挂载点")
check(diskRoots.filter { $0.path == homeDir().path }.count == 1, "整盘根不把家目录算两遍")
// 数据卷自己那层 /System/Volumes/Data/System 必须算：18.9 GB 的 AssetsV2 住在里面，
// 漏了它「整盘」就凭空少 5%，而那 5% 会被读成「盘上有东西我们扫不动」。
func isDirAt(_ url: URL) -> Bool {
    var d: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
}
let dataSystem = URL(fileURLWithPath: "/System/Volumes/Data/System", isDirectory: true)
if !homeIsDemo, isDirAt(dataSystem) {
    check(diskRoots.contains(dataSystem), "整盘根含数据卷那层 System（AssetsV2 在这里）")
}
// 别人的家目录也要算进整盘——它是盘上真实占着的地方
if !homeIsDemo {
    let others = ((try? FileManager.default.contentsOfDirectory(atPath: "/Users")) ?? [])
        .map { URL(fileURLWithPath: "/Users/\($0)", isDirectory: true).standardizedFileURL }
        .filter { isDirAt($0) && $0.path != homeDir().path
            && !$0.lastPathComponent.hasPrefix(".") }
    check(others.allSatisfy { diskRoots.contains($0) },
          "整盘根含其他用户的家目录（\(others.map(\.lastPathComponent).joined(separator: "、"))）")
}
check(Set(diskRoots.map { $0.path }).count == diskRoots.count, "整盘根没有重复项")

// 4e. 卷账拆分：环形的「没量到的地方」要按 APFS 卷点名，数据源是 diskutil 的按卷清单
//     （statfs 对每个卷都回同一份容器数；df 的表里没有平时不挂载的恢复卷）
let apfsPlist: [String: Any] = [
    "Containers": [
        ["APFSContainerUUID": "BOOT", "Volumes": [
            ["DeviceIdentifier": "disk3s1", "Roles": ["System"], "CapacityInUse": 12_639_088_640],
            ["DeviceIdentifier": "disk3s2", "Roles": ["Preboot"], "CapacityInUse": 9_033_097_216],
            ["DeviceIdentifier": "disk3s3", "Roles": ["Recovery"], "CapacityInUse": 1_284_472_832],
            ["DeviceIdentifier": "disk3s5", "Roles": ["Data"], "CapacityInUse": 424_415_780_864],
            ["DeviceIdentifier": "disk3s6", "Roles": ["VM"], "CapacityInUse": 22_550_147_072],
        ]],
        // 另一个容器（iOS 模拟器镜像那种）：不是这块盘的账
        ["APFSContainerUUID": "OTHER", "Volumes": [
            ["DeviceIdentifier": "disk10s1", "Roles": [String](), "CapacityInUse": 17_571_344_384],
        ]],
    ]
]
let apfsUsed: Int64 = 470_091_194_368
if let split = volumeSplit(apfsPlist: apfsPlist, diskUsed: apfsUsed) {
    check(split.dataVolume == 424_415_780_864, "数据卷按卷算，不是容器数")
    check(split.sealedSystem == 12_639_088_640, "只读系统卷单列")
    check(split.virtualMemory == 22_550_147_072, "VM 卷单列")
    // 回归：恢复卷平时不挂载，按挂载点拆账就会漏掉它，界面上「启动与恢复分区」
    // 这个名字就跟数字对不上了。
    check(split.bootAndRecovery == 9_033_097_216 + 1_284_472_832,
          "引导分区那一行含未挂载的恢复卷")
    check(split.unattributed == 168_607_744, "残差 = 整盘已用 − 容器里每一个卷")
    check(split.dataVolume + split.sealedSystem + split.virtualMemory
            + split.bootAndRecovery + split.unattributed == apfsUsed,
          "五块加起来正好等于已用总量，环形才不会算歪")
} else {
    check(false, "卷账该拆出来")
}
// 认不出引导容器（非 APFS、字段改名）时必须退回 nil，不能让界面拿 0 当账
check(volumeSplit(apfsPlist: ["Containers": [["Volumes": [["Roles": ["Data"],
                                                           "CapacityInUse": 1]]]]],
                  diskUsed: 1) == nil, "没有系统卷就不认引导容器")
// 真机跑一次：能拆的话点名的卷不能超过物理占用，拆不出（演示模式）就退回整块盘一个数
if let u = volumeUsage(), let real = volumeSplit(diskUsed: u.usedPhysical) {
    check(real.dataVolume + real.sealedSystem + real.virtualMemory + real.bootAndRecovery
            <= u.usedPhysical, "真机卷账各块加起来不超过物理占用 \(human(u.usedPhysical))")
    check(real.dataVolume > 0 && real.sealedSystem > 0 && real.bootAndRecovery > 0,
          "真机卷账点到了名（数据卷 + 系统卷 + 引导恢复）")
} else {
    check(homeIsDemo, "非演示模式该能拆卷账")
}

// 4f. 容量口径：界面上的「可用 / 已用」必须跟系统设置那一屏是同一个数
if let u = volumeUsage() {
    check(u.available == u.free + u.purgeable, "可用 = 空闲 + 系统可清除")
    check(u.used + u.available == u.total, "已用 + 可用 = 总容量，环形才不会画歪")
    check(u.usedPhysical == u.used + u.purgeable, "物理占用 = 已用 + 可清除（可清除此刻还占着盘）")
    check(u.purgeable >= 0, "可清除不为负")
    // 演示树不许掺真机的可清除账：假树配的是编造的容量，掺进来就是两本账记一张图
    if homeIsDemo { check(u.purgeable == 0, "演示盘没有可清除这块") }
}

// 4g. 环形分段：这张图唯一的信用来源是「加起来正好等于已用」，而且「其他已统计」
//     必须能被下面的列表逐段加出来——所以它只能等于「这一轮量到的 − 前三」，
//     不许掺第二本账。（以前这里按用户区/整盘两档拆弧、列表按整盘列，同一屏两个口径，
//     有人对着 134.7 GB 把列表加了三遍加不出来，从此不信这屏的数。）
let ringCovered: Int64 = 297_000_000_000
let ringUsed: Int64 = 374_500_000_000
if let r = ringSplit(covered: ringCovered, used: ringUsed, topSum: 100_000_000_000) {
    check(r.topSum + r.restMeasured + r.untouched == ringUsed, "环形三段加起来等于已用")
    check(r.topSum + r.restMeasured == ringCovered, "前三＋其他已统计 = 这一轮量到的，列表才摊得开")
    check(r.restMeasured == 197_000_000_000, "量到但没进前三的归「其他已统计」")
    check(r.untouched == 77_500_000_000, "没量到的剩下多少就说多少")
} else {
    check(false, "量完一轮后环形该拆得开")
}
// 拿不准就不拆：宁可含糊，不可画出一张加起来不等于已用的图
check(ringSplit(covered: 0, used: 400_000_000_000, topSum: 0) == nil, "还没量完一轮时不拆")
check(ringSplit(covered: 500_000_000_000, used: 400_000_000_000, topSum: 0) == nil,
      "量到的比整块盘的已用还多时不拆")
check(ringSplit(covered: 60_000_000_000, used: 400_000_000_000, topSum: 80_000_000_000) == nil,
      "前三名比整趟量到的还大时不拆")

// 4h. 搬进废纸篓不等于腾出空间：used 一个字节都没变，那些字节只能在弧之间挪家。
//     这条要是算错，环形就会「点一下少一圈」——图上凭空消失的字节比报多个数更糟。
let mvTop: Int64 = 40_000_000_000, mvRest: Int64 = 7_000_000_000
if let r = ringSplit(covered: ringCovered, used: ringUsed, topSum: 100_000_000_000,
                     movedOutTop: mvTop, movedOutRest: mvRest) {
    check(r.topSum + r.restMeasured + r.untouched + r.trash == ringUsed,
          "搬走之后四块加起来仍等于已用（字节只挪家、不掉盘）")
    check(r.trash == mvTop + mvRest, "「本次移入废纸篓」= 从各条弧上减掉的合计")
    check(r.topSum == 60_000_000_000 && r.restMeasured == 190_000_000_000,
          "前三与「其他已统计」各自减掉自己名下被搬走的那部分")
    check(r.untouched == 77_500_000_000, "没量到的那块不因搬动而变：废纸篓本来就已在已用里")
} else {
    check(false, "搬走一部分后环形该拆得开")
}
// 报不出来的账就不画：搬走的比那条弧本身还大，说明两本账对不上
check(ringSplit(covered: ringCovered, used: ringUsed, topSum: 100_000_000_000,
                movedOutTop: 120_000_000_000) == nil,
      "前三名名下搬走的比它们量到的还多时不拆")
check(ringSplit(covered: ringCovered, used: ringUsed, topSum: 100_000_000_000,
                movedOutRest: 300_000_000_000) == nil,
      "「其他已统计」名下搬走的超过它自己时不拆")

// 4i. 搬走的每一笔记在哪条弧上：认最长匹配，父子两条弧不许各记一遍，
//     归不进去的那些必须单列——它们不许偷偷变成一条凭空多出来的弧。
let ledRecords: [(original: String, bytes: Int64)] = [
    (home + "/.ollama/models/q3.bin", 30_000_000_000),   // 前三名下
    (home + "/.ollama", 4_000_000_000),                  // 目录本身被整个搬走
    (home + "/tmpcase/thing.bin", 2_000_000_000),        // 「其他已统计」名下
    (home + "/Deep/nested/x.mkv", 5_000_000_000),        // 父在前三、子在其余 → 记更深的那条
    (home + "/Solo/a.mov", 6_000_000_000),               // 只在前三名下
    ("/Volumes/Other/x.raw", 9_000_000_000)              // 这一轮压根没量到
]
let led = ringMoveLedger(records: ledRecords,
                         topPaths: [home + "/.ollama", home + "/Deep", home + "/Solo"],
                         otherPaths: [home + "/tmpcase", home + "/Deep/nested"])
check(led.perTop[home + "/.ollama"] == 34_000_000_000, "同一目录名下的多笔记在它自己那条弧上")
check(led.perTop[home + "/Solo"] == 6_000_000_000, "只在前三名下的记进前三")
check(led.perTop[home + "/Deep"] == nil, "父目录那条弧不替儿子记账（否则同一块字节记两遍）")
check(led.perOther[home + "/tmpcase"] == 2_000_000_000
        && led.perOther[home + "/Deep/nested"] == 5_000_000_000,
      "「其他已统计」里也要点得出是哪几个目录被搬走——列表逐行复述时按这个减")
check(led.topOut == 40_000_000_000 && led.restOut == 7_000_000_000,
      "父子都认得时只记最深的那条")
check(led.out(of: home + "/Deep/nested") == 5_000_000_000
        && led.out(of: home + "/.ollama") == 34_000_000_000
        && led.out(of: "/Volumes/Other") == 0,
      "同一个查询口覆盖前三名与其余，动不到的回 0")
check(led.unattributed == 9_000_000_000, "这轮没量到的位置删掉的，归不进环形")
check(led.topOut + led.restOut + led.unattributed + led.absorbed
        == ledRecords.reduce(Int64(0)) { $0 + $1.bytes },
      "每一笔字节恰好落进一个桶——不多记也不漏记")
check(led.trashArc == 47_000_000_000, "环上那条「本次移入」= 能归到弧上的合计")
if let r = ringSplit(covered: ringCovered, used: ringUsed, topSum: 100_000_000_000,
                     movedOutTop: led.topOut, movedOutRest: led.restOut) {
    check(r.topSum + r.restMeasured + r.untouched + r.trash == ringUsed,
          "账本喂进分段函数后四块仍等于已用")
    check(r.trash == 47_000_000_000,
          "环上只有 47 GB 那段是搬进来的——归不进弧的 9 GB 不许凭空变成弧")
} else {
    check(false, "这本账该拆得开")
}

// 4j. 清完一轮再点「重新扫描」：重新量到的尺寸里已经不含搬走的字节了（它们在废纸篓，
//     环形不量废纸篓），这笔账这时候要还记着，就会把「~/X 剩下的 5G」画成
//     「废纸篓的 5G」——一圈加起来还是整块盘，名字却全是错的。所以量过那条弧之后
//     落下水位线，水位线以下的旧账当场作废。
//     记录只往尾巴上追加，所以下标就是时间顺序：水位线之上那些是**量完之后**又搬走的。
let led2 = ringMoveLedger(records: ledRecords,
                          topPaths: [home + "/.ollama", home + "/Deep", home + "/Solo"],
                          otherPaths: [home + "/tmpcase", home + "/Deep/nested"],
                          voidedUpTo: [home + "/.ollama": 2])
check(led2.perTop[home + "/.ollama"] == nil, "重新量过的目录，旧账不许再扣第二遍")
check(led2.absorbed == 34_000_000_000, "作废的那 34 GB 明写在 absorbed 里，不是悄悄消失")
check(led2.perTop[home + "/Solo"] == 6_000_000_000, "没重量过的目录照旧记账")
check(led2.topOut + led2.restOut + led2.unattributed + led2.absorbed
        == ledRecords.reduce(Int64(0)) { $0 + $1.bytes },
      "重量过的、归不进弧的、还在弧上的，三类加起来仍是全部记录")
// 量完之后又搬走的那些必须**还**在弧上：这一条正是「用集合记哪些目录量过了」的旧写法
// 会做错的地方——它会把 8 GB 那笔一起作废掉，于是清空一轮后再删，环上永远长不出废纸篓弧。
let ledLate = ringMoveLedger(records: ledRecords + [(original: home + "/.ollama/cache.bin", bytes: Int64(8_000_000_000))],
                             topPaths: [home + "/.ollama", home + "/Deep", home + "/Solo"],
                             otherPaths: [home + "/tmpcase", home + "/Deep/nested"],
                             voidedUpTo: [home + "/.ollama": 2])
check(ledLate.perTop[home + "/.ollama"] == 8_000_000_000,
      "重量完成之后新搬走的那笔仍然要扣在那条弧上（环上就此长出废纸篓那段）")
check(ledLate.absorbed == 34_000_000_000 && ledLate.trashArc == 21_000_000_000,
      "作废的与作数的各归各：环上那段 21 GB = 新的 8 + Solo 6 + 其余 7")
// 整轮重扫：每条弧都刷新了自己的水位线 → 环上那条弧当场归零（一格不剩，因为已并进热点弧）
let ledAll = ringMoveLedger(records: ledRecords,
                            topPaths: [home + "/.ollama", home + "/Deep", home + "/Solo"],
                            otherPaths: [home + "/tmpcase", home + "/Deep/nested"],
                            voidedUpTo: [home + "/.ollama": 6, home + "/Deep": 6,
                                         home + "/Solo": 6, home + "/tmpcase": 6,
                                         home + "/Deep/nested": 6])
check(ledAll.trashArc == 0 && ledAll.unattributed == 9_000_000_000,
      "整轮重量过后环上不再单列搬走的，只有没量到的那 9 GB 仍在环外")
check(ledAll.absorbed == 47_000_000_000,
      "整轮重量过后作废的是全部能归弧的 47 GB，那 9 GB 走的是 unattributed 不是作废")

// 4k. 环形几何：「这一点归哪一段」决定的是第二下要把哪个目录搬进废纸篓。
//     算错的代价是删错东西，所以这段数学住在 Core 的 `RingGeometry.swift`，
//     在这里逐段断言，而不是只能靠真鼠标一遍遍试。（上一版它长在 `SweepRing` 里，
//     于是「无论点哪儿都是左上角有反应」只能由用户报出来。）
//     注意锁的口径：这里判的是**落点 → 段号**；弧画在哪个角度由截图对，单元测试管不着。
let ringVals: [Int64] = [23_200_000_000, 9_100_000_000, 6_300_000_000,
                         26_100_000_000, 15_300_000_000, 16_000_000_000]   // 演示数据集那六格
let ringDia: Double = 340
let ringBand = ringDia * 0.145
let ringRIn = ringDia / 2 - ringBand, ringROut = ringDia / 2
let segs = ringArcs(values: ringVals)
check(segs.count == 6, "六段都画得出来（含空闲那段）")
check(abs(segs.reduce(0) { $0 + $1.span } - 1.0) < 1e-9, "各段占比加起来正好一圈")
check(segs.allSatisfy { $0.from < $0.to }, "每段都是正宽度：发丝缝不吃掉整段")
check(ringArcs(values: [10, 0, 10]).count == 2, "值为 0 的不占一段")
check(ringArcs(values: [-5, 10]).count == 1 && ringArcs(values: [-5, 10])[0].span == 1,
      "负数当 0 处理，不吞占比也不产生整段")
check(ringArcs(values: [0, 0]).isEmpty, "整圈没东西时一段都不画")
// 归属区间必须无缝铺满一圈：命中层比的正是它，中间露一道缝就是死区，
// 多叠一段就是点错了人。
check(segs.first?.claimFrom == 0 && segs.last?.claimTo == 1
        && zip(segs, segs.dropFirst()).allSatisfy { $0.0.claimTo == $0.1.claimFrom }
        && segs.allSatisfy { $0.from >= $0.claimFrom && $0.to <= $0.claimTo },
      "各段的归属区间首尾相接铺满一圈，画出来那截收在自己归属区间里")

/// 环心坐标系里、12 点钟顺时针 `deg` 度、半径 `r` 的那个点的段号。
func at(_ deg: Double, _ r: Double, reveal: Double = 1) -> Int? {
    let a = deg * .pi / 180
    return ringArcIndex(x: ringDia / 2 + r * sin(a), y: ringDia / 2 - r * cos(a),
                        diameter: ringDia, rIn: ringRIn, rOut: ringROut,
                        arcs: segs, reveal: reveal)
}

// 绝对角度锚点：96 GB 折成一圈就是 0→87→121.125→144.75→242.625→300→360。
// 写死数而不是从 `segs` 反算，才拦得住「原点或旋向跑偏」——那种错在自证式的断言里是隐形的。
check(at(45, 145) == 0 && at(100, 145) == 1 && at(130, 145) == 2
        && at(200, 145) == 3 && at(270, 145) == 4 && at(330, 145) == 5,
      "六段各占自己那截角度，且顺时针排在 12 点钟之后")
let bounds: [(Double, Int)] = [(87, 0), (121.125, 1), (144.75, 2), (242.625, 3), (300, 4)]
var edgeBad = [String]()
for (deg, i) in bounds where at(deg - 3, 145) != i || at(deg + 3, 145) != i + 1 {
    edgeBad.append(String(format: "%.3f", deg))
}
check(edgeBad.isEmpty,
      "五道段界两侧 3° 各自归隔壁，不串段" + (edgeBad.isEmpty ? "" : "（出错：\(edgeBad.joined(separator: " "))）"))
check(at(0.05, 145) == 0 && at(359.95, 145) == 5, "12 点钟那道缝两头都有归属")

var dead = [String]()
var deadCount = 0
for deg in stride(from: 0.0, through: 359.9, by: 0.2) where at(deg, 145) == nil {
    if dead.count < 3 { dead.append(String(format: "%.1f", deg)) }
    deadCount += 1
}
check(deadCount == 0, "整圈 1800 个采样点无一死区" + (dead.isEmpty ? "" : "（首批无主角度：\(dead)）"))

// 半径：带子以外一律不算。上一版按 frame 方框收事件，孔里与环外都会点到弧上。
check(at(45, 60) == nil && at(45, 179) == nil, "孔里与环外都不认领")
check(at(45, 119) != nil && at(45, 171) != nil, "带的内外沿各 1pt 仍在带里")
check(at(45, 117) == nil && at(45, 173) == nil, "越出外沿 1pt 就交给隔壁层（圆心那格取消）")

// 入场那 0.9 秒：弧是压缩着画的（`trim(from:·reveal)`），落点必须跟着**画出来的**那段走。
check(at(45, 145, reveal: 0) == nil, "一圈还没画时整环都不接受悬停")
check(at(185, 145, reveal: 0.5) == nil, "半圈时未画到的那半边不提前接受悬停")
check(at(120, 145, reveal: 0.5) == 3, "半圈时 120° 落的是压缩后压在那儿的段，不是最终归它的第 1 段")
check(at(120, 145, reveal: 1) == 1, "画完之后同一点回到它自己的段")

// 细段：0.6° 的发丝缝在 4 TB 盘上是 6.7 GB，比缝还窄的那段过去算出 from > to，
// 于是既看不见也点不着——写死减缝不行，得按占比收。
let thin = ringArcs(values: [999_000_000_000, 500_000_000])
check(thin.count == 2 && thin[1].from < thin[1].to, "0.05% 的细段量窄于缝也要留得下")
let thinMid = (thin[1].from + thin[1].to) / 2 * 360
let thinHit = ringArcIndex(x: ringDia / 2 + 145 * sin(thinMid * .pi / 180),
                           y: ringDia / 2 - 145 * cos(thinMid * .pi / 180),
                           diameter: ringDia, rIn: ringRIn, rOut: ringROut, arcs: thin)
check(thinHit == 1, "细段在自己的中点上点得着")

// ── GaugeLayout：换了壳，壳里必须还是同一套数学 ────────────────────────────
//
// 2026-10-21 把 `ringArcs`/`ringArcIndex` 收进 `RadialGaugeLayout` 时，验收是
// 「六套皮肤的总览截图逐字节相同」（dawn 72a6efdc…、graphite 899d3d7f…、mint ac6738ef…、
// midnight dcaae6a6…、aurora 88285e1e…、inkwash 24f7f5a4…，改动前后一一对上）。
// 但截图只证得了**今天**这两条路一致。下面这几条证的是**以后也不许分叉**：
// 一旦 conformer 里偷偷加了自己的口径，画与点就各算各的半径，而那一次的代价是
// 第二下点击把别的目录搬进废纸篓（见 `Components.swift` 里 NSTrackingArea 那条事故记录）。
let rgl = RadialGaugeLayout()
let rglCanvas = GaugeCanvas(width: ringDia, height: ringDia)
check(rgl.regions(for: ringVals) == segs,
      "layout 切出来的区间与 ringArcs 逐个字段相同")
check(rgl.thickness(of: rglCanvas) == ringBand,
      "带宽由 layout 一家算，且仍是 diameter×0.145 那一档（拆协议不许顺手改数）")
var rglDead = 0, rglDiff = 0
for deg in stride(from: 0.0, through: 359.9, by: 0.2) {
    let a = deg * .pi / 180
    let p = GaugePoint(x: ringDia / 2 + 145 * sin(a), y: ringDia / 2 - 145 * cos(a))
    let viaLayout = rgl.regionIndex(at: p, canvas: rglCanvas, regions: segs, reveal: 1)
    if viaLayout != at(deg, 145) { rglDiff += 1 }
    if viaLayout == nil { rglDead += 1 }
}
check(rglDiff == 0 && rglDead == 0,
      "整圈 1800 个采样方位上 layout 的命中与 ringArcIndex 逐点一致、且无死区")
// 半径边界也要一致：带子以外一律 nil，这条是「孔里/环外不许点到弧上」在壳内的版本
for r in [60.0, 117.0, 119.0, 145.0, 171.0, 173.0, 179.0] {
    let a = 45.0 * .pi / 180
    let p = GaugePoint(x: ringDia / 2 + r * sin(a), y: ringDia / 2 - r * cos(a))
    check(rgl.regionIndex(at: p, canvas: rglCanvas, regions: segs, reveal: 1) == at(45, r),
          "半径 \(r) 处 layout 与直算同结论（带内外沿那几档正是当年踩过的位置）")
}
// reveal 也得穿过壳：入场压缩期间不许提前接受悬停
check(rgl.regionIndex(at: GaugePoint(x: ringDia / 2, y: ringDia / 2 - 145),
                      canvas: rglCanvas, regions: segs, reveal: 0) == nil,
      "layout 在 reveal=0 时整环都不接受悬停（没画出来的东西不该点得着）")
check(RadialGaugeLayout.layoutID == "radial",
      "layoutID 是配置里选形状用的名字，改名等于改了已出厂的配置文件")

var midBad = [String]()
for (i, s) in segs.enumerated() where at((s.from + s.to) / 2 * 360, 145) != i {
    midBad.append("\(i)")
}
check(midBad.isEmpty, "每段的角度中点都归回自己" + (midBad.isEmpty ? "" : "（错位：\(midBad)）"))

// 4l. 「还能腾出」这个数由缓存知识库拼出来，靠的是 Core 那两个纯函数。
//     它们决定圆心那个数与按钮真搬走的量是不是同一批字节：归错一次，人按下去就会发现
//     「说好的 22 GB 只搬回来 9 GB」——招牌画面报的数一旦复核不上，这一屏就再没人信。
let cach = home + "/Library/Caches", brew = home + "/Library/Caches/Homebrew"
check(dropNested([brew, cach, home + "/.npm"]) == [home + "/.npm", cach],
      "父项已计入就不重复加子项，剩下的按路径定死顺序（同一批输入必须每次出同一串）")
check(dropNested([cach, cach]) == [cach], "同一条路径出现两次只算一次")
check(dropNested([cach, home + "/Library/CachesX"]) == [cach, home + "/Library/CachesX"],
      "名字像儿子但不是儿子的不许被吃掉：比的是路径段，不是字符串前缀")
check(dropNested([brew, cach, home + "/Library/Caches/Google", home + "/.npm"])
        == [home + "/.npm", cach],
      "父、子、孙三代套在一起也只留最外那一层：同一段字节不许按三遍")

// 缓存页那一列的每一行都是「整棵子树」的量，所以全选合计不能按行相加：
// `~/Library/Caches` 3.0 GB 里本来就躺着 `Caches/Homebrew` 0.8 GB，
// 相加会报 3.8 GB，而用户按下去只搬回来 3.0 GB——这一格差多少，招牌那屏就失信多少。
check(contentsUnionSize([(cach, 3_000_000_000), (brew, 800_000_000)]) == 3_000_000_000,
      "父子同勾只算父那份：0.8 GB 已经在 3.0 GB 里面")
check(contentsUnionSize([(cach, 3_000_000_000), (brew, 800_000_000),
                         (home + "/.npm", 500_000_000)]) == 3_500_000_000,
      "不相交的那一段照加，被套住的那一段不重复计")
check(contentsUnionSize([(brew, 800_000_000)]) == 800_000_000,
      "只勾了孙子那一行时按孙子自己那一份算，不把父行的 3.0 GB 顺带算进去")
check(contentsUnionSize([(cach, 3_000_000_000), (cach, 3_000_000_000)]) == 3_000_000_000,
      "同一条路径出现两次只算一次")
check(contentsUnionSize([]) == 0, "一个都没勾是 0，不是 nil 也不是负数")

// 容器页：页头那个数答的是「容器这一类吃掉这块盘多少」，所以进展式的只有一行一个运行时的磁盘实占。
// 以前是 `docker system df` 四段相加（2026-09-26 实拍：页头 41.2 GB 就是四段之和），可那是引擎
// 自己报的逻辑大小：本机实测（2026-09-27）OrbStack 四段相加 38.4 GB，同一块磁盘实占只有 22.8 GB。
// 两本账同桌相加就是把同一段字节数两遍，所以段和镜像明细一并降级成批注。
check(DockerKind.runtime.countsInTotal,
      "页头那个数只由「一行一个运行时」的磁盘实占构成")
check([DockerKind.dfImages, .dfContainers, .dfVolumes, .dfCache, .other,
       .image, .danglingImage].allSatisfy { !$0.countsInTotal },
      "引擎报的账和镜像明细都不进展式：它们与磁盘实占那行量的是同一块盘")

// 一行一个运行时，包名得由运行时自己报：OrbStack 的数据目录叫
// `~/Library/Group Containers/HUAQ24HBR6.dev.orbstack`，顺着路径找包名找到的是 team 前缀，
// 那样行首永远挂不上它真正的图标（真包名是 dev.kdrag0n.MacVirt，2026-09-27 实测 Info.plist）。
check(DockerRuntime.orbstack.bundleID == "dev.kdrag0n.MacVirt"
        && DockerRuntime.dockerDesktop.bundleID == "com.docker.docker"
        && DockerRuntime.podman.bundleID == nil && DockerRuntime.colima.bundleID == nil,
      "四家运行时的归属包名：能查到 App 的两家各自报对，命令行那两家不硬凑")
check(DockerRuntime.allCases.allSatisfy { d in
          guard let p = d.dataDir?.path else { return true }
          return p.hasPrefix(homePath() + "/")
      },
      "哪家装了，它的数据目录就在这台机器的家目录里——不报系统区，也不报别人家")

// Docker 报的 Reclaimable 是一串它自己格式化的字（`13.04GB (54%)`，go-units 的 HumanSize：
// 底数 1000、单位粘在数字上）。直接印出来就和这一页其余各行的两档数字是两种口径，
// 所以先拆成字节 + 占比再交给界面。
check(parseDockerReclaimable("13.04GB (54%)") == (Int64(13.04 * 1_000_000_000), "54%"),
      "带占比的那种写法：字节段按 Docker 自己的十进制底数换算，占比原样带过来")
check(parseDockerSize("23.91GB") == Int64(23.91 * 1_000_000_000),
      "Docker 的 23.91GB 不能显示成 25.7 GB——按 1024 读就飘 7.4%")
check(parseDockerSize("44KiB") == 44 * 1024 && parseDockerSize("577.5kB") == 577_500,
      "带 i 的才是 1024，不带 i 的是 1000，两种都认得对")
check(parseDockerReclaimable("5.651GB").share == nil,
      "Build Cache 只写体积不写占比，不能凭空编一个 0% 出来")
check(parseDockerReclaimable("0B (0%)").bytes == 0,
      "一格 0 就是 0，界面据此决定这句话要不要说")

let arcs = [home + "/Library", home + "/Movies", reclaimRestKey]
check(reclaimBucket(of: brew, in: arcs) == home + "/Library", "归到最长的那个祖先前缀")
check(reclaimBucket(of: home + "/Library", in: arcs) == home + "/Library", "自己就是一条弧时归自己")
check(reclaimBucket(of: home + "/Documents/x", in: arcs) == nil,
      "不属于任何一条弧的必须回 nil，由调用方落到「其余」——不许硬塞进某条弧把它撑大")
check(reclaimBucket(of: home + "/Library/Caches", in: [home + "/Library/CachesX",
                                                       home + "/Library"]) == home + "/Library",
      "两条弧都能包住时认那条真的包住的（前缀像不算包住）")

// 4m. 同一屏那几行「可回收」必须加得起来。圆心写 22.4、三行相加却是 22.5，
//     用户的第一反应就是「这软件连自己的数都对不上」——2026-09-25 实拍到的就是这个。
//     钉的是最大余数法：先各自向下取到 0.1，缺的那几格发给最接近进位的那几行。
func tenths(_ s: String) -> Int { Int((Double(s.split(separator: " ").first ?? "") ?? -1) * 10) }
let drift: [Int64] = [11_960_000_000, 6_300_000_000, 4_180_000_000]
check(drift.map(human) == ["12.0 GB", "6.3 GB", "4.2 GB"],
      "各自四舍五入确实会飘：这三行单独印就是 12.0 + 6.3 + 4.2")
let fixed = addableHuman(drift, total: drift.reduce(0, +))
check(fixed.map(tenths).reduce(0, +) == tenths(human(drift.reduce(0, +))),
      "收成同一列之后三行相加正好等于圆心那个总数（\(fixed) 加起来 = \(human(22_440_000_000))）")
check(fixed.allSatisfy { $0.hasSuffix(" GB") },
      "整列还在同一个单位上，没为了凑数把某一行换成 MB")
var driftOK = true
for i in fixed.indices {
    let shown = (Double(fixed[i].dropLast(3)) ?? -1) * Double(GB)
    if abs(shown - Double(drift[i])) > 100_000_000 { driftOK = false }
}
check(driftOK, "补的那几格每行离真值都不超过 0.1 个单位：加得起来不是靠把某一行改离谱")
check(addableHuman([12_000_000_000, 6_300_000_000], total: 30_000_000_000)
        == ["12.0 GB", "6.3 GB"],
      "各行之和对不上总数时整体退回逐行 human——宁可各说各的，也不许凑出一列加得起来的假账")
check(addableHuman([900_000_000, 800_000_000, 300_000_000], total: 2_000_000_000)
        == ["900.0 MB", "800.0 MB", "300.0 MB"],
      "有一行落在别的单位（总数是 GB、这行是 MB）就不跨单位凑：那一列本来就不能相加")
check(addableHuman([22_440_000_000], total: 22_440_000_000) == ["22.4 GB"],
      "只有一行时它就得等于总数本身")

// 4n. 环形旁边那一列右边明写着「各段之和 494.4 GB」——那是一句算术承诺，
//     各行印出来的数必须真加得出它。可这一列里混着一行「系统可清除 501.6 MB」，
//     上面那条不跨单位凑的规矩于是让整列退回逐行四舍五入。2026-09-25 真机实拍：
//     那七行印出来加成 494.5，右边写着 494.4。
func asBytes(_ s: String) -> Int64 {
    let p = s.split(separator: " ")
    let mult = ["B": 1.0, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12, "PB": 1e15]
    return Int64(((Double(p.first ?? "") ?? 0) * (mult[String(p.last ?? "")] ?? 0)).rounded())
}
let ringCol: [Int64] = [78_240_000_000, 76_060_000_000, 60_270_000_000, 222_050_000_000,
                        43_530_000_000, 501_600_000, 13_790_000_000]
let ringTotal = ringCol.reduce(Int64(0), +)
check(addableHuman(ringCol, total: ringTotal) == ringCol.map(human),
      "有一行落在 MB 时 addableHuman 依旧不跨单位凑（上面那条规矩原样留着）")
check(ringCol.map(human).map(asBytes).reduce(Int64(0), +) != asBytes(human(ringTotal)),
      "逐行 human 确实加不出总数：这就是实拍到的那 0.1 漂移，不是我们凭空担心的")
let colFixed = addableHumanColumn(ringCol, total: ringTotal)
check(colFixed.allSatisfy { $0.hasSuffix(" GB") },
      "整列统一到总数的单位，那一行 501.6 MB 印成 0.5 GB（\(colFixed)）")
check(colFixed.map(asBytes).reduce(Int64(0), +) == asBytes(human(ringTotal)),
      "印出来的这几行相加正好等于「各段之和」那句（\(colFixed) 加起来 = \(human(ringTotal))）")
check(zip(colFixed, ringCol).allSatisfy { abs(Double(asBytes($0.0) - $0.1)) <= 100_000_000 },
      "统一单位没把任何一行改离谱：每行离真值都不超过 0.1 个单位")
check(addableHumanColumn([494_300_000_000, 20_000_000], total: 494_320_000_000)
        == ["494.3 GB", "< 0.1 GB"],
      "被分摊到 0 格的那一行印「< 0.1」而不是 0.0：它确实占着盘，印 0.0 等于这一行消失了")
check(asBytes("494.3 GB") + 0 == asBytes(human(494_320_000_000)),
      "改成印 < 0.1 之后这一列仍然加得起来：那一行本来就贡献 0 格")
check(addableHumanColumn([494_300_000_000, 40_000_000, 30_000_000],
                         total: 494_370_000_000)
        == ["494.3 GB", "0.1 GB", "< 0.1 GB"],
      "两行都小到不足一个刻度时不退成两个 0.0：余数大的那行拿到那一格（0.1），另一行印 < 0.1，"
      + "整列照样加得起来（\(addableHumanColumn([494_300_000_000, 40_000_000, 30_000_000], total: 494_370_000_000))）")
check(addableHumanColumn([12_000_000_000], total: 13_000_000_000) == ["12.0 GB"],
      "各行之和对不上总数时同样退回：不许为了凑上「各段之和」去补一个不存在的数")

// 废纸篓那一屏：操作记录相加等于「本次移入」，可那一页的展示级数字是**整个废纸篓**，
// 单位由它定。不指定这把尺，就会出现「1.3 GB」旁边挂着一列「900.0 MB」——
// 同一屏两把尺，规矩 2 与规矩 7 互相打架。
let trashRec: [Int64] = [780_000_000, 460_000_000]
let trashed = trashRec.reduce(Int64(0), +)
check(addableHumanColumn(trashRec, total: trashed, inRulerOf: 1_300_000_000)
        == ["0.8 GB", "0.4 GB"],
      "列的单位跟着屏上那个大数，不跟着自己那段（\(addableHumanColumn(trashRec, total: trashed, inRulerOf: 1_300_000_000))）")
check(addableHumanColumn(trashRec, total: trashed, inRulerOf: 1_300_000_000).map(asBytes)
        .reduce(Int64(0), +) == asBytes(human(trashed)),
      "换了尺照样加得起来：0.8 + 0.4 = 1.2，正是「本次移入」那个数")
check(addableHumanColumn([645_900, 87_900_000], total: 88_545_900, inRulerOf: 41_300_000_000)
        == ["< 0.1 GB", "0.1 GB"],
      "升到高一级单位后够不着一个刻度的行照样印 < 0.1，不退成 0.0")

// 4p. 「这一组不是同一笔账」的那几列（明细已算在段里、两块卡互相包含）不能分摊，
//     但并排印必须同一把尺：25.7 GB 挨着 501.6 MB 就没法比大小（设计稿规矩 2、7）。
check(unifiedHuman([25_700_000_000, 501_600_000]) == ["25.7 GB", "0.5 GB"],
      "整列统一到最大那档的单位，不做分摊：\(unifiedHuman([25_700_000_000, 501_600_000]))")
check(unifiedHuman([1_300_000_000, 0]) == ["1.3 GB", "0.0 GB"],
      "正好为 0 的照印 0.0——那是真没有，跟「有地方但不足一个刻度」是两件事")
check(unifiedHuman([645_900, 87_900_000, 1_300_000_000]) == ["< 0.1 GB", "0.1 GB", "1.3 GB"],
      "会被四舍五入压成 0.0 的印 < 0.1：容器 645.9 KB 那一行不是没量到")
check(unifiedHuman([900_000_000, 800_000_000]) == ["900.0 MB", "800.0 MB"],
      "整列都在 MB 时硬升到 GB 就没法比：单位跟这一组里最大那档走")
// 底部清理条那个「已选」跟着上面那一列同一把尺：整列是 GB、底下忽然冒出 400.0 MB，
// 读的人得先心算一次才知道自己选的是这页的大头还是零头。
check(human(400_000_000, inRulerOf: 23_000_000_000) == "0.4 GB",
      "单位由那一列的总数定，不由这个数自己定")
check(human(400_000_000, inRulerOf: 900_000_000) == "400.0 MB",
      "整列本来就在 MB 上时跟着 MB，不硬升到 GB")
check(human(0, inRulerOf: 23_000_000_000) == "0.0 GB",
      "一个都没勾时印 0.0 GB 而不是「0 B」：跟上面那一列同一把尺")
check(human(4_900_000, inRulerOf: 23_000_000_000) == "< 0.1 GB",
      "选了不到半个刻度的那些行不许印成 0.0——那是「什么都没选」")
check(human(-5, inRulerOf: 23_000_000_000) == "0.0 GB",
      "负数按 0 处理，不印出「-0.0 GB」这种屏幕上不存在的东西")

// 4o. 圆心那一格是「三个数当场加得起来」的现场：可用 ＋ 可回收 ＝ 全部清空后可用。
//     拿字节相加再四舍五入做不到——2026-09-25 实拍那屏印的是 14.2 / 18.6 / 32.7：
//     真值各自偏低（14.1x ＋ 18.5x = 32.7x），字节加法一步没错，
//     错在屏幕上那三串字加不起来。
check(human(14_160_000_000) == "14.2 GB" && human(18_660_000_000) == "18.7 GB",
      "屏上那两行各自印成 14.2 和 18.7")
check(human(14_160_000_000 + 18_660_000_000) == "32.8 GB",
      "字节相加再四舍五入印 32.8，跟上面两行加出来的 32.9 差 0.1——正是实拍那个形状")
check(sumShown(["14.2 GB", "18.7 GB"]) == "32.9 GB",
      "拿印出来的那两串字相加：圆心那三行当场加得起来")
check(sumShown(["14.1 GB", "18.6 GB", "0 B"]) == "32.7 GB",
      "真机 2026-09-25 实拍那一屏：可用 14.1 ＋ 可回收 18.6 ＝ 全部清空后可用 32.7")
check(sumShown(["14.2 GB", "18.7 GB", "0 B"]) == "32.9 GB",
      "废纸篓是空的时候把「0 B」加进来不改变和")
check(sumShown(["13.6 GB", "545.5 MB"]) == "14.1 GB",
      "跨单位也认：先按印出来的字换算，再相加")
check(diffShown("494.4 GB", "14.2 GB") == "480.2 GB",
      "「已用」＝印出来的整块盘 − 印出来的可用，跟圆心那一格同一套算法")
check(diffShown("14.2 GB", "494.4 GB") == nil, "减成负数不认，交回调用方按字节算")
check(sumShown(["14.2 GB", "全部清空后"]) == nil,
      "认不出的串不猜：返回 nil，由调用方退回 human(字节)")

// 5. 移废纸篓 + 撤销（/tmp 文件，来回一遍再清掉）
let src = fm.temporaryDirectory.appendingPathComponent("trashme-\(UUID().uuidString).txt")
try! "hello".write(to: src, atomically: true, encoding: .utf8)
var out: NSURL?
try! fm.trashItem(at: src, resultingItemURL: &out)
check(!fm.fileExists(atPath: src.path), "移入废纸篓后原位置消失")
let rec = TrashRecord(original: src, inTrash: out! as URL, size: 5, displayName: src.lastPathComponent)
try! untrash(rec)
check(fm.fileExists(atPath: src.path), "撤销后文件回来")
try? fm.removeItem(at: src)

// 6. 占盘统计：2MB 文件 + 1 个符号链接（链接不重复计）+ 一个进不去的目录要交代
let sbase = fm.temporaryDirectory.appendingPathComponent("sizetest-\(UUID().uuidString)")
try! fm.createDirectory(at: sbase, withIntermediateDirectories: true)
let big = sbase.appendingPathComponent("big.bin")
try! Data(count: 2 * 1024 * 1024).write(to: big)
try! fm.createSymbolicLink(at: sbase.appendingPathComponent("link.bin"), withDestinationURL: big)
let locked = sbase.appendingPathComponent("locked")
try! fm.createDirectory(at: locked, withIntermediateDirectories: true)
chmod(locked.path, mode_t(0))
// 任务必须 detached：顶层代码带 await 时整体跑在 async main（主 actor）上，
// 普通 `Task {}` 会继承主 actor，而下面 `sem.wait()` 正堵着主线程——它永远起不来。
let sem = DispatchSemaphore(value: 0)
Task.detached {
    let r = await dirSizeReport(sbase)
    check(r.bytes >= 2 * 1024 * 1024 && r.bytes < 3 * 1024 * 1024,
          "占盘约 2MB（得 \(r.bytes)，链接未重复计）")
    check(r.needAdmin.contains(locked.path),
          "读不动的目录按 EACCES 记成「只有管理员能读」，不是悄悄算成 0")
    check(r.needFullDiskAccess.isEmpty, "没缺 FDA 时不该报缺权限")
    chmod(locked.path, mode_t(0o755))
    try? fm.removeItem(at: sbase)
    sem.signal()
}
sem.wait()

// 7. 通用遍历 + 重复检测：三个相同文件（其中两个同秒）+ 一个不同文件
let dbase = fm.temporaryDirectory.appendingPathComponent("duptest-\(UUID().uuidString)")
try! fm.createDirectory(at: dbase, withIntermediateDirectories: true)
try! Data("same-content".utf8).write(to: dbase.appendingPathComponent("a.txt"))
try! Data("same-content".utf8).write(to: dbase.appendingPathComponent("b.txt"))
try! Data("same-content".utf8).write(to: dbase.appendingPathComponent("e.txt"))
try! Data("different!!".utf8).write(to: dbase.appendingPathComponent("c.txt"))
try! fm.createDirectory(at: dbase.appendingPathComponent("sub"), withIntermediateDirectories: true)
try! Data("nested-file!".utf8).write(to: dbase.appendingPathComponent("sub/d.txt"))
// 给 a/b/e 钉上明确的先后：留哪一份就是由日期定的，全同秒的话这条测不出东西。
// b 和 e 故意同秒——同秒里留谁必须由路径定死，不能看字典遍历的心情。
let olderMtime = Date(timeIntervalSince1970: 1_600_000_000)
let newerMtime = Date(timeIntervalSince1970: 1_700_000_000)
try! fm.setAttributes([.modificationDate: olderMtime],
                      ofItemAtPath: dbase.appendingPathComponent("a.txt").path)
try! fm.setAttributes([.modificationDate: newerMtime],
                      ofItemAtPath: dbase.appendingPathComponent("b.txt").path)
try! fm.setAttributes([.modificationDate: newerMtime],
                      ofItemAtPath: dbase.appendingPathComponent("e.txt").path)
let sem2 = DispatchSemaphore(value: 0)
Task.detached {
    let r = await walkFiles(dirs: [dbase])
    check(r.rows.count == 5 && r.matched == 5, "遍历到 5 个文件")
    let gs = findDupGroups(r.rows).groups
    check(gs.count == 1 && gs[0].files.count == 3, "检出 1 组重复（a/b/e），c、d 不在其中")
    // files[0] 就是界面上那颗「保留」。备份/导出目录按日期递增，留最旧等于删最新备份
    check(gs[0].files.first?.lastPathComponent == "b.txt",
          "重复组保留日期最新那份（实留 \(gs[0].files.first?.lastPathComponent ?? "无")）")
    check(gs[0].files.dropFirst().map(\.lastPathComponent) == ["e.txt", "a.txt"],
          "同秒的两份按路径定死先后（实排 \(gs[0].files.dropFirst().map(\.lastPathComponent))）")
    check(shortDate(fileDate(gs[0].files[0])) == shortDate(newerMtime),
          "行上标的日期就是排序依据（\(shortDate(fileDate(gs[0].files[0])))）")
    let capped = await walkFiles(dirs: [dbase], top: 2)
    check(capped.rows.count == 2 && capped.matched == 5, "top 2 只留两条，命中总数仍是 5")
    // 根套根（演示树里整盘根全落在假家目录底下）：同一份文件只能算一次
    let nested = await walkFiles(dirs: [dbase, dbase.appendingPathComponent("sub")])
    check(nested.rows.count == 5, "嵌套根不重复计数（实得 \(nested.rows.count) 条）")
    check(Set(nested.rows.map { $0.url.path }).count == nested.rows.count, "嵌套根交出来的路径不重复")
    try? fm.removeItem(at: dbase)
    sem2.signal()
}
sem2.wait()

// 7b. 受管环境（venv / site-packages / node_modules / DerivedData）里的副本不参与比对：
//     那些是某个环境自己装的零件，删一份那个环境就缺一块，要回收得卸掉整个环境。
let ebase = fm.temporaryDirectory.appendingPathComponent("envtest-\(UUID().uuidString)")
func mk(_ rel: String, _ text: String) -> URL {
    let u = ebase.appendingPathComponent(rel)
    try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: u)
    return u
}
let payload = "同一份 wheel 里的二进制"
mk("Documents/setup.bin", payload)
mk("proj/venv/lib/python3.12/site-packages/pkg/setup.bin", payload)
mk("web/node_modules/esbuild/bin/setup.bin", payload)
mk("Library/Developer/Xcode/DerivedData/App-abc/Build/setup.bin", payload)
let semEnv = DispatchSemaphore(value: 0)
Task.detached {
    // 先只放一份自由副本：凑不成一组，就不该报「可回收」
    var rows = (await walkFiles(dirs: [ebase])).rows
    let only = findDupGroups(rows)
    check(rows.count == 4, "四份内容相同的东西都遍历到了（实得 \(rows.count) 条）")
    check(only.groups.isEmpty,
          "只剩一份自由副本，凑不成一组，就不报「可回收」（实得 \(only.groups.count) 组）")
    check(only.excluded.count == 1 && only.excluded[0].files.count == 3,
          "三份环境副本归进名单同一组（实得 \(only.excluded.count) 组 / \(only.excluded.first?.files.count ?? 0) 份）")
    check(Set(only.excluded.first?.envs ?? []) ==
          Set([ebase.appendingPathComponent("proj/venv").path,
               ebase.appendingPathComponent("web/node_modules").path,
               ebase.appendingPathComponent("Library/Developer/Xcode/DerivedData/App-abc").path]),
          "名单报得出这三份各自住在哪个环境里")
    // 再加一份自由副本：自由的那两份照旧成组，环境那三份只在名单里出现
    mk("Downloads/setup.bin", payload)
    rows = (await walkFiles(dirs: [ebase])).rows
    let mixed = findDupGroups(rows)
    check(mixed.groups.count == 1 && mixed.groups[0].files.count == 2,
          "摘掉环境副本后，两份自由副本仍算一组（实得 \(mixed.groups.first?.files.count ?? 0) 份）")
    check(mixed.groups.first?.files.allSatisfy { managedEnv(of: $0) == nil } == true,
          "主列表里不会出现任何住在环境里的路径")
    check(mixed.excluded.first?.files.count == 3, "被摘出去的三份照旧列进名单")
    try? fm.removeItem(at: ebase)
    semEnv.signal()
}
semEnv.wait()

// 7c. managedEnv 认的是哪一层：环境根 = 标记那颗本身，site-packages 要往上退到 lib 的上一层
func envOf(_ p: String) -> String? { managedEnv(of: URL(fileURLWithPath: p)) }
check(envOf("/Users/x/Documents/a.bin") == nil, "普通文档不是环境里的零件")
check(envOf("/Users/x/a/node_modules/esbuild/bin/b") == "/Users/x/a/node_modules", "node_modules 归到那一层")
check(envOf("/Users/x/p/venv/lib/python3.12/site-packages/pkg/b") == "/Users/x/p/venv", "venv 里的包归到 venv")
check(envOf("/Users/x/.browser-use-env/lib/python3.12/site-packages/b") == "/Users/x/.browser-use-env", "点开头的手搓环境同样认")
check(envOf("/Users/x/opt/miniconda3/envs/dl/lib/python3.11/site-packages/b") == "/Users/x/opt/miniconda3/envs/dl", "conda 环境归到自己那个")
check(envOf("/Users/x/Library/Python/3.9/lib/python/site-packages/playwright/driver/node") == "/Users/x/Library/Python/3.9", "系统 python 的用户站点目录归到版本号那层")
check(envOf("/Users/x/.local/pipx/venvs/playwright/lib/python3.14/site-packages/b") == "/Users/x/.local/pipx/venvs/playwright", "pipx 环境归到工具名那一层")
check(envOf("/Users/x/Library/Developer/Xcode/DerivedData/App-abc/Build/b") == "/Users/x/Library/Developer/Xcode/DerivedData/App-abc", "DerivedData 归到具体那一个 App")
check(envOf("/Users/x/node_modules") == nil, "环境名字本身不能算一份副本")
check(envOf("/relative/venv/lib/python3.12/site-packages/b") == "/relative/venv", "相对路径也照规则走")

// 7d. 全量哈希读到一半出错或取消，已经读到的前缀不能当成整份文件的指纹。
do {
    struct TestReadError: Error {}
    var reads = 0
    let result = duplicateDigest {
        reads += 1
        if reads == 1 { return Data([1, 2, 3]) }
        throw TestReadError()
    }
    check(reads == 2 && result == nil, "第二块读取失败后丢弃前缀哈希（实读 \(reads) 次）")
}
await Task.detached {
    var reads = 0
    let result = duplicateDigest {
        reads += 1
        guard reads == 1 else { return nil }
        withUnsafeCurrentTask { $0?.cancel() }
        return Data([1, 2, 3])
    }
    check(reads == 1 && result == nil, "读到第一块后取消，不再读取也不交出哈希（实读 \(reads) 次）")
}.value

// 7e. 几个 20 MiB 的候选首尾相同：中间不同的要剔除，读过的块也要及时释放。
await Task.detached {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("dupmemory-\(UUID().uuidString)")
    do {
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let matches = (0..<6).map { base.appendingPathComponent("match-\($0).bin") }
        let different = base.appendingPathComponent("different-middle.bin")
        let block = Data(repeating: 0x5a, count: 1 << 20)
        var differentBlock = block
        differentBlock[0] = 0xa5
        for url in [matches[0], different] {
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            for index in 0..<20 {
                try handle.write(contentsOf: url == different && index == 10 ? differentBlock : block)
            }
        }
        // 用硬链接让扫描读取六份候选，临时目录只需存两份文件的数据。
        for url in matches.dropFirst() { try fm.linkItem(at: matches[0], to: url) }
        let rows = (await walkFiles(dirs: [base])).rows

        func physicalFootprint() -> UInt64? {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return status == KERN_SUCCESS ? info.phys_footprint : nil
        }

        // 两条的门槛都定在 160 MiB。代码释放了，系统未必马上把页收走：分配器会把刚释放的大块
        // 留在缓存里，所以「读完一块放一块」在 Intel 切片上也会显示成 8 MB 一级的台阶，
        // 实测最多攒到 80 MiB 左右才停，64 MiB 的门槛在那一刀上偶发越线。
        // 门槛要高过这笔缓存，又要低于不释放时的量：下面那条不逐块释放时实测涨 257 MiB。

        // 只在文件之间排空池也会通过下面的整组检查。反复读同一块模拟一份
        // 256 MiB 的文件，在摘要还没完成时取样，确保单个大文件也不会越读越涨。
        let reader = try FileHandle(forReadingFrom: matches[0])
        defer { try? reader.close() }
        autoreleasepool {
            let start = physicalFootprint()
            var peak: UInt64 = 0
            var chunks = 0
            let hash = duplicateDigest {
                guard let current = physicalFootprint() else { throw CocoaError(.fileReadUnknown) }
                peak = max(peak, current)
                guard chunks < 32 else { return nil }
                try reader.seek(toOffset: 0)
                chunks += 1
                return try reader.read(upToCount: 8 << 20)
            }
            let growth = start.map { peak > $0 ? peak - $0 : 0 } ?? 0
            check(hash != nil && chunks == 32 && start != nil && growth < (160 << 20),
                  "逐块读取 256 MiB 时物理内存增量低于 160 MiB（实增 \(growth) 字节）")
        }

        // 池排空前取样，才能看到一直攒到扫描结束的自动释放对象。
        autoreleasepool {
            let before = physicalFootprint()
            let result = findDupGroups(rows)
            let after = physicalFootprint()
            let names = result.groups.first?.files.map(\.lastPathComponent).sorted()
            check(result.groups.count == 1 && names == matches.map(\.lastPathComponent),
                  "完整哈希只把六份完全相同的文件分到一组，剔除仅中间不同的文件")
            guard let before, let after else {
                check(false, "读取重复扫描前后的进程物理内存失败")
                return
            }
            let growth = after > before ? after - before : 0
            check(growth < 160 << 20, "扫描 140 MiB 候选后物理内存增量低于 160 MiB（实增 \(growth) 字节）")
        }
    } catch {
        check(false, "准备重复扫描内存测试的文件失败（\(error)）")
    }
}.value

// 8. 总览行内摊开下一级：走的是 `dirLevel` 的「只要目录」那一档（`includeFiles: false`），
//    与文件夹详情页同一份实现。两页必须列同一批目录——只要差一处，同一台机器上点开
//    同一层就会看见两份不一样的名单。子层之和也不能超过父行，而且同一份字节
//    不能因为一个符号链接就被数第二遍。
let cbase = fm.temporaryDirectory.appendingPathComponent("kidtest-\(UUID().uuidString)")
for (n, mb) in [("small", 1), ("mid", 2), ("big", 3)] {
    let d = cbase.appendingPathComponent(n)
    try! fm.createDirectory(at: d, withIntermediateDirectories: true)
    try! Data(count: mb * 1024 * 1024).write(to: d.appendingPathComponent("f.bin"))
}
// 一个比所有子目录都大的文件：只列目录那一档必须把它挡在外面。
try! Data(count: 5 * 1024 * 1024).write(to: cbase.appendingPathComponent("big.bin"))
try! fm.createSymbolicLink(atPath: cbase.appendingPathComponent("linkdir").path,
                           withDestinationPath: cbase.appendingPathComponent("big").path)
let sem3 = DispatchSemaphore(value: 0)
Task.detached {
    let kids = await dirLevel(cbase, includeFiles: false, fileLimit: 0).entries
    check(kids.map(\.name) == ["big", "mid", "small"],
          "下一级按占盘从大到小排（得 \(kids.map(\.name))）")
    check(kids.allSatisfy(\.isDir),
          "总览那一档只摊目录：那个 5 MB 的文件比任何子目录都大，也不占一列")
    check(kids.allSatisfy { $0.size > 0 }, "摊出来的每一格都得有自己的数")
    check(!kids.contains { $0.name == "linkdir" },
          "指向目录的符号链接不摊成第二格")
    let parent = await dirSize(cbase)
    let sum = kids.reduce(Int64(0)) { $0 + $1.size }
    check(sum <= parent, "摊出来的格子加起来不超过父行那一格（\(sum) ≤ \(parent)）")
    check(await dirLevel(cbase.appendingPathComponent("big"),
                         includeFiles: false, fileLimit: 0).entries.isEmpty,
          "一层里没子目录时摊不出东西，不编一行 0 出来")
    try? fm.removeItem(at: cbase)
    sem3.signal()
}
sem3.wait()

// 9. 模拟器逐台摊开：一台 = 一个装着 `device.plist` 的目录，名字与系统都从那一份里取。
//    认 plist 而不是认 UUID 形状：同一层还散着 Caches 之类的目录，按形状认会把不是台子的算进来。
let simbase = fm.temporaryDirectory.appendingPathComponent("simtest-\(UUID().uuidString)")
func makeSim(_ udid: String, _ plist: [String: Any]?, mb: Int) {
    let d = simbase.appendingPathComponent(udid)
    try! fm.createDirectory(at: d.appendingPathComponent("data"), withIntermediateDirectories: true)
    if let p = plist {
        try! (p as NSDictionary).write(to: d.appendingPathComponent("device.plist"))
    }
    if mb > 0 {
        try! Data(count: mb * 1024 * 1024).write(to: d.appendingPathComponent("data/img.bin"))
    }
}
let booted = Date(timeIntervalSince1970: 1_700_000_000)
makeSim("AAAA", ["name": "iPhone 17",
                 "runtime": "com.apple.CoreSimulator.SimRuntime.iOS-26-5",
                 "lastBootedAt": booted], mb: 3)
makeSim("BBBB", ["name": "iPad Pro",
                 "runtime": "com.apple.CoreSimulator.SimRuntime.iOS-27-0"], mb: 1)
makeSim("CCCC", nil, mb: 2)                                   // 没有 plist：不是台子
try! fm.createDirectory(at: simbase.appendingPathComponent("Caches"), withIntermediateDirectories: true)
let sem4 = DispatchSemaphore(value: 0)
Task.detached {
    let sims = await scanSimulators(under: simbase)
    check(sims.map(\.id) == ["AAAA", "BBBB"],
          "一台模拟器 = 一个装着 device.plist 的目录，空目录与 Caches 都不算（得 \(sims.map(\.id))）")
    check(sims.first?.name == "iPhone 17" && sims.first?.os == "iOS 26.5",
          "台子叫什么、跑哪个系统，都取设备自己那份 plist，不是我们猜的（\(sims.first?.name ?? "-") · \(sims.first?.os ?? "-")）")
    check(sims.first?.lastBooted == booted && sims.last?.lastBooted == nil,
          "启动过的那台带着日期，从没启动过的就是 nil，不编一个日期出来")
    check(sims.allSatisfy { $0.size > 0 } && sims.first!.size > sims.last!.size,
          "占盘从大到小排：摊开这一行就是为了先看谁在吃盘")
    try? fm.removeItem(at: sbase)
    sem4.signal()
}
sem4.wait()

// 10. 文件夹下钻（dirLevel）：目录与文件混排、按占盘降序，`total` 覆盖**全部**子项。
//     「列出来的那几行 ＋ 尾巴那句」必须正好等于页头那个合计——这是这一页唯一的账，
//     对不上就等于让人拿两本凑不起来的数做决定。
let lbase = fm.temporaryDirectory.appendingPathComponent("leveltest-\(UUID().uuidString)")
for (n, mb) in [("small", 1), ("mid", 2), ("big", 3)] {
    let d = lbase.appendingPathComponent(n)
    try! fm.createDirectory(at: d, withIntermediateDirectories: true)
    try! Data(count: mb * 1024 * 1024).write(to: d.appendingPathComponent("f.bin"))
}
try! Data(count: 4 * 1024 * 1024).write(to: lbase.appendingPathComponent("top.bin"))
try! Data(count: 4096).write(to: lbase.appendingPathComponent("tiny.bin"))
try! fm.createSymbolicLink(atPath: lbase.appendingPathComponent("linkdir").path,
                           withDestinationPath: lbase.appendingPathComponent("big").path)
let lbaseEmpty = lbase.appendingPathComponent("empty")
try! fm.createDirectory(at: lbaseEmpty, withIntermediateDirectories: true)
// 读不动的目录：自己名下 2 MB，但整棵子树设成 000——`dirSizeReport` 会在它这一层
// 拿到 EACCES，于是它的量出 0。这个 0 跟 `empty` 那个 0 在屏幕上必须分得开。
let lbaseBlocked = lbase.appendingPathComponent("blocked")
try! fm.createDirectory(at: lbaseBlocked, withIntermediateDirectories: true)
try! Data(count: 2 * 1024 * 1024).write(to: lbaseBlocked.appendingPathComponent("f.bin"))
try! fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lbaseBlocked.path)
// 只缺一块的目录：自己读得动、量得出 1 MB，里面却藏着一个 000 的子目录。
// 它跟 `blocked` 在界面上必须长得不一样——一个给破折号，一个给数字。
let lbasePartial = lbase.appendingPathComponent("partial")
let lbasePartialSub = lbasePartial.appendingPathComponent("sub")
try! fm.createDirectory(at: lbasePartialSub, withIntermediateDirectories: true)
try! Data(count: 1 * 1024 * 1024).write(to: lbasePartial.appendingPathComponent("f.bin"))
try! Data(count: 2 * 1024 * 1024).write(to: lbasePartialSub.appendingPathComponent("f.bin"))
try! fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lbasePartialSub.path)
let sem5 = DispatchSemaphore(value: 0)
Task.detached {
    let lv = await dirLevel(lbase)
    check(lv.entries.first?.name == "top.bin",
          "目录和文件混在一张榜上按占盘降序（第一名 \(lv.entries.first?.name ?? "-")）")
    check(lv.entries.contains { $0.name == "top.bin" && !$0.isDir },
          "这一层自己的文件也要列出来——钻进来多半就是为了看它们")
    check(!lv.entries.contains { $0.name == "linkdir" },
          "指向目录的符号链接不占一格（不然共享的字节被数两遍）")
    check(lv.dirCount == 6 && lv.fileCount == 2,
          "一层里 6 个目录 2 个文件（得 \(lv.dirCount) 目录 / \(lv.fileCount) 文件）")
    let listed = lv.entries.reduce(Int64(0)) { $0 + $1.size }
    check(listed + lv.unlistedBytes == lv.total,
          "列出来的几行 ＋ 尾巴那句 ＝ 页头那个合计（\(listed) + \(lv.unlistedBytes) = \(lv.total)）")
    check(["small", "mid", "big"].allSatisfy { n in
        lv.entries.contains { $0.name == n && $0.files > 0 } },
        "有内容的目录带得住它名下有多少文件")
    check(lv.entries.allSatisfy { $0.isDir || $0.files == 1 },
          "文件那一格恒为 1")
    check(lv.entries.contains { $0.name == "empty" && $0.size == 0 && !$0.unreadable },
          "空目录也占一行：量到 0 ≠ 不存在，而且它的 0 是真 0（不标 unreadable）")
    check(lv.entries.contains { $0.name == "blocked" && $0.unreadable },
          "读不动的目录照样进榜并标上 unreadable——把它按 size>0 剔掉，就等于把"
          + "用户最想进去看的那一批从界面上抹掉（~/Library 一级丢 25 个）")
    check(lv.entries.first { $0.name == "blocked" }?.size == 0,
          "读不懂的那棵子树量出 0，界面据此显示破折号而不是 0 B")
    let partial = lv.entries.first { $0.name == "partial" }
    check(partial?.unreadable == true && (partial?.size ?? 0) > 0,
          "只缺一块的目录照样给出量到的数（这里是 1 MB）——把它也画成破折号，"
          + "是从一处错改成另一处错（得 \(partial?.size ?? -1) 字节）")
    let parentTotal = await dirSize(lbase)
    check(lv.total <= parentTotal,
          "这一层量到的合计量不超过父目录整棵树的量（\(lv.total) ≤ \(parentTotal)）")

    let capped = await dirLevel(lbase, fileLimit: 1)
    check(capped.entries.filter { !$0.isDir }.count == 1,
          "上限掐文件：只留 1 行（得 \(capped.entries.filter { !$0.isDir }.count)）")
    check(capped.entries.filter(\.isDir).count == capped.dirCount && capped.dirCount == 6,
          "上限不掐目录：6 个目录一个不少——少一个就是少一条往下走的路（得 \(capped.dirCount)）")
    check(capped.entries.contains { $0.name == "blocked" },
          "读不动的目录也不受上限影响，任何情况下都推不到榜外")
    check(capped.total == lv.total, "掐不动合计：total 覆盖全部子项，不只是列出来那几行")
    check(capped.unlistedCount == 1 && capped.unlistedBytes > 0,
          "没逐行列出的文件并进尾巴那句（\(capped.unlistedCount) 项 / \(capped.unlistedBytes) 字节）")

    let dirsOnly = await dirLevel(lbase, includeFiles: false)
    check(dirsOnly.fileCount == 0 && dirsOnly.entries.allSatisfy(\.isDir),
          "只要目录时，文件一格都不掺进来")

    let onlyFiles = await dirLevel(lbase.appendingPathComponent("small"))
    check(onlyFiles.dirCount == 0 && onlyFiles.fileCount == 1
          && onlyFiles.entries.first?.isDir == false,
          "只有文件的目录：列出来的是文件，目录数归 0")

    let empty = await dirLevel(lbaseEmpty)
    check(empty.entries.isEmpty && empty.total == 0 && empty.unlistedCount == 0,
          "空目录里面不编一行 0 出来")

    let missing = await dirLevel(lbase.appendingPathComponent("no-such-dir-\(UUID().uuidString)"))
    check(missing.entries.isEmpty && missing.total == 0,
          "读不动的目录给一层空的，不崩、也不编数")

    // 收尾：先把自己设的 000 摘掉，再删——留着它，下面 removeItem 会递归进不去。
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lbaseBlocked.path)
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lbasePartialSub.path)
    try? fm.removeItem(at: lbase)
    sem5.signal()
}
sem5.wait()

// 10b. 面包屑：**该路径自己的每一级**，每一格都是一个能点回去的真实祖先。
//      **不含盘顶 `/`**：界面上最左那一格固定是「空间总览」——那是这一页的来处，
//      而整盘的账本来就是空间总览那一页在做，再单列一格 `/` 等于把同一件事说第二遍；
//      更要紧的是它把「上一级」引到一页没什么可干的空账上（那页全是「本工具不碰」）。
//      也不从扫描根起头：`/Library` 本身就是一条扫描根，以根起头那一屏就只剩一格，
//      上面全不见——而人是在「进太深了、想退出去」的时候才看这一条。
check(crumbChain(for: "/") == [], "盘顶自己不占一格——它上面就是「空间总览」")
check(crumbChain(for: "/Library") == ["/Library"],
      "本身就是扫描根的地方，照样只有它自己这一格（得 \(crumbChain(for: "/Library"))）")
check(crumbChain(for: "/Applications/Xcode.app") == ["/Applications", "/Applications/Xcode.app"],
      "两格都在，一路能点回去")
let deep = home + "/Library/Developer/CoreSimulator"
check(crumbChain(for: deep) == [home, home + "/Library",
                                home + "/Library/Developer", deep],
      "家目录那两段并成一格 `~`，中间每一级都不落（得 \(crumbChain(for: deep))）")
check(crumbChain(for: deep).allSatisfy { deep.hasPrefix($0) },
      "每一格都是当前路径的祖先，没有一格是编出来的")
check(crumbChain(for: "/Users/别人/Documents") == ["/Users", "/Users/别人", "/Users/别人/Documents"],
      "别人的家目录不折叠：那里没有 `~` 可写")
check(crumbChain(for: home) == [home], "就在家目录本身时，`~` 是最后一格")
check(crumbChain(for: deep).first != "/" && crumbChain(for: "/Library").first != "/",
      "哪一格都不是盘顶 `/`——最左那格由界面固定摆成「空间总览」")

// 10c. 「上一级」的落点：`/Applications`、`/Library` 这类顶层目录再往上是**空间总览**，
//      不是盘顶那一站。两者同一口径，否则面包屑说着「空间总览 › Applications」，
//      按下去却落在一页只有「本工具不碰」、一个字节也清不动的空账上。
check(drillParent(of: "/Applications") == nil, "顶层的上一级是空间总览，不经过盘顶")
check(drillParent(of: "/") == nil, "盘顶自己没有上一级")
check(drillParent(of: "") == nil, "还没进任何目录时没有落点")
check(drillParent(of: "单个名字") == nil, "非绝对路径退出来是空的，同样当到顶")
check(drillParent(of: home + "/Library/Caches") == home + "/Library",
      "普通目录退到它的父目录")
check(drillParent(of: home) == (home as NSString).deletingLastPathComponent,
      "家目录自己也还有上一级（`/Users`），只有盘顶那两档才折回总览")
check(drillParent(of: "/Applications/Xcode.app") == "/Applications",
      "顶层下面一层照常退到父目录——折叠只发生在顶层那一跳")

// 11. 知识库判词（`VerdictIndex`）：总览与文件夹详情是从一个**已经量出来的目录**
//     反查「这一处是什么、能不能放心删」，走的是逐段比对，不是「截到第一个通配为止」的
//     前缀——后者会把 `~/Library/Application Support/*[Dd]ing[Tt]alk*/log` 截成
//     `~/Library/Application Support`，那一层住着几十个 App 的真实数据，却会被判成「删了没影响」。
//
//     `warn` 那一档还要再分两刀：「删了要重新下载」和「删了会丢数据」是两件对着干的事，
//     混进同一枚徽章，用户既不敢删该删的，也看不出哪个更该躲着走。
let vix = VerdictIndex(entries: entries)

let vNpm = vix.verdict(for: home + "/.npm")
check(vNpm.tier == .safe && vNpm.exact && vNpm.entry?.name == "npm 缓存目录",
      "精确命中一条 safe 条目（得 \(vNpm.tier.rawValue) / \(vNpm.entry?.name ?? "-")）")
check(vix.verdict(for: home + "/.ollama/models").tier == .redo,
      "标 warn + cost=redo 的条目判成「删了要重新下载」，不是「删了没影响」，也不是「删了会丢数据」")
check(vix.verdict(for: home + "/Library/Developer/CoreSimulator/Devices").tier == .risky,
      "标 warn + cost=data 的条目判成「删了会丢数据」——模拟器里装着已装 App 的数据与登录态")
// 大文件 / 很久没动那两页列出来的是**文件**，比条目深好几层，命中靠的是它上面的那一格。
// 这条钉的就是这个机制：exact 为 false，档位照祖先走。截图里那些
// `…/Devices/<UDID>/data/private/var/MobileAsset/…/UC_SIRL_….dmg` 正是这种路径——
// 修那条「大文件页对它们一个字都不说」的缺陷，靠的就是它。
let vSimFile = vix.verdict(for: home
    + "/Library/Developer/CoreSimulator/Devices/5BF3AD51-2DC2-4716-9526-F1D347F294E0"
    + "/data/private/var/MobileAsset/AssetsV2/com_apple_MobileAsset_UAF_Siri_Understanding/x.dmg")
check(vSimFile.tier == .redo && !vSimFile.exact
        && vSimFile.entry?.name == "模拟器内的系统资产",
      "模拟器里按需下载的资产落到更细的那一条上，判「删了要重新下载」——"
      + "不再被整条 Devices 的 warn=data 盖成「会丢数据」"
      + "（得 \(vSimFile.tier.rawValue) / \(vSimFile.entry?.name ?? "-") / exact=\(vSimFile.exact)）")
check(vix.verdict(for: home
        + "/Library/Developer/CoreSimulator/Devices/5BF3AD51-2DC2-4716-9526-F1D347F294E0"
        + "/data/var/db/uuidtext/dsc/x").tier == .redo,
      "模拟器内的共享缓存同样可重建，也不落进「会丢数据」")
// 同一批 warn 里两档必须真的分得开：这两条都是 warn，但代价一个天一个地。
check(vix.verdict(for: home + "/.ollama/models").tier
        != vix.verdict(for: home + "/Library/Developer/CoreSimulator/Devices").tier,
      "「重下几十 G」和「丢数据」不许落进同一档")
// 最长命中优先，两条要在同一棵树上对照：~/Library/Caches 自己是 warn，
// 它底下的 pip 是 safe——深的先命中，浅的那条不能把深的拉下水。
check(vix.verdict(for: home + "/Library/Caches").tier == .redo,
      "父目录照它自己那条 warn 判")
let vPip = vix.verdict(for: home + "/Library/Caches/pip")
check(vPip.tier == .safe && vPip.exact,
      "更深的条目先命中：pip 是 safe，不被父目录那条 warn 盖住（得 \(vPip.tier.rawValue)）")
// 落在条目**上面**的那层不算命中。这一条正是第一版实现错掉的地方。
let vAppSup = vix.verdict(for: home + "/Library/Application Support")
check(vAppSup.tier == .unknown && vAppSup.entry == nil,
      "住在它下面的条目不许把这一层判成「删了没影响」——那一层是几十个 App 的真实数据")
check(vAppSup.knownBelow >= 3,
      "但「底下有几处认得」要数得出来，否则「不认识」就是一句死话（得 \(vAppSup.knownBelow)）")
// 通配段：同一层里对得上的命中、对不上的不跟着命中。
check(vix.verdict(for: home + "/Library/Application Support/DingTalkMac/log").tier == .safe,
      "含通配的那一段走 fnmatch，正对得上的命中")
check(vix.verdict(for: home + "/Library/Application Support/DingTalkMac/别的").tier == .unknown,
      "同一层里对不上的子目录不跟着命中")
// Group Container 那一级带团队 ID，每条机器不一样，条目里写的是通配。
check(vix.verdict(for: home + "/Library/Group Containers/HUAQ24HBR6.dev.orbstack").tier == .risky,
      "Group Container 用通配匹团队 ID")
check(vix.verdict(for: "/System/Volumes/Data/System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime").tier == .redo,
      "家目录外的系统资产也认得出")
// 最后一档必须存在：没命中 ≠ 可以删。
check(vix.verdict(for: "/tmp/没这条-\(UUID().uuidString)").tier == .unknown,
      "知识库里没有的路径报「不认识」，不默认成「删了没影响」")
check(vix.verdict(for: "相对路径/不该认").tier == .unknown,
      "相对路径一律不认——认了会把判词挂到想不到的地方去")

// 12. 知识库的 `cost` 字段：`warn` 的每一条都要标，`safe` 的一条都不该有。
//     漏标一件「删了会丢数据」的，界面就会把它说成「删了要重新下载」——那不是文案问题，是让人
//     把不该删的东西删掉。所以这一层由自检从 JSON 里逐条盯，不靠写的人自觉。
let noCost = entries.filter { $0.level == "warn" && $0.cost == nil }.map(\.name)
check(noCost.isEmpty, "每条 warn 都标了 cost（缺：\(noCost.joined(separator: "、"))）")
let strayCost = entries.filter { $0.level != "warn" && $0.cost != nil }.map(\.name)
check(strayCost.isEmpty, "safe 条目不带 cost——那是「不用付代价」，不是「代价是空的」（多：\(strayCost.joined(separator: "、"))）")
let badCost = entries.filter { $0.cost != nil && $0.cost != "redo" && $0.cost != "data" }.map(\.name)
check(badCost.isEmpty, "cost 只认 redo / data（越界：\(badCost.joined(separator: "、"))）")
let tOllama = entries.first { $0.name == "Ollama 模型" }?.tier
let tSim = entries.first { $0.name == "Xcode 模拟器设备" }?.tier
let tNpm = entries.first { $0.name == "npm 缓存目录" }?.tier
check(tOllama == .redo && tSim == .risky && tNpm == .safe,
      "三档映射：warn+redo→删了要重新下载，warn+data→删了会丢数据，safe→删了没影响（得 \(tOllama?.rawValue ?? "-") / \(tSim?.rawValue ?? "-") / \(tNpm?.rawValue ?? "-")）")
let danglingWarn = entries.filter { $0.level == "warn" && $0.cost == nil }
check(danglingWarn.count == 0,
      "没有一条 warn 漏在 cost 之外")
// 兜底方向也要钉住：真漏了一条，它得往「更重」那档掉。
// 说轻了会让人把不该删的删掉；说重了只是白紧张一下——两种错代价不对等。
let rawNoCost = #"{"name":"x","what":"w","whatif":"i","rec":"r","path":"/tmp/x","level":"warn"}"#
if let e = try? JSONDecoder().decode(SafetyEntry.self, from: Data(rawNoCost.utf8)) {
    check(e.tier == .risky, "漏标 cost 的 warn 按「删了会丢数据」算，不许悄悄退回「删了要重新下载」（得 \(e.tier.rawValue)）")
} else {
    check(false, "缺 cost 字段的条目要能解得出来，不能整条解不动")
}

// 12b. 四类代价口径（`CostTier` / `costSums` / `CostLedger`）：总览那枚
//      「按空间 / 按代价」开关背后就是这本账。设计稿原来那四行混着两个分母
//      （零代价、不可逆按整段体积算，需重下按可回收量算，不碰按系统 + 空闲算），
//      加起来 62.4 GB 而盘是 96 GB——四行答的是四个不同的问题，用户没法判断哪一头更大。
//      这里只认一条：每一段字节归给覆盖它的**最轻**那一档，四类相加正好是整盘。
check(VerdictTier.safe.cost == .free && VerdictTier.redo.cost == .redo
        && VerdictTier.risky.cost == .irreversible && VerdictTier.unknown.cost == .off,
      "判词四档各归各的堆；`unknown` 归「不碰」——本工具不动的字节是补集，不是「删了没事」")

let g10 = 10 * GB, g8 = 8 * GB, g2 = 2 * GB, g1 = GB
// 非嵌套的三处 + 一整盘：补集＝空闲 + 系统区 + 知识库不认得的字节。
let flat = costSums(of: [
    CostItem(path: "/Users/a/Library/Caches/x", bytes: 3 * GB, tier: .safe),
    CostItem(path: "/Users/a/.ollama/models", bytes: g2, tier: .redo),
    CostItem(path: "/Users/a/Library/Developer/CoreSimulator/Devices", bytes: g1, tier: .risky),
])
check(flat.free == 3 * GB && flat.redo == g2 && flat.irreversible == g1
        && flat.actionable == 6 * GB,
      "三处各进各的堆，前三类合计就是它们之和（得 \(human(flat.actionable))）")
let flatLedger = CostLedger(sums: flat, total: 96 * GB)
check(flatLedger.off == 90 * GB && flatLedger.accounted == flatLedger.total
        && flatLedger.balanced,
      "四类相加正好是整盘：3 + 2 + 1 + 90 = 96（得 \(human(flatLedger.accounted)) / \(human(flatLedger.total))）")

// 嵌套两条方向都要钉住。父 redo 10 G、底下压着一块 safe 2 G：池子只会搬那块 2 G，
// 所以它按零代价记账、父项剩下的 8 G 才按需重下——清单和圆环不能一个说 10、一个说 2。
let nestUp = costSums(of: [
    CostItem(path: "/Users/a/Library/Caches", bytes: g10, tier: .redo),
    CostItem(path: "/Users/a/Library/Caches/pip", bytes: g2, tier: .safe),
])
check(nestUp.free == g2 && nestUp.redo == g8 && nestUp.actionable == g10,
      "父 redo / 子 safe：子那块零代价、父剩下的重下，合计不重不漏（得 \(human(nestUp.free)) + \(human(nestUp.redo))）")
// 反过来：父 safe 盖着子 redo——那块字节顺着父项就能零代价拿走，
// 不许因为它自己被标了重下就记成贵的。
let nestDown = costSums(of: [
    CostItem(path: "/Users/a/Library/Developer/Xcode/DerivedData", bytes: g10, tier: .safe),
    CostItem(path: "/Users/a/Library/Developer/Xcode/DerivedData/Proj", bytes: g2, tier: .redo),
])
check(nestDown.free == g10 && nestDown.redo == 0,
      "父 safe / 子 redo：整块都按零代价算（得 \(human(nestDown.free)) + \(human(nestDown.redo))）")
// 同档嵌套只算一次并集：10 G 里含 2 G，不是 12 G，也不是 8 G。
let nestSame = costSums(of: [
    CostItem(path: "/Users/a/Library/Caches", bytes: g10, tier: .redo),
    CostItem(path: "/Users/a/Library/Caches/Homebrew", bytes: g2, tier: .redo),
])
check(nestSame.redo == g10, "父 redo / 子 redo：合计按并集 10 G 记（得 \(human(nestSame.redo))）")
// 三层链：最轻那档盖住整条内层，外层只报自己不重叠的那截。
let chain = costSums(of: [
    CostItem(path: "/Users/a/Library", bytes: g10, tier: .redo),
    CostItem(path: "/Users/a/Library/Caches", bytes: 6 * GB, tier: .safe),
    CostItem(path: "/Users/a/Library/Caches/Devices", bytes: g1, tier: .risky),
])
check(chain.free == 6 * GB && chain.redo == 4 * GB && chain.irreversible == 0,
      "三层链按各层覆盖关系拆开：零代价 6 + 需重下 4（得 \(human(chain.free)) + \(human(chain.redo)) + \(human(chain.irreversible))）")
// 同一路径被两条知识库命中：取更轻的判词（池子也是 safe 先）。
let dupTier = costSums(of: [
    CostItem(path: "/Users/a/Library/Caches", bytes: g10, tier: .redo),
    CostItem(path: "/Users/a/Library/Caches", bytes: g10, tier: .safe),
])
check(dupTier.free == g10 && dupTier.redo == 0, "同一路径重复命中取更轻的判词")
let junk = costSums(of: [
    CostItem(path: "相对路径", bytes: 5 * GB, tier: .safe),
    CostItem(path: "/Users/a/zero", bytes: 0, tier: .safe),
    CostItem(path: "/Users/a/neg", bytes: -3, tier: .safe),
])
check(junk.actionable == 0, "相对路径、零字节、负字节都不进账")

// 归账合计必须等于这些路径的并集：多一个字节就是「能清」虚高，
// 少一个就是一段盘上的字节从四类里凭空消失。
let unionItems = [
    CostItem(path: "/Users/a/Library/Caches", bytes: g10, tier: .redo),
    CostItem(path: "/Users/a/Library/Caches/pip", bytes: g2, tier: .safe),
    CostItem(path: "/Users/a/Library/Caches/Homebrew", bytes: 3 * GB, tier: .redo),
    CostItem(path: "/Users/a/.ollama/models", bytes: 4 * GB, tier: .redo),
]
let unionSum = costSums(of: unionItems)
check(unionSum.actionable
        == contentsUnionSize(unionItems.map { (path: $0.path, bytes: $0.bytes) })
        && unionSum.free == g2,
      "四类合计与路径并集同一个数（得 \(human(unionSum.actionable))，零代价 \(human(unionSum.free))）")

// 认得比整盘还多时不许印负字节：`off` 压到 0，多出来的那截另记。
let overdrawn = CostLedger(sums: CostSums(free: 100 * GB, redo: 0, irreversible: 0),
                           total: 96 * GB)
check(overdrawn.off == 0 && overdrawn.overdrawn == 4 * GB && !overdrawn.balanced,
      "记账超出整盘时「不碰」是 0、超出量单独记（得 \(overdrawn.off) / \(human(overdrawn.overdrawn))）")

// 13. 导航历史：去重那一条是这套「返回」里唯一会算错的地方。
//     「上一级」往回走时父目录本来就在栈里，当成新的一站追加的话，
//     历史会变成「…父、子、父」，按返回又跳回子目录，来回打转出不去。
var nav = NavStack<String>(first: "总览")
check(!nav.canGoBack, "只有一站时不能返回")
check(nav.current == "总览", "栈顶就是此刻这一屏")
check(nav.arrive("大文件"), "落一站算真的动了地方")
check(nav.canGoBack, "两站之后能返回")
check(nav.previous == "总览", "上一站就是出发的那一站")
check(nav.pop() == "总览", "退一步回到出发那一站")
check(!nav.canGoBack, "退到底之后返回失效")
check(nav.pop() == nil, "只剩一站时退不动，也不许把栈退空")

var drill = NavStack<String>(first: "总览")
drill.arrive("/A"); drill.arrive("/A/B"); drill.arrive("/A/B/C")
check(drill.stops == ["总览", "/A", "/A/B", "/A/B/C"],
      "三层都记下来了（得 \(drill.stops)）")
check(drill.arrive("/A/B"), "「上一级」也是一次落站")
check(drill.stops == ["总览", "/A", "/A/B"],
      "回到去过的那一站，把它后面的整段丢掉（得 \(drill.stops)）")
check(drill.pop() == "/A", "再退一步到上一层——不是又跳回 /A/B/C")
check(drill.pop() == "总览", "继续退到最外面")
check(!drill.canGoBack, "退到栈底就停住")

var same = NavStack<String>(first: "总览")
check(!same.arrive("总览"), "落在同一站上不算动地方——视图据此不做多余的重量")
check(same.stops == ["总览"], "同一站不会把自己叠两层")

var root = NavStack<String>(first: "总览")
root.arrive("大文件"); root.arrive("缓存")
root.reset(to: "缓存")
check(root.stops == ["缓存"] && !root.canGoBack,
      "点侧栏是重新挑目的地，返回随即失效（得 \(root.stops)）")

// 14. 扫描清单的格子短名：清单答的是「现在走到哪一处」，两格同名就等于没答。
let hm = homePath()
check(ScanProgress.shortName(hm) == "~", "家目录那一格就是 ~")
check(ScanProgress.shortName("\(hm)/Library/Caches") == "Caches",
      "家目录里的一处只写尾段（面包屑已经说了在哪一层）")
check(ScanProgress.shortName("\(hm)/Library/Application Support") == "Application Support",
      "名字里带空格的原样留着（得 \(ScanProgress.shortName("\(hm)/Library/Application Support"))）")
check(ScanProgress.shortName("/opt") == "opt", "盘顶那几处本来就是一段")
// 这两条是整盘范围里的真根：只写尾段会跟别处混成同一件事
check(ScanProgress.shortName("/usr/local") == "usr/local",
      "深层绝对路径至少留两段，不写成一个光秃秃的 local")
check(ScanProgress.shortName("/System/Volumes/Data/System") == "Data/System",
      "数据卷底下那层 System 不能印成 System——那会跟密封系统卷混成一件事")
check(ScanProgress.shortName("com.example.legacyeditor") == "com.example.legacyeditor",
      "本来就不是路径的那几处（残留按目录名走）原样留着")

// 三处 Applications（用户装 App 的地方有两条，系统那条一条）必须分得开
let appNames = ScanProgress.labels(for: ["/Applications", "/System/Applications",
                                         "\(hm)/Applications"])
check(Set(appNames).count == 3, "三处 Applications 分开（得 \(appNames)）")
check(appNames[0] == "Applications", "盘顶那条仍是最短写法（得 \(appNames[0])）")
check(appNames[1] == "System/Applications", "系统那条补上一段（得 \(appNames[1])）")
check(appNames[2] == "~/Applications", "家目录那条把 ~ 摆回来（得 \(appNames[2])）")
// 不重名时不许无谓加长
let oneNames = ScanProgress.labels(for: ["/Applications", "/opt", "\(hm)/Library/Caches"])
check(oneNames == ["Applications", "opt", "Caches"],
      "没有重名就不加长（得 \(oneNames)）")
// 加长也不够分时继续往下加：两个都叫 Caches 的目录
let twoCaches = ScanProgress.labels(for: ["\(hm)/Library/Caches", "\(hm)/Caches"])
check(twoCaches == ["~/Library/Caches", "~/Caches"],
      "家目录里重名时补成从家目录起的两段（得 \(twoCaches)）")

// 14.5 卸载 App：盘点与认领口径
//      卸载页按「这个 App 的数据」删东西，认错一条就等于删了别人的数据，
//      所以这里钉的全是「认 / 不认」的边界，不是扫描速度。
do {
    let uroot = "/tmp/diskwise-selftest-uninstall-\(getpid())"
    let fm = FileManager.default
    try? fm.removeItem(atPath: uroot)
    func ufile(_ rel: String, _ bytes: Int = 1024) {
        let p = uroot + "/" + rel
        try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent,
                                withIntermediateDirectories: true)
        _ = fm.createFile(atPath: p, contents: Data(repeating: 0x41, count: bytes))
    }
    func uapp(_ rel: String, _ bid: String, store: Bool = false) {
        let p = uroot + "/" + rel
        let plist: [String: Any] = ["CFBundleIdentifier": bid,
                                    "CFBundleName": (rel as NSString).lastPathComponent]
        let data = (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml,
                                                        options: 0)) ?? Data()
        try? fm.createDirectory(atPath: p + "/Contents/MacOS", withIntermediateDirectories: true)
        _ = fm.createFile(atPath: p + "/Contents/Info.plist", contents: data)
        ufile(rel + "/Contents/MacOS/bin", 2048)
        if store { ufile(rel + "/Contents/_MASReceipt/receipt", 32) }
    }
    uapp("Applications/Demo Notes.app", "com.demo.notes", store: true)
    uapp("Applications/PixelForge.app", "com.pixelforge.editor")
    uapp("Applications/Shared One.app", "com.shared.one")
    uapp("Applications2/Shared One.app", "com.shared.one")
    uapp("Elsewhere/Remote.app", "com.remote.elsewhere")
    // 这个 App 的数据：包名、包名前缀、App 名去空格三条路各一份，另加一条「像但不是」
    // （`com.demo.notes2`）钉住前缀的边界；`sharedone` 是两份同名 App 共用的。
    ufile("Library/Application Support/com.demo.notes/data.bin")
    ufile("Library/Application Support/com.demo.notes.helper/x.bin")
    ufile("Library/Application Support/com.demo.notes2/x.bin")
    ufile("Library/Application Support/demonotes/x.bin")
    ufile("Library/Application Support/sharedone/x.bin")
    ufile("Library/Application Support/com.orphan.gone/x.bin")
    ufile("Library/Caches/com.demo.notes/c.bin")
    ufile("Library/Caches/toolcache/x.bin")
    ufile("Library/Preferences/com.demo.notes.plist")
    ufile("Library/LaunchAgents/com.demo.notes.plist")
    ufile("Library/Saved Application State/com.demo.notes.savedState/window.bin")
    ufile("Library/Logs/com.demo.notes/run.log")

    setenv("DISKWISE_HOME_SHIM", uroot, 1)
    let inv = await inventoryApps(at: [uroot + "/Applications", uroot + "/Applications2"])
    check(inv.appCount == 4, "盘点：两个 App 目录里的 4 份 App 都进表（得 \(inv.apps.map(\.name))）")
    let demo = inv.apps.first { $0.name == "Demo Notes" }
    check(demo?.isAppStore == true, "App Store 收据：带 _MASReceipt 才算「能免费装回来」")
    check(demo?.canUninstall == true, "家目录里的 App 搬得走")
    check(inv.strongMatches("com.demo.notes").map(\.name) == ["Demo Notes"], "包名全等算它自己的")
    check(inv.strongMatches("com.demo.notes.helper").count == 1, "包名 + 点 + 后缀算同一个 App")
    check(inv.strongMatches("com.demo.notes2").isEmpty, "前缀必须停在点上：notes2 不是它的")
    check(inv.strongMatches("demonotes").count == 1, "App 名去空格也认（googlechrome 那种）")
    check(inv.strongMatches("demo notes").isEmpty, "带空格的写法不是目录名，不许认")
    check(inv.strongMatches("sharedone").count == 2, "两份同名 App 都认领 sharedone")

    if let demo {
        let plan = await scanUninstall(demo, inventory: inv)
        check((plan.bundleBytes ?? 0) > 0, "本体体积量到了")
        check(plan.items.contains { $0.loc == "Caches" && $0.selected }, "缓存默认勾上（删了会自己重建）")
        check(plan.items.contains { $0.loc == "Preferences" && !$0.selected && ($0.size ?? 0) > 0 },
              "偏好设置默认不勾，但把那几 KB 量出来给用户看")
        check(plan.items.contains { $0.loc == "LaunchAgents" && !$0.selected }, "自启动项默认不勾")
        check(plan.items.contains { $0.name == "com.demo.notes.helper" }, "包名前缀那条数据算进来")
        check(plan.items.count == 8, "一个不多一个不少：8 处（得 \(plan.items.map { "\($0.loc)/\($0.name)" })）")
        check(!plan.items.contains { $0.name == "sharedone" }, "两个 App 都认领的目录不列给任何一个")
        check(plan.sharedPaths.isEmpty, "不是自己那份的共用目录也不进这一份计划")
        check(!plan.items.contains { $0.name == "com.demo.notes2" }, "别的 App 的目录不算进来")
        check(!plan.items.contains { $0.name == "com.orphan.gone" }, "没装的 App 的数据不算这一次卸载")
        check(plan.selectedBytes > 0 && plan.selectedBytes < plan.dataBytes,
              "默认勾选只覆盖安全那批：\(plan.selectedBytes) < \(plan.dataBytes)")
    } else {
        check(false, "盘点里找不到 Demo Notes")
    }
    if let shared = inv.apps.first(where: { $0.name == "Shared One" }) {
        let p = await scanUninstall(shared, inventory: inv)
        check(p.items.isEmpty, "共用目录全部跳过时一个数据行都不列（得 \(p.items.map(\.name))）")
        check(p.sharedPaths.contains { $0.lastPathComponent == "sharedone" },
              "共用目录单独记下来，好向用户解释为什么不删")
    }

    // 符号链接：搬走链接、真 App 还在盘上，数据却删了——那是「卸了一半」，不许入口。
    try? fm.createSymbolicLink(atPath: uroot + "/Applications/Linked.app",
                               withDestinationPath: uroot + "/Applications/PixelForge.app")
    try? fm.createSymbolicLink(atPath: uroot + "/Applications2/Remote Link.app",
                               withDestinationPath: uroot + "/Elsewhere/Remote.app")
    let inv2 = await inventoryApps(at: [uroot + "/Applications", uroot + "/Applications2"])
    check(inv2.apps.filter { $0.name == "PixelForge" }.count == 1, "同一份 App 链两次只算一行")
    check(!inv2.apps.contains { $0.name == "Linked" }, "链到已在册的 App 时只留本体那条")
    check(inv2.apps.first { $0.name == "Remote Link" }?.canUninstall == false,
          "只以链接形式出现的那份不可卸载（搬走的是链接，真 App 还在）")

    // 商店版（沙盒）卸载页只列家目录里的：/Applications 读得到、搬不动，
    // 列出来就是一排按了必失败的按钮。直装版照旧三个目录都列。
    check(isInUninstallScope(URL(fileURLWithPath: uroot + "/Applications/PixelForge.app"), sandboxed: true),
          "沙盒里家目录的 App 在卸载范围里")
    check(!isInUninstallScope(URL(fileURLWithPath: "/Applications/Xcode.app"), sandboxed: true),
          "沙盒里 /Applications 的 App 不进卸载列表")
    check(!isInUninstallScope(URL(fileURLWithPath: "/System/Applications/Music.app"), sandboxed: true),
          "沙盒里 /System/Applications 的 App 也不进")
    check(isInUninstallScope(URL(fileURLWithPath: "/Applications/Xcode.app"), sandboxed: false),
          "直装版照旧列 /Applications")

    // 残留页还是老口径：真孤儿照列，已装 App 的数据不算孤儿，Caches 里不带点的工具目录不当 App 数据。
    let (orphans, _) = await scanOrphans()
    check(orphans.contains { $0.name == "com.orphan.gone" }, "残留页仍然列出真孤儿")
    check(!orphans.contains { $0.name == "com.demo.notes" }, "已装 App 的数据不叫残留")
    check(!orphans.contains { $0.name == "toolcache" }, "Caches 里不带点的工具目录不当成 App 数据")

    // 套件共用的组容器不以任何一个 App 命名（GitHub #14）：`UBF8T346G9.Office` 属于 Word / Excel，
    // 名字里却没有它们任何一个的包名或名字，按名字比对永远对不上，Office 装着也会被报成残留。
    // 组容器名的前十位是开发商的 Team ID，从签名里读出来才认得出一家人。假 App 没有签名，
    // Team ID 那一步换成按名字给的桩；最后一条走默认那条路，读的是真签名。
    uapp("Applications/Microsoft Word.app", "com.microsoft.Word")
    uapp("Applications/Microsoft Excel.app", "com.microsoft.Excel")
    ufile("Library/Group Containers/UBF8T346G9.Office/OfficeFileCache/x.bin")
    ufile("Library/Group Containers/ZZZZZZZZZZ.OtherSuite/x.bin")
    let officeTeam: (URL) -> String? = { $0.lastPathComponent.hasPrefix("Microsoft ") ? "UBF8T346G9" : nil }
    let inv3 = await inventoryApps(at: [uroot + "/Applications"], teamID: officeTeam)
    check(inv3.teamIDs == ["UBF8T346G9"], "签名里的 Team ID 进了盘点（得 \(inv3.teamIDs.sorted())）")
    check(inv3.strongMatches("UBF8T346G9.Office").isEmpty, "按名字那几条强判据确实对不上它")
    let (kept, _) = await scanOrphans(inventory: inv3)
    check(!kept.contains { $0.name == "UBF8T346G9.Office" }, "Office 装着，全家桶共用的组容器不叫残留")
    check(kept.contains { $0.name == "ZZZZZZZZZZ.OtherSuite" }, "别的开发商的组容器照旧算残留")
    // 这一家一个 App 都不剩（Applications2 里没有微软的）：它的组容器回到残留里，不会被永久藏掉
    let noneLeft = await inventoryApps(at: [uroot + "/Applications2"], teamID: officeTeam)
    let (back, _) = await scanOrphans(inventory: noneLeft)
    check(back.contains { $0.name == "UBF8T346G9.Office" }, "这一家的 App 一个都不剩时，它的组容器照旧算残留")
    // 卸载页不跟着放宽：全家桶共用的组容器不是 Word 一个人的，不能跟着卸 Word 一起搬走
    if let word = inv3.apps.first(where: { $0.name == "Microsoft Word" }) {
        let plan = await scanUninstall(word, inventory: inv3)
        check(!plan.items.contains { $0.name == "UBF8T346G9.Office" }, "卸载页不认 Team ID：共用的组容器不进 Word 的卸载清单")
    } else {
        check(false, "盘点里找不到 Microsoft Word")
    }
    // 默认那条路读真签名：假 App 没签名，读不出 Team ID，这时不许按名字硬认
    let (raw, _) = await scanOrphans()
    check(raw.contains { $0.name == "UBF8T346G9.Office" }, "读不出 Team ID 时不硬认，照旧列出")
    unsetenv("DISKWISE_HOME_SHIM")
    try? fm.removeItem(atPath: uroot)
}

// 15. Agent 通道（AgentAPI）：判定管线 / 两步确认 / 执行重校验 / 撤销日志
//     整节跑在假家目录里；移废纸篓走注入的假实现（搬进 /tmp 下的目录），
//     不往真实 ~/.Trash 丢测试垃圾——真废纸篓的往返由 CLI 手测覆盖。
//
//     正文必须包在 detached 任务里：顶层代码一旦出现 await，main.swift 的顶层
//     就变成 MainActor 异步函数，上面第 6/7/8…节沿用多年的 Task+semaphore
//     模式会集体死锁（Task 转为继承 MainActor，而主线程正阻塞在 sem.wait 上）。
//     保持顶层同步、async 正文挪进 detached 任务（落全局执行器），旧节原样不动。
func agentSelfTest() async throws {
    // 用 /tmp 当根而不用 temporaryDirectory()：后者位于系统 T/ 下，
    // 2.4.5 起 T/<子项> 整棵子树都要求 needs_human_approval，会污染这里对常规家目录词条的断言。
    let aroot = URL(fileURLWithPath: "/tmp/dwagent-\(UUID().uuidString)", isDirectory: true)
    let ahome = aroot.appendingPathComponent("home")
    func afile(_ rel: String) -> URL { ahome.appendingPathComponent(rel) }
    // safe（whisper）/ redo（ollama）/ risky（Xcode 归档）各造一处，
    // 外加知识库外的目录与认识位置内部的子路径
    for rel in [".cache/whisper", ".ollama/models", "Library/Developer/Xcode/Archives",
                "my-stuff", ".cache/whisper/inner"] {
        try fm.createDirectory(at: afile(rel), withIntermediateDirectories: true)
        try "payload".write(to: afile(rel).appendingPathComponent("model.bin"),
                            atomically: true, encoding: .utf8)
    }
    try fm.createDirectory(at: afile("Documents"), withIntermediateDirectories: true)
    // 对抗：软链指向 ~/Documents，试图借它搬走别处的东西
    try fm.createSymbolicLink(atPath: afile("lnk").path,
                              withDestinationPath: afile("Documents").path)

    setenv("DISKWISE_HOME_SHIM", ahome.path, 1)
    // 关键：判词索引必须在 setenv 之后建——.shared 在首次访问时已把 ~ 展开
    // 到当时的家目录，假家目录下的路径只有「事后自建」的索引才认得
    let aidx = VerdictIndex(entries: loadSafetyEntries(from: _dbURL))

    // 15.1 判定管线的每条出口
    let xp = await agentExplain(path: "~/.cache/whisper", index: aidx)
    check(xp.agentMayTrash && xp.tier == "safe" && xp.exact && xp.refusal == nil,
          "Agent：safe 条目本体可动（\(xp.refusal?.rawValue ?? "ok")）")
    let inner = await agentExplain(path: "~/.cache/whisper/inner", index: aidx)
    check(!inner.agentMayTrash && inner.refusal == .notAKnownLocation && inner.humanMayTrash,
          "Agent：认识位置的子路径拒 not_a_known_location，--i-am-human 可动")
    let rsky = await agentExplain(path: "~/Library/Developer/Xcode/Archives", index: aidx)
    check(!rsky.agentMayTrash && !rsky.humanMayTrash && rsky.refusal == .mayLoseData,
          "Agent：risky 条目人与 agent 都拒 may_lose_data")
    let unk = await agentExplain(path: "~/my-stuff", index: aidx)
    check(!unk.agentMayTrash && unk.refusal == .unknownToKnowledgeBase && unk.humanMayTrash,
          "Agent：知识库外路径拒 unknown_to_knowledge_base")
    let docs = await agentExplain(path: "~/Documents", index: aidx)
    check(docs.refusal == .protected && !docs.agentMayTrash, "Agent：~/Documents 整体 protected")
    let usr = await agentExplain(path: "/usr/local/x", index: aidx)
    check(usr.refusal == .outsideAllowed,
          "Agent：/usr/local/x 报 outside_allowed（不因不存在报 not_found）")
    let miss = await agentExplain(path: "~/no-such-dir", index: aidx)
    check(miss.refusal == .notFound, "Agent：家目录里不存在的路径 not_found")
    let lnk = await agentExplain(path: "~/lnk", index: aidx)
    check(lnk.refusal == .symlink, "Agent：指向 Documents 的软链拒 symlink")
    let dotdot = await agentExplain(path: "~/.cache/../Documents", index: aidx)
    check(dotdot.refusal == .protected, "Agent：.. 词法折叠后按真实位置判 protected")
    let redo = await agentExplain(path: "~/.ollama/models", index: aidx)
    check(redo.agentMayTrash && redo.tier == "redo",
          "Agent：redo 条目（模型权重）可动但 tier 如实标注")

    // 15.2 scan：与缓存页同一个宇宙，产出的路径天然 exact
    let devScan = await agentScan(category: .dev, minBytes: 0, index: aidx)
    check(devScan.contains { $0.path == afile(".cache/whisper").path && $0.agentMayTrash },
          "Agent scan(dev) 含 whisper 且可动")
    // 断言只限定假家目录内的结果：知识库里有绝对系统路径的条目（模拟器运行时
    // 资产那类），scan 会在真机上如实解析出来并标 outside_allowed——那是产品
    // 行为，不该让断言依赖这台机器上装没装模拟器
    let devFake = devScan.filter { $0.path.hasPrefix(ahome.path) }
    check(devFake.allSatisfy { $0.exact },
          "Agent scan 的路径全是知识库条目本体（非 exact：\(devFake.filter { !$0.exact }.map(\.path))）")
    check(devScan.filter { !$0.path.hasPrefix(ahome.path) }
              .allSatisfy { !$0.agentMayTrash },
          "Agent scan：家目录与临时区之外的位置（系统区的知识库条目）一律不可动")
    let appsScan = await agentScan(category: .apps, index: aidx)
    check(appsScan.allSatisfy { $0.path != afile(".cache/whisper").path },
          "Agent scan(apps) 不含 dev 条目")

    // 15.3 plan → execute → undo 全链路（trash 注入假实现）
    let fakeTrashDir = aroot.appendingPathComponent("fake-trash")
    func fakeTrash(_ u: URL) throws -> URL {
        try fm.createDirectory(at: fakeTrashDir, withIntermediateDirectories: true)
        let dst = fakeTrashDir.appendingPathComponent(u.lastPathComponent)
        try fm.moveItem(at: u, to: dst)
        return dst
    }
    let plan1 = try await agentPlan(paths: ["~/.cache/whisper"], index: aidx)
    check(plan1.items.count == 1 && plan1.totalBytes > 0, "Agent plan：1 项、字节为实测值")
    let res1 = try agentExecute(planId: plan1.planId, index: aidx, trash: fakeTrash)
    check(res1.trashed.count == 1 && res1.failed.isEmpty, "Agent execute：搬走 1 项零失败")
    check(!fm.fileExists(atPath: afile(".cache/whisper/model.bin").path), "Agent：原文件已不在原处")
    check(fm.fileExists(atPath: fakeTrashDir.appendingPathComponent("whisper/model.bin").path),
          "Agent：文件进了（假）废纸篓")
    check(agentHistory(limit: 10).count == 1 && agentHistory(limit: 10)[0].undoneAt == nil,
          "Agent：操作日志记了 1 笔且未撤销")
    let undo1 = try agentUndo()
    check(undo1.count == 1 && undo1[0].status == "restored", "Agent undo：恢复 1 项")
    check(fm.fileExists(atPath: afile(".cache/whisper/model.bin").path), "Agent：文件回到原处")
    check(agentHistory(limit: 10)[0].undoneAt != nil, "Agent：撤销标记回填且不改写原行")
    check((try? agentUndo()) == nil, "Agent：没有可撤销的操作时抛 no_undoable_operation")

    // 15.4 计划生成后调包成软链：该项拒绝、其余照做（部分成功语义）
    let plan2 = try await agentPlan(paths: ["~/.cache/whisper", "~/.ollama/models"], index: aidx)
    try fm.removeItem(at: afile(".ollama/models"))
    try fm.createSymbolicLink(atPath: afile(".ollama/models").path,
                              withDestinationPath: afile("Documents").path)
    let res2 = try agentExecute(planId: plan2.planId, index: aidx, trash: fakeTrash)
    check(res2.trashed.count == 1 && res2.failed.contains { $0.reason == "symlink" },
          "Agent：调包成软链的项拒绝、其余照做（trashed=\(res2.trashed.map(\.original)) failed=\(res2.failed.map(\.reason))）")
    _ = try agentUndo()

    // 15.5 inode 绑定：路径还在、判词没变，但内容被原地换过
    let plan3 = try await agentPlan(paths: ["~/.cache/whisper"], index: aidx)
    try fm.removeItem(at: afile(".cache/whisper"))
    try fm.createDirectory(at: afile(".cache/whisper"), withIntermediateDirectories: true)
    try "other".write(to: afile(".cache/whisper/model.bin"), atomically: true, encoding: .utf8)
    let res3 = try agentExecute(planId: plan3.planId, index: aidx, trash: fakeTrash)
    check(res3.trashed.isEmpty && res3.failed.contains { $0.reason == "changed_since_plan" },
          "Agent：原地换内容被 inode 绑定拦下")

    // 15.6 过期与伪造：直接改计划文件的 expires_at（落盘结构是公开的磁盘格式）
    let plan4 = try await agentPlan(paths: ["~/.cache/whisper"], index: aidx)
    let plan4URL = agentPlansDir().appendingPathComponent("\(plan4.planId).json")
    var rec4 = try JSONDecoder.agentAPI.decode(AgentPlanRecord.self,
                                               from: Data(contentsOf: plan4URL))
    rec4.expiresAt = Date().addingTimeInterval(-60)
    try JSONEncoder.agentAPI.encode(rec4).write(to: plan4URL)
    check((try? agentExecute(planId: plan4.planId, index: aidx, trash: fakeTrash)) == nil,
          "Agent：过期计划抛 plan_expired")
    check((try? agentExecute(planId: "not-a-plan", index: aidx, trash: fakeTrash)) == nil,
          "Agent：伪造 plan_id 抛 plan_not_found")
    check((try? agentExecute(planId: "../evil", index: aidx, trash: fakeTrash)) == nil,
          "Agent：plan_id 带路径段一律 plan_not_found（不拼路径）")

    // 15.7 条数上限：201 个可动位置一次 plan → plan_too_large
    for k in 1...201 {
        try fm.createDirectory(at: ahome.appendingPathComponent("bulk/t\(k)"),
                               withIntermediateDirectories: true)
    }
    let bulkPaths = (1...201).map { "~/bulk/t\($0)" }
    do {
        _ = try await agentPlan(paths: bulkPaths, humanOverride: true, index: aidx)
        check(false, "Agent：201 项计划应抛 plan_too_large")
    } catch AgentAPIError.planTooLarge {
        check(true, "Agent：201 项计划抛 plan_too_large")
    } catch {
        check(false, "Agent：201 项计划抛了别的错：\(error)")
    }

    // 15.8 废纸篓里已不在的项：gone_from_trash，不算失败也不挡其余
    let plan5 = try await agentPlan(paths: ["~/.cache/whisper"], index: aidx)
    _ = try agentExecute(planId: plan5.planId, index: aidx, trash: fakeTrash)
    try fm.removeItem(at: fakeTrashDir.appendingPathComponent("whisper"))
    let undo5 = try agentUndo()
    check(undo5.count == 1 && undo5[0].status == "gone_from_trash",
          "Agent：废纸篓里已不在报 gone_from_trash")

    // 15.9 来源标注：client 落操作日志；不带 client 的旧行照常解析（向后兼容）
    try fm.createDirectory(at: afile(".cache/whisper"), withIntermediateDirectories: true)
    try "again".write(to: afile(".cache/whisper/model.bin"), atomically: true, encoding: .utf8)
    let plan6 = try await agentPlan(paths: ["~/.cache/whisper"], index: aidx)
    _ = try agentExecute(planId: plan6.planId, index: aidx,
                         client: "selftest-agent", trash: fakeTrash)
    check(agentHistory(limit: 10).last?.client == "selftest-agent",
          "Agent：操作日志记录来源客户端")
    _ = try agentUndo()
    let opsFile = agentStateDir().appendingPathComponent("operations.jsonl")
    let legacyFH = try FileHandle(forWritingTo: opsFile)
    try legacyFH.seekToEnd()
    try legacyFH.write(contentsOf: Data("{\"id\":\"legacy-op\",\"at\":\"2026-01-01T00:00:00Z\",\"items\":[]}\n".utf8))
    try legacyFH.close()
    let histLegacy = agentHistory(limit: 10)
    check(histLegacy.contains { $0.id == "legacy-op" && $0.client == nil && $0.undoneAt == nil },
          "Agent：旧格式日志行（无 client 字段）照常解析")

    unsetenv("DISKWISE_HOME_SHIM")
    try? fm.removeItem(at: aroot)
}
let agentDone = DispatchSemaphore(value: 0)
Task.detached {
    do {
        try await agentSelfTest()
    } catch {
        check(false, "Agent 节自身抛错：\(error)")
        unsetenv("DISKWISE_HOME_SHIM")
    }
    agentDone.signal()
}
agentDone.wait()

// MARK: - 16. AI Agent 页的数据层（AgentLedger）
//
// 那一页摆在用户眼前的每一笔数都从这几个纯函数出：整本账的累计、包里到底有没有
// CLI、一次整单撤销回执怎么分档、这一行是谁干的。它们不碰词表也不碰界面，
// 所以能用假数据钉死；只有最后一段走真磁盘，而且只在 /tmp。
func ledgerSelfTest() throws {
    let fm = FileManager.default
    let t = Date(timeIntervalSince1970: 1_760_000_000)
    func rec(_ original: String, _ trash: String, _ bytes: Int64) -> AgentTrashRecord {
        AgentTrashRecord(original: original, inTrash: trash, bytes: bytes, name: nil)
    }

    // 16.1 整本账的口径：放回的那一笔单独一档，绝不从合计里减
    let opA = AgentOperation(id: "op-a", at: t, client: "cursor",
                             items: [rec("/Users/x/.cache/a", "/T/a", 10),
                                     rec("/Users/x/.cache/b", "/T/b", 20)])
    let opB = AgentOperation(id: "op-b", at: t, items: [rec("/Users/x/.cache/c", "/T/c", 30)])
    let opC = AgentOperation(id: "op-c", at: t, client: "codex",
                             items: [rec("/Users/x/.cache/d", "/T/d", 40)],
                             undoneAt: t.addingTimeInterval(60))
    let totals = agentLedgerTotals([opA, opB, opC])
    check(totals.operations == 3 && totals.items == 4, "Agent 页账：3 次操作 / 4 项")
    check(totals.bytes == 100, "Agent 页账：移进废纸篓的合计 100，按项相加")
    check(totals.restoredOperations == 1 && totals.restoredItems == 1 && totals.restoredBytes == 40,
          "Agent 页账：放回的单独记档（1 次 / 1 项 / 40）")
    // 回归：这里曾想当然地把放回从合计里减掉，等于对用户说「那次没发生过」，
    // 可日志里那一行还端端正正躺着。
    check(totals.bytes - totals.restoredBytes == 60 && totals.bytes == 100,
          "Agent 页账：合计不扣放回（扣了才是 60，页面说的必须是 100）")
    check(totals.undoableOperations == 2, "Agent 页账：还能整单撤销的是 2 笔")
    check(!totals.isEmpty, "Agent 页账：有记录时不判空")
    check(agentOperationBytes(opA) == 30 && agentOperationBytes(opC) == 40,
          "Agent 页账：单行金额 = 这一行各项相加")

    // 16.2 空账：界面靠这个「整行不渲染」，不是靠数出一个 0
    let zero = agentLedgerTotals([])
    check(zero.isEmpty && zero.operations == 0 && zero.bytes == 0 && zero.undoableOperations == 0,
          "Agent 页账：空日志判空（宁可不画那一行，也不写 0 次操作）")

    // 16.3 包里有没有 CLI：只认磁盘，不拿渠道标志猜
    let shipped = Set([
        "/Applications/DiskWise.app/Contents/MacOS/diskwise",
        "/Users/x/Downloads/DiskWise.app/Contents/MacOS/diskwise",
        "/opt/pkg/DiskWise/MacOS/diskwise",
    ])
    func probe(_ bundle: String) -> AgentCLILocation {
        agentCLILocation(bundlePath: bundle, fileExists: shipped.contains)
    }
    check(probe("/Applications/DiskWise.app")
            == .present(path: "/Applications/DiskWise.app/Contents/MacOS/diskwise", stable: true),
          "Agent 页 CLI：从「应用程序」跑起来时给出稳定路径")
    check(probe("/Users/x/Downloads/DiskWise.app")
            == .present(path: "/Users/x/Downloads/DiskWise.app/Contents/MacOS/diskwise", stable: false),
          "Agent 页 CLI：桌面／下载里那份副本不算稳定（路径会随副本消失）")
    check(probe("/opt/pkg/DiskWise") == .present(path: "/opt/pkg/DiskWise/MacOS/diskwise", stable: false),
          "Agent 页 CLI：不以 .app 结尾的包走 MacOS/diskwise 那一支")
    check(probe("/Applications/这一版没带 CLI.app") == .missing,
          "Agent 页 CLI：文件不在就报缺——v1.7 及更早的包真没带，不能报「已带」")
    check(agentCLILocation(bundlePath: "", fileExists: { _ in true }) == .missing,
          "Agent 页 CLI：拿不到 bundle 路径时报缺，不拼半截路径给用户")

    // 16.4 一次整单撤销的回执分三档，各写各的
    let three = [rec("/U/x", "/T/x", 100), rec("/U/y", "/T/y", 200), rec("/U/z", "/T/z", 300)]
    let tally = agentUndoTally(
        statuses: [AgentUndoStatus(path: "/U/x", status: "restored"),
                   AgentUndoStatus(path: "/U/y", status: "gone_from_trash"),
                   AgentUndoStatus(path: "/U/z", status: "failed", detail: "EACCES")],
        items: three)
    check(tally.restored == 1 && tally.gone == 1 && tally.failed == 1 && tally.total == 3,
          "Agent 页撤销回执：放回 / 撤不回 / 放回失败 各数各的")
    check(tally.restoredBytes == 100, "Agent 页撤销回执：回来的字节只算真回到原位的")
    check(tally.isPartial, "Agent 页撤销回执：既有回来的又有回不来的一并存着摊开")
    check(!agentUndoTally(statuses: [AgentUndoStatus(path: "/U/x", status: "restored")],
                          items: three).isPartial,
          "Agent 页撤销回执：全数放回不标「部分」")
    check(!agentUndoTally(statuses: [AgentUndoStatus(path: "/U/y", status: "gone_from_trash")],
                          items: three).isPartial,
          "Agent 页撤销回执：一个都没回来时是一档而不是一句含糊的成功/失败")
    check(agentUndoTally(statuses: [AgentUndoStatus(path: "/U/账上没有", status: "restored")],
                         items: three).restoredBytes == 0,
          "Agent 页撤销回执：查不到项的字节按 0 计，宁可少说不虚报")
    check(agentUndoTally(statuses: [], items: three) == .empty,
          "Agent 页撤销回执：空回执不编出数字")

    // 16.5 按之前先查废纸篓：不把「撤不回来」留到按下之后才说
    let inTrashNow = Set(["/T/x", "/T/z"])
    let presence = agentTrashPresence(AgentOperation(id: "op-p", at: t, items: three),
                                     exists: inTrashNow.contains)
    check(presence.present == 2 && presence.missing == 1,
          "Agent 页按前检查：当下还躺在废纸篓里的数得出（2 在 / 1 不在）")
    check(agentTrashPresence(opA, exists: { _ in false }).missing == 2,
          "Agent 页按前检查：清空过废纸篓后整行都数成「不在」")
    check(agentTrashPresence(opB, exists: { _ in true }).present == 1,
          "Agent 页按前检查：都在时就只报 present，不猜为什么少")

    // 16.6 来源名：认得出的换正名，认不出的照抄，占位值收成 nil
    check(agentClientLabel(nil) == nil, "Agent 页来源：旧行没这个字段 → 界面写「未知来源」")
    check(agentClientLabel("cursor") == "Cursor" && agentClientLabel("Cursor/1.2") == "Cursor",
          "Agent 页来源：带版本号也认得出正名")
    check(agentClientLabel("CLAUDE_CODE") == "Claude Code" && agentClientLabel("codex cli") == "Codex",
          "Agent 页来源：大小写、下划线、空格都不影响比对")
    check(agentClientLabel("diskwise-cli") == "diskwise CLI" && agentClientLabel("diskwise") == "diskwise CLI",
          "Agent 页来源：终端那条路也归到同一个名字")
    check(agentClientLabel("my-custom-agent") == "my-custom-agent",
          "Agent 页来源：认不出的一律照抄——那是别人家的名字，不是我们的翻译对象")
    check(agentClientLabel("unknown") == nil && agentClientLabel("  ") == nil,
          "Agent 页来源：占位值与空白都归 nil，不画一个看着像名字的假来源")
    check(agentClientLabel("MCP") == "MCP", "Agent 页来源：只自报了协议名的照协议名显示")

    // 16.7 真日志回读：撤销标记回填时不许把来源抹掉
    let lroot = URL(fileURLWithPath: "/tmp/diskwise-ledger-selftest-\(getpid())")
    let logDir = lroot.appendingPathComponent("Library/Application Support/DiskWise/agent")
    try fm.createDirectory(at: logDir, withIntermediateDirectories: true)
    setenv("DISKWISE_HOME_SHIM", lroot.path, 1)
    let log = logDir.appendingPathComponent("operations.jsonl")
    try """
    {"id":"op-1","at":"2026-10-09T00:00:00Z","client":"cursor","items":[{"original":"/Users/x/.cache/one","in_trash":"/T/one","bytes":11,"name":null}]}
    {"id":"op-2","at":"2026-10-09T01:00:00Z","client":"codex","items":[{"original":"/Users/x/.cache/two","in_trash":"/T/two","bytes":22,"name":null}]}
    {"id":"op-2","undone_at":"2026-10-09T02:00:00Z"}

    """.write(to: log, atomically: true, encoding: .utf8)
    let read = agentAllOperations()
    check(read.count == 2, "Agent 页读整本日志：两次操作，标记行不额外成行")
    let back = read.first { $0.id == "op-2" }
    check(back?.undoneAt != nil, "Agent 页读整本日志：撤销标记按 id 回填")
    // 回归：回填曾写成不带 client 的构造，放回过的行就在页面上变成「未知来源」，
    // 而日志里那个自报名字好端端地躺着。
    check(back?.client == "codex", "Agent 页读整本日志：回填时把来源一起带上（放回过的行不许变成未知来源）")
    check(read.first { $0.id == "op-1" }?.items.first?.bytes == 11,
          "Agent 页读整本日志：项的字节读得出来，账面不是空的")
    check(agentLedgerTotals(read).bytes == 33 && agentLedgerTotals(read).restoredBytes == 22,
          "Agent 页读整本日志：盘上读回的账走同一个口径")
    unsetenv("DISKWISE_HOME_SHIM")
    try? fm.removeItem(at: lroot)
    check(!fm.fileExists(atPath: lroot.path), "Agent 页自检：/tmp 里的假家目录用完就删")
}
do {
    try ledgerSelfTest()
} catch {
    check(false, "Agent 页数据层自检自身抛错：\(error)")
    unsetenv("DISKWISE_HOME_SHIM")
}

// MARK: - 17. 八家 MCP 客户端的接法形状（AgentClientRecipes）

/// 在一段配置里找第一个 `command` 的值（字符串或数组都算找到）。
///
/// 八家的嵌套层次各不相同（`mcpServers` / `mcp` / `mcp.servers` /
/// `context_servers`），逐个写死取值路径的话，改一处形状就要跟着改一处断言，
/// 而这里要问的只是「那个路径有没有被完整地塞进去」。
private func firstCommandValue(in node: Any) -> Any? {
    if let dict = node as? [String: Any] {
        if let v = dict["command"] { return v }
        for (_, v) in dict { if let found = firstCommandValue(in: v) { return found } }
    }
    if let arr = node as? [Any] {
        for v in arr { if let found = firstCommandValue(in: v) { return found } }
    }
    return nil
}

func clientRecipeSelfTest() {
    let measured = "/Applications/DiskWise.app/Contents/MacOS/diskwise"
    let brew = "/opt/homebrew/bin/diskwise"
    let spaced = "/Users/me/My Apps/DiskWise.app/Contents/MacOS/diskwise"
    let nasty = "/Users/x/a\"b\\c/DiskWise.app"
    func snippet(_ client: AgentClient, _ kind: AgentSnippet.Kind, path: String = measured) -> String {
        client.snippets(cliPath: path).first { $0.kind == kind }?.text ?? ""
    }
    /// 「mcp」得是**那个参数**，不是命令名里凑巧的两个字母。
    ///
    /// `contains("mcp")` 在这里是废的：`claude mcp add diskwise -- <路径>` 把结尾
    /// 那个参数整个删掉，串里仍有 `mcp add`，断言照样绿。而少了参数，粘进去
    /// 起的是 GUI 而不是服务——这正是我们最容易对外发错的一种。
    func argToken(_ s: AgentSnippet) -> Bool {
        switch s.kind {
        case .shell: return s.text.hasSuffix(" mcp")
        case .toml: return s.text.contains("args = [\"mcp\"]")
        case .json: return s.text.contains("\"mcp\"")
        }
    }

    // 17.1 界面上那一排胶囊：八家一家不能少，顺序就是画出来的顺序，名字是专名不进词表
    check(AgentClient.allCases.map(\.title)
          == ["Claude Code", "Codex", "Qoder", "Cursor", "OpenCode", "Zed", "ZCode", "Claude Desktop"],
          "接法：八家齐全、顺序即界面顺序、专名不翻译")

    // 17.2 每一段的底线：不为空、含实测路径、且 `mcp` 是以**参数**的身份在场
    //（少了那个参数，粘进去起的是 GUI 而不是服务——这一条最难在屏幕上看出来）
    for c in AgentClient.allCases {
        let ss = c.snippets(cliPath: measured)
        check(!ss.isEmpty, "接法：\(c.title) 至少给一段能粘的东西")
        for s in ss {
            check(s.text.contains(measured), "接法：\(c.title) 的片段带的是实测路径")
            check(argToken(s), "接法：\(c.title) 的片段里 mcp 是那个参数，不是命令名里的字")
        }
    }

    // 17.3 换安装位置必须整段跟着换：形状里不许有 /Applications 的残渣写死
    for c in AgentClient.allCases {
        for s in c.snippets(cliPath: brew) {
            check(!s.text.contains("/Applications/DiskWise.app"),
                  "接法：\(c.title) 换到 Homebrew 路径后不留旧包残渣")
        }
    }

    // 17.4 终端里的路径：带空白才加引号
    check(agentQuotedForShell(spaced) == "\"\(spaced)\"",
          "接法：路径带空格必须加引号，否则粘进终端就是一句断掉的话")
    check(agentQuotedForShell(measured) == measured, "接法：路径没空格就不加引号")
    let quotedSpaced = agentQuotedForShell(spaced)
    for c in AgentClient.allCases {
        for s in c.snippets(cliPath: spaced) where s.kind == .shell {
            check(s.text.contains(quotedSpaced),
                  "接法：\(c.title) 的命令行片段给带空格的路径包了引号")
        }
    }

    // 17.5 方言逐家核对——形状由客户端自己定，抄别家的就是发一条跑不通的命令
    check(AgentClient.claudeCode.snippets(cliPath: measured).count == 1
          && snippet(.claudeCode, .shell).hasPrefix("claude mcp add diskwise -- "),
          "接法：Claude Code 只给一行，且是 `claude mcp add` 的方言")

    check(snippet(.codex, .shell).hasPrefix("codex mcp add diskwise -- "),
          "接法：Codex 走它自己的 `codex mcp add`，不是 claude 那条")
    let codexToml = snippet(.codex, .toml)
    check(codexToml.contains("[mcp_servers.diskwise]")
          && codexToml.contains("command = \"\(measured)\"")
          && codexToml.contains("args = [\"mcp\"]"),
          "接法：Codex 的配置文件段是 [mcp_servers.diskwise] + command/args")

    check(AgentClient.qoder.snippets(cliPath: measured).count == 2
          && snippet(.qoder, .shell).hasPrefix("qoder mcp add diskwise -- ")
          && snippet(.qoder, .json).contains("\"mcpServers\""),
          "接法：Qoder 两样都给（命令行 + IDE 那份 JSON）")

    check(snippet(.cursor, .json).contains("\"type\": \"stdio\""),
          "接法：Cursor 的字段表要求显式写 type: stdio")

    let openCode = snippet(.openCode, .json)
    check(openCode.contains("\"type\": \"local\"")
          && openCode.contains("\"command\": [\"\(measured)\", \"mcp\"]"),
          "接法：OpenCode 要 type: local + **数组形**的 command（字符串形它读不进去）")
    check(!openCode.contains("\"args\"") && !openCode.contains("\"env\""),
          "接法：OpenCode 没有 args 键、环境变量那格叫 environment 不叫 env")

    let zed = snippet(.zed, .json)
    check(zed.contains("\"context_servers\""), "接法：Zed 的键叫 context_servers")
    check(!zed.contains("agent_servers"),
          "接法：Zed 不是 agent_servers——抄别家的键名就是发一段静默失效的配置")

    check(snippet(.zcode, .json).contains("\"servers\""),
          "接法：ZCode 的 mcp 下面还有一层 servers")

    let desktop = snippet(.claudeDesktop, .json)
    check(desktop.contains("\"mcpServers\"") && !desktop.contains("\"type\""),
          "接法：Claude 桌面版那层不认 type，写了也不影响但要照它的表给")

    // 17.6 安装路径带引号或反斜杠时，整段 JSON 还得能被解析回原样。
    // 转义漏一处，坏在中间肉眼看不出来，用户粘进终端才发现是一坨废的。
    var parsed = 0
    for c in AgentClient.allCases {
        for s in c.snippets(cliPath: nasty) where s.kind == .json {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(s.text.utf8)) else {
                check(false, "接法：\(c.title) 的 JSON 在带引号的安装路径下解析不了（转义漏了）")
                continue
            }
            guard let raw = firstCommandValue(in: obj) else {
                check(false, "接法：\(c.title) 的 JSON 里找不到 command 这一格")
                continue
            }
            var got = raw as? String
            if got == nil { got = (raw as? [Any])?.first as? String }
            check(got == nasty, "接法：\(c.title) 的 JSON 里 command 解回来还是那个路径")
            parsed += 1
        }
    }
    check(parsed == 6,
          "接法：六段 JSON（qoder/cursor/openCode/zed/zcode/Claude 桌面版）全过 round-trip")

    // 17.7 上账时的归类：先长后短，认不出的照抄
    check(agentClient(matchingReported: "claude-desktop") == .claudeDesktop
          && agentClient(matchingReported: "claude") == .claudeCode,
          "接法：归类表先长后短——桌面版不许被叫成 Claude Code")
    let labels: [(String, String)] = [
        ("claude-desktop/1.2", "Claude Desktop"),
        ("opencode", "OpenCode"),
        ("sst-opencode", "OpenCode"),
        ("Qoder/1.9", "Qoder"),
        ("ZED", "Zed"),
        ("z_code", "ZCode"),
        ("cursor", "Cursor"),
    ]
    for (raw, want) in labels {
        check(agentClientLabel(raw) == want, "接法：自报 \(raw) 在账本上写作 \(want)")
    }
    check(agentClientLabel("mcp-test-client") == "mcp-test-client",
          "接法：没核对过的自报名照抄——那是别人家的名字，不是我们的翻译对象")
}
do {
    clientRecipeSelfTest()
}

// 16. 签名发现：引擎自管缓存按布局认（HF 模型仓 / 散装权重 / 更新器缓存），
//     agent 契约一字不动——tier 封顶 redo、exact 恒 false、来源标 signature。
let sem6 = DispatchSemaphore(value: 0)
Task.detached {
    defer { sem6.signal() }
    let fm = FileManager.default
    // 用 /tmp 当根：agent 管线的可删范围认 /tmp 下的条目，
    // temporaryDirectory() 的 /var/folders 会被 outside_allowed 挡在门外。
    let root = URL(fileURLWithPath: "/tmp/dw-sigtest", isDirectory: true)
    try? fm.removeItem(at: root)
    // HF 布局：hub 下 models--* 与 blobs/ 同层
    let hub = root.appendingPathComponent("proj/hf/hub", isDirectory: true)
    try? fm.createDirectory(at: hub.appendingPathComponent("models--org--m", isDirectory: true),
                            withIntermediateDirectories: true)
    try? fm.createDirectory(at: hub.appendingPathComponent("blobs", isDirectory: true),
                            withIntermediateDirectories: true)
    fm.createFile(atPath: hub.appendingPathComponent("blobs/69d0").path,
                  contents: Data(repeating: 7, count: 8192))
    // 散装权重：两个 .gguf
    let w = root.appendingPathComponent("weights", isDirectory: true)
    try? fm.createDirectory(at: w, withIntermediateDirectories: true)
    fm.createFile(atPath: w.appendingPathComponent("a.gguf").path, contents: Data(repeating: 1, count: 4096))
    fm.createFile(atPath: w.appendingPathComponent("b.gguf").path, contents: Data(repeating: 2, count: 4096))
    // 更新器缓存：Caches 树里的 *-updater；同名但不在 Caches 里的不许被认
    let upd = root.appendingPathComponent("Library/Caches/demo-updater", isDirectory: true)
    try? fm.createDirectory(at: upd, withIntermediateDirectories: true)
    fm.createFile(atPath: upd.appendingPathComponent("update.zip").path, contents: Data(repeating: 3, count: 512))
    let fakeUpd = root.appendingPathComponent("fake-updater", isDirectory: true)
    try? fm.createDirectory(at: fakeUpd, withIntermediateDirectories: true)

    let matches = await signatureScan(roots: [root], minWeightsBytes: 1)
    check(matches.first { $0.kind == .engineModelCache }?.url.path == hub.path,
          "签名：HF 布局认出模型仓本体")
    check(matches.first { $0.kind == .modelWeights }?.url.path == w.path,
          "签名：散装权重按目录聚合")
    check(matches.first { $0.kind == .updaterCache }?.url.path == upd.path,
          "签名：Caches 里的 -updater 认出")
    check(!matches.contains { $0.url.path == fakeUpd.path },
          "签名：Caches 之外的同名目录不认")

    let item = await agentExplain(path: hub.path)
    check(item.tier == "redo" && item.source == "signature" && item.exact == false,
          "签名：tier 封顶 redo、exact 恒 false、来源标 signature")
    check(item.agentMayTrash == false && item.humanMayTrash == true
          && item.refusal == .notAKnownLocation,
          "签名：agent 仍按 not_a_known_location 拒，人可带走")
    check(item.what != nil && item.howToRestore != nil,
          "签名：合成词条四句带全")
    let plain = await agentExplain(path: fakeUpd.path)
    check(plain.tier == "unknown" && plain.source == "knowledge_base",
          "签名：认不出的目录照旧 unknown，不冒充")
    try? fm.removeItem(at: root)
}
sem6.wait()

// MARK: - 18. 诊断转储：结构识别器 + 类别发现遍历
//
// 设计出处：plans/design-diagnostic-dumps-velocity-provenance-2026-10-27.md §3/§9。
// 反向用例（同名空目录不判定）与归属判定（父链 .app / 紧邻上级）都在这节钉住；
// 发现遍历用假家目录与假的系统报告根，不碰真实 /Library。
let sem7 = DispatchSemaphore(value: 0)
Task.detached {
    defer { sem7.signal() }
    let fm = FileManager.default
    // 用 /tmp 当根（学签名节）：isDeletable 只认家目录、/Applications 与共享临时区底下，
    // temporaryDirectory() 的 /var/folders 会被挡在 outside_allowed 门外，可清性断言就全错了。
    let root = URL(fileURLWithPath: "/tmp/dwtest-diag-\(UUID().uuidString)", isDirectory: true)
    let mk = { (path: String) -> URL in
        let u = root.appendingPathComponent(path, isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    let write = { (path: String, _ bytes: Int) in
        // createFile 不会自建中间目录：completed/a.dmp 这种要先把 completed/ 铺出来，
        // 否则静默失败，夹具变成「有名字没有货」，识别器按反向用例判掉。
        let u = root.appendingPathComponent(path)
        try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: u.path, contents: Data(repeating: 7, count: bytes))
    }

    // 标准结构：settings.dat + completed
    let foo = mk("Library/Application Support/Foo/Crashpad")
    write("Library/Application Support/Foo/Crashpad/settings.dat", 64)
    write("Library/Application Support/Foo/Crashpad/completed/a.dmp", 4096)
    // 只有标准子目录、没有 settings.dat
    let chrome = mk("Library/Application Support/Google/Chrome/Crashpad")
    write("Library/Application Support/Google/Chrome/Crashpad/completed/c.dmp", 4096)
    write("Library/Application Support/Google/Chrome/Crashpad/pending/d.dmp", 4096)
    // 反向用例：同名空目录、同名但无结构特征的目录
    _ = mk("Library/Application Support/Bad/Crashpad")
    let bare = mk("Library/Application Support/Bad2/Crashpad")
    write("Library/Application Support/Bad2/Crashpad/readme.txt", 12)
    // 诊断报告：两种认得的 + 一种不认的
    _ = mk("Library/Logs/DiagnosticReports")
    write("Library/Logs/DiagnosticReports/Chrome-2026-10-27-080000.ips", 2048)
    write("Library/Logs/DiagnosticReports/Xcode-2026-10-26-120000.hang", 2048)
    write("Library/Logs/DiagnosticReports/notareport.txt", 2048)
    // 系统侧报告（假根，代替真实 /Library/Logs/DiagnosticReports）
    _ = mk("sysroot/DiagnosticReports")
    write("sysroot/DiagnosticReports/Finder-2026-10-25-010000.panic", 2048)

    let crash = CrashpadMatcher()
    if case .matched(let host) = crash.match(foo) {
        check(host == "Foo", "诊断：标准结构命中，目录归属 Foo")
    } else { check(false, "诊断：标准结构命中，目录归属 Foo") }
    if case .matched(let host) = crash.match(chrome) {
        check(host == "Chrome", "诊断：无 settings.dat 但有标准子目录也命中，归属 Chrome")
    } else { check(false, "诊断：无 settings.dat 但有标准子目录也命中，归属 Chrome") }
    check(crash.match(root.appendingPathComponent("Library/Application Support/Bad/Crashpad")) == .no,
          "诊断：同名空目录不判定（用户自建目录）")
    check(crash.match(bare) == .no,
          "诊断：同名但无结构特征的目录不判定")
    check(CrashpadMatcher.host(of: root.appendingPathComponent("Library/Application Support/Crashpad")) == nil,
          "诊断：直接顶在 Application Support 底下的没有宿主，不冒名")

    let reports = DiagnosticReportsMatcher()
    let userFiles = reports.reportFiles(under: root.appendingPathComponent("Library/Logs/DiagnosticReports"))
    check(userFiles.count == 2, "诊断：报告目录只认 .ips/.hang/.panic，.txt 不算")
    check(userFiles.first { $0.url.lastPathComponent.hasPrefix("Chrome") }?.process == "Chrome"
          && userFiles.first { $0.url.lastPathComponent.hasPrefix("Xcode") }?.process == "Xcode",
          "诊断：文件名解出进程名")
    check(reports.reportFiles(under: root.appendingPathComponent("不存在的目录")).isEmpty,
          "诊断：读不动的报告目录给空数组，不抛错")

    // 可清理面：只列存在的子目录，settings.dat 永不在清理名单里
    let spec = CategoryRule.crashDumps.safeDeleteSpec!
    let cleanTargets = spec.cleanTargets(under: chrome)
    check(cleanTargets.map(\.lastPathComponent).sorted() == ["completed", "pending"],
          "诊断：可清理面只列存在的子目录")

    // 发现遍历：假家目录 + 假系统报告根 + 假黑名单，全程不碰真实系统位置
    let report = await discoverDiagnosticCategories(
        home: root,
        systemReportsRoot: root.appendingPathComponent("sysroot/DiagnosticReports"),
        blacklistRoots: ["/SysFake"])
    check(report.hits.count == 2, "诊断：发现遍历认出两个宿主的 Crashpad")
    check(report.hits.allSatisfy(\.deletable) && report.hits.allSatisfy { $0.bytes > 0 },
          "诊断：假家目录落在共享临时区里，命中都可清且量到真占盘")
    check(report.hits.contains { $0.host == "Chrome" },
          "诊断：嵌套两层厂商目录（Google/Chrome）也能发现")
    check(report.observation.contains {
        $0.reason == .unknownClass && $0.path.hasSuffix("Bad/Crashpad")
    }, "诊断：结构不完整的同名目录降级为观察项 unknown_class")
    check(report.observation.contains {
        $0.reason == .outsideAllowed && $0.files == 1 && ($0.bytes ?? 0) > 0
    }, "诊断：系统侧报告整目录落观察区 outside_allowed")
    check(report.observation.contains { $0.reason == .blacklistedSystemDir && $0.path == "/SysFake" },
          "诊断：黑名单根进观察区 blacklisted_system_dir")

    try? fm.removeItem(at: root)
}
sem7.wait()

// MARK: - 19. 流速：两档判定 + 快照库基线与滚动保留（PR-2）
//
// 判定口径按评审 §2.1：告警 OR（绝对量或速率任一命中），速率命中红、仅绝对量黄；
// AND 会漏「一周没开 app 回来 +105G」的事故形态，这里把三个形态都钉死。
do {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func snap(files: Int, bytes: Int64, at: Date) -> ScanSnapshot {
        ScanSnapshot(entryKey: "/k", scanID: UUID().uuidString, wallTime: at,
                     bytes: bytes, fileCount: files, newestMtime: nil)
    }
    // 突发形态（压测上限，非实测）：34 分钟 +161,833 个 ≈ 4,760 个/分钟 → 红
    let burst = VelocityReport.compute(
        current: snap(files: 161_837, bytes: 8_200_000_000, at: t),
        baseline: snap(files: 4, bytes: 100_000_000, at: t.addingTimeInterval(-34 * 60)))
    check(burst.tier == .red && burst.filesPerMinute > 4_000,
          "流速：突发形态判红（速率命中）")
    // 周末形态：3 天攒 6,000 个 / 600MB，均摊速率够不着 → 黄（仅绝对量命中）
    let weekend = VelocityReport.compute(
        current: snap(files: 6_000, bytes: 600_000_000, at: t),
        baseline: snap(files: 0, bytes: 0, at: t.addingTimeInterval(-3 * 86_400)))
    check(weekend.tier == .yellow,
          "流速：长间隔累积判黄（不能因为速率低就漏报）")
    // 小动静：不告警
    let small = VelocityReport.compute(
        current: snap(files: 100, bytes: 10_000_000, at: t),
        baseline: snap(files: 0, bytes: 0, at: t.addingTimeInterval(-10 * 60)))
    check(small.tier == nil, "流速：双阈值都不命中就不出徽标")
    // 清理过：负增长不告警
    let cleaned = VelocityReport.compute(
        current: snap(files: 0, bytes: 0, at: t),
        baseline: snap(files: 8000, bytes: 8_000_000_000, at: t.addingTimeInterval(-3_600)))
    check(cleaned.tier == nil && cleaned.deltaBytes < 0, "流速：清空过（Δ 为负）不告警")

    // 快照库：基线规则（10 分钟）与滚动保留。库里的 wallTime 用真实 now 造——
    // 基线查询按「距今」比较，上面 compute 的未来时间戳只是纯数学的输入。
    let dbPath = URL(fileURLWithPath: "/tmp/dwtest-vel-\(UUID().uuidString).sqlite")
    let store = SnapshotStore(path: dbPath, keepScans: 30)
    let key = "/tmp/crashpad-A"
    let now = Date()
    let scan1 = ScanSnapshot(entryKey: key, scanID: "s1", wallTime: now.addingTimeInterval(-3_600),
                             bytes: 100, fileCount: 1, newestMtime: nil)
    store.record(scanID: "s1", wallTime: scan1.wallTime, snapshots: [scan1])
    let scan2 = ScanSnapshot(entryKey: key, scanID: "s2", wallTime: now,
                             bytes: 8_000_000_000, fileCount: 161_837, newestMtime: nil)
    store.record(scanID: "s2", wallTime: now, snapshots: [scan2])
    let base = store.baseline(entryKey: key, now: now, currentScanID: "s2")
    check(base?.scanID == "s1",
          "流速：基线取距今超过 10 分钟的上一轮，不是刚才那一轮")
    check(store.baseline(entryKey: key, now: now, currentScanID: "s2", minAge: 1_800)?.scanID == "s1"
          && store.baseline(entryKey: key, now: now, currentScanID: "s2", minAge: 7_200) == nil,
          "流速：minAge 收到 30 分钟仍取到基线；要求两小时旧时一小时前的这轮不够格")
    if let pair = store.latestTwo(entryKey: key, now: now) {
        let r = VelocityReport.compute(current: pair.current, baseline: pair.baseline)
        check(r.tier == .red, "流速：latestTwo 拼出的差就是界面那个红徽标")
    } else { check(false, "流速：latestTwo 拼出的差就是界面那个红徽标") }
    // 30 秒内的连扫不换基线
    let scan3 = ScanSnapshot(entryKey: key, scanID: "s3", wallTime: now.addingTimeInterval(30),
                             bytes: 8_100_000_000, fileCount: 162_000, newestMtime: nil)
    store.record(scanID: "s3", wallTime: scan3.wallTime, snapshots: [scan3])
    check(store.baseline(entryKey: key, now: scan3.wallTime, currentScanID: "s3")?.scanID == "s1",
          "流速：连扫两次（间隔 30 秒）不把基线换成自己人")
    // 滚动保留：塞满 35 轮后，最早那轮被裁掉
    for i in 4...38 {
        let w = now.addingTimeInterval(Double(i) * 120)
        store.record(scanID: "s\(i)", wallTime: w,
                     snapshots: [ScanSnapshot(entryKey: key, scanID: "s\(i)", wallTime: w,
                                             bytes: Int64(i), fileCount: i, newestMtime: nil)])
    }
    check(!store.hasHistory(entryKey: key, before: now.addingTimeInterval(200)),
          "流速：滚动保留 30 轮，最早那轮已被裁掉")
    try? FileManager.default.removeItem(at: dbPath)
}

// MARK: - 20. 内容探针：MDMP 校验 / executable_path / 指纹脱敏 / 混合来源（PR-3）
//
// 探针是对「不读文档内容」承诺的显式放宽（PRIVACY.md 已同步）：只读 64KB、
// 非 minidump 一律「未探测」。事故复算的核心一行也在这节钉住：
// 目录挂在 Chrome 名下、内容归属是 WorkBuddy Helper。
do {
    let fm = FileManager.default
    let dir = URL(fileURLWithPath: "/tmp/dwtest-probe-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    func makeDump(_ name: String, exe: String?, hint: (String, String)? = nil, magic: Bool = true) -> URL {
        var b = Data()
        if magic { b.append(Data("MDMP".utf8)) }
        b.append(Data(repeating: 0x41, count: 64))
        if let exe { b.append(Data("executable_path=\(exe)\0".utf8)) }
        if let hint { b.append(Data("\(hint.0)=\(hint.1)\0".utf8)) }
        let u = dir.appendingPathComponent(name)
        fm.createFile(atPath: u.path, contents: b)
        return u
    }
    let probe = CrashpadProbe()

    let wb = makeDump("a.dmp",
                      exe: "/Applications/WorkBuddy.app/Contents/MacOS/WorkBuddy Helper",
                      hint: ("CODEBUDDY_SESSION_ID", "d5650085abcdef33"))
    let r1 = probe.probe(wb)
    check(r1.probed && r1.executablePath?.hasSuffix("WorkBuddy Helper") == true,
          "探针：MDMP 头里解出 executable_path")
    check(r1.originHints.contains("CODEBUDDY_SESSION_ID=d5650085abcdef33"),
          "探针：发起源指纹按键值收下")
    check(redactHint("CODEBUDDY_SESSION_ID=d5650085abcdef33") == "CODEBUDDY_SESSION_ID=d5••••33",
          "探针：指纹值只留头尾，中间打码")
    check(redactHint("K=abc") == "K=••••", "探针：过短的值整个打码，不留半个可猜的")

    check(!probe.probe(makeDump("fake.dmp", exe: nil, magic: false)).probed,
          "探针：非 minidump（无魔数）一律未探测，不冒充")

    check(ownerName(of: "/Applications/WorkBuddy.app/Contents/MacOS/WorkBuddy Helper") == "WorkBuddy",
          "探针：路径里带 .app 的取包名当归属")
    check(ownerName(of: "/usr/local/bin/node") == "node",
          "探针：裸可执行路径取最后一段")

    let same = resolveAttribution(directoryOwner: "Chrome", results: [
        r1,
        probe.probe(makeDump("b.dmp", exe: "/Applications/WorkBuddy.app/Contents/MacOS/WorkBuddy Helper"))
    ])
    check(same.probed && !same.mixed && same.contentOwner == "WorkBuddy"
          && same.directoryOwner == "Chrome" && same.crossAttribution,
          "探针：样本全一致出内容归属；目录 Chrome × 内容 WorkBuddy 即跨归属（事故形态）")
    let mixed = resolveAttribution(directoryOwner: "Chrome", results: [
        r1,
        probe.probe(makeDump("c.dmp", exe: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"))
    ])
    check(mixed.mixed, "探针：两个宿主的样本标混合来源，不出单一结论")
    check(!resolveAttribution(directoryOwner: "Chrome", results: []).probed,
          "探针：一个都没探上就是未探测")

    // 抽样：8 个文件抽 5，必含最新与最旧
    let sampleDir = dir.appendingPathComponent("completed", isDirectory: true)
    try? fm.createDirectory(at: sampleDir, withIntermediateDirectories: true)
    for i in 0..<8 {
        let u = sampleDir.appendingPathComponent("d\(i).dmp")
        fm.createFile(atPath: u.path, contents: Data("MDMP".utf8))
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(i - 8) * 3600)],
                              ofItemAtPath: u.path)
    }
    let picked = probeSampleFiles(under: [sampleDir])
    let names = Set(picked.map(\.lastPathComponent))
    check(picked.count == 5 && names.contains { $0.hasPrefix("d7.") } && names.contains { $0.hasPrefix("d0.") },
          "探针：抽样最新 3 + 最旧 1 + 随机 1，两端必中")

    try? fm.removeItem(at: dir)
}

// MARK: - 22. 保留策略与修剪（PR-4）
//
// 纯计算即终稿：保留最新 N（或最新 N 字节），其余进修剪名单；
// 执行侧的 dev/ino 复核在界面层，这里钉住名单本身的算术与修剪账本的整批撤销。
do {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/tmp/dwtest-trim-\(UUID().uuidString)", isDirectory: true)
    let completed = root.appendingPathComponent("Crashpad/completed", isDirectory: true)
    try? fm.createDirectory(at: completed, withIntermediateDirectories: true)
    // 10 个 dump，mtime 逐小时递增：d09 最新，d00 最旧
    for i in 0..<10 {
        let u = completed.appendingPathComponent("d\(String(format: "%02d", i)).dmp")
        fm.createFile(atPath: u.path, contents: Data(repeating: 1, count: 1000))
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(i - 10) * 3600)],
                              ofItemAtPath: u.path)
    }

    let byCount = trimPlan(under: [completed], retention: Retention(kind: .count(3)))
    check(byCount.keep == 3 && byCount.remove.count == 7,
          "修剪：count(3) 保留最新 3 个、修剪 7 个")
    check(byCount.remove.allSatisfy { !$0.url.lastPathComponent.hasPrefix("d09")
                                      && !$0.url.lastPathComponent.hasPrefix("d08")
                                      && !$0.url.lastPathComponent.hasPrefix("d07") },
          "修剪：名单里没有最新的三个")
    check(byCount.oldestKeptMtime != nil && byCount.removeBytes == 7_000,
          "修剪：最旧保留边界与字节合计都是纯算出来的")

    let byBytes = trimPlan(under: [completed], retention: Retention(kind: .bytes(2_500)))
    check(byBytes.keep == 3, "修剪：bytes(2500) 按体积收口，同样留最新在前")
    check(trimPlan(under: [completed], retention: Retention(kind: .count(100))).remove.isEmpty,
          "修剪：配额超过实有时一个都不动")

    // 修剪账本：入账 → 整批撤销 → 原路放回
    let dbPath = URL(fileURLWithPath: "/tmp/dwtest-trimdb-\(UUID().uuidString).sqlite")
    let store = SnapshotStore(path: dbPath, keepScans: 30)
    let batch = UUID().uuidString
    let items = byCount.remove.map { (original: $0.url, trash: $0.url.appendingPathExtension("trash-gone"), bytes: $0.size) }
    store.recordTrim(batchID: batch, at: Date(), entryKey: root.path, items: items)
    let back = store.undoTrim(batchID: batch)
    check(back.restored == 0 && back.missing == 7,
          "修剪：废纸篓路径不存在时按缺失计，不谎报放回")
    try? fm.removeItem(at: root)
    try? fm.removeItem(at: dbPath)
}


// ── 建议层：不改任何东西，只把「哪些东西没用了」判对 ──
//
// 这一层最容易错的地方全在时间上：目录 mtime 会因为被访问而刷新、快照里的文件
// 保留原始旧时间。夹具专门把「容器是新的、里面文件很旧」和「容器是旧的、里面文件很新」
// 都造出来——按错依据判，这两个会同时判反，断言就能钉住。
do {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/tmp/dwtest-advice-\(UUID().uuidString)")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    let stale = Date(timeIntervalSinceNow: -200 * 86400)
    func touch(_ p: String, _ size: Int, _ when: Date?) {
        fm.createFile(atPath: p, contents: Data(repeating: 7, count: size))
        if let d = when { try? fm.setAttributes([.modificationDate: d], ofItemAtPath: p) }
    }
    // 1) 旧备份：目录名写着 2020，里面的文件却是「今天」
    let backup = root.appendingPathComponent("nightly-backup-20200101")
    try? fm.createDirectory(at: backup, withIntermediateDirectories: true)
    touch(backup.appendingPathComponent("big.bin").path, 2_000_000, nil)
    // 2) 旧会话：名字就是 sessions，里面最后写入在两年前
    let sessions = root.appendingPathComponent("sessions")
    try? fm.createDirectory(at: sessions, withIntermediateDirectories: true)
    touch(sessions.appendingPathComponent("chat.jsonl").path, 1_000_000, stale)
    // 3) 旧项目：有 .git，两年没动
    let proj = root.appendingPathComponent("old-proj")
    try? fm.createDirectory(at: proj.appendingPathComponent(".git"), withIntermediateDirectories: true)
    touch(proj.appendingPathComponent("main.swift").path, 500_000, stale)
    try? fm.setAttributes([.modificationDate: stale], ofItemAtPath: proj.path)

    let report = await AdviceScanner.scan(roots: [backup.path, sessions.path, proj.path],
                                          minBytes: 100_000, staleDays: 90)
    func verdict(_ name: String) -> String? {
        report.items.first { $0.path.hasSuffix(name) }?.recommend
    }
    func basis(_ name: String) -> String? {
        report.items.first { $0.path.hasSuffix(name) }?.staleBasis
    }
    check(verdict("nightly-backup-20200101") == "review",
          "建议：旧备份按容器日期判成 review（不按内部文件的今天）")
    check(basis("nightly-backup-20200101") == "container_date",
          "建议：备份的时间依据写的是 container_date，不是 file_mtime")
    check(verdict("sessions") == "review", "建议：两年没写的会话历史判成 review")
    check(verdict("old-proj") == "review", "建议：两年没动的项目判成 review")
    check(report.items.allSatisfy { $0.blockedReason == "none" },
          "建议：/tmp 里可写的夹具不该被判 blocked")
    let sums = report.totals
    let buckets = ["safe_now_bytes", "review_bytes", "keep_bytes", "blocked_bytes"]
    let bucketTotal = buckets.reduce(Int64(0)) { $0 + (sums[$1] ?? 0) }
    check(bucketTotal == (sums["total_bytes"] ?? -1),
          "建议：四个分档加起来正好等于总量，没有漏账")
    try? fm.removeItem(at: root)
}

// 占盘统计的两条口径：物理块 vs 文件大小，以及软链不能跟
do {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/tmp/dwtest-sparse-\(UUID().uuidString)")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    // 稀疏文件：16 MB 逻辑，实际只写 4 KB
    let sparse = root.appendingPathComponent("sparse.img").path
    fm.createFile(atPath: sparse, contents: nil)
    let fh = FileHandle(forWritingAtPath: sparse)
    fh?.truncateFile(atOffset: 16 * 1024 * 1024)
    fh?.closeFile()
    // 软链指向别处的一大棵树：跟进去就会把别人的字节算进这里
    let elsewhere = URL(fileURLWithPath: "/tmp/dwtest-elsewhere-\(UUID().uuidString)")
    try? fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    _ = fm.createFile(atPath: elsewhere.appendingPathComponent("x.bin").path,
                      contents: Data(repeating: 1, count: 300_000))
    try? fm.createSymbolicLink(atPath: root.appendingPathComponent("link").path,
                               withDestinationPath: elsewhere.path)

    let scan = await dirSizeReport(root)
    check(scan.logicalBytes >= 16 * 1024 * 1024,
          "统计：稀疏文件的逻辑大小 \(human(scan.logicalBytes)) 如实记下")
    check(scan.bytes < scan.logicalBytes / 2,
          "统计：物理占盘 \(human(scan.bytes)) 远小于逻辑大小——假账在这里就被拆穿")
    check(scan.symlinksSkipped == 1, "统计：软链被跳过并计数，没有跟进别人的树")
    try? fm.removeItem(at: root)
    try? fm.removeItem(at: elsewhere)
}

// 整盘账的粗分类：只按名字和位置判，给的是「值不值得进去看」
check(AdviceScanner.quickView(name: "~/Library", path: home + "/Library").recommend == "review",
      "分类：~/Library 归 review（里面有可清的，但整块不能删）")
check(AdviceScanner.quickView(name: "~/Library", path: home + "/Library").kind == "app_support",
      "分类：~/Library 标成 app_support")
check(AdviceScanner.quickView(name: "/System", path: "/System").recommend == "keep",
      "分类：/System 归 keep")
check(AdviceScanner.quickView(name: "/System", path: "/System").kind == "system",
      "分类：/System 标成 system")
check(AdviceScanner.quickView(name: "~/openclaw-private-backup",
                              path: home + "/openclaw-private-backup").kind == "backup",
      "分类：名字里有 backup 的归 backup")
check(AdviceScanner.quickView(name: "~/.zcode", path: home + "/.zcode").kind == "hidden_tool_data",
      "分类：隐藏的工具数据目录单独一档")

// 系统缓存的判定：路径长得像 /System 不等于被 SIP 护着。
// `/System/Volumes/Data` 是可写的数据卷，Spotlight 索引就在它根下。
// 判错方向很要命：判成 SIP 就等于告诉用户「这块动不了」，而它恰好是最大的一块可清空间。
check(!AdviceScanner.isSIPProtected("/System/Volumes/Data/.Spotlight-V100"),
      "系统缓存：Data 卷下的 Spotlight 索引不算 SIP 保护")
check(!AdviceScanner.isSIPProtected("/System/Volumes/Data/.DocumentRevisions-V100"),
      "系统缓存：Data 卷下的版本历史不算 SIP 保护")
check(AdviceScanner.isSIPProtected("/System/Library/CoreServices"),
      "系统缓存：密封系统卷里的东西仍然算 SIP 保护")
check(AdviceScanner.isSIPProtected("/usr/bin/swift"),
      "系统缓存：/usr 仍然算 SIP 保护")

// MARK: - 本轮 MCP 修复回归自检

// A. 系统缓存/临时区放行边界：C、X 的子项可删，本体与 T 目录仍不可删
check(isDeletable(URL(fileURLWithPath: "/private/var/folders/yw/abc123/C/com.google.Chrome.code_sign_clone")) &&
      isDeletable(URL(fileURLWithPath: "/var/folders/yw/abc123/X/some.build/item")),
      "范围：/var/folders 下 C、X 的子项放行")
check(!isDeletable(URL(fileURLWithPath: "/private/var/folders/yw/abc123/C")) &&
      !isDeletable(URL(fileURLWithPath: "/private/var/folders/yw/abc123/X")) &&
      !isDeletable(URL(fileURLWithPath: "/private/var/folders/yw/abc123/T")) &&
      isDeletable(URL(fileURLWithPath: "/private/var/folders/yw/abc123/T/junk-dir")) &&
      !isDeletable(URL(fileURLWithPath: "/opt/homebrew/lib/libfoo.dylib")),
      "范围：C/X/T 目录本体与 /opt 库仍禁删，T 子项放行范围（仅 humanOverride 可执行）")

// B. unused_app 口径：拿不到可靠 last_used_date 时只报 file_mtime，绝不推 review
do {
    let now = Date()
    let oldMtime = now.addingTimeInterval(-120 * 86400)
    let fallback = AdviceScanner.evaluateAppCandidate(
        path: "/tmp/dw-selftest-fake-\(UUID().uuidString).app", name: "WeChat",
        newestFileDate: oldMtime, lastUsedDate: nil, staleDays: 90, now: now)
    check(fallback.recommend == "keep" && fallback.staleBasis == "file_mtime" &&
          fallback.why.contains("NOT days since"),
          "闲置 App：无 last_used_date 时判 keep 且标明 mtime 口径（\(fallback.recommend) / \(fallback.staleBasis)）")
    let reliable = AdviceScanner.evaluateAppCandidate(
        path: "/tmp/dw-selftest-fake2-\(UUID().uuidString).app", name: "OldApp",
        newestFileDate: now.addingTimeInterval(-30 * 86400),
        lastUsedDate: now.addingTimeInterval(-100 * 86400),
        staleDays: 90, now: now)
    check(reliable.recommend == "review" && reliable.staleBasis == "last_used_date",
          "闲置 App：可靠 last_used_date 超 90 天才判 review")
}

// C. Agent humanOverride、permission_denied 错误码与子项拆分建议、资产去重、PathExplorer
let extraFixtures = "/tmp/dw-selftest-extra-\(UUID().uuidString)"
let fx = URL(fileURLWithPath: extraFixtures)
do {
    let fm = FileManager.default
    let ahome = fx.appendingPathComponent("home")
    let unkDir = ahome.appendingPathComponent("my-unknown-cache")
    try fm.createDirectory(at: unkDir.appendingPathComponent("sub"), withIntermediateDirectories: true)
    try Data(repeating: 0x41, count: 65536).write(to: unkDir.appendingPathComponent("a.bin"))
    try Data(repeating: 0x42, count: 65536).write(to: unkDir.appendingPathComponent("sub/b.bin"))
    setenv("DISKWISE_HOME_SHIM", ahome.path, 1)
    let aidx = VerdictIndex(entries: loadSafetyEntries(from: _dbURL))

    do {
        _ = try await agentPlan(paths: [unkDir.path], humanOverride: false, index: aidx)
        check(false, "user_approved 缺省（严格模式）：知识库外路径单独成计划应抛 invalid_path")
    } catch AgentAPIError.invalidPath {
        check(true, "user_approved 缺省（严格模式）：知识库外路径单独成计划被拒（invalid_path，MCP 层展开逐项原因）")
    }
    // 混入假家目录下已知 safe 的 ~/.cache/whisper 验证部分被拒时 refused 明细保留
    let safeDir = ahome.appendingPathComponent(".cache/whisper")
    try fm.createDirectory(at: safeDir, withIntermediateDirectories: true)
    try Data(repeating: 0x11, count: 8192).write(to: safeDir.appendingPathComponent("c.bin"))
    let mixedPlan = try await agentPlan(paths: [safeDir.path, unkDir.path], humanOverride: false, index: aidx)
    check(mixedPlan.items.count == 1 && mixedPlan.refused.count == 1 &&
          mixedPlan.refused.first?.refusal?.rawValue == "unknown_to_knowledge_base",
          "部分被拒时计划保留 refused 明细与 unknown_to_knowledge_base 原因")

    let humanPlan = try await agentPlan(paths: [unkDir.path], humanOverride: true, index: aidx)
    check(humanPlan.items.count == 1, "user_approved=true（humanOverride）：知识库外非保护路径进计划")
    if humanPlan.items.count == 1 {
        let res = try agentExecute(planId: humanPlan.planId, index: aidx, trash: { _ in
            throw TrashError.permissionDenied("Operation not permitted (EPERM)")
        })
        let f = res.failed.first
        check(res.trashed.isEmpty && f?.reason == "permission_denied" &&
              f?.nextStep != nil && f?.detail != nil,
              "权限失败错误码为 permission_denied，并带 detail 与 next_step（实得 \(f?.reason ?? "nil")）")
        check(f?.suggestedSubpaths?.contains(unkDir.appendingPathComponent("sub").path) == true,
              "整包权限失败时给出可直接拆分子项建议（\(f?.suggestedSubpaths ?? [])）")
        check(fm.fileExists(atPath: unkDir.appendingPathComponent("a.bin").path),
              "权限失败时原文件仍在原处，未丢数据")
    }
    unsetenv("DISKWISE_HOME_SHIM")

    // 资产扫描：嵌套 roots 输入也不重复计数，total 等于各资产之和且物理字节口径成立
    let proj = fx.appendingPathComponent("proj")
    let outDir = proj.appendingPathComponent("build/out")
    try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
    try Data(repeating: 0x7F, count: 2 * 1024 * 1024).write(to: outDir.appendingPathComponent("app.bin"))
    let regen = RegenAssetScanner.scan(roots: [fx.appendingPathComponent("proj").path,
                                               proj.appendingPathComponent("build").path,
                                               outDir.path], minBytes: 1)
    let noOverlap = regen.assets.allSatisfy { a in
        regen.assets.allSatisfy { b in a.path == b.path || !b.path.hasPrefix(a.path + "/") }
    }
    check(noOverlap && regen.totalBytes == regen.assets.reduce(Int64(0), { $0 + $1.bytes }) && regen.totalBytes > 0,
          "scan_project_assets：资产两两不嵌套、total_bytes 等于各项之和（count=\(regen.assets.count), total=\(regen.totalBytes)）")

    // PathExplorer：子项归属、最大文件、创建 vs 修改口径分离
    try fm.createDirectory(at: fx.appendingPathComponent("scan/sub"), withIntermediateDirectories: true)
    let bigURL = fx.appendingPathComponent("scan/big.bin")
    let oldURL = fx.appendingPathComponent("scan/old.bin")
    try Data(repeating: 0x33, count: 4 * 1024 * 1024).write(to: bigURL)
    try Data(repeating: 0x44, count: 4096).write(to: fx.appendingPathComponent("scan/sub/small.bin"))
    try Data(repeating: 0x55, count: 3 * 1024 * 1024).write(to: oldURL)
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-45 * 86400)], ofItemAtPath: oldURL.path)
    // APFS 改 mtime 到过去会把 birthtime 一并往回拉；用 setattrlist 把创建时间单独设回此刻，
    // 造出「今天新建但内容写于 45 天前」的夹具，才能分开验 birthtime 与 mtime 两个口径。
    do {
        var al = attrlist()
        al.bitmapcount = 5
        al.commonattr = attrgroup_t(0x00000200) // ATTR_CMN_CRTIME
        let sz = MemoryLayout<attrlist>.size
        let buf = UnsafeMutableRawPointer.allocate(byteCount: sz + 16, alignment: 8)
        defer { buf.deallocate() }
        buf.initializeMemory(as: UInt8.self, repeating: 0, count: sz + 16)
        memcpy(buf, &al, sz)
        var ts = timespec(tv_sec: time(nil), tv_nsec: 0)
        withUnsafeBytes(of: &ts) { raw in buf.advanced(by: sz).copyMemory(from: raw.baseAddress!, byteCount: 16) }
        let rc = setattrlist(oldURL.path, &al, buf.advanced(by: sz), 16, 0)
        check(rc == 0, "夹具：setattrlist 成功把 old.bin 的 birthtime 设回当前时间（rc=\(rc) errno=\(errno)）")
    }
    let ps = PathExplorer.scan(path: fx.appendingPathComponent("scan").path)
    check(ps.exists && ps.files == 3 && !ps.partial, "scan_path：3 个文件全量读到且非 partial（files=\(ps.files)）")
    check(ps.largestFiles.first?.path == bigURL.path, "scan_path：largest_files 第一名是 4MB 文件")
    check(ps.children.contains { $0.name == "sub" && $0.bytes >= 4096 } &&
          ps.children.contains { $0.name == "big.bin" },
          "scan_path：children 直接子项排行含子目录大小与文件")
    check(ps.created30dBytes == ps.bytes && ps.modified30dBytes < ps.bytes,
          "scan_path：birthtime 口径含全部新建文件，mtime 口径排除 45 天前修改项（created=\(ps.created30dBytes), modified=\(ps.modified30dBytes), total=\(ps.bytes)）")
} catch {
    check(false, "新增回归测试抛错：\(error)")
    unsetenv("DISKWISE_HOME_SHIM")
}
try? FileManager.default.removeItem(at: fx)

// 软链启动（如 Homebrew /opt/homebrew/bin/diskwise）也能定位到 .app/Contents/Resources
do {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("dw-reslink-\(UUID().uuidString)", isDirectory: true)
    let macOS = root.appendingPathComponent("DiskWise.app/Contents/MacOS", isDirectory: true)
    let resDir = root.appendingPathComponent("DiskWise.app/Contents/Resources/en.lproj", isDirectory: true)
    try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
    try fm.createDirectory(at: resDir, withIntermediateDirectories: true)
    let realBin = macOS.appendingPathComponent("diskwise")
    fm.createFile(atPath: realBin.path, contents: Data([0x7f]))
    try Data("k".utf8).write(to: root.appendingPathComponent("DiskWise.app/Contents/Resources/safety_db.json"))
    try Data("en".utf8).write(to: resDir.appendingPathComponent("Localizable.strings"))
    let link = root.appendingPathComponent("bin-diskwise")
    try fm.createSymbolicLink(at: link, withDestinationURL: realBin)
    let foundDB = resourceUpwards(fromExecutable: link, name: "safety_db", ext: "json")
    check(foundDB?.path == root.appendingPathComponent("DiskWise.app/Contents/Resources/safety_db.json").path,
          "软链启动资源定位：沿真实可执行路径上溯命中 Contents/Resources/safety_db.json")
    let foundEn = resourceUpwards(fromExecutable: link, name: "Localizable", ext: "strings",
                                  subdirectory: "en.lproj")
    check(foundEn?.path == resDir.appendingPathComponent("Localizable.strings").path,
          "软链启动资源定位：en.lproj/Localizable.strings 同样命中")
    try? fm.removeItem(at: root)
}

// 新增 7 条知识库规则在真实 VerdictIndex 中命中预期 tier（纯字符串匹配，不依赖本机目录存在）
do {
    let realIdx = VerdictIndex(entries: loadSafetyEntries(from: _dbURL))
    let cases: [(String, VerdictTier)] = [
        ("~/.pub-cache", .safe),
        ("~/.qoder/plugins/cache", .redo),
        ("~/.zcode/cli/image-cache", .safe),
        ("~/Library/Application Support/Google/GoogleUpdater/crx_cache", .safe),
        ("~/Library/Caches/GoogleUpdater", .safe),
        ("~/Library/Caches/com.apple.SwiftUI.DragABCDEF", .safe),
        ("~/Library/Caches/qoder-updater", .safe),
    ]
    for (pat, expected) in cases {
        let got = realIdx.verdict(for: expandHome(pat)).tier
        check(got == expected, "知识库新规则命中：\(pat) -> \(expected.rawValue)（实测 \(got.rawValue)）")
    }
}


// MARK: - 2.4.5 大头拆解披露（what 与 tier 解耦）与 T 临时子项分级放行

do {
    // 1) T 子项严格模式拒绝（needs_human_approval），user_approved 放行，risky 仍拒；T 本体不可删
    let fm = FileManager.default
    let tmpRoot = fm.temporaryDirectory
    let tFixture = tmpRoot.appendingPathComponent("dw-selftest-t-sub-\(UUID().uuidString)")
    try? fm.createDirectory(at: tFixture.appendingPathComponent("inner"), withIntermediateDirectories: true)
    try? Data(repeating: 0x33, count: 4096).write(to: tFixture.appendingPathComponent("inner/a.log"))
    let tStateHome = "/tmp/dw-selftest-t-state-\(UUID().uuidString)"
    setenv("DISKWISE_HOME_SHIM", tStateHome, 1)
    let realIdx = VerdictIndex(entries: loadSafetyEntries(from: _dbURL))

    let expT = await agentExplain(path: tFixture.path, index: realIdx)
    check(expT.agentMayTrash == false && expT.humanMayTrash == true &&
          expT.refusal?.rawValue == "needs_human_approval" &&
          expT.what != nil && expT.whatSource == "inferred_profile",
          "T 子项画像：严格模式 needs_human_approval，human 可放行，且自带 what 解释（实得 refusal=\(expT.refusal?.rawValue ?? "nil")）")

    do {
        _ = try await agentPlan(paths: [tFixture.path], humanOverride: false, index: realIdx)
        check(false, "T 子项严格模式 plan 必须拒绝")
    } catch {
        check(true, "T 子项严格模式 plan 拒绝（仅 humanOverride 可进计划）")
    }

    let tRootExp = await agentExplain(path: tmpRoot.path, index: realIdx)
    check(tRootExp.humanMayTrash == false && tRootExp.agentMayTrash == false,
          "T 目录本体连 humanOverride 也不放行")

    let tPlan = try? await agentPlan(paths: [tFixture.path], humanOverride: true, index: realIdx)
    check(tPlan?.items.count == 1, "T 子项 user_approved=true 进计划（数量 \(tPlan?.items.count ?? -1)）")
    if let tp = tPlan {
        var trashCalls = 0
        let execRes = try? agentExecute(planId: tp.planId, index: realIdx, trash: { u in
            trashCalls += 1
            return URL(fileURLWithPath: u.path + "-fake-in-trash")
        })
        check(execRes?.trashed.count == 1 && execRes?.failed.isEmpty == true && trashCalls == 1 &&
              fm.fileExists(atPath: tFixture.path),
              "T 子项执行重校验通过并走注入的废纸篓通道（测试文件未被真删）")
    }
    unsetenv("DISKWISE_HOME_SHIM")
    try? fm.removeItem(at: tFixture)
    try? fm.removeItem(atPath: tStateHome)

    // 2) orphan_app_data 用 bundle id token 匹配中文名 App（office-raccoon ↔ com.sensetime.desktop.raccoon）
    let appsFixture = "/tmp/dw-selftest-apps-\(UUID().uuidString)"
    let appBundle = (appsFixture as NSString).appendingPathComponent("RaccoonApp.app/Contents")
    try? fm.createDirectory(atPath: appBundle, withIntermediateDirectories: true)
    let plistStr = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>com.sensetime.desktop.raccoon</string>
    <key>CFBundleDisplayName</key><string>TestRaccoon</string>
    </dict></plist>
    """
    try? plistStr.write(toFile: (appBundle as NSString).appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
    let fakeAppIdx = InstalledAppIndex(searchDirs: [appsFixture])
    check(fakeAppIdx.matchFolder("office-raccoon")?.bundleId == "com.sensetime.desktop.raccoon" &&
          AdviceScanner.isAppDataMatchedByName("office-raccoon", installedNames: [], appIndex: fakeAppIdx),
          "孤儿数据匹配：office-raccoon 通过 bundle token 认到 raccoon App，不误判卸载残留")
    check(!AdviceScanner.isAppDataMatchedByName("totally-uninstalled-xyz789", installedNames: [], appIndex: fakeAppIdx),
          "孤儿数据匹配：真正无主的目录不会被误判成已安装")

    // 3) SpaceExplainer 语义兜底：日志、项目、容器归属 App 名称
    let semLog = SpaceExplainer.quickExplain(
        path: "/Users/hangzhou/Library/Containers/com.fake.qoder/Data/Documents/logdir",
        isDir: true, bytes: 10_000_000, appIndex: fakeAppIdx)
    // com.fake.qoder is not in fakeAppIdx; create bundle-id folder for qoder test via lookup:
    let _ = semLog
    let semLog2 = SpaceExplainer.quickExplain(
        path: "/tmp/xyz/Logs", isDir: true, bytes: 10_000_000, appIndex: fakeAppIdx)
    check(semLog2.category == "logs" && semLog2.what.contains("Log"),
          "语义兜底：Logs 目录识别为 logs 并给出日志说明")

    let projFixture = "/tmp/dw-selftest-proj-\(UUID().uuidString)"
    try? fm.createDirectory(atPath: projFixture, withIntermediateDirectories: true)
    try? "{}".write(toFile: (projFixture as NSString).appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
    let semProj = SpaceExplainer.quickExplain(path: projFixture, isDir: true, bytes: 100_000_000, appIndex: fakeAppIdx)
    check(semProj.category == "project" && semProj.what.contains("project"),
          "语义兜底：带 package.json 的目录识别为源码项目（category=\(semProj.category)）")
    try? fm.removeItem(atPath: projFixture)
    try? fm.removeItem(atPath: appsFixture)

    // 4) SpaceBreakdown 单趟拆解：bytes 对账、子项不重叠、每节点有 what，叶子也有 topContents
    let sbRoot = "/tmp/dw-selftest-sb-\(UUID().uuidString)"
    let sbURL = URL(fileURLWithPath: sbRoot)
    try? fm.createDirectory(at: sbURL.appendingPathComponent("videos"), withIntermediateDirectories: true)
    try? fm.createDirectory(at: sbURL.appendingPathComponent("data/logs"), withIntermediateDirectories: true)
    try? fm.createDirectory(at: sbURL.appendingPathComponent("build"), withIntermediateDirectories: true)
    try? Data(count: 300_000).write(to: sbURL.appendingPathComponent("videos/a.mp4"))
    try? Data(count: 250_000).write(to: sbURL.appendingPathComponent("data/logs/x.log"))
    try? Data(count: 200_000).write(to: sbURL.appendingPathComponent("build/b.bin"))
    let sbIdx = VerdictIndex(entries: loadSafetyEntries(from: _dbURL))
    let sbRes = SpaceBreakdown.scanLocation(path: sbRoot, maxDepth: 4, childMinBytes: 1_000, index: sbIdx)
    check(sbRes.scan.bytes > 0 && sbRes.node.bytes == sbRes.scan.bytes && sbRes.node.files == 3,
          "SpaceBreakdown 对账：node.bytes == DirScan.bytes（\(sbRes.node.bytes)）且 files 计数一致（\(sbRes.node.files)）")
    var overlapOK = true
    var allWhatOK = true
    func walkCheck(_ n: SpaceBreakdownNode) {
        let cp = n.children.map { $0.path }
        if Set(cp).count != cp.count { overlapOK = false }
        for c in n.children {
            if n.path == c.path || c.path.hasPrefix(n.path + "/") == false { overlapOK = false }
            if c.bytes > n.bytes { overlapOK = false }
        }
        let sumC = n.children.reduce(Int64(0)) { $0 + $1.bytes }
        if sumC > n.bytes { overlapOK = false }
        if n.what.isEmpty || n.category.isEmpty || n.tier.isEmpty { allWhatOK = false }
        for c in n.children { walkCheck(c) }
    }
    walkCheck(sbRes.node)
    check(overlapOK, "SpaceBreakdown 树：所有同级子项互不重叠、sum(children) <= parent.bytes")
    check(allWhatOK && !sbRes.node.children.isEmpty &&
          sbRes.node.children.contains(where: { !$0.topContents.isEmpty || $0.bytes > 0 }),
          "SpaceBreakdown 节点全部带非空 what/category/tier，且一级子项按大小展开")
    let vidsNode = sbRes.node.children.first { $0.name == "videos" }
    check(vidsNode?.what.contains("video") == true || vidsNode?.topContents.isEmpty == false,
          "SpaceBreakdown 内容画像：videos 子目录解释里体现 video 或子项构成（\(vidsNode?.what ?? "nil")）")
    // 4b) 模拟器 device.plist 解析与 /private 语义
    let simUDID = sbRoot + "/CoreSimulator/Devices/TEST-UDID-0001"
    try? fm.createDirectory(atPath: simUDID, withIntermediateDirectories: true)
    try? NSDictionary(dictionary: ["name": "iPhone 18 Pro Max", "state": NSNumber(value: 3)])
        .write(toFile: simUDID + "/device.plist", atomically: true)
    let simLbl = SpaceExplainer.simulatorDeviceLabel(path: simUDID)
    check(simLbl?.name == "iPhone 18 Pro Max" && simLbl?.state == "booted/running",
          "模拟器画像：device.plist 解析出机型与运行状态（\(String(describing: simLbl))）")
    check(SpaceExplainer.quickExplain(path: "/private", isDir: true, bytes: 100).category == "system_temp",
          "语义兜底：/private 识别为 macOS 运行时/临时存储而非普通文件夹")
    // 4c) ownerApp 不得把桌面父目录误认成 bundle id 后缀（如 ai.opencode.desktop）
    let fakeAppsRoot = sbRoot + "/fakeapps"
    let ocAppInfo = fakeAppsRoot + "/OpenCode.app/Contents"
    try? fm.createDirectory(atPath: ocAppInfo, withIntermediateDirectories: true)
    try? NSDictionary(dictionary: ["CFBundleIdentifier": "ai.opencode.desktop", "CFBundleName": "OpenCode"])
        .write(toFile: ocAppInfo + "/Info.plist", atomically: true)
    let fakeIdx = InstalledAppIndex(searchDirs: [fakeAppsRoot])
    check(fakeIdx.ownerApp(forPath: "/Users/someone/Desktop/天道") == nil,
          "App 归属：桌面文件夹不再因 .desktop 后缀误判为 OpenCode")
    check(fakeIdx.ownerApp(forPath: "/Users/someone/Library/Containers/ai.opencode.desktop/Data")?.bundleId == "ai.opencode.desktop",
          "App 归属：真正的容器 bundle id 仍准确命中对应 App")
    // 4d) 过道目录折叠与原子单元不展开时，树依然互不重叠、sum(children) <= parent.bytes
    let appDir = sbRoot + "/BigDemo.app/Contents"
    try? fm.createDirectory(atPath: appDir, withIntermediateDirectories: true)
    try? Data(repeating: 0x55, count: 800_000).write(to: URL(fileURLWithPath: appDir + "/huge.bin"))
    let deepRes = SpaceBreakdown.scanLocation(path: sbRoot, maxDepth: 6, childMinBytes: 10_000, index: sbIdx)
    overlapOK = true
    walkCheck(deepRes.node)
    var appLeaked = false
    func checkNoAppInside(_ n: SpaceBreakdownNode) {
        if n.path.contains("BigDemo.app/") { appLeaked = true }
        for c in n.children { checkNoAppInside(c) }
    }
    checkNoAppInside(deepRes.node)
    check(overlapOK && !appLeaked && deepRes.node.bytes == deepRes.scan.bytes,
          "SpaceBreakdown 折叠与 .app 叶子约束下：非重叠、sum<=parent、总量对账通过")
    try? fm.removeItem(atPath: sbRoot)

    // 5) PathExplorer 子项带 what/tier
    let peR = PathExplorer.scan(path: sbRoot + "-nonexistent", topFilesLimit: 5)
    check(peR.exists == false, "PathExplorer 不存在路径照常报错")
} catch {
    check(false, "2.4.5 新自检出现未预期错误：\(error.localizedDescription)")
}

// 6) 2.4.5 新增知识库规则命中（纯字符串匹配）
do {
    let realIdx2 = VerdictIndex(entries: loadSafetyEntries(from: _dbURL))
    let csPat = "/var/folders/yw/abc123/X/com.google.Chrome.code_sign_clone"
    let csV = realIdx2.verdict(for: csPat)
    check(csV.tier == .safe && csV.exact, "新知识库：/var/folders/*/X/code_sign_clone 判为 safe exact（实得 \(csV.tier.rawValue)）")
    let iqPath = expandHome("~/Library/Containers/com.iqiyi.player/Data/Documents/logdir")
    let iqV = realIdx2.verdict(for: iqPath)
    check(iqV.tier == .safe && iqV.exact, "新知识库：爱奇艺 logdir 判为 safe exact（实得 \(iqV.tier.rawValue)）")
}


// ── 2.4.5 APFS 克隆共享物理块与真实可回收量验证（clonefile + getattrlist + statfs） ──
do {
    let cpRoot = "/tmp/dw-clone-selftest-\(UUID().uuidString)"
    try? fm.createDirectory(atPath: cpRoot + "/d1", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: cpRoot + "/d2", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: cpRoot + "/both", withIntermediateDirectories: true)

    let chunk = 1 << 20
    let bytes32 = (0..<chunk).map { UInt8(($0 * 19 + 5) & 0xff) }
    func writeMB(_ path: String, _ mb: Int) {
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        if fd >= 0 {
            bytes32.withUnsafeBytes { ptr in
                for _ in 0..<mb { _ = write(fd, ptr.baseAddress, chunk) }
            }
            close(fd)
        }
    }

    writeMB(cpRoot + "/d1/a.bin", 32)
    let clR = (cpRoot + "/d1/a.bin").withCString { src in
        (cpRoot + "/d2/b.bin").withCString { dst in clonefile(src, dst, 0) }
    }
    check(clR == 0, "克隆测试夹具：clonefile 创建成功")

    writeMB(cpRoot + "/both/orig.bin", 32)
    _ = (cpRoot + "/both/orig.bin").withCString { src in
        (cpRoot + "/both/copy.bin").withCString { dst in clonefile(src, dst, 0) }
    }

    let d2Est = measureReclaimEstimate(atPath: cpRoot + "/d2")
    check(d2Est.grossBytes >= 32_000_000 && d2Est.reclaimBytes < 1_000_000,
          "克隆物理测算：组外仍有引用的克隆目录名义 32MB、实际独占/预计释放接近 0（gross=\(d2Est.grossBytes), reclaim=\(d2Est.reclaimBytes)）")

    let bothEst = measureReclaimEstimate(atPath: cpRoot + "/both")
    // orig + its clone physically store ONE 32MB block; deleting both references frees that single 32MB block.
    check(bothEst.reclaimBytes > 30_000_000 && bothEst.reclaimBytes < 36_000_000,
          "克隆物理测算：同组两个克隆物理上只占一份 32MB 块，整组删除预测释放一份而非两份（reclaim=\(bothEst.reclaimBytes)）")

    let sbIdx2 = VerdictIndex(entries: loadSafetyEntries(from: _dbURL))
    let locRes = SpaceBreakdown.scanLocation(path: cpRoot, maxDepth: 3, childMinBytes: 1_000_000, index: sbIdx2)
    check(locRes.node.reclaimBytes <= locRes.node.bytes && locRes.node.sharedCloneBytes >= 30_000_000,
          "SpaceBreakdown 节点输出 clone 修正后的 reclaim_bytes 与 shared_clone_bytes")

    var reclaimOrderOK = true
    func checkReclaimOrder(_ n: SpaceBreakdownNode) {
        let kidSum = n.children.reduce(Int64(0)) { $0 + $1.reclaimBytes }
        if !n.children.isEmpty && kidSum > n.reclaimBytes + 1024 { reclaimOrderOK = false }
        for c in n.children { checkReclaimOrder(c) }
    }
    checkReclaimOrder(locRes.node)
    check(reclaimOrderOK, "SpaceBreakdown reclaim_bytes 满足 sum(children) <= parent 非重叠约束")

    let homeShim = "/tmp/dw-clone-home-\(UUID().uuidString)"
    setenv("DISKWISE_HOME_SHIM", homeShim, 1)
    let expClone = await agentExplain(path: cpRoot + "/d2/b.bin")
    unsetenv("DISKWISE_HOME_SHIM")
    check(expClone.reclaimBytes != nil && (expClone.reclaimBytes ?? Int64.max) < expClone.bytes,
          "agentExplain 返回 reclaim_bytes 且低于克隆文件名义大小")

    func freeBytes() -> Int64 {
        var st = statfs()
        _ = statfs(cpRoot, &st)
        return Int64(st.f_bavail) * Int64(st.f_bsize)
    }
    let f0 = freeBytes()
    try? fm.removeItem(atPath: cpRoot + "/d2/b.bin")
    let f1 = freeBytes()
    try? fm.removeItem(atPath: cpRoot + "/d1/a.bin")
    let f2 = freeBytes()
    check(f1 - f0 < 4_000_000 && f2 - f1 > 25_000_000,
          "克隆物理测算经 statfs 实测闭环：删单克隆几乎不释放，再删最后一个引用才释放 32MB（Δ1=\(f1-f0), Δ2=\(f2-f1)）")

    let fb0 = freeBytes()
    try? fm.removeItem(atPath: cpRoot + "/both")
    let fb1 = freeBytes()
    check(fb1 - fb0 > 28_000_000 && fb1 - fb0 < 36_000_000,
          "statfs 实测删除同组双克隆目录：真实释放恰为一份共享块 32MB（Δ=\(fb1 - fb0)）")

    try? fm.removeItem(atPath: cpRoot)
    try? fm.removeItem(atPath: homeShim)
}

print(failures == 0 ? "ALL PASS" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
