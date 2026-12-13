import Foundation

@main enum OrderBatchCheck {
    @MainActor static func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            if ContinuousClock.now > deadline { throw RailError("回执并发测试超时") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let file = dir.appendingPathComponent("pending")
        let plans = ["G105","G107","G109"].map { ["train":$0, "seat":"二等座"] }
        for old in ["booking:payment","booking","unreadable-old-record"] {
            try Data(old.utf8).write(to:file)
            let current = OrderBatch(file:file,kind:"booking")
            let receipt = try await current.run(plans:[plans[0]],capacity:{1},send:{_,_ in "preview"},event:{_,_ in})
            precondition(receipt["status"] as? String == "preview")
        }
        let limited = OrderBatch(file:file,kind:"booking")
        var limitSends = 0
        let rejected = try await limited.run(plans:plans,capacity:{1},
            refresh:{ _ in fatalError("账号限制后不应重试") },
            reconcile:{ _ in fatalError("账号限制后不应查单") },
            send:{ _,reserve in
                try reserve()
                limitSends += 1
                return "accountBlocked"
            }, event:{ _,_ in })
        precondition(limitSends == 1 && limited.pending.isEmpty)
        precondition(rejected["status"] as? String == "accountBlocked")
        precondition(rejected["detail"] as? String == OrderBatch.cancellationLimitMessage)
        let mixedLimit = OrderBatch(file:file, kind:"booking")
        var waiting = false, checked = 0
        let mixedResult = try await mixedLimit.run(plans:plans, capacity:{2}, reconcile:{ plan in
            precondition(mixedLimit.accountRestricted && plan["train"] == "G105")
            checked += 1
            return false
        }, send:{ plan,reserve in
            if plan["train"] == "G105" {
                try reserve()
                waiting = true
                try await wait { mixedLimit.accountRestricted }
                do {
                    try mixedLimit.checkBeforeSend()
                    preconditionFailure("账号受限后还能发起请求")
                } catch is OrderBatch.Stopped {}
                return "unknown"
            }
            precondition(plan["train"] == "G107")
            try await wait { waiting }
            return "accountBlocked"
        }, event:{ _,_ in })
        precondition(checked == 1 && mixedResult["status"] as? String == "accountBlockedPending")
        let mixedStates = Dictionary(uniqueKeysWithValues:(mixedResult["entries"] as! [[String:Any]]).map {
            ($0["train"] as! String,$0["state"] as! String)
        })
        precondition(mixedStates == ["G105":"unknown","G107":"accountBlocked","G109":"autoStopped"])
        let three = OrderBatch(file:file,kind:"booking")
        var submitted=false, verified=[String]()
        let report=try await three.run(plans:["G531","G547","G1"].map{["train":$0,"seat":"二等座"]},capacity:{3},
            reconcile:{ p in verified.append(p["train"]!); return false },
            send:{ p,reserve in
                switch p["train"] {
                case "G531": throw RailError("车次不匹配，未提交。")
                case "G547":
                    try reserve()
                    submitted=true
                    try await wait { three.accountRestricted }
                    return "unknown"
                default:
                    try await wait { submitted && three.detail(for:"G531") != nil }
                    try reserve()
                    return "accountBlocked"
                }
            },event:{_,_ in})
        precondition(report["status"] as? String == "accountBlockedPending" && verified == ["G547"])
        let outcomes=Dictionary(uniqueKeysWithValues:(report["entries"] as! [[String:Any]]).map {
            ($0["train"] as! String,$0["state"] as! String)
        })
        precondition(outcomes == ["G531":"failed","G547":"unknown","G1":"accountBlocked"])
        for end in ["preview","payment","unknown","stop"] {
            let group = OrderBatch(file:file,kind:"booking")
            var checked=Set<String>(), entered=[String](), activeForms=0
            let result = try await group.run(plans:plans,capacity:{3},send:{ plan,reserve in
                let id=plan["train"]!
                checked.insert(id)
                try await wait { checked.count==3 }
                try await group.enterForm(for:id)
                entered.append(id); activeForms+=1
                defer { activeForms-=1 }
                precondition(activeForms==1)
                try await Task.sleep(for:.milliseconds(20))
                if end=="stop" { group.stop();try group.checkBeforeSend() }
                if end != "preview" { try reserve() }
                return end
            },event:{_,_ in})
            precondition(checked.count==3 && entered.count==(["preview","unknown"].contains(end) ? 3:1))
            precondition(result["status"] as? String == (end=="stop" ? "stopped":end))
            if FileManager.default.fileExists(atPath:file.path){try FileManager.default.removeItem(at:file)}
        }
        // G3 times out after submission. G565 may still be preparing or already awaiting its receipt.
        for alreadySubmitted in [false,true] {
            let batch = OrderBatch(file:file,kind:"booking")
            let pair = ["G3","G565"].map { ["train":$0,"seat":"二等座"] }
            var submitted=[String:Int](), events=Set<String>()
            let result = try await batch.run(plans:pair,capacity:{2},send:{plan,reserve in
                let train=plan["train"]!
                if train=="G565" && !alreadySubmitted { try await wait { events.contains("G3 unknown") } }
                try reserve();submitted[train,default:0]+=1
                if train=="G3" {
                    if alreadySubmitted { try await wait { submitted["G565"]==1 } }
                    throw RailPageTimeout(message:"等候铁路回执超时")
                }
                try await wait { events.contains("G3 unknown") }
                return "payment"
            },event:{train,state in events.insert(train+" "+state)})
            precondition(submitted==["G3":1,"G565":1] && result["train"] as? String=="G565")
            precondition(result["pending"] as? String=="booking")
        }
        for late in ["unknown","payment","soldOut"] {
            var replies: [String:CheckedContinuation<String,Never>] = [:]
            var events: [String] = []
            let runner = OrderBatch(file:file, kind:"booking")
            let work = Task {
                try await runner.run(plans:plans, capacity:{2}, send:{ plan, reserve in
                    let train = plan["train"]!
                    try await runner.enterForm(for:train)
                    runner.releaseForm(for:train)
                    try reserve()
                    return await withCheckedContinuation { replies[train] = $0 }
                }, event:{ events.append($0+" "+$1) })
            }
            try await wait { replies.count == 2 }
            _ = runner.progress(for:"G105",state:"submitted")
            _ = runner.progress(for:"G107",state:"submitted")
            _ = runner.progress(for:"G107",state:"queued")
            _ = runner.progress(for:"G107",state:"queued")
            let staged = try JSONDecoder().decode(OrderJournal.self,from:Data(contentsOf:file))
            precondition(Set(staged.entries.map(\.train)) == Set(["G105","G107"]))
            precondition(staged.entries.allSatisfy { $0.state == "submitted" })
            precondition(staged.entries.first { $0.train == "G107" }?.milestones == ["submitted","queued"])
            precondition(staged.entries.first { $0.train == "G105" }?.milestones == ["submitted"])
            replies["G107"]!.resume(returning:"payment")
            try await wait { events.contains("G107 payment") }
            precondition(replies["G109"] == nil)
            replies["G105"]!.resume(returning:late)
            let result = try await work.value
            precondition(result["train"] as? String == "G107" && result["status"] as? String == "payment")
            let final = try JSONDecoder().decode(OrderJournal.self,from:Data(contentsOf:file))
            precondition(final.entries.first { $0.train == "G105" }?.state == late)
            precondition(final.pending == (late == "unknown" ? "booking" : "booking:payment"))
            precondition(!events.contains("G109 preparing") && events.contains("G109 autoStopped"))
            try FileManager.default.removeItem(at:file)
        }
        // The final button hasn't been clicked for G105. G107 has already gone to the railway.
        let stopping = OrderBatch(file:file, kind:"booking")
        var phases=Set<String>()
        var gates:[String:CheckedContinuation<Void,Never>]=[:]
        let interrupted=Task {
            try await stopping.run(plans:plans,capacity:{2},send:{ plan,reserve in
                let train=plan["train"]!
                try reserve()
                await withCheckedContinuation { gates[train]=$0 }
                if train=="G105" { try stopping.checkBeforeSend() }
                return "payment"
            },event:{phases.insert($0+" "+$1)})
        }
        try await wait { gates.count==2 }
        stopping.stop()
        gates.values.forEach { $0.resume() }
        let completed=try await interrupted.value
        precondition(completed["train"] as? String=="G107" && phases.contains("G105 skipped") && !phases.contains("G109 preparing"))
        try FileManager.default.removeItem(at:file)
        for outcome in ["recover","mismatchAgain","otherPaid","afterSubmit"] {
            let batch = OrderBatch(file:file, kind:"booking")
            var tries:[String:Int]=[:], active=0
            let groupPlans = plans.prefix(2).map { $0.merging(["names":"[\"示例甲\",\"示例乙\"]"]) { _, new in new } }
            do {
                let result = try await batch.run(plans:groupPlans,capacity:{2},send:{ plan,reserve in
                    let train=plan["train"]!
                    let attempt=tries[train,default:0]+1
                    tries[train]=attempt; active+=1
                    defer { active-=1 }
                    if train=="G105" {
                        if attempt==1 || outcome=="mismatchAgain" {
                            if outcome=="afterSubmit" { try reserve() }
                            throw OrderBatch.RouteMismatch(message:"确认页显示另一趟车")
                        }
                        precondition(attempt==2)
                        if outcome=="otherPaid" {
                            try await Task.sleep(for:.milliseconds(40))
                            try batch.checkBeforeSend()
                        }
                        try reserve(); return "payment"
                    }
                    try await Task.sleep(for:.milliseconds(15))
                    if outcome=="otherPaid" { try reserve();return "payment" }
                    return "soldOut"
                },event:{_,_ in})
                switch outcome {
                case "recover": precondition(result["train"] as? String=="G105" && tries["G105"]==2)
                case "otherPaid": precondition(result["train"] as? String=="G107" && tries["G105"]==2)
                case "afterSubmit": precondition(result["status"] as? String=="unknown" && tries["G105"]==1)
                default: fatalError("second mismatch accepted")
                }
            } catch is OrderBatch.RouteMismatch {
                precondition(outcome=="mismatchAgain" && tries["G105"]==2)
            }
            if FileManager.default.fileExists(atPath:file.path) {try FileManager.default.removeItem(at:file)}
        }
        for mode in ["recover", "allTimeout", "afterSubmit", "standby", "userStop", "otherPaid", "login"] {
            let batch = OrderBatch(file:file, kind:mode == "standby" ? "standby" : "booking")
            let candidates = Array(plans.prefix(["otherPaid", "allTimeout"].contains(mode) ? 3 : 1))
            var attempts = [String:Int](), events = [String]()
            do {
                let result = try await batch.run(plans:candidates, capacity:{1}, send:{ plan,reserve in
                    let train = plan["train"]!
                    attempts[train, default:0] += 1
                    if mode == "otherPaid" && train == "G107" { try reserve(); return "payment" }
                    if mode == "afterSubmit" { try reserve() }
                    if mode == "login" { throw RailError("登录已失效，请重新扫码。") }
                    if mode == "recover" && attempts[train] == 2 { return "preview" }
                    throw RailPageTimeout(message:"乘车人名单加载超时")
                }, event:{ _,state in
                    events.append(state)
                    if mode == "userStop" && state == "timeoutRetry" { batch.stop() }
                })
                let expected = ["recover":"preview","afterSubmit":"unknown","userStop":"stopped","otherPaid":"payment"]
                precondition(result["status"] as? String == expected[mode])
            } catch is RailPageTimeout {
                precondition(mode == "allTimeout" || mode == "standby")
            } catch is RailError {
                precondition(mode == "login")
            }
            let retryCount = mode == "allTimeout" ? 3 : (mode == "recover" || mode == "otherPaid" || mode == "userStop" ? 1 : 0)
            precondition(events.filter { $0 == "timeoutRetry" }.count == retryCount)
            precondition(attempts["G105"] == (["recover","allTimeout"].contains(mode) ? 2 : 1))
            if mode == "allTimeout" { precondition(attempts.values.sorted() == [2,2,2]) }
            if FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
        }
        for later in ["soldOut", "payment", "unknown", "stop"] {
            let batch = OrderBatch(file:file,kind:"booking")
            let result = try await batch.run(plans:Array(plans.prefix(2)),capacity:{1},send:{plan,reserve in
                try reserve()
                if plan["train"] == "G105" { return "retryableRejection" }
                return later
            },event:{_,state in
                if state == "retryableRejection" && later == "stop" { batch.stop() }
            })
            let expected = later == "soldOut" ? "retryableRejection" : later == "stop" ? "stopped" : later
            precondition(result["status"] as? String == expected)
            if FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
        }
        let duplicate = OrderBatch(file:file, kind:"booking")
        do {
            _ = try await duplicate.run(plans:[plans[0],plans[0]], capacity:{2}, send:{_,_ in fatalError()}, event:{_,_ in})
            fatalError("accepted duplicate")
        } catch is RailError {}
        var unavailable = [String]()
        let cleared = try await OrderBatch(file:file,kind:"booking").run(plans:plans,capacity:{1},send:{p,mark in
            try mark();unavailable.append(p["train"]!);return "soldOut"
        },event:{_,_ in})
        precondition(cleared["status"] as? String == "soldOut" && unavailable == ["G105","G107","G109"])
        let snapshot = try JSONDecoder().decode(OrderJournal.self,from:Data(contentsOf:file))
        precondition(snapshot.pending.isEmpty)
        print("通过：G105/G107 同时在途，G107 先成功，G109 停发，G105 晚到成功/无票/未知分别记录；重复车次拦截及无票清理")
    }
}
