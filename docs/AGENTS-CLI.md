# DiskWise for AI agents — CLI 与 MCP 安全模型

`diskwise` 是 DiskWise 的命令行形态（直装版随 App 附带；App Store 沙盒版不带）。
它把 App 的清理能力开放给终端与 AI agent（Claude Code、Cursor、Codex……），
但安全模型原封不动，且对 agent **更严**：

> **它不能 `rm -rf`。** 唯一的删除路径是把东西移进废纸篓，且每次操作都可整单撤销。

## 安全模型

**四档判词**（与 App 同一知识库，`safety_db.json`，现 80 条）：

| tier | 含义 | agent 能动吗 | `--i-am-human` 能动吗 |
|---|---|---|---|
| `safe` | 删了没影响，会自动重建（DerivedData、pip 缓存…） | ✅ | ✅ |
| `redo` | 认得，删了要重新下载（模型权重、依赖仓库…） | ✅（须用户同意计划） | ✅ |
| `risky` | 删了就真没了（模拟器设备、聊天记录…） | ❌ | ❌（谁都不行） |
| `unknown` | 知识库不认识（没命中 ≠ 安全） | ❌ | ✅ |

**agent 额外的三道闸**（人用 App 时没有的）：

1. **只动认识的位置本体**：agent 点名的路径必须就是知识库条目（或其通配实例）。
   缓存目录里用户自己建的子文件夹会拒（`not_a_known_location`）——人可以动它
   （App 下钻页同款自由），agent 不行。
2. **两步确认**：`plan` 生成计划文件（**10 分钟有效**、最多 **200 项 / 200 GB**），
   `trash` 只认 plan_id、不收裸路径；执行时**逐项重跑判定管线并核对 inode**——
   计划生成之后路径被换成软链（`symlink`）或原地换过内容（`changed_since_plan`）
   都会被当场拦下。
3. **持久留痕**：每次执行追加一行 `operations.jsonl`（只追加、永不改写），
   `undo` 按日志整单恢复；废纸篓里已被清掉的项报 `gone_from_trash`，不影响其余。

判定管线（所有入口共用，顺序固定）：路径展开 → 保护路径（`~/Documents`、`/`…）
→ 范围（家目录、`/Applications`、`/tmp`、`/var/tmp` 之外不动）→ lstat（不存在 /
软链拒绝）→ 知识库判词 → 放行。MCP 模式下**不存在** `--i-am-human`。

## 命令

```
diskwise report [--min 200MB] [--stale-days 90] [--json]   # 一次给完：账 + 建议
diskwise overview [--json]                    # 只给整盘账：空间到底去哪了
diskwise scan [--category all|dev|ai_models|apps] [--min 100MB] [--json]
diskwise project-assets [--roots DIR...] [--min 100MB] [--stale-days 90] [--json]
diskwise unused [--min 200MB] [--stale-days 90] [--roots DIR...] [--json]
diskwise grant-access                        # 打开完全磁盘访问授权页
diskwise explain <path> [--json]
diskwise plan <path>... [--i-am-human] [--json]
diskwise trash --plan <plan_id> [--json]     # 只认 plan_id
diskwise undo [<operation_id>] [--json]
diskwise history [--limit 20] [--json]
diskwise mcp                                 # stdio MCP server
diskwise --version
```

- stdout 只放结果（agent 解析它），日志走 stderr；`--json` 键为 snake_case、时间 ISO8601；
- 退出码：`0` 成功 · `1` 参数错误 · `2` 有项被拒（部分成功也是 2，明细在输出里）· `3` 计划过期或不存在；
- 大小参数十进制（`500MB`、`2GB`、纯字节），与 App 同口径。

`scan` 的结果由两路合并：**知识库词条**（人写的安全知识）加**签名发现**（引擎自管缓存按
布局认：HuggingFace 布局的模型仓、散装模型权重、更新器下载缓存——不管它长在家目录还是某个
项目的 var 里，`HF_HOME` 挪走的也算）。每项带 `source` 字段（`knowledge_base` |
`signature`）。签名项 tier 封顶 redo、`agent_may_trash` 恒 false——agent 契约不变，
`--i-am-human` 可以带走。

状态目录：`~/Library/Application Support/DiskWise/agent/`（`plans/` 计划文件、
`operations.jsonl` 操作日志）。每行操作记录**来源客户端**——MCP 按 initialize 里
自报的 `clientInfo.name`（如 claude-code），终端默认 `diskwise-cli`；不带该字段的
旧日志行视为未知来源。CLI 单写者假设：同一时刻只跑一个写操作。

## 接入你的 AI 工具

`diskwise mcp` 是标准的 stdio MCP server——任何能挂**本地 stdio 服务**的客户端都接得动。
各家不变的只有两件事：这个二进制的**绝对路径**，和参数 **`mcp`**；变的是方言。所以下面按客户端
分列，别把一家的写法粘进另一家。路径按 App 实际安装位置写，装在别处就把那一处路径整段换掉。

下表之外的客户端同样在支持范围内：本地 stdio 这一段走的是 MCP 标准协议，服务端这边按协议逐条
实测过（`initialize` / `tools/list` / `tools/call`，换行分隔的 JSON）。所以**接不上按客户端那边的
实现问题处理**——欢迎开 issue 或提 PR，附上客户端名与版本、你写进去的那段配置原文，以及直接跑
`"<路径>" mcp` 时它收到的输出。

| 客户端 | 放在哪儿 | 本机实测（2026-10-10） |
|---|---|---|
| Claude Code | 终端一条命令 | ✔ Connected |
| Qoder | CLI 一条命令，或 IDE 设置里粘 JSON | ✓ Connected |
| OpenCode | `opencode.json` | ✓ connected |
| Codex CLI | 终端一条命令，或 `~/.codex/config.toml` | 登记成功（它 list 时不握手） |
| Cursor | `~/.cursor/mcp.json` | 本机未装，按官方文档写 |
| Zed | `~/.config/zed/settings.json` 的 `context_servers` | 本机未装，按官方文档写 |
| ZCode | `~/.zcode/cli/config.json` 的 `mcp.servers` | 本机未装，按官方文档写 |
| Claude 桌面版 | `~/Library/Application Support/Claude/claude_desktop_config.json` | 本机未装，按官方文档写 |

### Claude Code

```sh
claude mcp add diskwise -- "/Applications/DiskWise.app/Contents/MacOS/diskwise" mcp
```

加到项目里（`--scope project`）时，还要在那个目录里进一次 `claude` 批准，服务才真启动——
实测新目录 add 完 `claude mcp list` 回的是「⏸ Pending approval」。

### Codex CLI

```sh
codex mcp add diskwise -- "/Applications/DiskWise.app/Contents/MacOS/diskwise" mcp
```

或直接写 `~/.codex/config.toml`：

```toml
[mcp_servers.diskwise]
command = "/Applications/DiskWise.app/Contents/MacOS/diskwise"
args = ["mcp"]
```

`codex mcp list` 只报登记状态、不发起握手，所以那里看不到「连上了没」，跑一次会话才算。

### Qoder

命令行（默认只作用于当前目录；`--scope project` 才写进项目的 `.mcp.json`）：

```sh
qoder mcp add diskwise -- "/Applications/DiskWise.app/Contents/MacOS/diskwise" mcp
```

或在 IDE 里：`⌘⇧,` → Qoder 设置 → MCP → 我的服务 → ＋ 添加，粘这段：

```json
{
  "mcpServers": {
    "diskwise": {
      "command": "/Applications/DiskWise.app/Contents/MacOS/diskwise",
      "args": ["mcp"]
    }
  }
}
```

### Cursor

`~/.cursor/mcp.json`（或项目里的 `.cursor/mcp.json`）：

```json
{
  "mcpServers": {
    "diskwise": {
      "type": "stdio",
      "command": "/Applications/DiskWise.app/Contents/MacOS/diskwise",
      "args": ["mcp"]
    }
  }
}
```

官方字段表要求写 `type`，它自己的示例片段里却省着——照这里写全就不会错。`command` 必须是
完整路径或系统 PATH 上有的程序。

### OpenCode

`~/.config/opencode/opencode.json`（或项目根目录的 `opencode.json`）：

```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "diskwise": {
      "type": "local",
      "command": ["/Applications/DiskWise.app/Contents/MacOS/diskwise", "mcp"],
      "enabled": true
    }
  }
}
```

三处和别家不一样，照抄别家的写法起不来：`type` 必须是 `"local"`、`command` 是**数组**
（程序和参数在同一个方括号里）、环境变量那个键叫 `environment` 而不是 `env`。

### Zed

`~/.config/zed/settings.json`：

```json
{
  "context_servers": {
    "diskwise": {
      "command": "/Applications/DiskWise.app/Contents/MacOS/diskwise",
      "args": ["mcp"]
    }
  }
}
```

是 `context_servers`，不是 `agent_servers`——后者用来挂外部编码 agent，挂 MCP 服务进去不会生效。

### ZCode

`~/.zcode/cli/config.json`（项目级是 `<项目根>/.zcode/config.json`，两处的目录深度不一样）：

```json
{
  "mcp": {
    "servers": {
      "diskwise": {
        "command": "/Applications/DiskWise.app/Contents/MacOS/diskwise",
        "args": ["mcp"]
      }
    }
  }
}
```

它的设置里也能直接从 Claude Code / Codex / OpenCode 的现有配置导入；另外它默认不吃系统的
`HTTP_PROXY`，走代理的机器上注意这点。

### Claude 桌面版

`~/Library/Application Support/Claude/claude_desktop_config.json`：

```json
{
  "mcpServers": {
    "diskwise": {
      "command": "/Applications/DiskWise.app/Contents/MacOS/diskwise",
      "args": ["mcp"]
    }
  }
}
```

改完要**完全退出**再打开（不是关窗口）。新版官方更推 `.mcpb` 扩展包那条路，手写配置仍然支持。

Homebrew 用户：自 v2.4.4 起 cask 提供 `diskwise` 命令（软链到 `.app` 内的 CLI，知识库与英文词表均可正常加载），
上述所有配置里的路径都可以换成 `/opt/homebrew/bin/diskwise`（Intel Mac 为 `/usr/local/bin/diskwise`）。
MCP 仅在 Homebrew / GitHub 直链版可用；Mac App Store 版不带 CLI 且受沙盒限制，无法做全盘扫描。

## MCP 工具

| 工具 | 说明 |
|---|---|
| `disk_overview(request_access?, force_request_access?, include_breakdown?, breakdown_min_bytes?, drill_min_bytes?, breakdown_depth?)` | 只读：整盘账 + **大头拆解（disclosure-first）**——闭合账（每块空间都有归属）、非重叠 `breakdown[]` 树（默认 ≥500MB 的位置拆到 6 层、子项 ≥600MB 展开，每个节点带 `what`/`category`/`origin`/`tier`/`what_source` 与互不重叠的 `children[]`），文本树贪心优先展开最大分支并对账已列/未列字节；`breakdown_summary` 给出根合计。`breakdown` 节点另带 `private_bytes` / `reclaim_bytes` / `shared_clone_bytes`（见下方「名义大小 ≠ 实际释放」），文本树主数字直接显示 `reclaim_bytes` 并在括注里给出 `gross`。另含 `access` 权限披露。回答「磁盘空间都去哪了、这几百 G 到底是什么」用它 |
| `open_access_settings()` | 打开系统设置「隐私与安全性 → 完全磁盘访问权限」。当扫描报读不到的目录时调它——macOS 不允许程序自己授权，必须由人勾；新拉起的扫描子进程通常立即继承权限，若仍报未授权则重启客户端的 MCP 连接后重扫 |
| `scan_disk(category?, min_bytes?, request_access?, force_request_access?)` | 只读：**只能删的清单**——知识库认识的位置，不是整盘用量。它的合计远小于盘的已用空间，这是设计如此；要查空间去向用 `disk_overview` |
| `scan_path(path, limit?, top_files?, request_access?, force_request_access?)` | 只读：**任意路径下钻**（不限知识库白名单）——直接子项大小排行、最大文件 Top N、按创建时间（birthtime）的近 7/14/30 天新增字节与按修改时间（mtime）的改动字节，以及一级子项增长排行。返回物理/逻辑字节、`partial` 与受阻路径列表。查「某个目录最近为什么暴涨」用它 |
| `scan_project_assets(roots?, min_bytes?, stale_days?, request_access?, force_request_access?)` | 只读：**白名单看不到的那部分**——项目内部的可再生资产（模型权重、node_modules、.venv、构建产物、历史跑分）。按 inode 去重硬链接（HuggingFace 的 snapshots/blobs 只算一次），资产根互不嵌套、按物理字节 `st_blocks×512` 计量并另给 `logical_bytes`，每个资产带恢复方式。把报出的路径交给 `plan_cleanup` 才真正进清理流程 |
| `scan_unused(roots?, min_bytes?, stale_days?, request_access?, force_request_access?)` | 只读：**建议层**——很久没打开的应用、旧会话历史、备份/快照、同一工具的多个版本、装完没删的安装包、没人管的旧项目、应用卸载后留下的数据、废纸篓。每条带 `recommend`：`safe` / `review` / `keep` / `blocked`（附 `blocked_reason` 与 `user_action`）。体积是物理占盘。**只给建议，不删任何东西** |
| `explain_path(path)` | 只读：一个路径的完整画像与拒绝原因。文本显式打印 `What:`（附 `[what_source=...]`）与 `If deleted:`；知识库未命中时 `what` 由已安装 App 归属、路径语义（模拟器名/容器/日志/模型等）与文件类型构成兜底推断（`what_source=inferred_profile`），`tier` 仍为 `unknown`，不会冒充知识库结论。对 ≥8MB 的路径另算并返回 `reclaim_bytes`（删除整项预计真实释放的物理字节）与共享块说明 |
| `plan_cleanup(paths[], user_approved?)` | 只读：生成计划。**description 要求模型把摘要给用户看、取得同意后再执行**。计划含 `estimated_reclaim_bytes`（所有入选项去嵌套后的预计真实物理释放量），文本同时给出 nominal size 与 estimated real physical space freed；两者差值 >100MB 时显式警告模型不要向用户承诺按名义体积释放。知识库外的 `unknown_to_knowledge_base` / `not_a_known_location` 项，以及 `$TMPDIR`（`/var/folders/.../T/`）下的子项（严格模式返回 `needs_human_approval`），在用户明确同意后传 `user_approved: true` 才放行；`may_lose_data` / `protected` / `symlink` 即使传了也拒。若部分或全部被拒，返回文本与 `structured.refused` 逐项列出拒绝原因（不会只报一句 `invalid_path`） |
| `execute_cleanup(plan_id)` | 按计划移入废纸篓（可撤销，`destructiveHint: false`）。**移入废纸篓不等于立即释放磁盘空间**：返回 `space_reclaimed_now: false` 并提示需清空废纸篓后才真正回收，附带 `undo` 撤销编号。单条失败返回 `reason`（权限问题为 `permission_denied`）、`detail`、`next_step`，整包失败时尽量给出可拆分重试的子路径 `suggested_subpaths` |
| `undo_cleanup(operation_id?)` | 整单恢复 |
| `cleanup_history(limit?)` | 只读：最近操作 |
| `diag_coverage()` | 只读：诊断转储的定向发现——命中清单 + 动不了的观察位置（原因码与拒绝词同源） |
| `diag_velocity()` | 只读：每个崩溃转储条目「本次 vs 上一轮」的增长差；`tier: fast`（突发）/ `growth`（长间隔累积） |
| `diag_probe(path)` | 只读：一个崩溃转储目录的内容归属（读样本文件头 64 KB，指纹永远脱敏输出）。本地「内容探针」开关关闭时拒绝 |

**先披露大头是什么，再列能删什么（2.4.5 起的口径）**：用户最常问的是「这 360 G 到底是什么」，
而不是只问哪些缓存无风险可删。`disk_overview` 的 `breakdown` 树负责把大头拆开、解释谁产生的、
里面装什么；**`what`（是什么）与 `tier`（可删性）解耦**——`what` 写得再清楚也不代表可以删，
`unknown` 只表示知识库没收录这个固定位置（此时看 `what_source` 区分词条结论与画像推断），
能不能删仍以 `tier` / `agent_may_trash` / `refusal` 为准。把大头摆给用户、让用户自己判断要不要删，
缓存白名单（`scan_disk`）只是其中可安全清理的子集。

**名义大小 ≠ 实际释放（2.4.5 起的 APFS 克隆口径）**：APFS 的克隆文件（`clonefile`，常见于
`code_sign_clone`、pnpm store、编辑器/Agent 快照回滚目录、拷贝的大视频）共享同一份物理数据块，
但每个文件的 `st_blocks` 都把整块算满，`du` 和 Finder 也照样按全量相加。结果就是「显示 30G，
删完清空废纸篓只释放几 MB」——因为块还被目录外的引用持有。
- 三个口径分开看：`bytes` 是名义物理分配（`st_blocks×512` 合计，反映它「看起来占多大」）；
  `private_bytes` 是该子树文件独占的数据块；`reclaim_bytes` 是**把该子树整体删掉并清空废纸篓后
  预计真正释放的字节** = `private_bytes` + 全部引用都在该子树内集齐的克隆组共享块（越界保护夹在 `[0, bytes]`）。
- `shared_clone_bytes = bytes - reclaim_bytes` 主要是被外部引用共享、**本次单独删除不会释放**的部分。
- 测量走 `getattrlist` / `getattrlistbulk` 的 `ATTR_CMNEXT_PRIVATESIZE` / `CLONEID` / `CLONE_REFCNT`
  （普通用户可读，无需 root）。对子树内节点的 `reclaim_bytes` 满足子项之和 ≤ 父项（跨子项共享的块只在公共祖先集齐时计入）。
- **跨目录引用边界**：如果两份克隆分别位于两个不同目录（例如桌面视频与 `~/Movies` 下的转码副本互为克隆），
  单独看其中任何一个目录，`reclaim_bytes` 都不会把这份共享块算进去（各自显示可能远小于 `bytes`，甚至接近 0）；
  只有两份一起删（或外部引用退出/删除后），这块空间才会真正释放。向用户解释时必须区分「单独删这一项」与「两处一起删」。
- 成本提示：读取克隆属性走批量接口，整盘 `disk_overview`（含 breakdown）实测约 2 分钟级；客户端若有
  60s 工具超时，可用 `include_breakdown: false` 只要汇总账，或用 `explain_path` 对单个大项单独测量。`scan_disk` 不逐大项重扫 `reclaim_bytes`。

**四个工具各管一段，别拿错**：
- `disk_overview` 回答「盘满是因为什么、大头是什么」（整盘量体积 + `breakdown` 非重叠拆解树，每块有归属）。
- `scan_disk` 回答「哪些缓存能安全删」（知识库白名单固定路径）。
- `scan_project_assets` 回答「项目里那些过期的、非缓存的东西能不能删」（模型权重、依赖、构建产物、旧跑分）——这部分白名单永远扫不到，在一台开发机上常常是最大的可腾空间。
- `scan_unused` 回答「还有什么是我不要了的」（应用、会话、备份、旧版本、安装包、旧项目）——它给结论，不动手。

`scan_disk` 在 500 GB 的盘上常常只报几十 GB，那不是漏扫——它本来就只管白名单里那部分。
把它的合计当成盘的已用空间，或当成全部可删空间，都会得出错误结论。
**要列全「能删什么」，三个都要调**：`scan_disk` + `scan_project_assets` + `scan_unused`；
`disk_overview` 只是空间去向账。四个工具的 description 和返回文本里都写明了边界。

`scan_unused` 的关键口径：
- 体积是物理占盘（`physical_bytes`，st_blocks×512），另给 `logical_bytes`。两者差一个量级就是稀疏
  文件（虚拟机磁盘、预留日志）——删它腾不出它号称的那么多，返回里会直接写明。
- `stale_days` 一定配 `stale_basis`：`file_mtime`（按内部最新文件）/ `container_date`（按备份/快照
  容器自身的日期）/ `last_used_date`（按系统记的上次打开）。**备份目录必须看 container_date**——
  快照里的文件保留着原始旧时间，按文件时间判会把昨天刚备份的记忆说成两年前的老东西。
- 应用的上次打开时间在 macOS 上经常是 `(null)`，而且偶尔是假的（索引活动会刷新它）。拿不到可靠的
  `last_used_date` 时退回 `file_mtime`（bundle 内最新文件时间，代表安装/更新时间），在 `why` 与文本里
  明确标出 `NOT last-open`，且 `unused_app` 强制判 `keep`——不再把「98 天没更新」误报成「98 天没打开」。
- `blocked_reason` 是枚举：`needs_fda` / `needs_admin` / `sip` / `readonly_volume` / `in_use` /
  `functional_dependency`。`user_action` 写明人该怎么处理；「需要管理员密码」不算删不掉——那只是
  要人自己输一次密码。
- **系统缓存（`kind` 为 `system_index` / `version_history`）的量出 0 字节不等于空的。**
  `/System/Volumes/Data/.Spotlight-V100`、`.DocumentRevisions-V100`、`.fseventsd` 的所有者是
  root 或 `_mds_stores`，普通权限读不到体积，返回 `blocked_reason: needs_admin` 并在 `user_action`
  里给出 `sudo` 测量命令。**不要因为 0 字节就跳过这一条**——实测一台机器上 Spotlight 索引涨到
  47 GB（三百万文件正常 2~5 GB），是整机最大的单块可清项，而它既不在家目录、也不在任何应用的
  缓存路径，只有这类专门的探测能看到。
- 判断索引该不该清，看的是**比它该有的大多少**，不是「多久没动」：索引天天在写，按时间判会判成
  「刚用过」。超过 8 GB（索引）/ 2 GB（版本历史）才提示。
- 清 Spotlight 索引必须用完整序列：`sudo mdutil -i off / && sudo killall mds mds_stores;
  sudo rm -rf <path>; sudo mdutil -i on /`。**`sudo mdutil -E /` 单独用不够**——它只标记重建，
  旧索引原地不动，空间一个字节都不回来（实测还新写了 6 GB）。`user_action` 里已经写死这一点，
  照抄即可。

`scan_project_assets` 的关键口径：
- 硬链接按 APFS 文件 ID 去重——HuggingFace 的 `snapshots/` 和 `blobs/` 共享块，只算一次；
  删除时必须删整个 `hf/hub`，只删 snapshots 不会真正释放空间（返回里写明了）。
- `stale_days` 过滤「至少 N 天没动过」的资产（按目录内最新文件算）。传 90 只看真正陈旧的。
- `roots` 默认扫家目录顶层（不含 Library，那是 `scan_disk` 的地盘）；可传绝对目录数组缩小范围、提速。
- `state/`、`runtime/` 这类运行数据不归为资产，不会出现在这个工具里——它们不是可再生的。

业务错误（被拒、过期、超限）以 `isError: true` 的结果返回并附下一步指引
（例如 `plan_expired` → 重新 `plan_cleanup`）。

**读不全时怎么办**：**所有扫描工具**（`disk_overview` / `scan_disk` / `scan_unused` /
`scan_project_assets` / `scan_path`）的 `structuredContent.access` 都带 `partial`、
`has_full_disk_access`、`need_full_disk_access_dirs`、`need_admin_dirs`、`unreadable_paths`
（前 100 条具体路径；`scan_path` 的完整列表在 `report.need_full_disk_access_paths`）、
`unreadable_path_count`、`next_step`、`settings_url`；文本开头统一有 `⚠ INCOMPLETE RESULT`
警告块列出未扫到的具体路径。看到 `partial: true` 就明确告诉用户哪些目录没扫到、报的体积是下限。

**自动请求授权**：上述工具默认 `request_access: true`——发现存在需要完全磁盘访问（FDA）的受阻
目录时，会自动调起系统设置「完全磁盘访问权限」页（10 分钟冷却期内不重复弹窗，`settings_opened`
表示本次是否真的打开了窗口，`auth_requested: true` 表示已发出请求；`force_request_access: true`
可无视冷却再开一次）。不想自动开窗就传 `request_access: false`。注意：
- 通过宿主客户端（如 WorkBuddy、Claude Code）拉起 MCP 时，TCC 权限可能记在**宿主 App** 名下，
  需要给宿主 App（或 DiskWise，视归因而定）勾选完全磁盘访问。
- FDA 对受保护目录（`~/Library/Messages`、`Mail`、`Safari` 等）的拦截errno 是 `EPERM`；少数 root
  独占目录报 `EACCES`（`need_admin`），FDA 解决不了，需要管理员权限，工具会分开列出。
- 授权后若当前 MCP 长驻进程仍报未授权，重启客户端里的 DiskWise MCP 连接再扫。
`need_admin_dirs` 是 root 或其他用户才能读的（系统数据、别人的家目录），不归这个授权管，
也不该删——如实报，别承诺能修。CLI 里同样的动作是 `diskwise grant-access`。

诊断三工具的边界：**只读，不提供删除或修剪**。一次性清理仍走 `plan_cleanup` / `execute_cleanup`
那条两步确认的链路；「按保留策略修剪」是 App 内的人工动作，不进 agent 通道——
agent 看见增长可以报告，动手的是人。

## 一段真实对话（Claude Code + diskwise MCP）

> **我**：看看我的 Mac 哪里能清
>
> **assistant**（调 `scan_disk`）：
> 扫描结果（category=dev，min_bytes=100000000）：
> - 总共 30 处；agent 能动 23 处，合计约 57.7 GB；
> - 最大三项：OrbStack 虚拟机磁盘 19.7 GB（`may_lose_data`，不能动）、
>   Ollama 模型 17.7 GB（`redo`，能动能撤销）、iOS 模拟器运行时 16.6 GB
>   （系统区，`outside_allowed`）。
> 要清哪些？
>
> **我**：把 Ollama 和 oMLX 的模型清了吧
>
> **assistant**（调 `plan_cleanup`）：
> 计划已生成，两项合计 31.4 GB，进废纸篓（可随时撤销）：
> `~/.ollama/models` 17.7 GB · `~/.omlx/models` 13.7 GB。确认执行吗？
>
> **我**：可以
>
> **assistant**（调 `execute_cleanup`）：
> 已移入废纸篓，腾出 31.4 GB。后悔的话说一声，我用 undo_cleanup 原样放回。

## 维护备注

- 直装版打包：`build_app/build.sh` 会把 CLI 编进 `Contents/MacOS/diskwise`，
  **先单独签嵌套二进制、再签整包**（两个签名分支都如此），并在签名后冒烟
  `diskwise --version`；App Store 分支不拷贝 CLI。
- 发新版时 cask 需加一行：`binary "#{appdir}/DiskWise.app/Contents/MacOS/diskwise"`
  （连同 version / sha256 一起更新；当前未加，因为线上最后一个 DMG 里还没有这个二进制）。
- 词表：CLI/MCP 面向 agent 的解释字段走 `en.lproj/Localizable.strings` 查表，
  查不到回落中文原文；`DISKWISE_RESOURCES` 环境变量可覆盖资源目录（测试用）。
