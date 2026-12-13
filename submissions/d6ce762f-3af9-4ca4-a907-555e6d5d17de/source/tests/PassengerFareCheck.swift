import Foundation

@main enum PassengerFareCheck {
    static func main() throws {
        let day="2026-12-13"
        func profile(_ dob:String,_ type:String="2")->PassengerFare {
            PassengerFare(["passenger_type":type,"born_date":dob])
        }
        let adult=profile("1990-03-08","1"), infant=profile("2020-12-14")
        let profiles=["甲":adult,"乙":infant,"丙":infant,"丁":profile("2020-12-13"),"戊":profile("2012-12-13"),"己":profile("")]
        precondition(infant.kind(day) == .infant && profiles["丁"]!.kind(day) == .child)
        precondition(profile("2012-12-14").kind(day) == .child && profiles["戊"]!.kind(day) == .full)
        precondition(profile("2015-02-01","1").kind(day) == .child)
        let group=try FareGroup(["甲","乙","丙","丁","戊"],profiles,["乙":.free,"丙":.seat],day)
        precondition(group.names==["甲","丙","丁","戊"] && group.ticketTypes==["1","2","2","1"] && group.free==1)
        precondition((try? FareGroup(["甲","乙"],profiles,[:],day)) == nil)
        precondition((try? FareGroup(["甲","己"],profiles,[:],day)) == nil)
        precondition((try? FareGroup(["甲","己"],profiles,["己":.child],day))?.ticketTypes == ["1","2"])
        precondition((try? FareGroup(["甲","乙","丙"],profiles,["乙":.free,"丙":.free],day)) == nil)
        precondition((try? FareGroup(["戊","丁"],profiles,[:],day)) == nil)
        print("儿童年龄边界、占座、免费名额、同行成年人通过")
    }
}
