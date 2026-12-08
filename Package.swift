// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DiskWise",
    // target 名保持 DiskCleaner / DiskCleanerCore：build.sh 的产物路径、
    // L10n 与知识库的 dev-tree 兜底路径都按它拼，改名只会带来无谓的构建风险。
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "DiskCleanerCore",
            path: "Sources/DiskCleanerCore"
        ),
        .executableTarget(
            name: "DiskCleaner",
            dependencies: ["DiskCleanerCore"],
            path: "Sources/DiskCleaner",
            // 故意不声明 resources：SPM 生成的 Bundle.module 会在找不到 .bundle 时
            // fatalError，并把开发者本机的绝对构建路径烧进发布二进制。
            // safety_db.json 由 build.sh 拷进 Contents/Resources，运行时走 Bundle.main。
            exclude: ["Resources"]
        ),
        // 自检程序：无 XCTest 环境也能跑（纯命令行工具链），断言失败即非零退出。
        // 用法：swift run SelfTest
        .executableTarget(
            name: "SelfTest",
            dependencies: ["DiskCleanerCore"],
            path: "Sources/SelfTest"
        ),
        // Agent 通道的命令行（diskwise）：CLI 子命令 + stdio MCP server 同体。
        // 产物在 build.sh 拷进 .app 时改名为 diskwise；dev 下叫 DiskWiseCLI。
        .executableTarget(
            name: "DiskWiseCLI",
            dependencies: ["DiskCleanerCore"],
            path: "Sources/DiskWiseCLI"
        ),
        // 扫描基准：只有开发者跑。build.sh 的拷贝清单里没有它，进不了任何发布产物。
        // 源码必须入库：这个目录曾被 .gitignore 挡掉，结果任何干净检出都编不过。
        .executableTarget(
            name: "ScanBench",
            dependencies: ["DiskCleanerCore"],
            path: "Sources/ScanBench"
        )
    ]
)
