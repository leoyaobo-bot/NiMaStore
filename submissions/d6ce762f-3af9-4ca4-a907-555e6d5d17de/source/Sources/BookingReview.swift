import Foundation

extension Train {
    var key: String { [id,fromCode,toCode,departure].joined(separator:"/") }
    func offers(_ seat:String) -> Bool {
        guard let value=seats[seat] else { return false }
        return !["","--","*"].contains(value)
    }
    func enough(_ seat:String,_ count:Int) -> Bool {
        guard availability=="Y", let value=seats[seat] else { return false }
        return value=="有" || (Int(value) ?? 0) >= count
    }
}

@MainActor final class BookingReview {
    typealias Plan = OrderBatch.Plan
    let http: RailHTTP
    let resources: URL
    private var tickets = [String:String]()
    private var references = [String:String]()
    private var restrictedLookup: Task<[String:Any],Error>?
    var allocations = [String:String]()
    init(_ http:RailHTTP, resources:URL) { self.http=http; self.resources=resources }
    func script(_ name:String) throws -> String {
        try String(contentsOf:resources.appendingPathComponent(name+".js"),encoding:.utf8)
    }
    private(set) var profiles=[String:PassengerFare]()
    func passengers() async throws -> [String] {
        let reply=try await http.postJSON("/otn/confirmPassenger/getPassengerDTOs",fields:[:])
        guard reply["status"] as? Bool == true,
              let rows=(reply["data"] as? [String:Any])?["normal_passengers"] as? [[String:Any]] else {
            throw RailError("未能读取铁路乘车人名单，请刷新或重新登录。")
        }
        let names=rows.compactMap{$0["passenger_name"] as? String}
        let unique=names.filter { name in !name.isEmpty && names.filter{$0==name}.count==1 }
        profiles.removeAll()
        for row in rows {
            if let name=row["passenger_name"] as? String, unique.contains(name) { profiles[name]=PassengerFare(row) }
        }
        return unique
    }
    func query(_ date:String,_ from:String,_ to:String, refresh:Bool=false) async throws -> [Train] {
        let result=try await http.evaluate(script("rail-inventory"),args:["operation":"query","date":date,"from":from,"to":to])
        guard let json=result["json"] as? String else { throw RailError(result["error"] as? String ?? "余票查询失败。") }
        var fresh=[String:String]()
        let rows=try RailService.decode(Data(json.utf8),date:date){ fresh[$0.key]=$1 }
        if refresh { tickets.merge(fresh){_,new in new} } else { tickets=fresh }
        return rows
    }
    func begin() { references.removeAll(); allocations.removeAll(); restrictedLookup=nil }
    func params(_ p:Plan) throws -> [String:Any] {
        var args:[String:Any]=p
        let names=try JSONDecoder().decode([String].self,from:Data((p["names"] ?? "").utf8))
        guard !names.isEmpty, Set(names).count==names.count else { throw RailError("请核对乘车人。") }
        args["names"]=names
        for key in ["ticketTypes","rosterTypes"] {
            guard let raw=p[key] else { continue }
            let values=try JSONDecoder().decode([String].self,from:Data(raw.utf8))
            guard values.count==names.count,values.allSatisfy({["1","2"].contains($0)}) else { throw RailError("请核对乘车人票种。") }
            args[key]=values
        }
        return args
    }
    // The queue receipt can arrive before the unpaid order is visible.
    // Recheck only reads. Never drop a known order reference to match by itinerary.
    func reconcile(_ p:Plan, batch:OrderBatch) async throws -> Bool {
        let clock=ContinuousClock()
        let deadline=clock.now.advanced(by:.seconds(10))
        for delay in [0,1,2,4] {
            if delay>0 {
                guard !batch.accountRestricted, clock.now.advanced(by:.seconds(delay)) <= deadline else { break }
                try await Task.sleep(for:.seconds(delay))
                if batch.accountRestricted { break }
            }
            try Task.checkCancellation()
            do {
                let status=try await verify(p,restricted:batch.accountRestricted)
                batch.noteResponse(for:p["train"]!,trace:["orderLookup "+status.rawValue],detail:nil)
                if status == .matched { return true }
                if status == .mismatch { break }
            } catch {
                batch.noteResponse(for:p["train"]!,trace:["orderLookup unavailable"],detail:nil)
            }
        }
        return false
    }
    private enum Lookup:String { case matched, missing, mismatch, invalid }
    private func verify(_ p:Plan, restricted:Bool) async throws -> Lookup {
        func lookup() async throws -> [String:Any] {
            try await http.postJSON("/otn/queryOrder/queryMyOrderNoComplete",fields:["_json_att":""])
        }
        let reply:[String:Any]
        if restricted {
            if restrictedLookup == nil { restrictedLookup=Task { try await lookup() } }
            reply=try await restrictedLookup!.value
        } else { reply=try await lookup() }
        guard reply["status"] as? Bool == true, let data=reply["data"] as? [String:Any] else { return .invalid }
        let train=p["train"]!
        let result=try await http.evaluate(script("rail-match")+"""

        const matches=(data.orderDBList||[]).filter(o=>(!id || o.sequence_no===id) && matchReceiptOrder(data,o.sequence_no,plan));
        if(matches.length!==1)return {ok:false, conflict:matches.length>1 ||
          (!!id && (data.orderDBList||[]).some(o=>o.sequence_no===id))};
        const seats=matches[0].tickets.filter(t=>t.seat_name||t.seat_no).map(t=>({name:t.passengerDTO.passenger_name,seat:String(t.seat_name||t.seat_no)}));
        return {ok:true,seats};
        """,args:["plan":try params(p),"data":data,"id":references[train] ?? ""])
        allocations[train]=(result["seats"] as? [[String:String]])?.compactMap { row -> String? in
            guard let name=row["name"], let seat=row["seat"] else { return nil }
            return PassengerName.masked(name)+" "+seat
        }.joined(separator:"、")
        if result["ok"] as? Bool == true { return .matched }
        return result["conflict"] as? Bool == true ? .mismatch : .missing
    }
    static func preflightDelay(_ result:[String:Any])->Int? {
        guard let info=result["transient"] as? [String:Any],let code=info["code"] as? Int,
              let hints=info["waits"] as? [String] else {return nil}
        if ![429,502,503,504].contains(code) {
            guard let message=info["message"] as? String,
                  message.wholeMatch(of:/(?:系统繁?忙|服务器暂时不可用|(?:您的)?请求(?:过于|太)频繁)[，,。！! ]*请稍后(?:重试|再试)[！!。]*/) != nil else {return nil}
        }
        var delay=0
        for hint in hints {
            let value=hint.trimmingCharacters(in:.whitespaces)
            if let seconds=Int(value),seconds>=0,seconds<=86400 {
                delay=max(delay,seconds)
            } else {
                let format=DateFormatter()
                format.locale=Locale(identifier:"en_US_POSIX")
                format.timeZone=TimeZone(secondsFromGMT:0)
                format.dateFormat="EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                guard let date=format.date(from:value),date.timeIntervalSinceNow<=86400 else {return nil}
                delay=max(delay,Int(ceil(date.timeIntervalSinceNow)))
            }
        }
        return delay
    }
    func send(_ p:Plan, batch:OrderBatch, reserve:() throws -> Void,
              progress:(String)->Void) async throws -> String {
        let train=p["train"]!, standby=p["kind"]=="standby"
        guard let ticket=tickets[p["key"]!] else { throw RailError("缺少本次预订凭据，请重新查询车次。") }
        var plan=try params(p)
        plan["ticket"]=ticket
        plan["code"]=RailService.standbyCodes[p["seat"]!]
        let code="const scope=(globalThis.orders ??= Object.create(null))[key] ??= {};\n" +
            (try script(standby ? "rail-standby":"rail-http-order"))
        let key=UUID().uuidString
        defer { http.clearOrder(key) }
        // Check between preflight requests as well as at the final submission boundary.
        let mayPrepare: @convention(block) () -> Bool = { !batch.stopped }
        var draftHTML=""
        func phase(_ phase:String) async throws -> String {
            let result=try await http.evaluate(code,args:["key":key,"plan":plan,"phase":phase,"draftHTML":draftHTML,"mayPrepare":mayPrepare])
            if phase=="prepare" { try batch.checkBeforeSend() }
            batch.noteResponse(for:train,trace:result["trace"] as? [String] ?? [],detail:result["detail"] as? String)
            if !standby,phase=="prepare",let delay=Self.preflightDelay(result) {
                batch.noteRetryDelay(delay,for:train)
                batch.noteResponse(for:train,trace:[],detail:result["reason"] as? String)
                return "preflightBusy"
            }
            if let reason=result["reason"] as? String { throw RailError(reason) }
            if let error=result["error"] as? String { throw RailError(error) }
            if let id=result["orderID"] as? String { references[train]=id }
            if result["status"] as? String == "rateLimited",let delay=result["retrySeconds"] as? Int {
                batch.noteRetryDelay(delay,for:train)
            }
            return result["status"] as? String ?? "unknown"
        }
        try batch.checkBeforeSend()
        if !standby {
            // Keep the session draft stable through getQueueCount. OrderBatch.perform releases it on early exits.
            try await batch.enterForm(for:train)
            let inventory=try script("rail-inventory")
            func load(_ operation:String) async throws -> [String:Any] {
                try batch.checkBeforeSend()
                let response=try await http.evaluate(inventory,args:["operation":operation,"ticket":ticket,
                    "date":p["date"]!,"from":p["from"]!,"to":p["to"]!,"names":plan["names"]!])
                batch.noteResponse(for:train,trace:response["trace"] as? [String] ?? [],detail:response["detail"] as? String)
                return response
            }
            for operation in ["draft","form"] {
                var response=try await load(operation)
                if operation=="form",response["checkSession"] as? Bool == true {
                    try batch.checkBeforeSend()
                    let reason=response["error"] as? String ?? "确认资料重定向。"
                    let check=try? await http.evaluate(inventory,args:["operation":"checkUser"])
                    let active=check?["loggedIn"] as? Bool
                    let state=active.map { $0 ? "active":"expired" } ?? "unknown"
                    batch.noteResponse(for:train,trace:["checkUser "+state],detail:nil)
                    guard let active else { throw RailError(reason+"暂时无法核实登录状态。") }
                    guard active else {
                        batch.expireLogin()
                        throw RailError(reason+"登录已失效，请重新扫码。")
                    }
                    // Keep the same train's draft locked. Never repeat the booking POST.
                    response=try await load("form")
                    if response["checkSession"] as? Bool == true {
                        throw RailError((response["error"] as? String ?? reason)+"已核实登录有效，重读一次仍未取得资料。")
                    }
                }
                try batch.checkBeforeSend()
                if let error=response["error"] as? String {
                    if error.contains("取消次数过多") && error.contains("不能继续受理") {
                        batch.noteResponse(for:train,trace:[],detail:error)
                        return "accountBlocked"
                    }
                    if error.contains(/未(?:完成|处理|支付)的?(?:车票)?订单|待支付订单|未付款订单/) {
                        batch.noteResponse(for:train,trace:[],detail:error)
                        return "existingUnpaid"
                    }
                    if let delay=Self.preflightDelay(response) {
                        batch.noteRetryDelay(delay,for:train)
                        batch.noteResponse(for:train,trace:[],detail:error)
                        return "preflightBusy"
                    }
                    throw RailError(error)
                }
                if response["soldOut"] as? Bool == true { return "soldOut" }
                if operation=="draft" {
                    guard response["ready"] as? Bool == true else { throw RailError("未能确认预订准备结果。") }
                } else {
                    guard let html=response["html"] as? String,!html.isEmpty else { throw RailError("未能读取订单确认资料。") }
                    draftHTML=html
                }
            }
        }
        try batch.checkBeforeSend()
        let ready=try await phase("prepare")
        if ready=="accountBlocked" || ready=="preflightBusy" { return ready }
        if ready=="blocked" { return "existingUnpaid" }
        guard ready=="ready" else { throw RailError("未收到有效的预检结果，未提交。") }
        if !standby { batch.releaseForm(for:train) }
        #if RAIL_TEST_ONLY
        return "preview"
        #else
        try reserve()
        progress("submitted")
        draftHTML=""
        let submitted=try await phase("confirm")
        if submitted=="blocked" { return "existingUnpaid" }
        guard submitted=="queued" else { return submitted }
        progress("queued")
        for _ in 0..<18 {
            let status=try await phase("poll")
            if status=="confirmed" {
                progress("reconciling")
                return (try? await reconcile(p,batch:batch)) == true ? "payment":"checkedUnknown"
            }
            if status != "waiting" { return status }
            try await Task.sleep(for:.seconds(1))
        }
        return "unknown"
        #endif
    }
}
