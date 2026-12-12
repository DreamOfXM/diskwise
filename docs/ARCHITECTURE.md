# DiskWise · 架构与约定

> 一句话：macOS 磁盘清理工具，SwiftUI 原生重写——不依赖 Python、不起本地服务、无端口，双击即用。
>
> **English.** A native SwiftUI disk cleaner for macOS: no Python, no local server, no ports.
> Everything you delete goes to the Trash and can be undone. This document describes the module
> layout, the three hard constraints (one delete path, protected paths, Finder-only empty),
> the theming engine, the localization pipeline, and the build/release commands.

---

## 1. 目录结构

```
diskwise/
├── Package.swift                  # SPM，tools 5.9，macOS 13+，五个 target（Core / App / CLI / SelfTest / ScanBench）
├── Sources/
│   ├── DiskCleaner/               # App 层（UI + 打包资源）
│   │   ├── DiskCleanerApp.swift   # 入口、侧边栏、ScanStore（13 个模型）、AppStore（跳转 + 返回历史 + 撤销栈）
│   │   ├── Product.swift          # 品牌常量 + 反馈入口 Contact + 编译期开关 Channel（isAppStore / showsPricing）
│   │   ├── L10n.swift             # L() / LF() / cnt()：中文原文即 key，10 种界面语言
│   │   ├── HomeGrant.swift        # 商店版首启授权：NSOpenPanel + 授权页（Core 不含 AppKit，所以在这层）
│   │   ├── Prefs.swift            # 用户偏好与一次性状态（菜单栏、开机启动、总览读法、声音、首屏、清理说明）
│   │   ├── MenuBar.swift          # 菜单栏常驻卷余量读数
│   │   ├── Sound.swift            # 启动离线合成 PCM 的交互音效引擎
│   │   ├── EscapeTap.swift        # Esc 撤下膛监听
│   │   ├── SnapshotMode.swift     # 截图与连拍模式（DISKWISE_* 环境变量驱动，README 用图靠它）
│   │   ├── PerfProbe.swift        # 性能探针（DISKWISE_PERF 启用）
│   │   ├── Theme/                 # ★皮肤与环形绘制引擎：
│   │   │   ├── Theme.swift        #   纯数据类型：Theme / ThemePalette / 结构化 token / Environment key
│   │   │   ├── SkinCatalog.swift  #   加载 Resources/skins.json（6 套皮肤），加皮肤只改 JSON
│   │   │   ├── ThemeManager.swift #   单例：持久化 + 试穿 + canUse/unlock
│   │   │   ├── BrandIcons.swift   #   命令行工具官方品牌标映射与 BrandTile
│   │   │   ├── RingStyle.swift    #   环形材质配方（standard / crystal）
│   │   │   ├── RingLayers.swift   #   环形绘制层与 Core Animation 永续动画
│   │   │   ├── RingEdgeLights.swift # 环上扫描线框与能量流亮丝
│   │   │   └── Components.swift   #   自绘组件库：卡片/按钮/徽章/环形仪表/背景/图标块
│   │   ├── Views/                 # 20 个页面与交互文件（含 SharedViews / TrashFlight / ReclaimFX / PreviewHold 等）
│   │   └── Resources/
│   │       ├── safety_db.json     # 缓存知识库（80 条，路径写成 ~ 可移植格式）
│   │       ├── skins.json         # 6 套皮肤数据定义
│   │       ├── BrandIcons/        # 品牌标 1x / @2x PNG
│   │       ├── zh-Hans.lproj/InfoPlist.strings  # 简体无 Localizable.strings，中文原文即 key
│   │       └── {en,zh-Hant,ja,ko,de,es,fr,ru,pt-BR}.lproj/Localizable.strings  # 9 张译文表
│   ├── DiskCleanerCore/           # 无 UI 纯逻辑（跨 target 符号必须 public）
│   │   ├── HomeAccess.swift       # ★家目录唯一入口：真实家目录、是否沙盒、授权书签（见 4.7）
│   │   ├── Models.swift           # 知识库解析、路径展开、保护/可删规则、十进制容量与分摊、去嵌套合计
│   │   ├── Scanner.swift          # 占盘统计（st_blocks×512）、dirLevel、通配展开、卷账、trashItem/untrash、访达清空
│   │   ├── Verdict.swift          # ★知识库判词：从目录反查「这是什么、删了要付什么代价」（见 4.10）
│   │   ├── NavStack.swift         # ★导航历史：返回靠的那本账，去重与截断规则（见 4.6）
│   │   ├── ScanScope.swift        # ★扫描范围：用户区 / 整盘的根清单、系统白名单、卷号（见 4.8）
│   │   ├── ScanProgress.swift     # 扫描期实时读数与预列站点表
│   │   ├── RingGeometry.swift     # 环形分段弧与命中判定（GaugeLayout / RadialGaugeLayout）
│   │   ├── CostLedger.swift       # 总览「按代价」四类账本（free / redo / irreversible / off）
│   │   ├── ScanJobs.swift         # 遍历、重复检测、卸载残留、分块流式 node_modules、容器运行时、模拟器
│   │   ├── Uninstall.swift        # 已装 App 盘点、签名 Team ID 与强匹配数据认领（卸载页 / 残留页共用盘点）
│   │   ├── Advice.swift           # 「该清了」只读建议层（四档判词 + 时间出处 + 阻塞原因）
│   │   ├── RegenAssets.swift      # 项目内可再生资产只读盘点（模型权重、依赖、构建产物等）
│   │   ├── SignatureScan.swift    # 引擎自管缓存签名发现（HF 模型仓、散装权重、更新器缓存）
│   │   ├── AgentAPI.swift         # ★Agent 通道核心：判定管线、plan/execute/undo/history 与 operations.jsonl（见 4.11）
│   │   ├── AgentClientRecipes.swift # 8 家 MCP 客户端配置片段生成与名称识别
│   │   ├── AgentLedger.swift      # AI Agent 页数据层：操作日志统计、撤销清点、包内 CLI 实测
│   │   ├── Categories.swift       # 诊断转储结构匹配规则与只读观察报告
│   │   ├── Velocity.swift         # 诊断转储 SQLite 快照与两档流速徽标
│   │   ├── Probe.swift            # 崩溃转储 64 KB 文件头内容探针（默认关闭）与归属判定
│   │   └── Retention.swift        # 崩溃转储保留策略与纯计算修剪计划（手动执行）
│   ├── DiskWiseCLI/               # 随直装包分发的 diskwise CLI 与 stdio MCP 服务（商店版不带）
│   │   ├── main.swift             # 12 个子命令入口与退出码约定
│   │   ├── MCPServer.swift        # stdio JSON-RPC 2.0 MCP 服务（13 个工具）
│   │   ├── Output.swift           # 表格与 JSON 输出（stdout 只放结果、日志走 stderr）
│   │   └── SizeArg.swift          # 十进制大小参数解析
│   ├── SelfTest/main.swift        # 全量逻辑自检（没有 XCTest 环境时的替代，见 §3）
│   └── ScanBench/main.swift       # 开发用 node_modules 扫描基准（不进发布产物）
├── build_app/
│   ├── build.sh                   # 七步：对账 → 图标 → 编译自检 → 组装 .app → 签名 → DMG/.pkg → 公证
│   │                              #   两个渠道两张证书：CHANNEL=oss 找 Developer ID，appstore 找 Apple Distribution
│   ├── entitlements.plist         # 直链版：刻意一条都不给
│   ├── entitlements-appstore.plist # 商店版：沙盒 + 用户选择读写（+ 一条实测不生效的访达自动化）
│   ├── l10n_tool.swift            # 多语言覆盖率对账：缺译文 / 占位符不匹配 / Int 喂给 %@ 都拦下
│   ├── make_icon.swift            # App 图标参数化生成（CoreGraphics 画一环开口霓虹管 + 环心桶）
│   ├── make_demo_home.sh          # 造一棵演示用假家目录，给截图和界面自查用
│   └── make_safety_doc.py         # 由 safety_db.json 重新生成 docs/safe-to-delete.md
├── Casks/
│   └── diskwise.rb                # Homebrew cask：pin 当前 release 的 dmg 与 sha256，bump 见 docs/homebrew.md
├── docs/
│   ├── ARCHITECTURE.md            # 本文件
│   ├── AGENTS-CLI.md              # Agent 通道对外契约：安全模型、CLI 命令、8 家客户端配置与 MCP 工具表
│   ├── DESIGN.md                  # 两条跨皮肤铁律 + 皮肤阵容与配色语义 + 文案语气
│   ├── PRIVACY.md                 # 零收集声明（中英双语），对外文本以它为唯一口径；商店隐私链接指向此路径，勿改名勿挪走
│   ├── homebrew.md                # cask 怎么装、怎么 bump、装完怎么自检
│   ├── safe-to-delete.md          # 由 safety_db.json 生成的知识库速查表（勿手改）
│   └── screenshots/               # README 用图（中英 × 多皮肤，由 SnapshotMode 拍出）
├── website/                       # 官网（React + Vite + TanStack Router，静态预渲染部署到 GitHub Pages）
├── README.md                      # 英文首页（唯一真源；另有 zh-CN / ja / ko 三份译文）
├── CONTRIBUTING.md                # 安全铁律 + 知识库怎么加条目 + 翻译规矩
└── LICENSE                        # Apache-2.0
```

---

## 2. 环境要求

- macOS 13+。发布包是通用二进制（arm64 + x86_64 两个切片），本机开发只用 arm64 也够；
  要出发布那份就 `ARCH=universal bash build_app/build.sh`
- **只需要 Xcode 命令行工具，不需要完整 Xcode**（`xcodebuild` 不可用是正常的）
- CLT 里**没有 XCTest**，所以没有 `swift test`——回归靠独立的 `SelfTest` target

## 3. 常用命令（都在项目根目录执行）

```bash
swift build                  # debug 编译
swift run SelfTest           # ★全量逻辑自检，全绿是打包前提
swift run DiskCleaner        # 直跑 App（调试用）

swift build_app/l10n_tool.swift check      # 各语言覆盖率对账（build.sh 会自动跑）
bash build_app/build.sh      # 完整打包：对账 → 编译 → 自检 → .app → 签名 → DMG + SHA256
                             # 商店版（进沙盒 + 出 .pkg）：CHANNEL=appstore ARCH=universal bash build_app/build.sh

# 演示数据 + 截图（README 的图就是这么来的，不需要录屏权限）
# DISKWISE_ONLY=overview,dup 只拍某几页；DISKWISE_WIN=1280x920 换画幅（皮肤页那种长页，
#   窗口得整扇放得下屏幕，超出屏幕的那一截拍不到）
# DISKWISE_DRILL='~/Library' 拍完总览再摊开那一行的下一级（补一张 01-overview-drill.png）
# DISKWISE_FLIGHT=0.5 把「搬进废纸篓」那枚筹码钉在行程一半处（0 = 刚离开环心 / 0.5 = 抛到最高 /
#   1 = 已落进废纸篓那一格）。它整个 0.62 秒都在动，静帧判定等不到它停下来——同 RING_GLINT
# DISKWISE_BACK=1 配 DISKWISE_ONLY=big DISKWISE_BIGDRILL=… 时，大文件页那张先按「从总览深挖过来」
#   把导航历史铺成两站（顶上那颗「返回」才会画出来），拍完再真按一次，补一张 *-back.png
# DISKWISE_DEMO_USAGE=96:16 把盘容量钉死（仅假家目录生效）。不带也行——假家目录一定自带
#   兜底容量，绝不读真盘；这组数就是跟 make_demo_home.sh 那棵树相配的那一档
bash build_app/make_demo_home.sh /tmp/DiskWiseDemoHome
DISKWISE_HOME_SHIM=/tmp/DiskWiseDemoHome DISKWISE_SHOTS=/tmp/shots \
  DISKWISE_DEMO_USAGE=96:16 \
  DISKWISE_SKIN=dawn ./build_app/DiskWise.app/Contents/MacOS/DiskCleaner -diskcleaner.language en
```

发版流程：`SelfTest 全绿 → build.sh → 记下 DMG 的 SHA256 → 传 GitHub Releases`。

---

## 4. 架构要点（改代码前必读）

### 4.1 分层与资源加载

- `DiskCleanerCore` 是纯逻辑库（不依赖 SwiftUI；`Scanner.swift` 用到 AppKit 的 NSWorkspace / NSAppleScript）。跨层符号必须标 `public`——SPM 多 target 下 `internal` 默认不可见。
- **禁止使用 `Bundle.module`。** SPM 生成的 resource accessor 只在 `.app` 根目录找 `<Target>_<Target>.bundle`，找不到就回退到构建机绝对路径——那等于只有开发者自己的机器能用，还会把个人路径烧进发布二进制。
  规矩：`Package.swift` 里 `exclude: ["Resources"]`，资源由 `build.sh` 平铺拷进 `Contents/Resources`，运行时走 `Bundle.main`；`swift run` 的裸二进制靠包根目录相对路径兜底。`build.sh` 有存在性断言，漏拷直接构建失败。

### 4.2 皮肤引擎 v2

- `Theme` 是纯数据，但**不只颜色**：`face`（圆体/衬线/几何）、`elevation`（浮起/描边/玻璃）、`backdrop`（纯色/渐变/极光/宣纸纹）、`metric`（圆角/行高/间距）、`motion`（动效签名）、`tileShape` + `tileStrategy`（图标块形状与取色策略）。进阶皮肤靠这些**结构差异**立住，只换色的皮肤没有存在必要。
- 注入走 Environment：App 根 `.themed(themeManager.effective)`，视图里 `@Environment(\.theme) private var theme`。不要用 `.id("skin-…")` 强制重建子树——那样每换一次肤就把全盘扫描重跑一遍。
- 视图层只准引用 `theme.*`，禁止手写色值、禁止用系统控件色。
- `ThemeManager` 单例（刻意不标 `@MainActor`）。持久化三个键：`diskcleaner.theme.id` / `diskcleaner.theme.premium.unlocked` / `diskcleaner.theme.forcedScheme`。
- 现有 6 套定义在 `Sources/DiskCleaner/Resources/skins.json`（由 `Theme/SkinCatalog.swift` 解析，数组顺序即展示顺序）：`dawn` 晨雾（默认）· `graphite` 石墨 · `mint` 薄荷 · `midnight` 极夜黑金 · `aurora` 极光玻璃 · `inkwash` 水墨宣纸。加一套只需往 JSON 追加对象，不用写 Swift 代码。
- 试穿 `startTrying/stopTrying` 只改 `effective`，不写偏好，切走即还原。
- `Channel.showsPricing`（`Product.swift`）是编译期常量，两个渠道都是 false：六套皮肤一律可用，不渲染分区标题、试穿横幅和 `PaywallSheet`。此时「这套皮肤能不能用」只由 `ThemeManager.canUse` / `unlock` 两处判定，视图不感知开关。`-DAPPSTORE` 与它是两回事，只决定沙盒、签名身份和产物格式（见 4.7）。
- `palette.chart` 约定：**下标 4 恒为兜底色**，必须是整套里最弱的一支（灰 / 低饱和）——总览环形的
  「其他已统计」用它，那一段可以很大，抢色就把前三名的柱子糊了。「没量到」用 `inkTertiary`，
  因为它不是量出来的东西，不该占一个真实色相。
- macOS 13 的 `ScrollView` 会把**内容的完整高度**当成自己的理想尺寸上报。页面里再套 `ScrollView`/`List`，detail 列会胀到一千多磅、整页被顶出窗口。规矩：**每页只有一个滚动容器**，列表行用 `LazyVStack` 自绘卡片。

### 4.3 安全铁律（产品立身之本，任何需求不得违反）

- 全 App 唯一删除路径是 `trashItem()`（`FileManager.trashItem`，只进废纸篓）；
- `isProtected()` 路径（家目录本体、`~/Library` 等）整体不可删，里面的子项可以；
- `isDeletable()` 划出能动手的位置（家目录 + 装 App 的目录）。整盘扫描会把系统区摆上列表，
  但那些行只算账不伸手：勾选框锁死、带「系统区」标记，展开还有一句为什么不动它（见 4.8）；
- 清空废纸篓永远由访达执行，本工具不自己永久删除。非沙盒版用 AppleScript 请访达清空
  （`emptyTrashViaFinder`）；商店沙盒版实测发往访达的事件被系统直接掐掉（`appleeventsd`
  记 `deny appleevent-send`，连自动化授权框都不弹），所以那颗按钮在沙盒版是
  「在访达中清空」——打开废纸篓窗口，由用户在访达里按 ⌘⇧⌫ 确认；
- Docker 占用页只读不删（镜像/卷活在虚拟盘里，没有独立路径，只指路）。页头那个「共 X」只加**一行一个运行时的磁盘实占**；`docker system df` 那四段和镜像明细是引擎自己报的逻辑大小，同屏相加就是把同一段字节数两遍（实测一台机器：四段相加 38.4 GB，那块磁盘实占 22.8 GB）。

### 4.4 多语言（i18n）

- **中文原文就是 key**：视图里写 `L("正在比对…")`，各语言在自己那份 `<code>.lproj/Localizable.strings` 里给值。
- 简体中文没有词表——读 key 本身就是简体渲染，所以 `zh-Hans.lproj` 里只有 `InfoPlist.strings`。目前九张表：
  `en`、`zh-Hant`、`ja`、`ko`、`de`、`es`、`fr`、`ru`、`pt-BR`。漏译只会静默退回中文，所以覆盖率靠工具卡。
- 语言靠目录发现，没有注册表：加一份 `<code>.lproj/Localizable.strings`、`AppLanguage` 里加一个 case，就是全部接线。
- `LF()` 带 `%@` / `%1$@` 参数；`cnt(n, "个文件")` 处理量词变形（英德西法巴葡分单复数、俄语多一档 2–4 的少数形、日韩不分），`measureGap()` 决定数词与量词之间要不要空格（拉丁西里尔要，韩语不要）；`errList()` 拼多条失败原因。
- ⚠️ `String(format:)` 的 `%@` 只接受对象：直接把 `Int` 喂给 `%@` 是 `EXC_BAD_ACCESS`，debug 跑不崩、英文界面一点就崩。`l10n_tool.swift` 会把这种写法拦成构建失败。
- 位置参数两侧的 `%1$@` / `%2$@` 集合必须一致，工具同样会查。
- ⚠️ **一条串里不能混用带序号和不带序号的参数**：写了 `%1$d` 就不许再有 `%@`。这种串解析时直接
  `EXC_BAD_ACCESS`，而且只在走到那条分支时才炸——当时总览那句「展开其余 N 处」（那颗按钮现已收进
  就地摊开的明细）就是这么躲过演示树、崩在真机上的。`l10n_tool.swift check` 现在把这条也拦下来（key 和译文各查一遍）。
- 切语言**当次生效**：`L10n.apply()` 换掉 `active` 与词表，`AppStore.setLanguage` 再发布一次选择状态让整棵树重画。
  只写 `AppleLanguages` 是不够的——那只影响下次启动，而商店版不允许自己起子进程重启。
  选「自动」用的是启动那一刻的系统语言快照（`systemResolved`），本会话写进的覆盖不会让「自动」在运行中变卦。
- 品牌名不进词表：`Product.name` 在任何语言里都写作 DiskWise。bundle id 保持 `com.dreamofxm.diskcleaner`——它是钥匙串、自动化授权、UserDefaults 的锚点，改名等于让老用户的授权和购买记录作废。

### 4.5 演示数据与截图

- `homeDir()` 是家目录的唯一入口。设了 `DISKWISE_HOME_SHIM` 就整棵树换到演示目录（`applicationsDir()` 跟着搬进演示树），扫描、统计、废纸篓全在假树里跑。
- 为什么不用真家目录截图：总览页会把 `~/Desktop`、`~/Documents` 连同体积原样晒出去，那是隐私不是演示。
- `make_demo_home.sh` 只写零 + 给每个文件首字节盖唯一标记（块分配是真的，内容哈希又是唯一的，不会被误判成一整组重复）；`dup()` 才用 `cp` 造真正的逐字节副本。脚本从不删任何东西，重跑幂等。
- `SnapshotMode.swift` 开一扇真窗口逐页出图。主路径是问窗口服务器要这一扇窗的合成像素（`CGWindowListCreateImage` 配 `optionIncludingWindow`，只取自己那一张，别的窗口压上来也混不进去，所以不需要录屏权限）。**侧边栏非走这条路不可**：它的列表由 `_NSCoreHostingView` 画，像素只存在于服务器端那份合成里，离线 `layer.render(in:)` 拍出来是一片纯白（导航项全丢，还不报错）。问不到才退回离线画 layer 树，那条路径下系统材质（`NSVisualEffectView` 那一类）会成一条黑带，拍之前得先摘掉。
- `DISKWISE_DRILL='~/Library'`：拍完总览再往那一行上走一次「就地摊开下一级」，补一张 `01-overview-drill.png`。
  它调的就是行上那颗箭头调的同一个方法（经 `AppStore.overviewDrill` 递进去，读完即清空），不是为截图另画的假界面。
  为什么要这条：**锁屏状态下 AX 点不动按钮**，而展开态恰恰是这屏最需要留证的部分。
- `DISKWISE_JUMP=rest|restnote|gap|<某行完整路径>`：把总览那一格就地摊开，补 `01-overview-jump.png`——
  `rest` 摊「其他已统计」（它名下的那些行，加上尾巴那句逐段对账），`gap` 摊「没量到」（卷账逐块点名），
  给完整路径就摊那个目录的下一级；`restnote` 是 `rest` 的旧名，现在两者指同一处。
  走的是行首那颗 `▸` 的同一条路径（`openDrill`），所以这一张连带把**下钻态本身**也拍了出来：环收成
  132 pt 的参照盘、明细顶到环原来那半幅的位置。
  这两个钩子合起来才拍得到「摊开后的下一级 + 那几行总账」——它们只在点开之后存在，
  而这两处正是「其他已统计那块弧到底回答了没有」的证据所在。
- `DISKWISE_DRILLDIR='/tmp/DiskWiseDemoHome/Library'`：下钻页（`14-folder-drill`）从哪一层进去。不写就落在「还没选文件夹」那屏——那一屏本身也要留证，所以没给默认值。写落点、不切页：切页会把这一趟的画幅换掉，后面每张图就都比 01 矮一截。
- `DISKWISE_DRILL_INTO=1`：下钻页第一层量完自动钻第一个子目录一次，好让出的图里能看见面包屑和「深一层」。走的是行上那颗箭头调的同一条 `into`。
- `DISKWISE_ONLY=<页名,…>` 的口令与页名**两边都转小写**再比；对不上的口令会把可用页名一并打到 stderr（这条是补的：以前 `folderDrill` 这种带大写的页名永远对不上，而失败是静默的，拍图的人只会以为自家敲错了）。
- 演示树拍不到的东西别当 bug 查，也别拿演示图宣称验过了：热点封顶 20 行，假树只有 16 个够格的目录，
  所以「其他已统计」摊开后第 20 名之外的那几行、以及里面混着标「只能看」的那一堆，只有真机能拍到
  （整盘档下 `/Library`、`/usr/local` 这些都在家目录之外）。同理，可清除空间在演示树里恒为 0，环形就不画那条弧。

### 4.6 页面状态与跨页跳转

- **扫描结果是 App 级状态，不是视图状态**。侧边栏是 `switch` 切分支，页面视图随导航销毁——所以模型
  一旦写成 `@StateObject`，每切一次 tab 就把全盘遍历重跑一遍（切来切去卡的就是这个）。十三个扫描与状态页的
  模型（`overview / big / old / dup / nodemodules / docker / advice / caches / devcache / orphans / uninstall / folderDrill / diagnostics`）现在统归 `ScanStore`（`DiskCleanerApp.swift`，由 `ContentView` 持有）所有，页面只接 `@ObservedObject var model`。
- 因此每页的规矩是：**首次进入自动扫一次**（`if !model.started`），结果留下；之后再进来直接用缓存；
  要新结果由用户点工具条右侧的 `ScanControl`（扫描中是「停止」，扫完是「重新扫描」）。
  **离开页面不再取消任务**——取消了结果就作废，下次进来还是重跑，等于白折腾。
- 遍历的内存上界在 `walkFiles`：`top` 只保留最大的前 N 条（攒到 4N 收缩一次），`olderThan` 把日期过滤
  下推进遍历。命中总数走 `WalkResult.matched`，所以「共扫到 N 个文件」的口径不因为截断而变。
  大文件页的「前 N」因此不重扫：候选集（≤200）留着，`applyLimit()` 只重切显示，勾选按下标写回。
- 删完不重扫：大文件 / 重复 / node_modules 三页改为就地剔除已消失的条目。整库重哈希留给用户主动点。
- `AppStore.jumpTo` + `bigScanDir`：总览点「深挖」→ 大文件页带定向范围扫描，一次性消费。
- **返回**：`AppStore` 里另有一本导航历史（`NavStack<NavStop>`），**栈顶就是此刻这一屏**；
  窗口顶上那颗「返回」（`BackButton`，栈空即消失）按的就是它。每一站记两截——哪一页 ＋
  页内落在哪一层，所以从文件夹详情页退出来落回刚才那一层目录，而不是这一页的入口。

  两种入口分得很清楚，这条界线就是「返回」的边界：

  - **「根」入口**（侧栏点页、⌘,、面包屑首格「空间总览」）走 `resetNav(to:)`：历史压成
    只有这一站，返回按钮随即消失。点侧栏是在重新挑目的地，不是往下走一步。
  - **内容跳转**（深挖、点文件夹名、「查看所在文件夹」、下钻页里进一层 / 「上一级」）走
    `arrive(_:)`：一步步都记得住，返回能按着一路退回去。

  两个必须守住的细节，都由 `SelfTest` 钉住：

  1. `arrive` 对**去过的地方**是「回到那一站、把它后面的整段丢掉」，不是追加。下钻页按
     「上一级」时父目录本来就在历史里，追加的话历史会变成「…父、子、父」，按返回又跳回
     子目录，来回打转出不去。
  2. 下钻页除 `folderDrillPath` 外还要听 `navPulse`。后退的落点可能和来处**恰好是同一个
     值**（中间那段被截掉了），值没变 `onChange` 不响，界面会停在原来的子目录上不动。

  大文件页原先钉着一颗写死的「返回空间总览」（深挖进来后删空就是死胡同），现在撤了：
  两个返回入口会打架，而全局那颗落在哪儿就写哪儿，深挖进来自然就是回总览。

### 4.7 沙盒与家目录授权（商店版）

商店包必须 `com.apple.security.app-sandbox`，而这个 App 的每件事都发生在家目录里。危险不在于读不到，
在于**读错了还像读对了**：

- 沙盒里 `NSHomeDirectory()` 和 `FileManager.default.homeDirectoryForCurrentUser` 都会返回
  `~/Library/Containers/<bundle id>/Data`。拿它当扫描根不报错、不弹窗，只是那棵树几乎为空——
  总览页会显示「你的盘很干净」。**这是本 App 最坏的一种错**，所以宁可什么都不显示。

三层设计（`Sources/DiskCleanerCore/HomeAccess.swift`，全 AppKit-free）：

1. `realHomeDir()` 从 `getpwuid(getuid())->pw_dir` 取，不经 Foundation，拿到的永远是真实家目录；
2. `HomeAccess.runsSandboxed` **运行时**判定（看 Foundation 的家目录是不是容器路径），不看编译开关——
   同一个二进制在两环境下都该表现正确，`-DAPPSTORE` 只影响签名不影响这套逻辑；
3. `HomeAccess.granted` 有值才允许扫描。没值时 `DiskWiseApp` 的 `ContentView` 把侧边栏禁用、
   detail 换成 `HomeGrantView`（`Sources/DiskCleaner/HomeGrant.swift`），扫描作业一次都不发。

`grant()` 存的是一条 security-scoped bookmark，`init()` 里 `HomeAccess.restore()` 把它解回来续上，
所以授权是一次性的、重启仍在。解不开（换机器 / 重新签名换了容器身份）就**清档回授权页**，
不拿着读不到的路径继续跑——所有失败分支都朝「回到授权页」收，没有一处朝「当作成功」收。

实测出来的三条，别重新推一遍：

- `startAccessingSecurityScopedResource()` 只认**从书签解析回来的那个 URL 实例**。把 `NSOpenPanel`
  返回的 URL 直接拿去调用会返回 false（`grant()` 里先写书签再解析回来 adopt，就是在绕这条）。
- `/Applications` 在沙盒里可枚举 → 卸载残留页一行没改。
- `com.apple.security.temporary-exception.files.home-relative-path.read-write` 能把真实家目录整条
  放开（实测可用），但**商店包不能用**：temporary exception 是审核红线，写了等于给自己找拒。
- **沙盒读不到 `~/.Trash`**，而且有了家目录书签也读不到（废纸篓在沙盒的禁读名单里）。真值实测：同一段
  统计代码在沙盒外枚举到 65 项 / 368 MB，在商店包里 `contentsOfDirectory` 直接抛错。所以
  `trashInfo()` 返回 `nil` 表示「读不到」，界面把「未知」和「0」分开——把 `try?` 吞掉的错误当成
  「废纸篓是空的」，后果是清空按钮永久禁用。按钮只在**确知条目数为 0** 时才禁，读不到照样可点：
  清空一个空废纸篓本来就没后果，而那一步本来就必须经过访达。

约束：Core 不许 `import AppKit`，所以弹面板、按钮、状态提示全在 `DiskWise` 那层的 `HomeGrant`
（`@MainActor` 单例，UI 只读它的 `needsGrant` / `failure`）；反馈页留了「重新授权」出口，
用户改主意或书签失效都能就地重来，不用删 App。`DISKWISE_HOME_SHIM` 的优先级仍高于授权结果
（见 4.5），截图链路不受沙盒改造影响。

### 4.8 扫描范围：算账的范围和动手的范围是两件事

这产品卖的是「大文件」，那只看 `~/Downloads` 就是虚假承诺：在一台 434 GB 的盘上，以前写死的六个
家目录子夹只覆盖约 20 GB，用户照着列表清完盘还是满的。所以范围是一等公民，`ScanScope.swift` 一处定义：

- `ScanScope.user` 家目录（含隐藏项）+ 装 App 的目录 —— 沙盒版能稳定拿到的最大范围，也是商店版默认。
- `ScanScope.disk` 再加 `systemScanRoots()` 白名单：`/Applications`、`/Library`、`/opt`、`/private`、
  `/usr/local`、`/System/Volumes/Data/System`，外加 `otherHomeRoots()` 列出的**别人家目录**
  （`/Users/<每个非当前用户>`，`/Users/Shared` 就在其中）。**白名单不是从 `/` 往下爬**：`/System`
  是只读密封卷（SIP，扫它等于白跑十几 GB）、`/Volumes` 会挂进外置盘和时间机器备份盘、`/dev` 是设备
  结点的家。root-only 的目录不用列黑名单——`dirSizeReport()` 打不开目录时按 errno 分类记下来（见 4.9），
  **读不到不等于 0**，这类路径只能进「没量到」，不能进「已统计」。
- 那两条后来补的根各治一个具体的漏：`/System/Volumes/Data/System` 路径长得像系统卷，其实挂在**数据卷**
  底下，装着 `AssetsV2`（App Store 与系统更新的下载缓存），一台机器上实测 18.9 GB；别人的家目录则
  是「整盘」这个词字面上就该包含的东西。两处漏掉时「整盘」比真实值少报 20.6 GB，而差额会滑进环形
  「没量到」那块——等于把我们自己的疏漏说成盘的账。算到 ≠ 删得动：这两处只进账，
  `isDeletable()` 不认它们（见本节「算到 ≠ 删得动」）。
- **界面上没有范围开关**：`ScanScope.effective` 一处定死——沙盒版 `.user`，非沙盒 `.disk`，
  也就是「这一版物理上扫得到的最大范围」。以前这里有两档可选，实测一台机器上就出了事：环形的
  「其他已统计」按用户区的账画，下面的列表按整盘的账列，同一屏两套口径，谁都对不上谁，而「对不上」
  是直接砸信任的。留着开关还有第二种坏法：沙盒里点「整盘」只会扫一堆读不到的路径，等于摆一颗没反应的钮。
  所以 `AppStore.scope` 现在只是 `ScanScope.effective` 的只读别名，没有存盘键、没有切换、没有重扫信号。
  「这一轮到底扫了哪些地方」由 `scopeNote` 一句话交代清楚（见 4.9）。
- 每页页头贴本次范围（`范围：用户区` / `范围：整盘`）。总览**不贴**范围标：它这一屏只有一套账，
  再挂一枚范围徽章反而像「还有另一套没给你看」。node_modules 与 Docker 两页**不吃**这个范围
  （理由写在 `findNodeModules` 的注释里）：前者标死「范围：用户区」，后者只对着一个数据目录，没有范围可谈。
- **跨卷守卫按根算**：`dirSize` 和 `walkFiles` 都先取根的 `st_dev`，遇到卷号不同的目录就停。
  APFS 上 `/`、`/Applications`、`/Users` 因 firmlink 共享同一个 `st_dev`，所以这条守卫不会把
  整盘切成一堆碎片，只挡住真正挂载在别处的卷。
- **根套根要剪掉**：`walkFiles` 开走前算好「哪些别的根就在我底下」，走到就跳过，那块由它自己
  当根去扫。演示树把整盘根全挪进假家目录，不剪的话同一份文件走两遍：列表按 path 作 `ForEach`
  的 id，第二条只占行高不画字，重复文件页还会把一份内容算成两组（实测一次整盘扫描多报 29 条）。
- **算到 ≠ 删得动**：`isDeletable()` 只认家目录与装 App 的目录。整盘扫出来的系统区条目照样列
  （那是账），但勾选框锁死 + 「系统区」标记 + 展开说明。重复文件页更硬：候选先 `filter(\.deletable)`，
  因为对 root 文件做一次全量哈希再告诉用户「删不了」是纯浪费。
- **全选不越权，而且只有一颗**：批量勾选的入口只有底部清理条那颗「全选」，页头不再放第二颗
  （重复文件页原先那颗「全选多余」就是漏网的，五页两种位置）。它只勾这一页勾得动的行——系统区的、
  体积还没统计出来的、卸载残留里标「留意」的都不在内（那页的立脚点是宁可漏报不可误删，一键带走「留意」
  等于把这页存在的理由按掉）。差额写在按钮提示里；一行都勾不动时按钮不画，画一颗点了没反应的比没有更糟。
- **全选必须能按回去**：勾得动就得取消得动，`SelectAll.allSelected` 决定那颗按钮变成「取消全选」，
  两态走同一个 `toggle(Bool)`。重复文件页曾经只能勾不能撤，一页 170 项、10.1 GB 挂在废纸篓按钮上
  没有回头路——这种状态不能上线。截图链路用 `DISKWISE_PICK=<页名>` 真按两次，
  拍出 `-selected` 与 `-deselected` 两张，后者必须跟原始那张一模一样。

### 4.9 容量数字的口径：单位、差额、演示数据

这屏上每一个数字都会被拿去跟「关于本机」对。对不上，用户就认定工具算错了账——数字小一点没人管，
单位错一次这产品就不值得信了。

- **单位一律十进制**（1 GB = 10⁹ B），跟访达「显示简介」、「关于本机」、`diskutil` 同口径。
  以前 `human()` 按 1024 算数却标 GB：同一块 494.4 GB 的盘报成 460.4 GB，比系统界面少 7%，
  而且列表里所有体积一起缩水。界面上出现的阈值（`sizeFloor`、「可用不足 20GB」、重复文件的
  `≥ N MB`）统一用 `Models.swift` 里的 `kB/MB/GB/TB` 常量，不再手写 `1024 * 1024 * 1024`。
  唯一例外：`parseDockerSize` 解的是 Docker CLI 自己的输出，按它的单位读。
- **盘容量取 `attributesOfFileSystem(forPath: "/")` 的 `.systemSize/.systemFreeSize`**，也就是整个
  APFS 容器（含系统卷、Preboot、VM 卷）。所以「已用 − 已扫到的」天然包含用户读不到的那一块，
  差额不是 bug，但必须交代清楚，见下条。
- **差额必须点名，不能只是一块灰**：`dirSizeReport()` 在目录打不开时按 errno 分类返回
  （`EPERM` = 缺「完全磁盘访问权限」；`EACCES` = 只有管理员能读，只能说明）。但 **errno 计数不能拿来
  当授权状态**：TCC 的授权只在进程启动那一刻挂上，所以「刚勾完还没重启」和「压根没勾」在扫描里长得
  一模一样，拿它决定按钮就会对着一个已经授权过的人喊「去授权」——真机上就是这么错过一次。授权与否改由
  `fullDiskAccessGranted()`（`Scanner.swift`）实测：直接 `open()` 两个 0644 的金丝雀
  （`/Library/Application Support/com.apple.TCC/TCC.db` 和 `~/Library/Safari/Bookmarks.plist`），
  读得动才算已授权，`ENOENT`/`ENOTDIR` 换下一个，其余 errno 即未授权。这颗按钮（`canGrantFDA`）只在
  「非沙盒 ＋ 探针说没授权 ＋ 确实有 EPERM 目录」三条同时成立时才画；已授权仍读不到的那几处，
  标签换成「已授权仍读不到」并明说重启提权都换不回来。沙盒版另一套话术：那条出路是给非沙盒渠道的，
  在容器里按下去没有可核对的效果，所以只报「沙盒读不到的目录 N 处」，不指门也不摆按钮。
  总览环形下面常驻一行，把整块盘的账一路减到底：「整块盘 T：可用 A（空闲 F ＋ 系统可清除 P），已用 U。
  已用里这一轮量到 C（p%），剩下的 G 在下面逐块点名。」**可清除为 0 时那半句整段不写**，改成
  「可用 A（全是空闲）」：环形本来就不画 0 字节的弧，句子照抄模板就会拍出一张「系统可清除 0 B」的图，
  那是在演示一个不存在的东西。只报「已量到 C」是不够的——人手里记的是「我这盘 500 G」，
  看到三百多就以为工具宣称整块盘只有三百多，那一瞬间这屏就成了骗人。实测一台 500 GB 的机器：
  整盘扫一轮量到已用的 85%，剩下的分在密封系统卷、引导与恢复分区、root-only 目录三处。
- **可用那个数跟系统「储存空间」页对齐，但必须拆成两段写**：`volumeUsage()` 的可用取
  `volumeAvailableCapacityForImportantUsageKey`（系统界面报的就是它），`statvfs` 的真空闲单列成
  `free`，两者之差就是 `purgeable`（快照、缓存那一类，系统记作可用、此刻还占着盘）。
  `available = free + purgeable`、`used = total − available`，而卷账 `volumeSplit` 必须喂
  `usedPhysical = total − free`：拿系统口径的已用去减卷账，会凭空少算 10 GB 那一坨可清除。
  自检钉的是这三条等式，任何一条挪账都会红。
- **环形每一段都要能对回已用**：`ringSplit(covered:used:topSum:)`（`Scanner.swift`，纯函数）把账拆成
  「前 3 大 + 其余量到的 + 这一轮没量到的」三块，三块加起来不等于已用就返回 nil，界面回落到单块灰。
  自检直接喂假表钉住这条，因为这块的错法是「图看着挺满、数字全是编的」。
- **「其他已统计」那块弧必须能逐段对上**，这是它的验收线（一块一百多 G 的弧只写一个名字，等于让人
  拿放大镜找不着北）。这一条弧没有路径、住不进任何一行目录，所以它有自己的那一格账目行：点开它
  （`restGroupPanel()`），第 4 名往后那些行连同封顶之外被切掉的那些一起列在**它自己名下**，
  最后一段就是收口话：把 `restMeasured` 拆成「这里这 N 处」＋「N 处不到 `sizeFloor` 的小目录」，
  逐段带数相加，明写「就是这几段相加」。
  从前这两段话躺在页面底下另一张列表里、隔着一次滚动，真机上出过事：弧上 221.9 GB，屏幕里只看得见
  21.2 GB，剩下 200 GB 没人框，用户读到的结论是「大头你一直找不到」。
  这个恒等式是**构造出来的**而不是巧合：`covered` 就是这几处的总和，`unlistedBytes = covered − Σ列出过的`，
  所以余数永远有归属，不会出现「凑不出那个数」。任何一段变了（阈值、封顶行数、摊开与否）这句话跟着变。
  相加用的是**印出来的那些字**（`addableHumanColumn` 把整列钉在父格那个数上、`sumShown` 只求那几行之和），
  拿字节加完再格式化，人拿计算器对屏幕就会差出 0.1。
  摊出来的每一格顶上那道沿只准用 `overlay` 画：SwiftUI 会把写在 `ForEach` 内容闭包里的节点冻在
  首次扫到那一刻的旧值上不刷新，数当场变假账（演示树实测：13 行 24.8 GB 渲染成 1 行 398.5 MB）。
- **环形上每一块弧都得回答三问：是什么、在哪、能不能删**。这一条是这屏的验收线：占大空间又不是系统级
  受保护的东西，用户却看不见也动不了，等于工具不合格。落地成四件事：
  1. 环与右边这本账是同一格的两半（`GaugeSegment.armKey` 把弧和行对上）：戳弧 → 对应那行亮、其余退后，
     点这一行（那颗 `▸` 连同名字、色块、条子整块都是命中区）→ 就地摊开它的明细，**下钻不跳页也不滚**；
     「点两次才收走」只住在行尾那道 `›` 和它管着的数上，同一处落点不兼任两件事。
     `jumpTo` 只留给真要在别的页上的那一格
     （「本次移入废纸篓」→ 废纸篓页）。只有「空闲」「系统可清除」不给摊：它们本来就不是「谁占了地方」的答案。
  2. 目录行能就地摊开下一级（`dirLevel`，`Scanner.swift`）：点开才量，只量一级、不跨卷、
     符号链接不算第二格（跟 `dirSizeReport` 同规矩，否则共享字节会被数两遍），并发掐在 6，
     否则 `~/Library` 一级四十多个目录会跟主扫描抢工作线程。
     **量到 0 的目录照样进榜**：0 在这个层级上几乎都是「读不动」，按 `size > 0` 剔掉等于抹掉
     用户最想进去看的那一批（`~/Library` 一级丢 25 个），真的空目录本身也是这一层的事实。
     这一档不带文件（`includeFiles: false`），页尾那句报的是这一层自己的文件合计——
     摊开的几格 ＋ 那句 ＝ 上面那一行。重扫时 `dropChildren()` 把旧的下级账整体作废，视图那一头
     同时收回下钻（`onChange(of: model.scanning)` → `setDrill(nil)`）：账没了还留着摊开的键，
     那一格就空摊着，看着像「扫到一半把东西弄丢了」。
  3. 摊开的那一行带一颗「访达显示」，摊出来的每条明细行也各带一颗，`.help` 里给全路径——这是「在哪」。
     没摊开的行不画：那一列六格里同时挂六颗按钮，就没人去找真正要点的那颗。
  4. 能不能动手，全页只认一个口径 `reclaimable(of:)`（知识库白名单算出「这一路径下动得了多少字节」）：
     `> 0` 才给灯色、才给勾选，`= 0` 的明细行明写「只能看」。**两态都要画出来**，缺一种会被读成「大概能删」。
     从前这里另有一枚 `ActionBadge`，按 `isDeletable(路径)` 对整个目录二判「能删 / 只能看」——同一屏两套口径，
     同一行两处的说法互相打脸（部分可回收的目录徽章说「只能看」，数却报「X 可回收」），所以徽章删了。
- **动手的弧点两下才进废纸篓（方案 A）**：第一下只「上膛」——那条弧内外两道墨色轮廓、配一圈
  主色呼吸光，圆心从百分比换成「6.3 GB / 确认移入废纸篓」，环下方那句话写清第二下会做什么；
  第二下才真 `trashItem`。
  3.2 秒不点自动解除，点圆心、点别的弧、切走这一页也都解除（`OverviewModel.arm/disarm`，
  计时在模型不在视图，切页不会留下一个还亮着的膛）。搬走的字节当场从原弧挪到虚线那条「在废纸篓」的弧上，
  一整圈仍是整块盘——不从天上掉，也不凭空少。为什么不走「点一下就删」：环上那一条弧代表的是
  一整棵目录树，用户点下去时看到的是一句短标签，代价是几十 G 的文件进废纸篓，这个不对称只有
  第二次点击能补。判据 `reclaim > 0` 决定哪条弧理得上膛，`reclaim == 0` 的弧点下去当场解释自己
  （受保护 / 不在动手范围内 / 只是账上的一格），不沉默。
- **搬完那一趟，有东西从环心飞到废纸篓那一格**（`Views/TrashFlight.swift`）：一枚写着体积的小筹码
  沿着一条抛物线落进右下角那一格，同一时间那格里的斜纹条按同一个时长涨到新位置。
  为什么是「从环心出发」而不是「从按钮出发」：这一屏全部立身之本是「环上每一段 = 盘上一块真字节」，
  而刚搬走的那一块原先就画在环里、数就写在环心——从环心起飞是那句话的续写，从按钮起飞就退化成
  「这个按钮做了点什么」的通用反馈。三条不发的情形写在 `flyToTrash` 里：一处都没搬动、两个锚点
  （环心与废纸篓那格，走 `HeroAnchorKey` 量在同一个命名坐标系里）还没到、已经有三枚在空中。
  实现上有两处容易踩空：①金币的位置得自己按进度算抛物线——`withAnimation` 只会插值 `position`
  的起止两点，中间是**直线**，所以画它的那一层得是 `Animatable`、进度逐帧喂进去（走 `Animatable`
  而不是 `TimelineView`：环上那道反光已经吃过一次「永续每帧重算把截图静帧判定拖到上限」的亏）；
  ②废纸篓那格的斜纹条原来是「按宽度绘制」，`Canvas` 不参与插值、宽度一变就是硬跳，
  改成满幅画纹 + 宽度当遮罩，动的是可插值的那个宽度。

- **卷账来自 `diskutil apfs list -plist`**：`volumeSplit()` 按角色点出密封系统卷、引导与恢复分区、
  虚拟内存与休眠镜像、卷间元数据残差，扣完剩下的才是「数据卷里没量到的部分」。全 App 只有两处
  读外部命令的输出（另一处是 Docker CLI，见上面单位那条），都走 `runTool()` 且只解析 plist 不解析
  文本。演示模式一定返回 nil：一棵几十 G 的假树跟真机的卷账混在一张图上，正是 4.9 开头要避免的事。
- **演示树一定自带盘容量、也一定自报是演示**：`DISKWISE_HOME_SHIM` 生效时 `volumeUsage()` 只走
  `demoVolume()`，没给 `DISKWISE_DEMO_USAGE` 就用兜底数（96:16，跟 `make_demo_home.sh` 那棵树相配），
  绝不回落到真盘。曾经少带一个变量，界面上就画出了「一棵几十 G 的假树 + 一台真机的已用总量」，
  没量到的那一块占到 81%——那不是扫描失败，是两本账混在了一张图上。现在只要 `homeIsDemo`，
  总览页头就整条挂着「演示数据：这一屏的目录、文件和整块盘的容量都是造的」那条横幅，
  谁看都知道这屏不是真机；真机那一屏不会出现它。演示树里还固定造了一个 `chmod 000` 的目录，
  否则「另有 N 处只有管理员能读」那半句在截图里永远拍不到（假家目录整棵都属于当前用户）。

### 4.10 知识库判词：从目录反查「这是什么」

缓存那两页是**从条目出发**找路径（`globExpand` 把知识库几十条展开成具体位置）；总览与
文件夹详情正相反，是从一个**已经量出来的目录**出发反问「它是什么、能不能放心删」。
后者不能跑 glob：一层九十多个目录，每个都展开一遍通配是白烧，而且展开给出的是「现在存在的位置」，
反查一个已经不存在的路径就没答案了。

`VerdictIndex` 因此走**逐段比对**：条目路径与候选路径都按 `/` 切开，字面段要求相等，
含通配的段走 `fnmatch`。不截成前缀是有代价的——`~/Library/Application Support/*[Dd]ing[Tt]alk*/log`
截出来是 `~/Library/Application Support`，而那一层住着几十个 App 的真实数据，
把它挂上「安全」是这条规则最坏的后果。命中取**最深**的那条：`~/Library/Caches` 是 warn，
它底下的 `pip` 是 safe，同一个路径只能有一个结论。

四档：`safe`（有可靠的再生成路径）/ `redo`（认得，删了要重新下载或重装）/
`risky`（认得，删了就真没了）/ `unknown`（知识库里没有它）。

**`warn` 那一档必须再分两刀。** 判据是条目里的 `cost` 字段：`redo` 是「原始数据不丢，
重新获取就能回来」，`risky` 是「用户自己的数据、只此一份的记录」。这两件事原先共用一枚
「留意」徽章，结果是用户两头都错——不敢删那些其实删了会自己回来的（几十 G 的模型权重
和依赖仓库），也没看出剩下那些里哪个真不该碰（模拟器里已装 App 的数据与登录态）。
分成两条之后，行内徽章说的是「能重下」和「会丢数据」两种话，页头那笔账也从两档拆成
三档，两处共用 `SharedViews.verdictBadge` 一份措辞——各自 `switch` 一遍，迟早有一处漏改，
用户就会在总览看到「会丢数据」、点进去变成「能重下」。

分档不靠猜 `rec` 的措辞：那半句是给人读的散文，改一个标点就会让判词换档。
没标 `cost` 的 `warn` 一律按 `risky` 兜底（说重了只是白紧张，说轻了会让人把不该删的删掉），
`SelfTest` 里逐条盯着这件事，不靠写的人自觉。

**最后一档必须存在，而且界面上要明说。** 没命中不等于安全：`~/Library` 本身不在知识库的任何一条里，
而它不是「可以删」。所以行内徽章只在命中时才画——一屏九十行挂九十枚一样的徽章就不再是信息；
「这一层有多少项不在库里」交给页尾那一句，与「认得且能放心删的」并排说：
只报认得的那几项，等于把不认识的默认洗成安全。`Verdict.knownBelow` 数的是
「这个路径底下还有几处认得」，它是把「不认得」这句话说出下一步的那一半。

### 4.11 Agent 通道（CLI / MCP）：同一个 Core，多一道闸

`diskwise`（`Sources/DiskWiseCLI`，直装版进 `Contents/MacOS/`，商店版不带）把清理能力开放给
终端与 MCP 客户端：CLI 提供 12 个子命令（`overview / report / scan / project-assets / unused / explain / plan / trash / undo / history / grant-access / mcp`），stdio MCP 服务暴露 13 个工具（`disk_overview / open_access_settings / scan_disk / scan_project_assets / scan_unused / explain_path / plan_cleanup / execute_cleanup / undo_cleanup / cleanup_history / diag_coverage / diag_velocity / diag_probe`），对外契约以 `docs/AGENTS-CLI.md` 为准。清理主逻辑住在 Core 的 `AgentAPI.swift`：判定管线（`展开 → 保护 → 范围 → lstat → 软链 → 判词 → 签名兜底`）所有入口共用，删除最终仍走 `trashItem` 那一个函数。知识库未命中时由 `SignatureScan.swift` 按目录布局兜底认出引擎自管缓存（HF 模型仓、散装权重、更新器缓存），判词封顶 `redo` 且 `exact` 恒为 `false`，agent 契约不变。

与 App 的三处差别，改动前必须知道：

- **判得更严**：agent 只能动知识库条目本体（`Verdict.exact`），认识位置里的子路径与签名兜底项拒
  `not_a_known_location`；软链一律拒 `symlink`；risky 对人也不放开；`--i-am-human` 只放开 unknown 与非 exact，
  MCP 模式下没有这个口子。
- **两步确认换形态**：plan 文件（10 分钟有效、200 项 / 200 GB 上限、每项绑定 dev/ino）＋
  execute 逐项重校验——软链替换、原地换内容在执行时都会被拦。状态在
  `~/Library/Application Support/DiskWise/agent/`（基于 `homeDir()`，勿写死路径）。
- **留痕持久化**：`operations.jsonl` 只追加、永不改写；撤销 = 按日志整单 `untrash`。
  它与 App 界面各页的内存撤销栈仍是两本账；直装版的「AI Agent」页（`AgentPageView` + `AgentLedger`）会读 `operations.jsonl` 展示累计与最近记录，并允许按单整批撤销。

两条工程纪律：`VerdictIndex.shared` 在首次访问时按当时的 `homeDir()` 展开 `~`，测试假家目录
必须自建索引传参进去（SelfTest §15 的写法）；SelfTest 顶层一旦出现 `await`，第 6–8 节的
Task＋semaphore 模式会死锁，async 正文只能包在 `Task.detached` 里跑。

---

## 5. 功能清单（侧边栏 7 组 19 页 ＋ 1 页不进侧边栏）

`AppPanel` 共 20 项：侧边栏分 7 组（看清空间 4、开发机专项 3、清理 5、诊断与转储 2、观察 1、AI 1、设置 3），另加 1 页不进侧边栏（文件夹详情）。其中「诊断与转储」一组仅在启动定向遍历有命中时出现，「AI」一组仅在直装渠道出现。另有两层窗口内浮层引导（不占 `AppPanel`）：首次运行 `FirstRunView` 与 ⌘?「清理说明」四页 `CleanupGuide`（都用窗口内浮层而非 sheet，确保截图链路可拍）。

| 页 | 侧栏分组 | 后端 | 说明 |
|---|---|---|---|
| 空间总览 | 看清空间 | `volumeUsage` + TaskGroup 并行 + `CostLedger` | 英雄卡是 `SweepRing` 扫描光带环（一段弧 = 一整块真字节、弧上直接标数、能整个搬走的那段内侧有一道亮沿、光束严格钉在量到的边界上；各段加起来正好等于整块盘，见 4.9），并支持「按空间 / 按代价」两种读法、按住空格预演、首次清理三步与 Core Animation 回收动效（`ReclaimFX`）；**整页只有环旁边那本账**：每格行首一颗 `▸`，点下去就地摊开它名下的明细（某个目录的下一级 / 「其他已统计」那几处 / 「没量到」的卷账），摊出来的每一行行首都占一格 26 pt 图形位（`RowIconView`：目录取系统图标，「没量到」那几行取各自的 SF Symbol），摊开时环收成 132 pt 参照盘、只剩「可用」一个数，另外两个数仍写在卡片底下那行；跨页出口走 `jumpTo`（「本次移入废纸篓」→ 废纸篓页）；动得了的弧走两段式确认（见 4.9）；页头只有扫描控件，没有范围开关（范围由 `ScanScope.effective` 一处定，见 4.8），演示树额外挂一条横幅；卡片底下常驻一句覆盖范围说明＋一路减到底的「整块盘 = 可用（空闲＋可清除）+ 已用，已用 = 量到 + 量不到」，再下面是那句右对齐的对账「各段之和 = 整块盘」（原来垫在下面的那条七段彩带已撤，见 4.9；每一格行首改画一道定宽 232 的比例条，条和行首那颗色块同一档）；「没量到」那一格摊开逐块给多大、为什么、动得了动不了，只有探针确认没授权时才在那一格行尾画「去授权」；「访达显示」和「深挖」（跳大文件页带定向范围）只画在摊开的那一行上；摊开出来的明细行（某一格的下一级 / 「其他已统计」那几处）**整行可点**，名字后面常驻一颗 `›`，点进「文件夹详情」逐层往下走。再进来只刷余量，热点体积用缓存（见 4.6） |
| 大文件 | 看清空间 | `walkFiles(top: 200)` | 按范围根遍历（见 4.8），可跳开发目录，支持总览定向范围；「前 N」只在候选集上重切，不重扫；行尾一颗「查看所在文件夹」跳下钻页 |
| 很久没动 | 看清空间 | `walkFiles(olderThan:)` | 与大文件同一批范围根，天数可调；日期过滤在遍历里做，不收全量数组 |
| 重复文件 | 看清空间 | 大小 → 部分哈希 → 全量哈希 | 每组日期最新一份锁定保留（列在组里第一行、带锁、勾不动）；候选先过 `isDeletable`，系统区的重复不进这一页；再**逐份**过 `managedEnv`：住在 venv / `.venv` / site-packages / pipx venvs / DerivedData 里的那几份不参与比对，摘出来按组列进页顶那句点开的名单（`EnvDupGroup`，只列被摘出的那几份，与主列表相加才是这一组的全部），剩下的自由副本不足两份就不成组；哈希的读缓冲**一块读完一块就放**，内存不随读过的字节数涨（不包释放池时全量哈希读到多少占多少，大文件一多能把 App 撑到几十 GB，#15）；比对跑在 `Task.detached` 里，它不继承外层任务的取消，所以句柄单独留着——「停止」连它一起取消（一块之内应验），重扫先等上一趟收工再开新的，被取消的那一趟不交半截结果 |
| node_modules | 开发机专项 | `findNodeModules`（按家目录一级分块流式出账） | 按项目聚合，行首挂对应包管理器品牌标；刻意只走用户区那一档范围（见 4.8）；按家目录一级目录分块扫描、`onBatch` 边量完边上屏（每个项目下全量量完才发，终值不跳），不等待整盘走完 |
| Docker 占用 | 开发机专项 | 一行一个运行时（磁盘实占）+ 只读 CLI 明细 | 无删除键；装了哪家出哪行，一家都没有才空态。OrbStack 的 `docker` 命令与 Docker Desktop 同源，所以段上的指路主语跟着软链真身走，不写死成 Docker Desktop |
| 开发缓存 | 开发机专项 | `safety_db.json`（`grp=dev`）+ glob | 与应用缓存共用 `CachesView`，口径见下「应用缓存」 |
| 该清了 | 清理 | `AdviceScanner`（`Advice.swift`） | 清理组首位：回答「什么已经用不上了」——很久没打开的应用、旧备份与快照、旧会话、同工具多版本、装完没删的安装包、卸载残留。每行归入四档之一（删了不丢东西 / 先看一眼再删 / 动不了 / 先不动），标明时间出处（目录内最新文件 / 容器自身日期 / 系统记录的上次打开时间）与恢复或处置办法；判词全由 Core 给出，全选只碰第一档，「动不了」不可勾 |
| 应用缓存 | 清理 | `safety_db.json`（`grp=general+cn_app`）+ glob | 与开发缓存共用 `CachesView`。每项四元组解释（这是什么 / 删了会怎样 / 怎么恢复 / 代价分档）。分档不是两级而是三级——安全 / 能重下 / 会丢数据，判据是条目里的 `cost`（见 4.10）；页头那笔账按这三档分开记；**条目重叠不可加总**，合计走 `contentsUnionSize`；行首统一走四档图标链：①归属 App 真图标 → ②官方品牌标（`icon` 字段，`Resources/BrandIcons`）→ ③类别符号（只给没有路径的行）→ ④通用兜底。「Xcode 模拟器设备」那一行摊开逐台列占用与上次启动 |
| 卸载残留 | 清理 | `scanOrphans` + `inventoryApps` + 签名 Team ID + denylist | 以已装 App 为基准找孤儿，宁可漏报；名字带开发商 Team ID 前缀的目录（`UBF8T346G9.Office` 这种全家桶共用的组容器）只要同一家还有 App 装着就不算孤儿，这一道只在残留页用 |
| 卸载 App | 清理 | `inventoryApps` + `scanUninstall`（`Uninstall.swift`） | 左栏列搬得动的已装 App，右栏列该 App 名下数据，连本体一起搬进废纸篓并共用撤销栈；与残留页共用盘点但匹配口径相反——这里只走强匹配不许模糊，两个以上 App 共用的目录只列出来解释、不删；先搬本体后搬数据，本体搬不动就一处数据也不动 |
| 废纸篓 | 清理 | `trashInfo` / undo / empty | 撤销栈在 `AppStore`；读不到体积时不判空（见 4.7）；沙盒版按钮改为在访达中打开 |
| 崩溃转储 | 诊断与转储（有命中时出现） | `DiagnosticsHub`（`Categories` / `Velocity` / `Probe` / `Retention`） | 按结构匹配识别崩溃转储（不靠名单），保留 `settings.dat` 与目录骨架；配套本机 SQLite 快照的两档流速徽标（OR 判据、基线粘滞）、默认关闭的 64 KB 文件头内容探针与手动预览确认的保留策略修剪（预览即终稿，执行前复核 dev/ino，不做自动修剪） |
| 系统诊断报告 | 诊断与转储（有命中时出现） | `DiagnosticsHub`（`Categories`） | 与崩溃转储、观察区共用一次启动期定向遍历，列可清理的系统诊断报告 |
| 观察 | 观察（常驻） | `DiagnosticsHub`（`Categories`） | 只读观察区（例如仅管理员可读的 `/Library` 等系统路径），只列账说明归属与原因，没有勾选框与清理条 |
| AI Agent | AI（仅直装渠道） | `AgentLedger` + `AgentClientRecipes` + `AgentAPI` | 透出随包 `diskwise` CLI 与 stdio MCP 服务：按运行时实测包内文件判断带没带 CLI（不靠 `Channel.isAppStore` 猜），给 8 家客户端现拼配置片段，读 `operations.jsonl` 展示移入废纸篓累计、最近 20 笔记录与按单整批撤销 |
| 外观皮肤 | 设置 | `ThemeManager` + `SkinCatalog` | 六套皮肤全部可选：每张卡带实时缩略微组件；进阶组靠结构差异不靠配色；明暗三选；界面语言当次生效（见 4.4） |
| 问题反馈 | 设置 | 无（纯静态） | 邮箱 / QQ 群 / GitHub 三条渠道，地址只在 `Product.swift` 的 `Contact` 定义一处；二维码走 `Contents/Resources` + 源码树兜底，同 `safety_db.json` 套路 |
| 菜单栏与启动 | 设置 | `Prefs` + `MenuBar` + `SMAppService` | ⌘, 落点：菜单栏可用容量开关、开机启动（以 `SMAppService` 登记状态为真相），以及诊断转储的内容探针开关（默认关）与崩溃转储保留个数策略（默认关、手动修剪） |
| 文件夹详情 | 不进侧边栏 | `dirLevel` | 从总览的账目行/明细行、大文件/很久没动的「查看所在文件夹」、以及本页自己的行与面包屑进来。每进一层才量一层（目录并发出 6 路、文件只 `lstat` 一次读 `st_blocks`），**目录与文件混排**按占盘降序；**目录一个都不掐**——量到 0 的目录照样进榜（0 在这类位置上几乎都是「读不动」而不是「不存在」：`~/Library` 一级九十多个目录里有二十多个是系统看着的，按 `size > 0` 剔掉就是把用户最想进去看的那批从界面上抹掉），上限只作用在文件上（200 条），多出来的并进尾巴那句，因此「列出来的几行 ＋ 尾巴」永远等于页头那个「这一层量到」；读不动的分两种说法——整棵读不动（`size == 0`）给破折号而不是 `0 B`，只缺一块的照给数字、行内标「有读不动的地方」，尾巴那句把两类分开数，免得那个合计被读成全量；可删性照抄大文件页（本工具不碰的位置只列不勾，带「本工具不碰」徽章）；面包屑走 `crumbChain`：**该路径自己的每一级**一路都在、每一格都能点，最左那格固定是「空间总览」——盘顶 `/` 不单列（整盘的账是总览那一页在做，它那页一个字节也清不动），家目录那两段并成一格 `~`（也不从扫描根起头——`/Library`、`/Applications` 本身就是扫描根，以根起头那些地方只剩孤零零一格）；页头那颗「上一级」是常驻出口，深到十几层时不用先看清自己在哪儿，顶层目录按它**回空间总览**（与面包屑同一口径，落点见 `drillParent`）。行内那颗「进入」箭头**不跟着可删性变暗**：能不能删和能不能进去看是两件事 |

---

## 6. 已知缺口（按建议顺序修）

1. 扫描期内存会冲高后回落到 ~115MB idle（不是泄漏）。列表页的候选集已封顶（`walkFiles(top:)`），
   `findNodeModules` 也已改为按家目录一级分块流式出账（见 `ScanJobs.swift` 与 `ScanBench`）；
   剩下的冲高来自并行 `dirSize`/哈希，低端机可做并发限流（`withTaskGroup` 目前多数无上限）。
2. DMG 卷图标仍是系统默认：`Icon\r` + `SetFile -a C` 的标志位在 `hdiutil create` 后会丢，未解。
3. **商店包的授权闭环只能真点一次验证**：`NSOpenPanel` 选中目录这个动作本身才是 powerbox 交出访问权
   的时机，无头环境里造不出来说「用户选过了」的东西。已用探针量清的部分见 4.7（容器改写、书签解析、
   失败分支一律回授权页）；剩下「面板 → 存书签 → 重启后 `restore()` 仍能读到」这一条要靠人点。

---

## 7. 设计资产

- `docs/DESIGN.md`：皮肤设计规则（阵容、「差异写在骨架上不写在配色上」、图标块 `tileStrategy`、`chart[]` 位语义）+ 两条跨皮肤铁律：**正文禁染色**（只用 `palette.ink` / `inkSecondary`，彩色只给图标块、环形图、按钮、徽章）；**页头 / banner 禁整块高饱和底色**。皮肤数据的权威定义始终在 `Sources/DiskCleaner/Resources/skins.json`（解析见 `Sources/DiskCleaner/Theme/SkinCatalog.swift`）。
- `docs/PRIVACY.md`：对外隐私政策，中英各一段，口径必须和代码一致——不联网、不收集、只写本机偏好与快照库、删除只进废纸篓，不读文档内容的唯一例外是默认关闭的崩溃转储文件头内容探针。**这个文件的路径就是商店产品页上「隐私政策」指向的地址**（`https://github.com/DreamOfXM/diskwise/blob/main/docs/PRIVACY.md`），改名、挪目录或删除都会让那条链接失效，动它之前先确认商店侧同步过。
- **App 图标**：`build_app/make_icon.swift` 用 CoreGraphics 现画一环开口的霓虹管（右上收成箭头）+ 环心一只桶，4 倍超采样合成辉光后逐级折半输出整套 iconset 尺寸。三层：深底圆角底板（含氛围光与斜穿光带）→ 两层外发光（细青 + 宽紫）→ 图形本体（冷→暖色相渐变管身 + 亮芯 + 外沿冷白描边）。配色独立，刻意不跟皮肤联动。`AppIcon.icns` 和 `docs/icon.png` 都是生成物，改样式改脚本，别改图。

---

## 8. 接手第一步

1. `swift run SelfTest` —— ALL PASS 是红线；
2. `bash build_app/build.sh` —— 三道闸门（双语覆盖、自检、资源断言）任一失败不出包，记下 DMG 的 SHA256；
3. `bash build_app/make_demo_home.sh /tmp/DiskWiseDemoHome` 造演示数据，开截图模式逐页点一遍「勾选 → 删除 → 撤销 → 文件回来」（尤其重复文件和卸载残留）；
4. 再碰皮肤和新功能。改 token 前先读 §7 的两条铁律，并用两种语言各看一遍图——英文比中文长 30%，很多宽度问题只有拍出来才看得见。
