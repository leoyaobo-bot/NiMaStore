import Foundation
@main enum ReceiptLabCheck {
    static func main() throws {
        precondition(labCapacity(cores: 12, load: 0, thermal: .nominal, lowPower: false) > labCapacity(cores: 4, load: 0, thermal: .nominal, lowPower: false))
        precondition(labCapacity(cores: 12, load: 0, thermal: .critical, lowPower: false) == 1)
        precondition(labCapacity(cores: 12, load: 12, thermal: .nominal, lowPower: false) < labCapacity(cores: 12, load: 0, thermal: .nominal, lowPower: false))
        let start = Date(timeIntervalSince1970: 1000)
        var batch = LabBatch(scenario: .two)
        batch.advance(at: start, capacity: 4)
        precondition(batch.attempts.map(\.train) == ["G105","G107","G105","G107"])
        batch.advance(at: start.addingTimeInterval(1), capacity: 1)
        precondition(batch.active == 4)
        batch.advance(at: start.addingTimeInterval(2), capacity: 8)
        precondition(batch.active == 3 && batch.stopped && batch.attempts.count == 4)
        batch = try JSONDecoder().decode(LabBatch.self, from: JSONEncoder().encode(batch))
        batch.advance(at: start.addingTimeInterval(20), capacity: 8)
        precondition(batch.active == 0 && batch.attempts.count == 4 && batch.wins == 2)
        precondition(batch.attempts.allSatisfy { $0.received != nil })
        for scenario in [LabScenario.empty, .unknown] {
            var run = LabBatch(scenario: scenario)
            for tick in 0...90 { run.advance(at:start.addingTimeInterval(Double(tick)), capacity:3) }
            precondition(run.finished && run.wins == 0)
            if scenario == .empty {precondition(run.attempts.count == LabBatch.sampleCount)}
            else {precondition(run.attempts.contains {$0.result == .unknown})}
        }
        print("通过：动态容量、跨车次同时派发、降并发不丢在途、首笔成功停发、晚到回执、恢复、无票、超时")
    }
}
