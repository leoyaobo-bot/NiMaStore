import Foundation

@main enum RateLimitCheck {
    @MainActor static func main() async throws {
        func delay(_ code:Int,_ message:String,_ waits:[String]=[])->Int? {
            BookingReview.preflightDelay(["transient":["code":code,"message":message,"waits":waits]])
        }
        precondition(delay(503,"",["2","7"])==7 && delay(429,"")==0)
        precondition(delay(200,"系统忙，请稍后重试")==0 && delay(200,"系统繁忙，请稍后再试！")==0)
        precondition(delay(200,"余票不足")==nil && delay(200,"系统忙，请稍后重试",["invalid"])==nil)
        let plans=[ "G3","G565" ].map { ["train":$0,"seat":"二等座","names":"[\"甲\",\"乙\"]"] }
        do {
            let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer {try? FileManager.default.removeItem(at:file)}
            let batch=OrderBatch(file:file,kind:"booking")
            var attempts=0
            let result=try await batch.run(plans:plans,capacity:{1},refresh:{_ in true},send:{plan,reserve in
                if plan==plans[0] {throw RailError("本车席别校验失败")}
                attempts+=1
                if attempts==1 {return "preflightBusy"}
                try reserve()
                return "payment"
            },event:{_,_ in})
            precondition(attempts==2 && result["status"] as? String=="payment")
        }
        for otherDelay in [0,2300] {
            let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:file) }
            let batch=OrderBatch(file:file,kind:"booking")
            var attempts=0, waiting=false, retryBeforeReceipt=false, finished=false
            let start=ContinuousClock.now
            let result=try await batch.run(plans:plans,capacity:{2},refresh:{_ in true},send:{p,reserve in
                try reserve()
                if p==plans[0] {
                    try await Task.sleep(for:.milliseconds(otherDelay))
                    finished=true
                    return "soldOut"
                }
                attempts+=1
                if attempts==1 && otherDelay==0 {batch.noteRetryDelay(2,for:"G565")}
                if attempts==2 { retryBeforeReceipt = !finished }
                return attempts==1 ? (otherDelay>0 ? "preflightBusy":"rateLimited"):"payment"
            },event:{train,state in
                if train=="G565" && state=="retryWaiting" {
                    waiting=true
                    for step in ["retryWaiting","retryChecking","preparing","submitted"] {
                        precondition(batch.reissuing(train,state:step))
                    }
                    precondition(!batch.reissuing(train,state:"queued") && !batch.reissuing("G3",state:"submitted"))
                }
            })
            let elapsed=start.duration(to:.now)
            print("模拟在途耗时",otherDelay,"ms，批次耗时",elapsed)
            precondition(attempts==2 && result["status"] as? String=="payment")
            precondition(waiting && elapsed >= .milliseconds(max(2000,otherDelay)))
            if otherDelay>0 { precondition(retryBeforeReceipt,"G565 重试被 G3 回执阻塞") }
        }
        for mode in ["again","accountBlocked","payment","unknown","existingUnpaid","soldOut","stop","short"] {
            let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:file) }
            let batch=OrderBatch(file:file,kind:"booking")
            var calls=0, refreshes=0, otherDone=false
            var stamps=[ContinuousClock.Instant]()
            let result=try? await batch.run(plans:plans,capacity:{2},retryDelay:.milliseconds(10),refresh:{ p in
                precondition(otherDone && p==plans[1])
                refreshes+=1
                return mode != "short"
            },reconcile:{_ in false},send:{p,reserve in
                try reserve()
                if p==plans[0] {
                    try await Task.sleep(for:.milliseconds(45))
                    otherDone=true
                    return ["stop","short","again"].contains(mode) ? "soldOut":mode
                }
                calls+=1
                stamps.append(.now)
                precondition(calls<=6)
                return calls==1 || (mode=="again" && calls<=5) ? "rateLimited":"payment"
            },event:{_,state in
                if mode=="stop" && state=="retryWaiting" { batch.stop() }
            })
            precondition(refreshes==(mode=="again" ? 5 : ["soldOut","short"].contains(mode) ? 1:0),mode)
            precondition(calls==(mode=="again" ? 6 : mode=="soldOut" ? 2:1),mode)
            let saved=try String(contentsOf:file,encoding:.utf8)
            precondition(saved.contains("submitGapMs=") && !saved.contains("甲"))
            if mode=="again" {
                precondition(result?["status"] as? String=="payment")
                for (i,seconds) in [1,2,3,3,3].enumerated() {
                    let gap=stamps[i].duration(to:stamps[i+1])
                    print("重试间隔",gap)
                    precondition(gap >= .seconds(seconds) && gap < .seconds(seconds+1))
                }
            }
            if mode=="existingUnpaid" { precondition(result == nil) }
            if mode=="soldOut" { precondition(result?["status"] as? String=="payment") }
            if mode=="stop" { precondition(result?["status"] as? String=="stopped") }
        }
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        let pair=OrderBatch(file:file,kind:"booking")
        var waits=[String:Int](), sends=[String:Int]()
        let result=try await pair.run(plans:plans,capacity:{2},refresh:{_ in true},send:{plan,reserve in
            try reserve()
            sends[plan["train"]!,default:0]+=1
            return "rateLimited"
        },event:{train,state in
            if state=="retryWaiting" {
                waits[train,default:0]+=1
                if waits["G3"]==2 && waits["G565"]==2 { pair.stop() }
            }
        })
        precondition(result["status"] as? String=="stopped" && sends==["G3":2,"G565":2])
        precondition(!pair.reissuing("G3",state:"retryWaiting"))
        print("双车连续限频后同时终止通过")
        print("连续限频按 1、2、3、3、3 秒退避、与其他车次排队并行、限购停发和待核实不重发通过")
    }
}
