import Foundation

@main enum TrainRetryCheck {
    @MainActor static func until(_ condition: () -> Bool) async throws {
        let deadline=ContinuousClock.now + .seconds(3)
        while !condition() {
            if ContinuousClock.now > deadline { throw RailError("等待模拟事件超时") }
            try await Task.sleep(for:.milliseconds(2))
        }
    }
    @MainActor static func bothTrainsRetry() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let batch = OrderBatch(file: file, kind: "booking")
        let plans = ["G3", "G565"].map { ["train": $0, "seat": "二等座", "names": "[\"甲\",\"乙\"]"] }
        var calls = [String: Int]()
        let outcome = try await batch.run(plans: plans, capacity: { 1 }, retryDelay: .milliseconds(10), refresh: { plan in
            if plan["train"] == "G3" { try await until { calls["G565"] != nil } }
            return true
        }, send: { plan, reserve in
            try reserve()
            calls[plan["train"]!, default: 0] += 1
            return "retryableRejection"
        }, event: { _,_ in })
        precondition(calls == ["G3": 2, "G565": 2])
        precondition(outcome["status"] as? String == "retryEnded")
        print("单发送槽中，两趟车各自重试一次，通过")
    }
    @MainActor static func mixedSubmissionStates() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let batch = OrderBatch(file: file, kind: "booking")
        var checked: [String] = []
        var attempts = [String:Int]()
        let result = try await batch.run(plans: [["train":"G1025"], ["train":"G301"]], capacity: { 2 },
            reconcile: { plan in
                checked.append(plan["train"]!)
                return false
            }, send: { plan, reserve in
                let train = plan["train"]!
                attempts[train, default: 0] += 1
                if train == "G301" { throw RailPageTimeout(message:"铁路填写页未加载行程标题。") }
                try reserve()
                return "unknown"
            }, event: { _,_ in })
        let rows = result["entries"] as! [[String:Any]]
        let failed = rows.first { $0["train"] as? String == "G301" }
        precondition(attempts == ["G1025":1,"G301":2] && checked == ["G1025"])
        precondition(result["status"] as? String == "unknown" && failed?["state"] as? String == "failed")
        precondition((failed?["detail"] as? String)?.contains("本次尝试未提交") == true)
    }
    @MainActor static func main() async throws {
        try await mixedSubmissionStates()
        try await bothTrainsRetry()
        for mode in ["mixed","anotherPaid","stop","stopRefreshing","latePaid","short","refusedTwice","transport","inFlight"] {
            let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:file) }
            let batch=OrderBatch(file:file,kind:"booking")
            var submits=[String:Int](), refreshes=0, checks=0, checked=false, waiting=false, paid=false
            let plans=["G3","G565"].map { ["train":$0,"seat":"二等座","names":"[\"甲\",\"乙\"]"] }
            let result=try await batch.run(plans:plans,capacity:{2},retryDelay:.milliseconds(70),refresh:{ plan in
                precondition(plan==plans[1]);refreshes+=1
                if mode=="stopRefreshing" { batch.stop() }
                return mode != "short"
            },reconcile:{ plan in
                precondition(plan==plans[0]);checks+=1
                if mode=="mixed" || mode=="transport" { try await until { submits["G565"]==2 } }
                if mode=="latePaid" { try await until { waiting } }
                checked=true
                return mode=="latePaid"
            },send:{ plan,reserve in
                let id=plan["train"]!
                try reserve();submits[id,default:0]+=1
                if id=="G3" {
                    if mode=="anotherPaid" { try await until { waiting }; return "payment" }
                    if mode=="transport" { throw URLError(.networkConnectionLost) }
                    if mode=="inFlight" { try await until { submits["G565"]==2 }; return "payment" }
                    return "unknown"
                }
                if mode=="inFlight" && submits[id]==2 { try await until { paid }; return "soldOut" }
                return submits[id]==1 || mode=="refusedTwice" ? "retryableRejection":"payment"
            },event:{train,state in
                if state=="retryWaiting" { waiting=true }
                if train=="G3" && state=="payment" { paid=true }
                if mode=="stop" && state=="retryWaiting" {batch.stop()}
            })
            let shouldRetry=["mixed","refusedTwice","transport","inFlight"].contains(mode)
            precondition(submits==["G3":1,"G565":shouldRetry ? 2:1],mode)
            precondition(refreshes==(["mixed","short","stopRefreshing","refusedTwice","transport","inFlight"].contains(mode) ? 1:0),mode)
            precondition(["anotherPaid","inFlight"].contains(mode) || (checks==1 && checked),mode)
            if ["mixed","anotherPaid","latePaid","transport","inFlight"].contains(mode){precondition(result["status"] as? String=="payment",mode)}
            else {precondition(result["status"] as? String=="unknown",mode)}
            print(mode,"通过")
        }
    }
}
