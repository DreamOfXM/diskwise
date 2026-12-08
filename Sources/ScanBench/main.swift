// 开发用的扫描基准：只在命令行跑，build.sh 不把它拷进任何发布产物。
//
// 它回答两个改完代码看不出来的问题：
//   1. 分批真的分了吗——批次数、每批行数、相邻批次的间隔；
//   2. 首批结果比整轮早到多久——这一版的全部意义就在这段时间里。
// 顺带核对不变量：每批都是上一批的超集、同一行的数字不会越扫越小、
// 收尾返回的集合与流出来的最后一批一字不差。
//
//   swift run ScanBench            # 走真实家目录
//   swift run ScanBench <路径前缀>  # 只报落在这些前缀下的行（路仍是真路）

import Foundation
import DiskCleanerCore

final class Sink: @unchecked Sendable {
    let lock = NSLock()
    var batches: [(at: Date, rows: [String: Int64])] = []
    var violations: [String] = []

    func collect(_ list: [NMProject]) {
        lock.lock(); defer { lock.unlock() }
        var rows = [String: Int64]()
        for p in list {
            if let old = rows[p.project], old != p.size {
                violations.append("\(p.project)：同一批里出现两个数 \(old) / \(p.size)")
            }
            rows[p.project] = p.size
        }
        if let prev = batches.last {
            for (k, v) in prev.rows {
                guard let now = rows[k] else { violations.append("上一批有 \(k)，这一批没了"); continue }
                if now < v { violations.append("\(k) 越扫越小：\(v) → \(now)") }
            }
        }
        batches.append((Date(), rows))
    }
}

let prefixes = Array(CommandLine.arguments.dropFirst())
let sink = Sink()
let t0 = Date()
let done = DispatchSemaphore(value: 0)
var result: [NMProject] = []
Task {
    // 基准走的就是界面那一条路：根写死在家目录，这里不按前缀改路，只按前缀挑行。
    let all = await findNodeModules(onBatch: { sink.collect($0) })
    result = prefixes.isEmpty ? all : all.filter { p in prefixes.contains { pre in p.project.hasPrefix(pre) } }
    done.signal()
}
done.wait()
let tEnd = Date()

var ru = rusage()
getrusage(RUSAGE_SELF, &ru)
let peak = ru.ru_maxrss
let first = sink.batches.first?.at ?? tEnd
let f = { (d: TimeInterval) in String(format: "%.1f s", d) }

print("总耗时    \(f(tEnd.timeIntervalSince(t0)))")
print("首批到达  \(f(first.timeIntervalSince(t0)))（\(sink.batches.first?.rows.count ?? 0) 行）")
print("批次数    \(sink.batches.count)，返回行数 \(result.count)")
if sink.batches.count > 1 {
    var gaps: [Double] = []
    for i in 1 ..< sink.batches.count {
        gaps.append(sink.batches[i].at.timeIntervalSince(sink.batches[i - 1].at))
    }
    let sorted = gaps.sorted()
    print("批次间隔  最小 \(f(sorted[0]))，最大 \(f(sorted[sorted.count - 1]))，中位 \(f(sorted[sorted.count / 2]))")
}
if let last = sink.batches.last {
    let a = Set(last.rows.keys), b = Set(result.map(\.project))
    if a != b { sink.violations.append("末批与返回值集合不一致：差 \(a.symmetricDifference(b).count) 项") }
}
print("峰值 RSS  \(String(format: "%.1f MB", Double(peak) / 1_048_576))")
print("合计      \(result.reduce(0) { $0 + $1.size }) bytes，\(result.count) 行")
for v in sink.violations { print("不变量违背：\(v)") }
if !sink.violations.isEmpty {
    FileHandle.standardError.write(Data("ScanBench: \(sink.violations.count) 条不变量违背\n".utf8))
    exit(1)
}
if sink.batches.count < 2 { print("注意：只出了一批——树太小，测不出节流。") }
