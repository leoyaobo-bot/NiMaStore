import SwiftUI
import Darwin
import Combine

// Shared budget for Mac window tasks.
func labCapacity(cores: Int, load: Double, thermal: ProcessInfo.ThermalState, lowPower: Bool) -> Int {
    if thermal == .critical { return 1 }
    let ceiling = min(8, max(1, cores / 2))
    let busy = load / Double(max(1, cores))
    var limit = busy >= 1 ? max(1, ceiling / 2) : ceiling
    if lowPower || thermal == .serious { limit = max(1, limit / 2) }
    if thermal == .fair { limit = max(1, limit - 1) }
    return limit
}

func currentOrderCapacity() -> Int {
    let info = ProcessInfo.processInfo
    var average: Double = 0
    if getloadavg(&average, 1) != 1 { average = 0 }
    return labCapacity(cores: info.activeProcessorCount, load: average,
                   thermal: info.thermalState, lowPower: info.isLowPowerModeEnabled)
}

enum LabScenario: String, Codable, CaseIterable {
    case one = "一路成功", empty = "全部无票", unknown = "回执超时", two = "两路先后成功"
}
enum LabResult: String, Codable { case success = "模拟成功", empty = "无票", unknown = "待核实" }

struct LabAttempt: Codable, Identifiable, Equatable {
    let id: Int
    let train: String
    let sent: Date
    var result: LabResult?
    var received: Date?
    var due: Date { sent.addingTimeInterval(id == 1 ? 2 : 3 + Double(id % 5) / 2) }
}

struct LabBatch: Codable, Equatable {
    static let sampleCount = 16
    let scenario: LabScenario
    var attempts: [LabAttempt] = []
    var active: Int { attempts.filter { $0.result == nil }.count }
    var wins: Int { attempts.filter { $0.result == .success }.count }
    var stopped: Bool { attempts.contains { $0.result == .success || $0.result == .unknown } }
    var finished: Bool { active == 0 && (stopped || attempts.count == Self.sampleCount) }

    mutating func advance(at now: Date, capacity: Int) {
        for index in attempts.indices where attempts[index].result == nil && attempts[index].due <= now {
            let id = attempts[index].id
            switch (scenario, id) {
            case (.one, 1), (.two, 1), (.two, 2): attempts[index].result = .success
            case (.unknown, 1): attempts[index].result = .unknown
            default: attempts[index].result = .empty
            }
            attempts[index].received = attempts[index].due
        }
        guard !stopped else { return }
        let count = min(max(0, capacity - active), Self.sampleCount - attempts.count)
        for _ in 0..<count {
            let id = attempts.count + 1
            attempts.append(LabAttempt(id: id, train: id.isMultiple(of: 2) ? "G107" : "G105", sent: now))
        }
    }
}

struct LabWindow: View {
    let file: URL
    let close: () -> Void
    @State private var scenario = LabScenario.one
    @State private var batch: LabBatch?
    @State private var capacity = 1
    @State private var warning = ""
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private var headline: String {
        guard let batch else { return "准备模拟" }
        if batch.wins > 1 { return "收到 \(batch.wins) 笔模拟成功回执" }
        if batch.wins == 1 { return "已成功，停止发起新尝试" }
        if batch.stopped { return "回执待核实，停止发起新尝试" }
        return batch.finished ? "所选车次均无票" : "正在等待模拟回执"
    }

    private func tick(_ now: Date) {
        capacity = currentOrderCapacity()
        guard var next = batch, !next.finished else { return }
        next.advance(at: now, capacity: capacity)
        guard next != batch else { return }
        batch = next
        do { try JSONEncoder().encode(next).write(to: file, options: .atomic); warning = "" }
        catch { warning = "无法保存本轮记录，当前窗口仍可查看。" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("并发回执测试").font(.title2.bold())
                Spacer()
                Button("关闭", action: close)
            }
            Text("离线模拟 · G105 / G107 · 同一位示例乘车人 · 二等座").foregroundStyle(.secondary)
            HStack {
                Picker("模拟结果", selection: $scenario) {
                    ForEach(LabScenario.allCases, id: \.self) { Text($0.rawValue) }
                }
                .disabled(batch.map { !$0.finished } ?? false)
                Button("开始测试") { batch = LabBatch(scenario: scenario); tick(Date()) }
                    .disabled(batch.map { !$0.finished } ?? false)
            }
            Divider()
            HStack {
                Text(headline).font(.headline)
                Spacer()
                Text("在途 \(batch?.active ?? 0) · 当前上限 \(capacity)").monospacedDigit()
            }
            Table(batch?.attempts ?? []) {
                TableColumn("尝试") { Text("#\($0.id)") }.width(45)
                TableColumn("车次", value: \.train).width(50)
                TableColumn("发起") { Text($0.sent.formatted(date: .omitted, time: .standard)) }
                TableColumn("回执") { row in
                    if let date = row.received { Text(date.formatted(date: .omitted, time: .standard)) }
                    else { Text("—") }
                }
                TableColumn("结果") { Text($0.result?.rawValue ?? "在途") }
            }
            Text(warning.isEmpty ? "每秒按可用核心、系统负载、温度和低电量模式调整。保留最近一轮记录。" : warning)
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20).frame(width: 540, height: 420)
        .onAppear {
            if let data = try? Data(contentsOf: file) {
                do { let saved = try JSONDecoder().decode(LabBatch.self, from: data); batch = saved; scenario = saved.scenario }
                catch { warning = "上次的模拟记录无法读取。" }
            }
            tick(Date())
        }
        .onReceive(clock) { tick($0) }
    }
}
