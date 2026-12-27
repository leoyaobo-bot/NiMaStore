import Foundation

// All requests, including the final POSTs, terminate in this process.
private final class Fixture:URLProtocol {
    static let lock=NSLock()
    static var redirect="", forms=0, drafts=0, checks=0
    static var delayed=false, lookups=0
    static var expectPair=false
    static var holdReceipt=false
    static var busyChecks=0
    static var limited=false
    static var mixed=false
    static var family=false
    static var current="", confirmations=[String](), standby=false, mismatch=false
    override class func canInit(with request:URLRequest)->Bool { true }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let url=request.url!
        var body=request.httpBody ?? Data()
        if let stream=request.httpBodyStream {
            stream.open()
            var buffer=[UInt8](repeating:0,count:4096)
            while true {let n=stream.read(&buffer,maxLength:4096);if n<=0 {break};body.append(contentsOf:buffer.prefix(n))}
            stream.close()
        }
        let params=URLComponents(string:"?"+String(decoding:body,as:UTF8.self))?.queryItems ?? []
        func field(_ key:String)->String { params.first{$0.name==key}?.value ?? "" }
        var data:Any=["flag":true]
        var html:String?
        var headers=[String:String]()
        let names=Self.delayed ? ["示例甲"]:["示例甲","示例乙"]
        switch url.lastPathComponent {
        case "init":html="CLeftTicketUrl='leftTicket/query';"
        case "query":
            let lines=(Self.mixed ? ["G531","G547","G1"]:["G1","G3"]).map { id -> String in
                var row=Array(repeating:"",count:40)
                row[0]=id;row[3]=id;row[6]="VNP";row[7]="AOH";row[8]="06:08";row[11]="Y"
                row[30]=Self.standby ? "无":(Self.mixed ? (id=="G531" ? "1":"无"):"有");row[37]="1"
                return row.joined(separator:"|")
            }
            data=["map":["VNP":"北京南","AOH":"上海虹桥"],"result":lines]
        case "checkUser":
            Self.checks+=1
            if Self.forms>0 && Self.redirect=="expired" { data=["flag":false] }
            if Self.forms>0 && Self.redirect=="unclear" { data=["flag":"unknown"] }
        case "getPassengerDTOs":
            data=["normal_passengers":names.map{["passenger_name":$0,"is_buy_ticket":"N","passenger_type":Self.family && $0==names[1] ? "2":"1","born_date":Self.family && $0==names[1] ? "2090-01-01":"2050-01-01","passenger_id_type_code":"1","passenger_id_no":"EXAMPLE","allEncStr":"TEST"]}]
        case "submitOrderRequest":
            if url.path.contains("leftTicket") { Self.drafts+=1;Self.current=field("secretStr");data="N" }
            else { precondition(field("secretList")=="G1#O|") }
        case "initDc":
            Self.forms+=1
            if Self.redirect=="parallel" ? Self.forms%2==1 : (!Self.redirect.isEmpty && (Self.forms==1 || Self.redirect != "once")) {
                let target=Self.redirect=="foreign" ? "https://example.org/" :
                    Self.redirect=="expired" ? "/otn/resources/login.html":"https://www.12306.cn/index/"
                headers["Location"]=target+"?key=PRIVATE"
                html=""
                break
            }
            let id=Self.current
            html="""
            var globalRepeatSubmitToken='\(id)';
            var if_check_slide_passcode='0';
            var orderRequestDTO={'station_train_code':'\(id)','from_station_telecode':'VNP','to_station_telecode':'AOH','start_time':{'hours':6,'minutes':8},'train_date':{'year':199,'month':11,'date':13},'isShowPassCode':null,'train_no':'\(id)'};
            var ticketInfoForPassengerForm={'limitBuySeatTicketDTO':{'ticket_seat_codeMap':{'1':[{'id':'O','value':'二等座'}],'2':[{'id':'O','value':'二等座'}]}},'purpose_codes':'00','train_location':'AB','leftTicketStr':'LEFT','key_check_isChange':'CHECK'};

            """
        case "checkOrderInfo":data=["submitStatus":true,"canChooseSeats":"Y","choose_Seats":"MO"]
        case "resultOrderForDcQueue":data=["submitStatus":true]
        case "getQueueCount":
            precondition(field("stationTrainCode")==Self.current,"下一趟车在排队资格检查结束前覆盖了预订")
            data=["op_2":"false"]
        case "confirmSingleForQueue":
            precondition(field("choose_seats")==((names.count==1) ? "1D":"1D1F"))
            precondition(field("passengerTicketStr").split(separator:"_").count==names.count)
            if Self.family { precondition(field("passengerTicketStr").contains("_O,0,2,示例乙,")) }
            Self.confirmations.append(field("REPEAT_SUBMIT_TOKEN"));data=["submitStatus":true]
        case "queryOrderWaitTime":
            if Self.holdReceipt || (Self.expectPair && Self.confirmations.count<2) {
                data=["queryOrderWaitTimeStatus":true]
            } else {
                data=["queryOrderWaitTimeStatus":true,"orderId":"ID1"]
            }
        case "queryMyOrderNoComplete":
            if Self.delayed {
                Self.lookups+=1
                if Self.lookups<=2 { data=["orderDBList":[]];break }
            }
            let trip=["station_train_code":"G1","from_station_name":"北京南","to_station_name":"上海虹桥"]
            let rows:[[String:Any]]=names.map{["ticket_type_code":Self.family && $0==names[1] ? "2":"1","sequence_no":"ID1","seat_type_name":"二等座","ticket_status_name":"待支付","start_train_date_page":"2099-12-13","seat_name":"01车02D","passengerDTO":["passenger_name":$0],"stationTrainDTO":trip]}
            data=["orderDBList":[["sequence_no":"ID1","tickets":rows]]]
        case "chechFace":data=["login_flag":true,"face_flag":true]
        case "passengerInitApi":
            let trip=["station_train_code":Self.mismatch ? "G3":"G1","from_station_telecode":"VNP","to_station_telecode":"AOH","seat_type_code":"O","train_date_str":"2099-12-13","start_time":"06:08"]
            data=["hbTrainList":[trip],"jzdhDiffSelect":[360],"if_check_slide_passcode":"0"]
        case "confirmHB":
            precondition(field("passengerInfo").split(separator:";").count==2 && field("if_receive_wseat")=="N" && field("realize_limit_time_diff")=="360")
            if Self.family { precondition(field("passengerInfo").contains(";2#示例乙#")) }
            Self.confirmations.append("HB")
        case "queryQueue":data=["flag":true,"isAsync":true,"status":"1"]
        default: fatalError(url.lastPathComponent)
        }
        if url.lastPathComponent=="checkOrderInfo" && Self.busyChecks>0 {
            Self.busyChecks-=1
            data=["submitStatus":false,"errMsg":Self.busyChecks==1 ? "系统忙，请稍后重试":"系统繁忙，请稍后再试！"]
            headers["Retry-After"]="1"
        }
        if Self.mixed {
            switch (field("REPEAT_SUBMIT_TOKEN"),url.lastPathComponent) {
            case ("G531","checkOrderInfo"): data=["submitStatus":false,"errMsg":"示例乙票种不符"]
            case ("G547","confirmSingleForQueue"): data=["submitStatus":false,"msg":"行程冲突"]
            case ("G1","getQueueCount"): data=["op_2":"true","messages":["余票不足"]]
            default:break
            }
        }
        if Self.limited || Self.holdReceipt {
            if url.lastPathComponent=="confirmSingleForQueue" && field("REPEAT_SUBMIT_TOKEN")=="G3" {
                data=["submitStatus":false,"msg":"您的请求过于频繁，请稍后重试！"]
            }
            if Self.limited && url.lastPathComponent=="queryOrderWaitTime" && Self.confirmations.count==2 {
                data=["queryOrderWaitTimeStatus":false,"msg":"对不起，由于您取消次数过多，今日将不能继续受理您的订票请求。明日您可继续使用订票功能"]
            }
        }
        let payload=html.map{Data($0.utf8)} ?? (try! JSONSerialization.data(withJSONObject:["status":true,"data":data]))
        headers["Content-Type"]=html==nil ? "application/json":"text/html"
        client!.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:headers["Location"]==nil ? 200:302,httpVersion:nil,headerFields:headers)!,cacheStoragePolicy:.notAllowed)
        client!.urlProtocol(self,didLoad:payload)
        client!.urlProtocolDidFinishLoading(self)
    }
}

@main enum NativeFlowCheck {
    @MainActor static func main() async throws {
        let c=URLSessionConfiguration.ephemeral
        c.protocolClasses=[Fixture.self]
        let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        let m=try TicketModel(file:file,resources:URL(fileURLWithPath:"ui"),transport:RailHTTP(cookies:[],configuration:c))
        m.logged=true
        m.day=ISO8601DateFormatter().date(from:"2099-12-13T00:00:00Z")!
        m.now=ISO8601DateFormatter().date(from:"2099-12-12T08:00:00+08:00")!
        await m.refresh()
        m.names=m.people
        await m.search()
        m.selected=m.rows
        m.seats=["二等座"]
        Fixture.busyChecks=2
        m.selected=[m.rows[0]]
        let startBusy=ContinuousClock.now
        try await m.run()
        precondition(Fixture.busyChecks==0 && Fixture.confirmations==["G1"] && m.states["G1"]=="payment")
        precondition(startBusy.duration(to:.now) >= .seconds(2))
        print("连续两次预检系统忙，重试后只提交一次通过")
        Fixture.confirmations=[];m.states=[:];m.batch=nil
        let scheduled=m.rows.map { t in
            Train(id:t.id,from:t.from,to:t.to,fromCode:t.fromCode,toCode:t.toCode,departure:t.departure,arrival:t.arrival,duration:t.duration,state:"12月12日<br>09:30起售",availability:"IS_TIME_NOT_BUY",seats:[:],standbySeats:[])
        }
        m.selected=scheduled
        precondition(m.launchGroups.count==1 && m.launchGroups[0].time != nil)
        let draftsBeforeStop=Fixture.drafts
        m.start()
        try await Task.sleep(for:.milliseconds(15))
        precondition(m.running)
        m.stop()
        precondition(m.globallyStopped && m.title=="已终止" && m.states["G1"]=="skipped","终止后仍显示抢票中")
        try await Task.sleep(for:.milliseconds(30))
        precondition(!m.running && Fixture.drafts==draftsBeforeStop)
        m.selected=[m.rows[0],scheduled[1]]
        m.start()
        for _ in 0..<400 where m.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(!m.running && Fixture.confirmations==["G1"] && m.states["G3"]=="skipped")
        Fixture.confirmations=[]
        m.selected=scheduled
        Fixture.expectPair=true
        let launch=m.launchGroups.first!.time!
        m.offset=launch.timeIntervalSinceNow-0.4
        m.start()
        try await Task.sleep(for:.milliseconds(80))
        precondition(m.states["G1"]=="scheduled" && Fixture.confirmations.isEmpty && m.launchNotice?.active==true)
        for _ in 0..<500 where m.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(!m.running && Fixture.confirmations.sorted()==["G1","G3"] && m.states["G1"]=="payment")
        print("混选即抢成功取消后续预约、同一时刻自动发起双车通过")
        Fixture.confirmations=[]
        Fixture.expectPair=false
        m.offset=0
        m.selected=m.rows
        m.stopped=false
        Fixture.holdReceipt=true
        m.start()
        for _ in 0..<400 {
            if m.states["G1"]=="queued" && m.states["G3"]=="retryWaiting" { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        precondition(m.states["G3"]=="retryWaiting")
        m.stop()
        precondition(m.states["G1"]=="queued" && m.states["G3"]=="skipped" && m.details["G3"]==nil)
        precondition(m.title.contains("回执"))
        Fixture.holdReceipt=false
        for _ in 0..<400 where m.running { try await Task.sleep(for:.milliseconds(10)) }
        precondition(!m.running && m.states["G1"]=="payment" && m.states["G3"]=="skipped")
        precondition(Fixture.confirmations.sorted()==["G1","G3"])
        m.stopped=false
        m.states=[:]
        print("定时取消、停止重试与已提交回执保护通过")
        Fixture.delayed=true
        Fixture.confirmations=[]
        await m.refresh()
        m.names=m.people
        await m.search()
        m.selected=Array(m.rows.prefix(1))
        m.seats=["二等座"]
        try await m.run()
        guard m.states["G1"]=="payment", Fixture.lookups==3, Fixture.confirmations==["G1"] else {
            print("延迟订单漏判",m.states,Fixture.lookups,Fixture.confirmations.count)
            exit(1)
        }
        print("单人订单第三次查单才可见，确认成功且只提交一次")
        let lookupLog=try String(contentsOf:file,encoding:.utf8)
        guard m.details["G1"]=="示*甲 01车02D", m.names==["示例甲"] else {
            print("乘车人显示未脱敏或原名被改动",m.details["G1"] ?? "无座位")
            exit(1)
        }
        precondition(lookupLog.contains("orderLookup missing") && lookupLog.contains("orderLookup matched"))
        precondition(!lookupLog.contains("示例甲") && !lookupLog.contains("ID1"))
        Fixture.delayed=false
        for family in [false,true] {
        Fixture.family=family
        await m.refresh()
        m.names=m.people
        for mode in 0...3 {
            Fixture.expectPair=mode==1
            Fixture.standby=mode>=2;Fixture.mismatch=mode==3;Fixture.confirmations=[]
            await m.search()
            precondition(m.rows.count==2 && m.names.count==2)
            m.selected=Array(m.rows.prefix(mode==1 ? 2:1))
            m.seats=["二等座"];m.standby=Fixture.standby
            do { try await m.run();precondition(mode != 3) } catch { if mode != 3 {throw error} }
            if mode==3 {precondition(Fixture.confirmations.isEmpty)}
            else {precondition(m.states["G1"]=="payment")}
            if mode==1 {precondition(m.states["G3"]=="unknown" && Fixture.confirmations.sorted()==["G1","G3"])}
            if mode==2 {precondition(Fixture.confirmations==["HB"])}
        }
        }
        Fixture.mixed=true;Fixture.standby=false;Fixture.confirmations=[]
        await m.search()
        m.selected=m.rows;m.seats=["二等座"];m.standby=false
        do { try await m.run() } catch is RailError {}
        precondition(Fixture.confirmations==["G547"])
        let raw=try Data(contentsOf:file)
        let saved=String(decoding:raw,as:UTF8.self)
        let journal=try JSONDecoder().decode(OrderJournal.self,from:raw)
        for (train,reason,endpoint) in [("G531","票种不符","checkOrderInfo"),("G547","行程冲突","confirmSingleForQueue"),("G1","余票不足","getQueueCount")] {
            precondition(m.details[train]?.contains(reason)==true && !saved.contains(reason))
            let trace=journal.entries.first{$0.train==train}?.trace ?? []
            precondition(Array(trace.prefix(2))==["submitOrderRequest HTTP 200 ready","initDc HTTP 200 received"])
            precondition(journal.entries.first{$0.train==train}?.trace?.last?.hasPrefix(endpoint+" HTTP 200")==true)
        }
        precondition(!saved.contains("示例") && !saved.contains("EXAMPLE") && !saved.contains("TOKEN"))
        Fixture.mixed=false
        await m.search()
        Fixture.limited=true;Fixture.expectPair=true;Fixture.confirmations=[]
        m.selected=m.rows;m.seats=["二等座"];m.states=[:];m.details=[:]
        try await m.run()
        precondition(Fixture.confirmations.sorted()==["G1","G3"])
        precondition(m.title=="今日订票受限" && m.message.contains("明日您可继续使用订票功能"),"缺少统一受限原因")
        precondition(m.states["G1"]=="accountBlocked" && m.states["G3"]=="accountBlocked")
        precondition(m.details.isEmpty)
        Fixture.limited=false
        for mode in ["once","parallel","loop","foreign","unclear","expired"] {
            Fixture.expectPair=mode=="parallel"
            Fixture.redirect=mode;Fixture.forms=0;Fixture.drafts=0;Fixture.checks=0;Fixture.confirmations=[]
            m.seats=["二等座"];m.selected=Array(m.rows.prefix(["parallel","expired"].contains(mode) ? 2:1))
            do { try await m.run() } catch is RailError {}
            if mode=="parallel" {
                precondition(Fixture.drafts==2 && Fixture.forms==4 && Fixture.confirmations.sorted()==["G1","G3"])
                precondition(m.states["G1"]=="payment" && m.states["G3"]=="unknown")
                continue
            }
            precondition(Fixture.drafts==1 && Fixture.forms==(["once","loop"].contains(mode) ? 2:1),mode)
            precondition(Fixture.confirmations==(mode=="once" ? ["G1"]:[]),mode)
            precondition(m.logged == (mode != "expired"),mode)
            let record=try String(contentsOf:file,encoding:.utf8)
            precondition(record.contains("initDc HTTP 302") && !record.contains("PRIVATE"),mode)
        }
        m.summaries=["G1":"二等座","G3":"二等座","G5":"二等座","G7":"二等座"]
        m.states=["G1":"payment","G3":"preparing","G5":"queued","G7":"retryWaiting"]
        m.details=["G1":"01车","G7":"旧错误"]
        m.showStopReason(winner:"G1",restriction:nil)
        precondition(m.states==["G1":"payment","G3":"autoStopped","G5":"queued","G7":"autoStopped"])
        precondition(m.details["G7"]=="G1 已抢票成功" && m.details["G1"]=="01车")
        m.states["G5"]="unknown"
        m.states["G3"]="failed"
        m.showStopReason(winner:"G1",restriction:nil)
        precondition(m.states["G3"]=="autoStopped" && m.states["G5"]=="unknown")
        precondition(m.progressState("G5")=="autoStopped" && m.progressState("G1")=="payment")
        m.showStopReason(winner:"G1",restriction:"今日订票受限")
        precondition(m.states["G1"]=="payment" && m.states["G5"]=="unknown")
        print("全局受限原因去重、成功停发、晚到回执与待核实保留通过")
        print("302 单次恢复、循环、外域、核验不确定和登录失效通过")
        print("三趟车独立显示阶段及铁路原因，持久化诊断脱敏通过")
        print("成人及亲子单车、双车同一回执、候补、候补错车拦截通过")
    }
}
