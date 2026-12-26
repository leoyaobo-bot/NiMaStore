import Foundation

enum PassengerName {
    static func masked(_ name:String) -> String {
        let count=name.count
        guard count>1 else { return name }
        if count==2 { return String(name.prefix(1))+"*" }
        let visible=count==3 ? 1:2
        return String(name.prefix(visible))+String(repeating:"*",count:count-visible-1)+String(name.suffix(1))
    }
}

struct PassengerFare {
    enum Kind { case infant, child, full, unknownChild, unsupported }
    enum Choice:String { case unset="请选择", seat="未满6岁·占座", free="未满6岁·不占座", child="6至13岁" }
    let type:String
    private let birth:Int?
    init(_ row:[String:Any]) {
        type=row["passenger_type"] as? String ?? ""
        var value=String((row["born_date"] as? String ?? "").prefix(10)).replacingOccurrences(of:"-",with:"")
        if value.count != 8, row["passenger_id_type_code"] as? String=="1",
           let id=row["passenger_id_no"] as? String,id.count==18 {
            value=String(id.dropFirst(6).prefix(8))
        }
        let parser=DateFormatter()
        parser.locale=Locale(identifier:"en_US_POSIX")
        parser.dateFormat="yyyyMMdd"
        birth=value.count==8 && parser.date(from:value) != nil ? Int(value):nil
    }
    func age(_ day:String)->Int? {
        guard let birth,let date=Int(day.replacingOccurrences(of:"-",with:"")) else { return nil }
        return (date-birth)/10000
    }
    func kind(_ day:String)->Kind {
        guard ["1","2"].contains(type) else { return .unsupported }
        guard let age=age(day) else { return type=="2" ? .unknownChild:.full }
        if age<0 { return .unsupported }
        return age<6 ? .infant:age<14 ? .child:.full
    }
}

struct FareGroup {
    var names=[String](), ticketTypes=[String](), rosterTypes=[String]()
    var free=0
    init(_ selected:[String],_ profiles:[String:PassengerFare],_ choices:[String:PassengerFare.Choice],_ date:String) throws {
        var adults=0
        for name in selected {
            guard let p=profiles[name] else { throw RailError("请刷新乘车人名单。") }
            let kind=p.kind(date)
            switch kind {
            case .unsupported: throw RailError(name+" 的票种无法确认，请在铁路 12306 核对。")
            case .infant,.unknownChild:
                switch choices[name] ?? .unset {
                case .free: free+=1; continue
                case .seat: break
                case .child where kind == .unknownChild: break
                default: throw RailError("请先确认 "+name+" 的儿童乘车方式。")
                }
            case .child: break
            case .full:
                if let age=p.age(date) { if age>=18 { adults+=1 } }
                else if p.type=="1" { adults+=1 }
            }
            names.append(name)
            ticketTypes.append(kind == .full ? "1":"2")
            rosterTypes.append(p.type)
        }
        guard adults>=free else { throw RailError("每位持票成年人只能携带一名免费儿童，请为其他儿童选择占座。") }
        guard adults>0 || !ticketTypes.contains("2") else { throw RailError("儿童票需选择同行成年人。") }
    }
}
