import Foundation

struct OrderEntry: Codable {
    let train, seat, from, to, date: String
    var state: String
    // Display messages may contain private data. Persist only structured status diagnostics.
    enum CodingKeys:String,CodingKey { case train,seat,from,to,date,state,milestones,trace }
    var trace:[String]?
    var detail: String?
    var milestones: [String]?
    var displayFields: [String:Any] {
        ["train":train, "seat":seat, "state":state, "detail":detail ?? "", "milestones":milestones ?? []]
    }
}

struct OrderJournal: Codable {
    let kind: String
    var entries: [OrderEntry]
    var pending: String {
        if entries.contains(where: { ["submitted","unknown"].contains($0.state) }) { return kind }
        return entries.contains(where: { $0.state == "payment" }) ? kind + ":payment" : ""
    }
}

@MainActor
final class OrderBatch {
    typealias Plan = [String:String]
    typealias Sender = (Plan, () throws -> Void) async throws -> String
    struct Stopped: Error {}
    struct RouteMismatch: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    private let file: URL
    private var journal: OrderJournal
    var pending: String { journal.pending }
    typealias RetryCheck = @MainActor (Plan) async throws -> Bool
    private enum Completion {
        case sent(Plan,String)
        case retryReady(Plan)
        case done
    }
    private var retryTasks = [String:Task<Bool,Error>]()
    private var serverDelay=[String:Int]()
    func noteRetryDelay(_ seconds:Int,for train:String) {
        serverDelay[train]=seconds
    }
    private var limitSeconds = [String:Int]()
    private func backsOff(_ state:String)->Bool {
        state=="rateLimited" || state=="preflightBusy"
    }
    func reissuing(_ train:String, state:String) -> Bool {
        guard !stopped else { return false }
        if backsOff(state) { return !limitRetryBlocked }
        return limitSeconds[train] != nil && ["retryWaiting","retryChecking","preparing","submitted"].contains(state)
    }
    private var lastSubmit:ContinuousClock.Instant?
    private var userStopped = false
    private(set) var stopped = false
    private var formOwner: String?
    private var formWaiters: [(train:String, wake:CheckedContinuation<Void,Never>)] = []
    func enterForm(for train: String) async throws {
        guard !stopped else { throw Stopped() }
        try Task.checkCancellation()
        if formOwner == nil {
            formOwner = train
        } else {
            await withCheckedContinuation { formWaiters.append((train,$0)) }
        }
        guard !stopped, formOwner == train else { throw Stopped() }
        try Task.checkCancellation()
    }
    func releaseForm(for train: String) {
        guard formOwner == train else { return }
        formOwner = nil
        if stopped { wakeStoppedWaiters() }
        else if !formWaiters.isEmpty {
            let next = formWaiters.removeFirst()
            formOwner = next.train
            next.wake.resume()
        }
    }
    private func wakeStoppedWaiters() {
        for waiter in formWaiters { waiter.wake.resume() }
        formWaiters.removeAll()
    }
    private func stopSending() {
        stopped = true
        wakeStoppedWaiters()
        for work in retryTasks.values { work.cancel() }
    }
    private(set) var loginExpired=false
    func expireLogin() { loginExpired=true;stopSending() }
    func stop() { userStopped = true; stopSending() }
    func checkBeforeSend() throws { if stopped { throw Stopped() } }
    private(set) var restrictionReason:String?
    var accountRestricted: Bool { restrictionReason != nil }
    func noteResponse(for train:String,trace:[String],detail:String?) {
        guard let i=journal.entries.firstIndex(where:{$0.train==train}) else { return }
        journal.entries[i].trace=Array(((journal.entries[i].trace ?? []) + trace).suffix(96))
        if let detail { journal.entries[i].detail=detail }
    }
    func detail(for train: String) -> String? { journal.entries.first { $0.train == train }?.detail }
    static let cancellationLimitMessage = "今日订票受限。"
    private var issue: Error?
    // A failure before reserve() belongs to this train, not to the whole account.
    private var preparationIssue: Error?
    private(set) var winner: String?
    init(file: URL, kind: String) {
        self.file = file
        journal = OrderJournal(kind: kind, entries: [])
    }
    private func save() throws { try JSONEncoder().encode(journal).write(to:file, options:.atomic) }

    func progress(for train: String, state: String) -> [String] {
        guard let index = journal.entries.firstIndex(where: { $0.train == train }) else { return [] }
        var steps = journal.entries[index].milestones ?? []
        if ["submitted","queued"].contains(state), !steps.contains(state) {
            steps.append(state)
            journal.entries[index].milestones = steps
            do { try save() } catch { stopSending(); issue = error }
        }
        return steps
    }

    func run(plans: [Plan], capacity: () -> Int, retryDelay: Duration = .seconds(5),
             refresh: RetryCheck? = nil, reconcile: RetryCheck? = nil, send: @escaping Sender,
             event: @escaping (String,String) async -> Void) async throws -> [String:Any] {
        guard !plans.isEmpty, Set(plans.compactMap { $0["train"] }).count == plans.count else {
            throw RailError("同一轮每个车次只能发起一笔预订。")
        }
        try save()
        var queue = plans
        var repaired = Set<String>(), retried = Set<String>()
        await withTaskGroup(of:Completion.self) { group in
            var active = 0
            while true {
                while !stopped, !Task.isCancelled, active < max(1,capacity()), !queue.isEmpty {
                    let plan = queue.removeFirst()
                    let allowRepair = plans.count > 1 && !repaired.contains(plan["train"]!)
                    active += 1
                    group.addTask { @MainActor in
                        let status = await self.perform(plan,allowRouteRetry:allowRepair,send:send,event:event)
                        return .sent(plan,status)
                    }
                }
                var retry:Plan?
                var retryState="rateLimited"
                var limitDeadline:ContinuousClock.Instant?
                switch await group.next() {
                case nil: return
                case let .sent(plan,status):
                    active -= 1
                    let train = plan["train"]!
                    if ["timeoutRetry","routeRecheck"].contains(status), repaired.insert(train).inserted {
                        queue.append(plan)
                    } else if status == "unknown", journal.kind == "booking", let reconcile {
                        // Read-only work continues after stop or another train's success.
                        group.addTask { @MainActor in
                            await event(train,self.accountRestricted ? "checkingRestrictedOrder":"reconciling")
                            if (try? await reconcile(plan)) == true {
                                if self.winner == nil { self.winner=train }
                                self.stopSending()
                                await self.record(train,"payment",nil,event)
                            } else {
                                await event(train,"unknown")
                            }
                            return .done
                        }
                    } else if backsOff(status),journal.kind=="booking",refresh != nil,
                              !stopped,!limitRetryBlocked {
                        retryState=status
                        let seconds=min(3,(limitSeconds[train] ?? 0)+1)
                        limitSeconds[train]=seconds
                        let suggested=serverDelay.removeValue(forKey:train) ?? 0
                        limitDeadline=ContinuousClock.now.advanced(by:.seconds(suggested>0 ? suggested:seconds))
                        retry=plan
                    } else if status=="retryableRejection" {
                        limitSeconds[train]=nil
                        retry=plan
                    }
                case let .retryReady(plan):
                    queue.append(plan)
                case .done: break
                }
                if let plan=retry,let train=plan["train"],journal.kind=="booking",let refresh,
                   !stopped,limitDeadline != nil || retried.insert(train).inserted {
                    let deadline=limitDeadline ?? ContinuousClock.now.advanced(by:retryDelay)
                    let limited=limitDeadline != nil
                    let blockedState=retryState
                    let work = Task { @MainActor in
                        if deadline > .now { try await Task.sleep(until:deadline,clock:.continuous) }
                        try Task.checkCancellation()
                        guard !self.stopped else { throw Stopped() }
                        if limited && self.limitRetryBlocked { throw Stopped() }
                        await event(train,"retryChecking")
                        try Task.checkCancellation()
                        return try await refresh(plan)
                    }
                    retryTasks[train]=work
                    await event(train,"retryWaiting")
                    group.addTask { @MainActor in
                        defer { self.retryTasks[train]=nil }
                        do {
                            let enough=try await work.value
                            if self.stopped || (limited && self.limitRetryBlocked) { throw Stopped() }
                            if enough { return .retryReady(plan) }
                            await self.record(train,"retryUnavailable","刷新后未能确认原车次和席别可供全部乘车人预订。",event)
                        } catch {
                            if self.stopped || work.isCancelled {
                                await self.record(train,self.stopState,nil,event)
                            } else if limited && self.limitRetryBlocked {
                                await self.record(train,blockedState,self.detail(for:train),event)
                            } else {
                                await self.record(train,"failed","未发起重试："+error.localizedDescription,event)
                            }
                        }
                        return .done
                    }
                }
            }
        }
        if stopped {
            for plan in queue {
                if let train=plan["train"], journal.entries.contains(where:{$0.train==train}) {
                    await record(train,stopState,nil,event)
                }
            }
        }
        if (winner != nil || accountRestricted) && !userStopped {
            let attempted = Set(journal.entries.map(\.train))
            for plan in plans {
                guard let train = plan["train"], !attempted.contains(train) else { continue }
                journal.entries.append(OrderEntry(train:train, seat:plan["seat"] ?? "", from:plan["from"] ?? "",
                                                  to:plan["to"] ?? "", date:plan["date"] ?? "", state:stopState))
                await event(train,stopState)
            }
        }
        let pending = journal.pending
        try save()
        let states = journal.entries.map(\.displayFields)
        if let winner { return ["status":"payment","train":winner,"pending":pending,"entries":states] }
        if !pending.isEmpty {
            if let restrictionReason { return ["status":"accountBlockedPending","detail":restrictionReason,"entries":states] }
            return ["status":"unknown","entries":states]
        }
        if let restrictionReason { return ["status":"accountBlocked","detail":restrictionReason,"entries":states] }
        if userStopped { return ["status":"stopped","entries":states] }
        if let error=issue ?? preparationIssue { throw error }
        if journal.entries.contains(where: { $0.state == "preview" }) { return ["status":"preview","entries":states] }
        try Task.checkCancellation()
        if !retried.isEmpty { return ["status":"retryEnded","entries":states] }
        if journal.entries.contains(where:{$0.state == "rejected" || backsOff($0.state)}) { return ["status":"rejected","entries":states] }
        let rejected = journal.entries.contains { $0.state == "retryableRejection" }
        return ["status":rejected ? "retryableRejection" : "soldOut","entries":states]
    }

    private var limitRetryBlocked:Bool {
        issue != nil || journal.entries.contains { $0.state == "unknown" }
    }
    private var stopState: String { (winner != nil || accountRestricted) && !userStopped ? "autoStopped":"skipped" }
    private func record(_ train:String, _ state:String, _ detail:String?, _ event:(String,String) async -> Void) async {
        guard let i=journal.entries.firstIndex(where:{$0.train==train}) else { return }
        journal.entries[i].state=state
        journal.entries[i].detail=detail
        do { try save() } catch { stopSending(); issue=error }
        await event(train,state)
    }

    private func perform(_ plan: Plan, allowRouteRetry: Bool, send: Sender, event: (String,String) async -> Void) async -> String {
        guard !stopped, !Task.isCancelled, let train = plan["train"] else { return stopState }
        defer { releaseForm(for:train) }
        let i: Int
        let previousAttempt = journal.entries.firstIndex(where: { $0.train == train })
        let limitedRetry = previousAttempt.map { backsOff(journal.entries[$0].state) } ?? false
        if let previous = previousAttempt {
            i = previous
            if limitedRetry && limitRetryBlocked {
                await event(train,journal.entries[i].state)
                return journal.entries[i].state
            }
            journal.entries[i].state = "preparing"
            journal.entries[i].detail = nil
            journal.entries[i].milestones = nil
        } else {
            i = journal.entries.count
            journal.entries.append(OrderEntry(train:train, seat:plan["seat"] ?? "", from:plan["from"] ?? "",
                                              to:plan["to"] ?? "", date:plan["date"] ?? "", state:"preparing"))
        }
        await event(train,"preparing")
        let status: String
        do {
            guard !stopped else { throw Stopped() }
            try Task.checkCancellation()
            status = try await send(plan) {
                guard !self.stopped else { throw Stopped() }
                try Task.checkCancellation()
                if limitedRetry && self.limitRetryBlocked { throw Stopped() }
                let now=ContinuousClock.now
                if let last=self.lastSubmit {
                    let gap=last.duration(to:now).components
                    let ms=gap.seconds*1000 + gap.attoseconds/1_000_000_000_000_000
                    self.noteResponse(for:train,trace:["submitGapMs=\(ms)"],detail:nil)
                }
                self.lastSubmit=now
                self.journal.entries[i].state = "submitted"
                do { try self.save() } catch {
                    self.issue=error
                    self.stopSending()
                    throw error
                }
            }
        } catch is RouteMismatch where allowRouteRetry && journal.entries[i].state == "preparing" {
            status = "routeRecheck"
        } catch let timeout as RailPageTimeout where journal.kind == "booking" && journal.entries[i].state == "preparing" {
            if previousAttempt == nil {
                status = "timeoutRetry"
            } else {
                status = "failed"
                let failure = RailPageTimeout(message:"已重试一次，本次尝试未提交。" + timeout.message)
                journal.entries[i].detail = failure.message
                preparationIssue = failure
            }
        } catch let timeout as RailPageTimeout where journal.kind == "booking" && journal.entries[i].state == "submitted" {
            status = "unknown"
            journal.entries[i].detail = timeout.message
        } catch is Stopped {
            status = stopState
        } catch {
            status = journal.entries[i].state == "submitted" ? "unknown" : "failed"
            journal.entries[i].detail = (error as? RailError)?.message ?? error.localizedDescription
            if journal.kind != "booking" {
                issue = error
                stopSending()
            } else if status=="failed" {
                preparationIssue=error
            }
        }
        // An exact-reference lookup was already attempted. Never retry it as a different order by itinerary only.
        let visibleState: String
        switch status {
        case "checkedUnknown": visibleState = "unknown"
        case "accountBlocked":
            if restrictionReason == nil { restrictionReason=journal.entries[i].detail ?? Self.cancellationLimitMessage }
            visibleState = status
            journal.entries[i].detail = journal.entries[i].detail ?? Self.cancellationLimitMessage
            stopSending()
        case "rejected":
            visibleState = status
            journal.entries[i].detail = journal.entries[i].detail ?? "提交订单 · 未收到具体原因。"
        case "existingUnpaid":
            visibleState = "failed"
            let error = RailError(journal.entries[i].detail ?? "铁路提示有未处理的订单。")
            journal.entries[i].detail = error.localizedDescription
            issue = error
        default: visibleState = status
        }
        journal.entries[i].state = visibleState
        if status == "payment" && winner == nil { winner = train }
        if status == "payment" || (status == "unknown" && journal.kind != "booking") { stopSending() }
        do { try save() } catch { stopSending(); issue = error }
        await event(train,visibleState)
        return status
    }
}
