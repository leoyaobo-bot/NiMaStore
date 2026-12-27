import SwiftUI

@MainActor final class TicketModel:ObservableObject {
    static func retryLabel(at date:Date) -> String {
        let frame=Int(date.timeIntervalSince1970*2) % 3
        return "正在重新发起"+String(repeating:".",count:1+frame)
    }
    static let zone=TimeZone(identifier:"Asia/Shanghai")!
    static func format(_ date:Date,_ pattern:String="yyyy-MM-dd HH:mm:ss")->String {
        let f=DateFormatter()
        f.locale=Locale(identifier:"en_US_POSIX")
        f.timeZone=zone
        f.dateFormat=pattern
        return f.string(from:date)
    }
    let file:URL
    let service:BookingReview
    private var stationCities=[String:String]()
    private var stations=[[String]]()
    let codes:[String:String]
    @Published var from="北京"; @Published var to="上海"; @Published var day=Date().addingTimeInterval(86400)
    @Published var rows=[Train](); @Published var selected=[Train](); @Published var seats=[String](); @Published var names=[String](); @Published var people=[String]()
    @Published var logged=false; @Published var busy=false; @Published var running=false; @Published var showing=false; @Published var login=false
    @Published var loginDisplay:LoginDisplay = .loading; @Published var title=""
    @Published private(set) var footerMessage=AttributedString()
    var message:String { String(footerMessage.characters) }
    func setMessage(_ text:String,_ color:Color) {
        var value=AttributedString(text)
        value.foregroundColor=color
        footerMessage=value
    }
    func appendMessage(_ text:String,_ color:Color) {
        var part=AttributedString(text)
        part.foregroundColor=color
        footerMessage.append(part)
    }
    @Published var states=[String:String](); @Published var summaries=[String:String]()
    @Published var details=[String:String]()
    @Published var standby=false; @Published var deadline="360"; @Published var now=Date()
    @Published var choices=[String:PassengerFare.Choice]()
    func fare(_ name:String)->PassengerFare.Kind { service.profiles[name]?.kind(date) ?? .unsupported }
    func group() throws -> FareGroup { try FareGroup(names,service.profiles,choices,date) }
    @Published var berths=[String:String]()
    var offset=0.0
    var batch:OrderBatch?
    @Published var stopped=false
    private var bookingTask:Task<Void,Never>?
    var date:String { Self.format(day,"yyyy-MM-dd") }
    var route:String { [date,from,to].joined(separator:"/") }
    var queried=""
    var seatList:[String] {
        let trains=selected.isEmpty ? rows:selected
        return ["二等座","一等座","商务座","硬座","硬卧","软卧","软座","一等卧","二等卧","高级软卧","动卧","特等座","优选一等座","无座"].filter { seat in
            trains.contains { !["","--","*"].contains($0.seats[seat] ?? "") || $0.availability=="IS_TIME_NOT_BUY" }
        }
    }
    init(file:URL,resources:URL,transport:RailHTTP?=nil) throws {
        self.file=file
        service=BookingReview(transport ?? RailHTTP(cookies:[]),resources:resources)
        let text=try service.script("codes")
        guard let a=text.firstIndex(of:"{"),let b=text.lastIndex(of:"}") else { throw RailError("车站表缺失。") }
        codes=try JSONDecoder().decode([String:String].self,from:Data(text[a...b].utf8))
        let stationFile=resources.lastPathComponent=="ui" && resources.deletingLastPathComponent().lastPathComponent != "Resources"
            ? resources.deletingLastPathComponent().appendingPathComponent("prototype/station-data.js")
            : resources.appendingPathComponent("station-data.js")
        if let raw=try? String(contentsOf:stationFile,encoding:.utf8) {
            stations=raw.components(separatedBy:.newlines).compactMap { row in
                guard row.hasPrefix("[") else {return nil}
                return try? JSONDecoder().decode([String].self,from:Data(row.trimmingCharacters(in:CharacterSet(charactersIn:", ")).utf8))
            }.filter{$0.count>=3}
            for row in stations where row.count>=4 { stationCities[row[0]]=row[3] }
        }
        if let data=try? Data(contentsOf:file),let journal=try? JSONDecoder().decode(OrderJournal.self,from:data),
           journal.entries.contains(where:{["submitted","unknown"].contains($0.state)}) {
            setMessage("上次有订单待核实，请先在铁路 12306 查看。",.muted)
        }
    }
    func clock() async {
        if let ms=try? await NetworkClock.sample()["epochMs"] { offset=ms/1000-Date().timeIntervalSince1970 }
        while !Task.isCancelled {
            updateTime(Date().addingTimeInterval(offset))
            try? await Task.sleep(for:.seconds(1))
        }
    }
    func authenticate() async {
        let auth=RailQRSession(transport:service.http)
        do {
            while !Task.isCancelled {
                loginDisplay = .loading
                let data=try await auth.createCode()
                try Task.checkCancellation()
                guard let image=NSImage(data:data) else { throw RailError("二维码读取失败。") }
                loginDisplay = .ready(image)
                var scanned=false
                poll: while true {
                    try await Task.sleep(for:.seconds(2))
                    let state=try await auth.poll()
                    try Task.checkCancellation()
                    switch state {
                    case .waiting: continue
                    case .scanned: scanned=true; loginDisplay = .scanned
                    case .expired:
                        if scanned { throw RailError("确认已超时，请重新登录。") }
                        break poll
                    case .authenticated:
                        loginDisplay = .scanned
                        logged=true
                        login=false
                        Task { await self.refresh() }
                        return
                    }
                }
            }
        } catch { if !Task.isCancelled { loginDisplay = .failed(error.localizedDescription) } }
    }
    func refresh() async {
        guard !busy,!running else { return }
        busy=true
        defer { busy=false }
        do {
            people=try await service.passengers()
            choices.removeAll()
            names=names.filter{people.contains($0)}
            setMessage(people.isEmpty ? "未获取到可唯一识别的乘车人。":"",.bad)
        } catch { setMessage(error.localizedDescription,.bad)}
    }
    var destinations:[String] {
        var seen=Set<String>()
        return to.split(whereSeparator:{"、,，".contains($0)}).map{$0.trimmingCharacters(in:.whitespaces)}.filter{!$0.isEmpty && seen.insert($0).inserted}
    }
    func suggestions(_ input:String)->[String] {
        let q=input.lowercased()
        guard !q.isEmpty else { return [] }
        var seen=Set<String>()
        let matches=stations.filter{row in row.prefix(3).contains{$0.hasPrefix(q)} && codes[row[0]] != nil && seen.insert(row[0]).inserted}
        return Array(matches.sorted{$0[0].count<$1[0].count}.prefix(10)).map{$0[0]}
    }
    func matchesStation(_ requested:String,actual:String)->Bool {
        requested==actual || stationCities[actual]==requested
    }
    func invalidateOldResults() {
        guard !running,!busy,!queried.isEmpty,queried != route else {return}
        selected=[]; rows=[]; seats=[]; queried=""; berths=[:]
    }
    private func loadRoute() async throws -> [Train] {
        guard let a=codes[from], !destinations.isEmpty, destinations.allSatisfy({codes[$0] != nil && codes[$0] != a}) else {
            throw RailError("请输入不同的出发站和到达站。")
        }
        var seen=Set<String>(), result=[Train]()
        for (index,dest) in destinations.enumerated() {
            try Task.checkCancellation()
            let items=try await service.query(date,a,codes[dest]!,refresh:index>0)
            result += items.filter {
                matchesStation(from,actual:$0.from) && matchesStation(dest,actual:$0.to) && seen.insert($0.key).inserted
            }
        }
        return result
    }
    func search() async {
        guard !busy,!running else { return }
        guard canTravel(on:day) else { setMessage("请选择今天至未来第 14 天的乘车日期。",.bad); return }
        busy=true
        defer { busy=false }
        setMessage("正在查询余票…",.muted)
        selected=[]; rows=[]; seats=[]; queried=""; berths=[:]
        do {
            rows=try await loadRoute()
            queried=route
            setMessage(rows.isEmpty ? "未查到车次。":"",.bad)
        } catch { setMessage(error.localizedDescription,.bad)}
    }
    func toggle(_ t:Train) {
        if let i=selected.firstIndex(where:{$0.key==t.key}) { selected.remove(at:i) }
        else { selected.removeAll{$0.id==t.id}; selected.append(t) }
        seats=seats.filter{seatList.contains($0)}
    }
    func launchTime(for t:Train) -> Date? {
        guard t.availability=="IS_TIME_NOT_BUY",
              let m=t.state.replacingOccurrences(of:"<br>",with:" ").replacingOccurrences(of:"<br/>",with:" ").replacingOccurrences(of:"<br />",with:" ").firstMatch(of:/(?:(\d{1,2})月(\d{1,2})日)?\s*(\d{1,2})[点时:](\d{1,2})?分?\s*起售/) else { return nil }
        var d=Self.format(day.addingTimeInterval(-14*86400),"yyyy-MM-dd")
        if let month=m.1.flatMap({Int($0)}),let n=m.2.flatMap({Int($0)}) {
            let year=Int(date.prefix(4))! - (month > Int(Self.format(day,"MM"))! ? 1:0)
            d=String(format:"%04d-%02d-%02d",year,month,n)
        }
        let value=d+String(format:"T%02d:%02d:00+08:00",Int(m.3)!,Int(m.4 ?? "0")!)
        return ISO8601DateFormatter().date(from:value)?.addingTimeInterval(-2)
    }
    struct LaunchGroup {
        let time:Date?
        let trains:[Train]
    }
    var launchGroups:[LaunchGroup] {
        let groups=Dictionary(grouping:selected) { train in
            guard let time=launchTime(for:train),time>now else { return Date.distantPast }
            return time
        }
        return groups.keys.sorted().map { time in
            LaunchGroup(time:time == .distantPast ? nil:time,trains:groups[time]!)
        }
    }
    var globallyStopped:Bool { stopped || batch?.winner != nil || batch?.accountRestricted == true }
    func stop() {
        guard !globallyStopped else { return }
        stopped=true
        batch?.stop()
        let inFlight=["submitted","queued","reconciling","checkingRestrictedOrder"]
        let pending=states.values.contains(where:inFlight.contains)
        for train in selected {
            let state=states[train.id] ?? "waiting"
            if ["scheduled","waiting","preparing","retryWaiting","retryChecking","timeoutRetry","routeRecheck","preflightBusy","rateLimited","retryableRejection"].contains(state) {
                states[train.id]="skipped"
                details[train.id]=nil
            }
        }
        title=pending ? "已终止抢票，等待已提交订单的回执":"已终止"
        // Keep receipt polling alive once a submission has crossed the send boundary.
        if !pending { bookingTask?.cancel() }
    }
    func progressState(_ id:String)->String {
        let state=states[id] ?? "waiting"
        if state=="unknown",states.values.contains("payment"),!stopped {return "autoStopped"}
        return state
    }
    // Keep the original per-train receipts in OrderBatch. Only unify the progress display.
    func showStopReason(winner:String?,restriction:String?) {
        guard winner != nil || restriction != nil else { return }
        for id in summaries.keys {
            let state=states[id] ?? "waiting"
            if stopped && state=="skipped" { continue }
            if ["payment","submitted","queued","unknown","reconciling","checkingRestrictedOrder"].contains(state) { continue }
            if restriction != nil {
                states[id]="accountBlocked"
                details[id]=nil
            } else if let winner,["failed","unavailable","soldOut","retryUnavailable","scheduled","preparing","waiting","skipped","autoStopped","retryWaiting","retryChecking","preflightBusy","rateLimited","timeoutRetry","routeRecheck"].contains(state) {
                states[id]="autoStopped"
                details[id]=winner+" 已抢票成功"
            }
        }
        if winner==nil,let restriction {
            title="今日订票受限"
            setMessage(restriction,.bad)
        }
    }
    func start() {
        guard !busy,!running else { return }
        guard logged else { loginDisplay = .loading; login=true; return }
        guard canTravel(on:day) else { setMessage("请选择今天至未来第 14 天的乘车日期。",.bad); return }
        guard route==queried,!selected.isEmpty,!seats.isEmpty,!names.isEmpty else { setMessage("请查询行程并选择车次、席别和乘车人。",.bad); return }
        do { _=try group() } catch { setMessage(error.localizedDescription,.bad);return }
        let launches=launchGroups
        guard (try? FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)) != nil else { setMessage("无法打开插件数据目录。",.bad); return }
        running=true; showing=true; stopped=false; states=[:]; summaries=[:]; details=[:]; setMessage("",.muted)
        title="正在抢票"
        bookingTask=Task {
            defer {
                for train in selected where states[train.id]=="scheduled" {
                    states[train.id]="skipped"
                    details[train.id]=nil
                }
                self.running=false; self.batch=nil; self.bookingTask=nil
            }
            do {
                for group in launches {
                    guard let time=group.time else { continue }
                    for train in group.trains {
                        states[train.id]="scheduled"
                        details[train.id]=Self.launchText(time)
                    }
                }
                for group in launches {
                    try Task.checkCancellation()
                    guard !stopped else { return }
                    if let time=group.time {
                        title="等待起售"
                        try await waitUntil(time)
                    }
                    title="正在抢票"
                    for train in group.trains {
                        states[train.id]="waiting"
                        details[train.id]=nil
                    }
                    if group.trains.contains(where:{$0.availability=="IS_TIME_NOT_BUY"}) {
                        rows=try await loadRoute()
                        try Task.checkCancellation()
                        if group.trains.contains(where:{ old in rows.contains{$0.key==old.key && $0.availability=="IS_TIME_NOT_BUY"} }) {
                            if let time=group.time { try await waitUntil(time.addingTimeInterval(2)) }
                            else { try await Task.sleep(for:.seconds(2)) }
                            rows=try await loadRoute()
                        }
                    }
                    try Task.checkCancellation()
                    guard !stopped else { return }
                    try await run(trains:group.trains)
                    if globallyStopped { return }
                    if let batch,batch.stopped || !batch.pending.isEmpty { return }
                    batch=nil
                }
            } catch {
                if stopped { title="已终止"; return }
                title="未能完成预订"
                setMessage(details.values.contains(error.localizedDescription) ? "":error.localizedDescription,.bad)
            }
        }
    }
    private func waitUntil(_ time:Date) async throws {
        while time.timeIntervalSinceNow>offset {
            try await Task.sleep(for:.milliseconds(100))
        }
        try Task.checkCancellation()
    }
    func run(trains:[Train]?=nil) async throws {
        let account=try await service.http.postJSON("/otn/login/checkUser",fields:[:])
        guard !stopped else { title="已终止"; return }
        guard account["status"] as? Bool == true, let flag=(account["data"] as? [String:Any])?["flag"] as? Bool else { throw RailError("未能核实登录状态。") }
        guard flag else { logged=false; people=[]; names=[]; throw RailError("请重新扫码登录。") }
        let fares=try group()
        let names=fares.names
        func encode(_ values:[String]) throws -> String { String(decoding:try JSONEncoder().encode(values),as:UTF8.self) }
        let encoded=try encode(names)
        var plans=[OrderBatch.Plan](), alternatives=[OrderBatch.Plan]()
        for train in trains ?? selected {
            states[train.id]="unavailable"
            guard let t=rows.first(where:{$0.key==train.key}) else {
                details[train.id]="当前查询结果中没有该车次的对应站点和发车时间，请重新查询。"
                continue
            }
            if t.availability=="IS_TIME_NOT_BUY" {
                details[train.id]="本次查询仍显示未开售。"
                continue
            }
            // Use the snapshot for preference only. The current order precheck decides availability.
            let candidate=standby ? seats.first{t.standbySeats.contains($0)}:nil
            let normal=seats.first{t.enough($0,names.count)} ?? (candidate == nil ? seats.first(where:t.offers):nil)
            guard let seat=normal ?? candidate else {
                details[train.id]="未能匹配所选席别，请核对车次和席别。"
                continue
            }
            var p=["key":t.key,"train":t.id,"seat":seat,"date":date,"from":t.from,"to":t.to,"fromCode":t.fromCode,
                   "toCode":t.toCode,"departure":t.departure,"names":encoded,"ticketTypes":try encode(fares.ticketTypes),
                   "rosterTypes":try encode(fares.rosterTypes),"kind":normal==nil ? "standby":"booking"]
            if normal==nil {
                p["allowStandby"]="true"; p["deadline"]=deadline
                alternatives.append(p)
            } else {
                if let pref=berths[seat],seat.contains("卧"),pref != "系统分配" {
                    let counts=pref=="一上一下" ? ["上铺":1,"下铺":1]:[pref:names.count]
                    guard counts.values.reduce(0,+)<=names.count else { throw RailError("一上一下需要两位乘车人。") }
                    p["berths"]=String(decoding:try JSONEncoder().encode(counts),as:UTF8.self)
                }
                plans.append(p)
            }
        }
        if plans.isEmpty {
            plans=Array(alternatives.prefix(1))
        }
        for other in alternatives where !plans.contains(other) {
            let id=other["train"]!
            states[id]="skipped"
            details[id]=plans.first?["kind"]=="booking" ? "本轮有可直接预订的车次，未发起候补。":"本轮已选择其他车次候补。"
        }
        guard let kind=plans.first?["kind"] else {
            if trains != nil { title="未能完成预订"; return }
            throw RailError("本轮没有可提交的车次。")
        }
        let b=OrderBatch(file:file,kind:kind)
        batch=b
        defer {
            if b.loginExpired { logged=false;people=[];self.names=[];choices.removeAll() }
        }
        service.begin()
        let count=names.count
        let service=self.service
        for p in plans { states[p["train"]!]="preparing"; summaries[p["train"]!]=p["seat"]!+" · \(count) 人" }
        let paymentMessage="请打开铁路 12306 app，订单 - 待支付 中付款"
        let result=try await b.run(plans:plans,capacity:currentOrderCapacity,refresh:{ p in
            let rows=try await service.query(p["date"]!,p["fromCode"]!,p["toCode"]!,refresh:true)
            return rows.contains{$0.key==p["key"] && $0.enough(p["seat"]!,count)}
        },reconcile:{ p in try await service.reconcile(p,batch:b) },send:{ p,reserve in
            try await service.send(p,batch:b,reserve:reserve){ self.states[p["train"]!]=$0 }
        },event:{ train,state in
            if self.stopped && self.states[train]=="skipped" { return }
            self.states[train]=state
            if state=="payment" {
                self.title=kind=="standby" ? "候补已提交":"抢票成功"
                self.setMessage(paymentMessage,.good)
            }
            self.details[train]=b.detail(for:train) ?? service.allocations[train]
            self.showStopReason(winner:b.winner,restriction:b.restrictionReason)
        })
        switch result["status"] as? String {
        case "payment":
            if let restriction=b.restrictionReason { appendMessage("\n"+restriction, .bad)}
            if fares.free>0 { appendMessage("。付款后请在铁路 12306 申报免费乘车儿童（\(fares.free) 人）。", .muted)}
        case "accountBlockedPending":
            title="今日订票受限"
            let unresolved=plans.compactMap{$0["train"]}.filter{states[$0]=="unknown"}.joined(separator:"、")
            appendMessage("\n请在铁路 12306 核对 "+unresolved+" 的订单状态。", .muted)
        case "accountBlocked": title="今日订票受限"
        case "unknown": title="提交结果待核实"; setMessage("请在铁路 12306 核对订单，避免重复预订。",.muted)
        case "stopped": title="已终止"
        default: title="未能完成预订"
        }
    }
}
