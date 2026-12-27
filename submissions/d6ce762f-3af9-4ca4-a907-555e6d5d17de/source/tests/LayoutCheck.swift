import SwiftUI
@main enum LayoutCheck {
    @MainActor static func main() throws {
        for (name,masked) in [("",""),("李","李"),("李明","李*"),("王小明","王*明"),
                              ("欧阳小明","欧阳*明"),("阿布都拉明","阿布**明"),
                              ("阿依古丽娜尔","阿依***尔"),("𠮷小明","𠮷*明")] {
            precondition(PassengerName.masked(name)==masked)
        }
        let frames=(0...3).map { TicketModel.retryLabel(at:Date(timeIntervalSince1970:Double($0)/2)) }
        precondition(frames==["正在重新发起.","正在重新发起..","正在重新发起...","正在重新发起."])
        let model=try TicketModel(file:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),resources:URL(fileURLWithPath:"ui"))
        let row=Train(id:"G531",from:"北京南",to:"上海虹桥",fromCode:"VNP",toCode:"AOH",departure:"06:30",arrival:"12:00",duration:"05:30",state:"预订",availability:"Y",seats:["二等座":"1","一等座":"有","硬卧":"无"],standbySeats:[])
        precondition(RailLayout.columns([row]) == ["二等座","一等座","硬卧"])
        precondition(RailLayout.station(["北京南","北京西"],fallback:"北京")=="北京")
        precondition(RailLayout.station(["上海虹桥","上海虹桥"],fallback:"上海")=="上海虹桥")
        precondition(RailLayout.station([],fallback:"北京")=="北京")
        precondition(row.offers("二等座") && row.offers("硬卧") && !row.offers("软卧"))
        precondition(row.enough("一等座",2) && !row.enough("二等座",2))
        precondition(model.matchesStation("淄博北",actual:"淄博北"))
        precondition(!model.matchesStation("淄博北",actual:"淄博"))
        precondition(model.matchesStation("淄博",actual:"淄博北"))
        precondition(model.matchesStation("北京",actual:"北京南"))
        precondition(!model.matchesStation("北京南",actual:"北京西"))
        model.rows=[row];model.selected=[row];model.queried=model.route
        model.to="淄博北"
        model.invalidateOldResults()
        precondition(model.rows.isEmpty && model.selected.isEmpty && model.queried.isEmpty)
        model.to="上海"
        let clock=ISO8601DateFormatter()
        model.now=clock.date(from:"2026-12-30T16:00:00Z")!
        let days=model.travelDays
        precondition(TicketModel.weekday(days[1])=="周五")
        precondition(days.count==15 && Set(days).count==15)
        precondition(TicketModel.format(days[0],"yyyy-MM-dd")=="2026-12-31")
        precondition(TicketModel.format(days[14],"yyyy-MM-dd")=="2027-01-14")
        precondition(model.canTravel(on:model.now) && !model.canTravel(on:days[0].addingTimeInterval(-1)) && !model.canTravel(on:days[14].addingTimeInterval(86400)))
        for start in days.prefix(7) {
            model.now=start
            let cells=model.travelGrid
            precondition(cells.count==21 && cells.compactMap{$0}==model.travelDays)
            for (i,day) in cells.enumerated() {
                if let day { precondition(TicketModel.beijing.component(.weekday,from:day)==i%7+1) }
            }
        }
        model.now=days[0]
        precondition(model.travelGrid[4]==days[0] && model.travelGrid[18]==days[14])
        print("周日至周六七种起始日及跨年列对齐通过")
        model.selectDay(days[14])
        precondition(model.date=="2027-01-14")
        model.selectDay(model.now)
        precondition(model.date=="2026-12-31")
        model.now=clock.date(from:"2028-02-28T23:59:59+08:00")!
        precondition(TicketModel.format(model.travelDays[1],"MM-dd")=="02-29")
        model.selectDay(model.travelDays[0])
        model.updateTime(model.now.addingTimeInterval(1))
        precondition(model.date=="2028-02-29")
        print("北京时间跨年、闰日、午夜更新和今天起 15 天边界通过")
        model.day=clock.date(from:"2026-12-27T00:00:00+08:00")!
        model.now=clock.date(from:"2026-12-13T08:00:00+08:00")!
        model.selected=[row]
        precondition(model.launchGroups.count==1 && model.launchGroups[0].time==nil)
        model.selected=[Train(id:"G1",from:"北京南",to:"上海",fromCode:"VNP",toCode:"SHH",departure:"06:30",arrival:"11:00",duration:"04:30",state:"12月13日<br/>09:30 起售",availability:"IS_TIME_NOT_BUY",seats:[:],standbySeats:[])]
        precondition(TicketModel.format(model.launchGroups[0].time!)=="2026-12-13 09:29:58")
        precondition(model.launchNotice?.time=="09:29:58 发起自动抢票")
        model.selected.append(row)
        precondition(model.launchGroups.count==2 && model.launchGroups[0].trains.first?.id=="G531")
        precondition(model.launchNotice?.mixed==true)
        model.now.addTimeInterval(7200)
        precondition(model.launchNotice==nil)
        precondition(model.launchGroups.count==1 && model.launchGroups[0].time==nil)
        print("已售立即发起、待售提前两秒、混选分组和已开售恢复立即发起通过")
        model.to="上海、广州、上海"
        precondition(model.destinations == ["上海","广州"])
        precondition(model.suggestions("bjn").contains("北京南"))
        precondition(model.suggestions("shanghai").contains("上海"))
        precondition(Train.nextDay("21:10","05:20","08:10")=="05:20 +1")
        precondition(Train.nextDay("06:30","11:24","04:54")=="11:24")
        model.setMessage("待支付订单读取失败",.bad)
        precondition(model.footerMessage.foregroundColor == Color.bad)
        model.setMessage("已成功预订",.good)
        precondition(model.footerMessage.foregroundColor == Color.good)
        model.appendMessage("今日订票受限",.bad)
        model.appendMessage("请核对订单",.muted)
        precondition(model.footerMessage.runs.compactMap{$0.foregroundColor} == [Color.good,Color.bad,Color.muted])
        model.logged=true
        model.start()
        precondition(model.footerMessage.foregroundColor == Color.bad)
        print("底部成功、失败、混合回执与重新校验颜色通过")
        print("目的地、拼音、跨日到达显示通过")
    }
}
