import Foundation

struct Train: Codable {
    let id, from, to, fromCode, toCode, departure, arrival, duration, state, availability: String
    let seats: [String:String]
    let standbySeats: [String]
}

struct RailError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct RailPageTimeout: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

actor RailService {
    static let standbyCodes=["商务座":"9","一等座":"M","二等座":"O","硬座":"1","一等卧":"I","二等卧":"J","硬卧":"3","软卧":"4",
                          "优选一等座":"D","高级软卧":"6","软座":"2","特等座":"P","动卧":"F"]

    private let session = URLSession(configuration: {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.urlCache = nil
        return cfg
    }())
    private let home = URL(string: "https://kyfw.12306.cn/otn/leftTicket/init")!
    private var endpoint: URL?

    private func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url?.scheme == "https", response.url?.host == home.host else {
            throw RailError("12306 暂未返回可用数据，请稍后重试。")
        }
        return data
    }

    func trains(date: String, from: String, to: String) async throws -> [Train] {
        guard date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              [from,to].allSatisfy({ $0.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil }) else {
            throw RailError("请重新选择日期及车站。")
        }
        if endpoint == nil {
            let html = try await fetch(URLRequest(url: home))
            guard let page = String(data: html, encoding: .utf8),
                  let match = page.firstMatch(of: /CLeftTicketUrl\s*=\s*['"](leftTicket\/query[A-Za-z]*)['"]/),
                  let url = URL(string:"https://kyfw.12306.cn/otn/" + String(match.1)) else {
                throw RailError("12306 查询入口暂不可用。")
            }
            endpoint = url
        }
        guard let endpoint, var parts = URLComponents(url:endpoint,resolvingAgainstBaseURL:false) else {
            throw RailError("无法读取查询入口。")
        }
        parts.queryItems = [URLQueryItem(name:"leftTicketDTO.train_date",value:date),
                            URLQueryItem(name:"leftTicketDTO.from_station",value:from),
                            URLQueryItem(name:"leftTicketDTO.to_station",value:to),
                            URLQueryItem(name:"purpose_codes",value:"ADULT")]
        guard let url = parts.url else { throw RailError("无效行程。") }
        var request = URLRequest(url:url)
        request.setValue(home.absoluteString, forHTTPHeaderField:"Referer")
        request.setValue("application/json", forHTTPHeaderField:"Accept")
        do { return try Self.decode(try await fetch(request), date: date) }
        catch { self.endpoint = nil; throw error }
    }

    static func decode(_ data: Data, date: String, bookingRow: ((Train, String) -> Void)? = nil) throws -> [Train] {
        struct Payload: Decodable {
            struct Result: Decodable { let map: [String:String]?; let result: [String] }
            let status: Bool
            let data: Result?
        }
        guard let response = try? JSONDecoder().decode(Payload.self, from:data),
              response.status, let body = response.data else {
            throw RailError("12306 未返回有效余票，稍后可重新查询。")
        }
        let columns=[("商务座",32),("一等座",31),("二等座",30),("硬座",29),("硬卧",28),("软卧",23),
                     ("优选一等座",20),("高级软卧",21),("其他",22),("软座",24),("特等座",25),("无座",26),("动卧",33)]
        let standbyCodes=Self.standbyCodes
        let clock=ISO8601DateFormatter()
        let cutoff=Date().addingTimeInterval(20*60)
        return try body.result.map { line in
            let f=line.components(separatedBy:"|")
            guard f.count > 32, !f[3].isEmpty else { throw RailError("未能解析车次数据。") }
            var seats: [String:String] = [:]
            for (name,index) in columns where index < f.count { seats[name] = f[index] }
            // The railway reuses the soft/hard sleeper inventory columns for I/J.
            let offered = f.count > 35 ? f[35] : ""
            for (legacy, code, sleeper, sleeperCode) in [("软卧","4","一等卧","I"), ("硬卧","3","二等卧","J")] where offered.contains(sleeperCode) {
                let shared = seats.removeValue(forKey:legacy)
                if !offered.contains(code) { seats[sleeper] = shared }
            }
            let departure=clock.date(from:date+"T"+f[8]+":59+08:00")
            let acceptsStandby = f.count > 38 && f[37] == "1" && !f[0].isEmpty && f[0] != "null"
                && (departure ?? .distantPast) >= cutoff
            let standbySeats = acceptsStandby ? standbyCodes.compactMap { seat, code in
                seats[seat] == "无" && !f[38].contains(code) ? seat : nil
            } : []
            let train = Train(id:f[3], from:body.map?[f[6]] ?? f[6], to:body.map?[f[7]] ?? f[7],
                         fromCode:f[6],toCode:f[7],departure:f[8],arrival:f[9],duration:f[10],
                         state:f[1],availability:f[11],seats:seats,standbySeats:standbySeats)
            if f[11] == "Y" || !standbySeats.isEmpty, !f[0].isEmpty, f[0] != "null" { bookingRow?(train,f[0]) }
            return train
        }
    }
}
