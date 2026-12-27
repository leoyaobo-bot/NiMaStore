import SwiftUI

extension TicketModel {
    static let beijing:Calendar = {
        var calendar=Calendar(identifier:.gregorian)
        calendar.timeZone=zone
        return calendar
    }()
    static let weekdays=["周日","周一","周二","周三","周四","周五","周六"]
    static func weekday(_ date:Date) -> String {
        weekdays[beijing.component(.weekday,from:date)-1]
    }
    var travelDays:[Date] {
        let today=Self.beijing.startOfDay(for:now)
        return (0...14).compactMap { Self.beijing.date(byAdding:.day,value:$0,to:today) }
    }
    var travelGrid:[Date?] {
        let offset=Self.beijing.component(.weekday,from:now)-1
        var cells=[Date?](repeating:nil,count:21)
        for (index,day) in travelDays.enumerated() { cells[offset+index]=day }
        return cells
    }
    func canTravel(on value:Date) -> Bool {
        let c=Self.beijing
        let days=c.dateComponents([.day],from:c.startOfDay(for:now),to:c.startOfDay(for:value)).day ?? 0
        return (0...14).contains(days)
    }
    func selectDay(_ value:Date) {
        guard !running,!busy,canTravel(on:value),!Self.beijing.isDate(value,inSameDayAs:day) else { return }
        day=value
        choices.removeAll()
        rows=[]; selected=[]; seats=[]; queried=""; berths=[:]
        setMessage("",.muted)
    }
    func updateTime(_ value:Date) {
        now=value
        if !running && !busy && !showing && !canTravel(on:day) { selectDay(travelDays[0]) }
    }
    struct LaunchNotice {
        let time:String
        let mixed:Bool
        let multiple:Bool
        let active:Bool
        var caption:String? {
            if active { return "已开启 · 等待发起" }
            if mixed { return "待售车次" }
            return multiple ? "首批车次":nil
        }
    }
    static func launchText(_ time:Date) -> String {
        format(time,"HH:mm:ss")+" 发起自动抢票"
    }
    var launchNotice:LaunchNotice? {
        guard !selected.isEmpty, !globallyStopped, !running || states.values.contains("scheduled") else { return nil }
        let groups=launchGroups
        guard let next=groups.compactMap(\.time).first else { return nil }
        return LaunchNotice(time:Self.launchText(next),
                            mixed:groups.first?.time==nil,multiple:groups.count>1,active:running)
    }
}

struct TravelDates:View {
    @ObservedObject var m:TicketModel
    let dismiss:()->Void
    private func dayButton(_ day:Date) -> some View {
        let on=TicketModel.beijing.isDate(day,inSameDayAs:m.day)
        let delta=TicketModel.beijing.dateComponents([.day],from:TicketModel.beijing.startOfDay(for:m.now),to:day).day
        return Button { m.selectDay(day);dismiss() } label:{
            VStack(spacing:2) {
                HStack(alignment:.firstTextBaseline,spacing:3) {
                    Text(TicketModel.format(day,"M 月")).font(.system(size:11)).foregroundStyle(on ? Color.white:Color.muted)
                    Text(TicketModel.format(day,"d 日")).font(.system(size:14,weight:.semibold))
                }
                    .foregroundStyle(on ? Color.white:Color.ink)
                if delta==0 || delta==1 {
                    Text(delta==0 ? "今天":"明天").font(.system(size:11,weight:.medium))
                        .foregroundStyle(on ? Color.white:Color.accentRail)
                }
            }.frame(width:74,height:50)
                .background(on ? Color.solid:Color.soft.opacity(0.45),in:RoundedRectangle(cornerRadius:9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
         .accessibilityLabel(TicketModel.format(day,"yyyy年M月d日")+TicketModel.weekday(day))
         .accessibilityAddTraits(on ? .isSelected:[])
    }
    var body:some View {
        let cells=m.travelGrid
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("乘车日期").font(.system(size:16,weight:.semibold))
                Spacer()
                Text("今天起 15 天").font(.system(size:13)).foregroundStyle(Color.muted)
            }
            Grid(horizontalSpacing:6,verticalSpacing:8) {
                GridRow {
                    ForEach(TicketModel.weekdays,id:\.self) { name in
                        Text(name).font(.system(size:13,weight:.medium)).foregroundStyle(Color.muted)
                    }
                }
                ForEach(0..<3,id:\.self) { row in
                    GridRow {
                        ForEach(0..<7,id:\.self) { column in
                            if let day=cells[row*7+column] {
                                dayButton(day)
                            } else {
                                Color.clear.frame(width:74,height:50).accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
        }.padding(18).frame(width:590)
    }
}

struct LaunchBanner:View {
    let notice:TicketModel.LaunchNotice
    var body:some View {
        VStack(alignment:.leading,spacing:5) {
            if let caption=notice.caption { Text(caption).font(.system(size:13,weight:.medium)) }
            Text(notice.time).font(.system(size:19,weight:.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
        }.foregroundStyle(Color.accentRail).padding(.horizontal,13).padding(.vertical,10)
            .frame(maxWidth:.infinity)
            .background(Color.chosen,in:RoundedRectangle(cornerRadius:9))
    }
}
