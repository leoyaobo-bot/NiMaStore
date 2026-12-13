import Foundation

@main enum BerthInventoryCheck {
    static func main() throws {
        for (id, codes, upperClass, lowerClass) in [("D7","JOIO","一等卧","二等卧"),("Z281","1431","软卧","硬卧"),("D25","341","软卧","硬卧")] {
            var fields = Array(repeating:"",count:40)
            fields[3]=id; fields[35]=codes; fields[23]="2"; fields[28]="无"; fields[0]="mock"; fields[8]="08:00"; fields[37]="1"
            let payload = try JSONSerialization.data(withJSONObject:["status":true,"data":["result":[fields.joined(separator:"|")]]])
            let train = try RailService.decode(payload,date:"2099-12-08")[0]
            precondition(train.seats[upperClass]=="2" && train.seats[lowerClass]=="无")
            precondition(train.standbySeats.contains(lowerClass))
            precondition(train.seats[id=="D7" ? "硬卧":"二等卧"] == nil)
        }
    }
}
