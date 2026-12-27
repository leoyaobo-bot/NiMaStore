import Foundation

// The app's native request bridge runs against a URLProtocol stub and never opens a socket.
final class RailwayFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.host == "kyfw.12306.cn",
              request.httpMethod == "GET" || request.value(forHTTPHeaderField:"Origin") == "https://kyfw.12306.cn",
              request.value(forHTTPHeaderField:"Cookie")?.contains("railtest=example") == true else {
            client?.urlProtocol(self,didFailWithError:URLError(.badURL))
            return
        }
        if url.path == "/otn/confirmPassenger/initDc" {
            guard request.value(forHTTPHeaderField:"X-Requested-With") == nil,
                  request.value(forHTTPHeaderField:"Accept")?.contains("text/html") == true,
                  request.value(forHTTPHeaderField:"Referer") == "https://kyfw.12306.cn/otn/leftTicket/init",
                  request.value(forHTTPHeaderField:"Content-Type") == "application/x-www-form-urlencoded" else {
                client?.urlProtocol(self,didFailWithError:URLError(.badServerResponse))
                return
            }
        }
        let mime: String
        let payload: String
        switch url.lastPathComponent {
        case "initDc":
            mime = "text/html"
            payload = """
                var globalRepeatSubmitToken='TEST';
                var if_check_slide_passcode='0';
                var orderRequestDTO={'station_train_code':'G531','from_station_telecode':'VNP','to_station_telecode':'AOH','start_time':{'hours':6,'minutes':8},'train_date':{'year':126,'month':11,'date':13},'isShowPassCode':null,'train_no':'TEST-TRAIN'};
                var ticketInfoForPassengerForm={'limitBuySeatTicketDTO':{'ticket_seat_codeMap':{'1':[{'id':'9','value':'商务座'}]}},'purpose_codes':'00','train_location':'AB','leftTicketStr':'TEST-LEFT','key_check_isChange':'TEST-CHECK'};
                """
        case "checkUser":
            mime = "application/json"
            payload = #"{"status":true,"data":{"flag":true}}"#
        case "getPassengerDTOs":
            mime = "application/json"
            payload = #"{"status":true,"data":{"normal_passengers":[{"passenger_name":"示例","passenger_type":"1","passenger_id_type_code":"1","passenger_id_no":"EXAMPLE","allEncStr":"TEST"}]}}"#
        case "getQueueCount":
            mime = "application/json"
            payload = #"{"status":true,"data":{"op_2":"false"}}"#
        case "queryOrderWaitTime":
            mime = "application/json"
            payload = #"{"status":true,"data":{"queryOrderWaitTimeStatus":true,"orderId":"TEST1"}}"#
        case "queryMyOrderNoComplete":
            mime = "application/json"
            payload = #"{"status":true,"data":{"orderDBList":[{"sequence_no":"TEST1","tickets":[{"sequence_no":"TEST1","ticket_status_name":"待支付","seat_type_name":"商务座","start_train_date_page":"2026-12-13 06:08","passengerDTO":{"passenger_name":"示例"},"stationTrainDTO":{"station_train_code":"G531","from_station_name":"北京南","to_station_name":"上海虹桥"}}]}]}}"#
        case "checkOrderInfo","confirmSingleForQueue","resultOrderForDcQueue":
            mime = "application/json"
            payload = #"{"status":true,"data":{"submitStatus":true}}"#
        default:
            client?.urlProtocol(self,didFailWithError:URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:["Content-Type":mime,"Retry-After":"7"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data((payload + "\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main enum RailHTTPCheck {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RailwayFixture.self]
        let cookie = HTTPCookie(properties:[.name:"railtest",.value:"example",.path:"/otn",
            .domain:"kyfw.12306.cn",.secure:"TRUE"])!
        let http = RailHTTP(cookies:[cookie],configuration:config)
        let code = try String(contentsOfFile:"ui/rail-inventory.js",encoding:.utf8)
        let result = try await http.evaluate(code,args:["operation":"checkUser"])
        precondition(result["loggedIn"] as? Bool == true)
        let document = try await http.evaluate("""
            const response = await fetch('/otn/confirmPassenger/initDc',
              {method:'POST',body:new URLSearchParams({_json_att:''})});
            return {status:response.status,delay:response.headers.get('Retry-After'),mime:response.headers.get('Content-Type')};
            """,args:[:])
        precondition(document["status"] as? Int == 200)
        precondition(document["delay"] as? String=="7" && document["mime"] as? String != "7")
        let rejected = try await http.evaluate("""
            try { await fetch('https://www.12306.cn/'); return {rejected:false}; }
            catch { return {rejected:true}; }
            """,args:[:])
        precondition(rejected["rejected"] as? Bool == true)
        let order = try String(contentsOfFile:"ui/rail-http-order.js",encoding:.utf8)
        let plan: [String:Any] = ["train":"G531","date":"2026-12-13","from":"北京南","to":"上海虹桥",
            "fromCode":"VNP","toCode":"AOH","departure":"06:08","seat":"商务座","names":["示例"]]
        func step(_ phase: String) async throws -> [String:Any] {
            try await http.evaluate(order,args:["phase":phase,"plan":plan])
        }
        let prepared = try await step("prepare")
        precondition(prepared["status"] as? String == "ready")
        let accepted = try await step("confirm")
        precondition(accepted["status"] as? String == "queued")
        let duplicate = try await step("confirm")
        precondition(duplicate["status"] as? String == "unknown")
        let receipt = try await step("poll")
        precondition(receipt["status"] as? String == "confirmed" && receipt["orderID"] as? String == "TEST1")
        let orders = try String(contentsOfFile:"ui/rail-match.js",encoding:.utf8)
        let verified = try await http.evaluate(orders+"\nconst r=await fetch('/otn/queryOrder/queryMyOrderNoComplete',{method:'POST'}); return {verified:matchReceiptOrder((await r.json()).data,orderID,plan)};",
            args:["orderID":"TEST1","plan":plan])
        precondition(verified["verified"] as? Bool == true)
        print("原生 HTTP 扫码会话、预检、提交、排队、待付款核对与重复提交保护通过")
    }
}
