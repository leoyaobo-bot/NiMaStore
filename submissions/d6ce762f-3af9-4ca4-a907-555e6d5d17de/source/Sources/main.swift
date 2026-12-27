import SwiftUI

struct TicketView: View {
    @ObservedObject var m:TicketModel
    @Environment(\.accessibilityReduceTransparency) private var opaquePanels
    @State private var loginAttempt=0
    @State private var hoveredPassenger:String?
    @Environment(\.controlActiveState) private var activeState
    @State private var groups:Set<String>=["高铁 / 动车 / 城际"]
    @State private var available=true
    @State private var ascending=true
    let categories=["高铁 / 动车 / 城际","Z / T 字头","K 字头","其他"]
    func group(_ train:Train)->String {
        switch train.id.first {
        case "G","D","C": return categories[0]
        case "Z","T": return categories[1]
        case "K": return categories[2]
        default:return categories[3]
        }
    }
    @State private var progressHeight:CGFloat=110
    @State private var sort="出发时间"
    @State private var calendar=false
    @State private var fieldFrames=[String:CGRect]()
    @State private var stationPanel=CGRect.zero
    @FocusState private var focus:String?
    @State private var options=StationChoices()
    @State private var berth:String?
    var visible:[Train] {
        func value(_ t:Train)->String {
            switch sort {
            case "车次":return t.id
            case "到达时间":return t.arrival
            case "历时":return t.duration
            case "席别余票":
                let keys=m.seats.isEmpty ? Array(t.seats.keys):m.seats
                return String(keys.map{t.seats[$0]=="有" ? 999:Int(t.seats[$0] ?? "") ?? 0}.max() ?? 0)
            case "出发时间":return t.departure
            default:return t.seats[sort]=="有" ? "999":String(Int(t.seats[sort] ?? "") ?? 0)
            }
        }
        return m.rows.filter { t in groups.contains(group(t)) && (!available || t.availability=="IS_TIME_NOT_BUY" || t.seats.keys.contains{t.enough($0,1)}) }
            .sorted{value($0).localizedStandardCompare(value($1)) == (ascending ? .orderedAscending:.orderedDescending)}
    }
    func pill(_ text:String,_ chosen:Bool,_ action:@escaping ()->Void)->some View {
        Button(action:action) {
            Text(text).font(.system(size:12)).fontWeight(chosen ? .semibold:.regular).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth:.infinity)
                .foregroundStyle(chosen ? Color.accentRail:.ink).railBox(chosen ? .chosen:.paper,height:29).overlay(RoundedRectangle(cornerRadius:6).strokeBorder(chosen ? Color.solid:.clear))
        }.buttonStyle(.plain)
    }
    func place(_ title:String,_ text:Binding<String>,adding:Bool=false)->some View {
        HStack(spacing:4) {
                TextField(title,text:text).accessibilityLabel(title).font(.system(size:21,weight:.semibold)).textFieldStyle(.plain).focused($focus,equals:title)
                    .onChange(of:text.wrappedValue){_,v in
                        guard focus==title else {return}
                        let q=v.components(separatedBy:CharacterSet(charactersIn:"、,，")).last ?? ""
                        options.reset(m.suggestions(q))
                    }
                    .onChange(of:focus){ _,which in
                        if which==title {options.reset(m.suggestions(text.wrappedValue.components(separatedBy:CharacterSet(charactersIn:"、,，")).last ?? ""))}
                        else if which==nil {options.reset([])}
                    }
                    .onKeyPress(keys:[.upArrow,.downArrow,.escape],phases:[.down,.repeat]){ key in
                        guard focus==title,options.selected != nil,key.modifiers.intersection([.command,.control,.option,.shift]).isEmpty else {return .ignored}
                        if let editor=NSApp.keyWindow?.firstResponder as? NSTextView,editor.hasMarkedText(){return .ignored}
                        if key.key == .escape {options.reset([])}
                        else {options.move(key.key == .downArrow ? 1:-1)}
                        return .handled
                    }
                    .onSubmit {
                        text.wrappedValue=options.accept(text.wrappedValue)
                        focus=nil
                    }
            Button {focus=title;if !text.wrappedValue.isEmpty && options.selected==nil {options.reset(m.suggestions(text.wrappedValue))}} label:{
                Image(systemName:"chevron.down").font(.system(size:10,weight:.bold)).foregroundStyle(Color.muted)
            }.buttonStyle(.plain).accessibilityLabel("展开"+title)
            if adding {
                Button { if !m.to.isEmpty && !m.to.hasSuffix("、"){m.to+="、"};focus=title }
                    label:{Image(systemName:"plus.circle").foregroundStyle(Color.muted)}.buttonStyle(.plain).help("添加目的地")
            }
        }.padding(.horizontal,8).frame(width:adding ? 135:110,height:40)
        .overlay(alignment:.topLeading){
            if focus==title && options.selected != nil {
                VStack(spacing:2) {
                    Text(title).font(.caption).foregroundStyle(Color.muted).frame(maxWidth:.infinity,alignment:.leading).padding(8)
                    ForEach(options.items,id:\.self){ s in
                        Button {
                            text.wrappedValue=StationChoices.replacingLast(text.wrappedValue,with:s)
                            focus=nil
                        } label:{
                            HStack {
                                Text(s).fontWeight(.medium)
                                Spacer()
                                Text(m.codes[s] ?? "").font(.caption).opacity(0.8)
                            }.padding(.horizontal,12).frame(height:34)
                                .foregroundStyle(s==options.selected ? Color.white:.ink)
                                .background(s==options.selected ? Color.solid:.clear,in:RoundedRectangle(cornerRadius:7))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Divider().padding(.top,4)
                    HStack{Text("↑ ↓  选择");Spacer();Text("↵  确认");Spacer();Text("Esc  关闭")}
                        .font(.caption).foregroundStyle(Color.muted).padding(7)
                }.padding(7).frame(width:278).fixedSize(horizontal:false,vertical:true)
                 .background {
                     let shape=RoundedRectangle(cornerRadius:15)
                     shape.fill(.thinMaterial)
                         .overlay(shape.fill(Color.paper.opacity(opaquePanels ? 1:0.48)))
                         .overlay(shape.strokeBorder(Color.line.opacity(0.55)))
                         .shadow(color:.black.opacity(0.16),radius:12,y:5)
                 }
                 .onGeometryChange(for:CGRect.self){$0.frame(in:.named(title))} action:{stationPanel=$0}
                 .offset(y:48)
            }
        }.coordinateSpace(name:title)
        .onGeometryChange(for:CGRect.self){$0.frame(in:.named("routeBar"))} action:{fieldFrames[title]=$0}
        .background {
            if focus==title && options.selected != nil {
                let own=fieldFrames[title] ?? .zero
                let other=fieldFrames[adding ? "出发地":"目的地"] ?? .zero
                OutsidePress(panel:stationPanel,otherField:other.offsetBy(dx:-own.minX,dy:-own.minY)){focus=nil;options.reset([])}
            }
        }.zIndex(focus==title ? 2:0)
    }
    var search:some View {
        HStack(spacing:10){
            place("出发地",$m.from)
            Button { let old=m.from;m.from=m.destinations.first ?? "";m.to=old;focus=nil }
                label:{Image(systemName:"arrow.left.arrow.right").frame(width:30,height:30).background(Color.soft,in:Circle())}.buttonStyle(.plain).help("交换出发地与目的地")
            place("目的地",$m.to,adding:true)
            Divider().frame(height:28)
            Button {calendar.toggle();focus=nil} label:{
                HStack{
                    Image(systemName:"calendar").foregroundStyle(Color.muted)
                    Text(TicketModel.format(m.day,"M 月 d 日")+"   "+TicketModel.weekday(m.day)).fontWeight(.medium)
                    Image(systemName:"chevron.down").font(.caption).foregroundStyle(Color.muted)
                }.padding(.horizontal,12).railBox(height:35)
            }.buttonStyle(.plain).background {
                if calendar {OutsidePress {calendar=false}}
            }.popover(isPresented:$calendar){
                TravelDates(m:m) { calendar=false }.presentationBackground(.regularMaterial)
            }
            Button {focus=nil;Task{await m.search()}} label:{Text("查询车次").fontWeight(.medium).frame(width:91).railBox(height:35)}.buttonStyle(.plain)
            Spacer()
        }.padding(.horizontal,14).frame(height:76).coordinateSpace(name:"routeBar").background(Skyline()).disabled(m.running || m.busy).zIndex(3)
    }
    func times(_ time:String,_ place:String)->some View {
        VStack(spacing:1){Text(time).monospacedDigit().font(.system(size:15,weight:.semibold));Text(place).font(.system(size:11)).foregroundStyle(Color.muted)}
            .lineLimit(1).minimumScaleFactor(0.75).frame(width:87)
    }
    func inventory(_ t:Train,_ seat:String)->some View {
        let v=t.seats[seat] ?? ""
        let standby=t.standbySeats.contains(seat)
        let amount=Int(v) != nil ? v+" 张":v=="无" ? "无票":v
        let stock=t.enough(seat,1)
        return Text(stock ? amount:standby ? "可候补":t.offers(seat) ? amount:"—")
            .foregroundStyle(stock ? Color.stock:standby ? .amber:.muted).fontWeight(.medium).frame(maxWidth:.infinity)
    }
    func heading(_ title:String,_ width:CGFloat?=nil)->some View {
        Button {if sort==title {ascending.toggle()} else {sort=title;ascending=true}} label:{
            HStack(spacing:3){Text(title);if sort==title {Image(systemName:ascending ? "chevron.up":"chevron.down").font(.system(size:9,weight:.bold))}}
                .foregroundStyle(sort==title ? Color.ink:.muted).frame(width:width)
        }.buttonStyle(.plain)
    }
    func header(_ list:[Train],_ cols:[String])->some View {
        let keys=Set(list.map(\.id)), chosen=Set(m.selected.map(\.id)).intersection(keys)
        let all = !keys.isEmpty && keys==chosen
        return HStack(spacing:0) {
            Button {
                if all { for t in m.selected where keys.contains(t.id){m.toggle(t)} }
                else {var ids=Set<String>();for t in list where ids.insert(t.id).inserted && !chosen.contains(t.id){m.toggle(t)}}
            } label:{RailCheck(on:all,mixed:!all && !chosen.isEmpty)}.buttonStyle(.plain).accessibilityLabel("全选")
            .frame(width:50)
            heading("车次",51);heading("出发时间",87);heading("历时",65);heading("到达时间",87)
            if cols.isEmpty {heading("席别余票").frame(maxWidth:.infinity)}
            ForEach(cols,id:\.self){seat in heading(seat).frame(maxWidth:.infinity)}
        }.font(.system(size:12,weight:.medium)).frame(height:32).background(Color.soft)
    }
    func row(_ t:Train,_ cols:[String])->some View {
        let on=m.selected.contains{$0.key==t.key}
        return Button {m.toggle(t)} label:{
            HStack(spacing:0) {
                RailCheck(on:on).frame(width:50)
                Text(t.id).font(.system(size:14,weight:.semibold)).frame(width:51)
                times(t.departure,t.from)
                Text(t.duration).foregroundStyle(Color.muted).frame(width:65)
                times(Train.nextDay(t.departure,t.arrival,t.duration),t.to)
                if (t.availability=="Y" || !t.standbySeats.isEmpty) && !cols.isEmpty {
                    ForEach(cols,id:\.self){seat in inventory(t,seat)}
                } else {
                    Text(t.state.replacingOccurrences(of:"<br */?>",with:" ",options:.regularExpression)).foregroundStyle(Color.muted).frame(maxWidth:.infinity)
                }
            }.font(.system(size:13)).frame(height:48)
                .background(on ? Color.chosen:Color.paper).contentShape(Rectangle())
        }.buttonStyle(.plain).overlay(alignment:.bottom){Color.rule.frame(height:1)}
    }
    var trains:some View {
        let list=visible
        let cols=RailLayout.columns(list)
        return VStack(alignment:.leading,spacing:0){
            HStack(spacing:5) {
                Text("车次").font(.system(size:16,weight:.semibold))
                Text("\(list.count) 趟").foregroundStyle(Color.muted)
                Divider().frame(height:18).padding(.horizontal,6)
                ForEach(categories,id:\.self){item in
                    let on=groups.contains(item)
                    Button {if !groups.insert(item).inserted {groups.remove(item)}} label:{
                        Text(item).fontWeight(on ? .semibold:.regular).foregroundStyle(on ? Color.accentRail:.muted)
                            .padding(.horizontal,8).frame(height:27).background(on ? Color.chosen:.clear,in:RoundedRectangle(cornerRadius:6))
                    }.buttonStyle(.plain)
                }
                Spacer()
                Toggle(m.rows.contains{$0.availability=="IS_TIME_NOT_BUY"} ? "有票或待售":"仅有票",isOn:$available)
            }.font(.system(size:13)).padding(.horizontal,18).frame(height:52)
            Divider()
            GeometryReader { g in
                ScrollView([.horizontal,.vertical]) {
                    LazyVStack(spacing:0,pinnedViews:[.sectionHeaders]){
                        Section {
                            ForEach(list,id:\.key){t in row(t,cols)}
                        } header:{header(list,cols)}
                    }.frame(width:max(g.size.width,340+CGFloat(cols.count)*78))
                }
            }.overlay {if list.isEmpty {Text(m.rows.isEmpty ? "请选择行程并查询车次":"暂无符合筛选条件的车次").foregroundStyle(Color.muted)}}
        }.background(Color.paper).disabled(m.running || m.busy)
    }
    var settings:some View {
        VStack(alignment:.leading,spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    TicketStub(m:m)
                    VStack(alignment:.leading,spacing:7) {
                        Text("席别").fontWeight(.semibold)
                        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:5),count:3),spacing:5) {
                            ForEach(m.seatList,id:\.self){ s in
                                pill(s,m.seats.contains(s)){
                                    if m.seats.contains(s){m.seats.removeAll{$0==s}}
                                    else {m.seats.append(s);if s.contains("卧"){berth=s}}
                                }
                            }
                        }
                    }
                    if m.seats.contains(where:{$0.contains("卧")}) {
                        VStack(alignment:.leading,spacing:7) {
                            Text("铺位偏好").fontWeight(.semibold)
                            ForEach(m.seats.filter{$0.contains("卧")},id:\.self){ s in
                                Button {berth=s} label:{Text(s+" · "+(m.berths[s] ?? "系统分配")).padding(.horizontal,9).railBox(height:29)}
                                    .buttonStyle(.plain).popover(isPresented:Binding(get:{berth==s},set:{if !$0 {berth=nil}})){
                                        VStack(alignment:.leading) {
                                            Text(s+"铺位偏好").bold()
                                            ForEach(["系统分配","上铺"]+(s=="硬卧" ? ["中铺"]:[])+["下铺","一上一下"],id:\.self){item in
                                                pill(item,(m.berths[s] ?? "系统分配")==item){m.berths[s]=item;berth=nil}
                                            }
                                        }.padding().frame(width:180).presentationBackground(.regularMaterial)
                                    }
                            }
                        }
                    }
                    VStack(alignment:.leading,spacing:8) {
                        HStack {
                            Text("乘车人").fontWeight(.semibold);Spacer()
                            if m.logged {
                                Button("刷新名单"){Task{await m.refresh()}}.buttonStyle(.plain).foregroundStyle(Color.accentRail).contextMenu {
                                    Button("重新登录"){m.logged=false;m.people=[];m.names=[];m.loginDisplay = .loading;m.login=true}
                                }
                            }
                        }
                        if !m.logged {Text("登录后在这里选择乘车人").font(.system(size:13)).foregroundStyle(Color.muted)}
                        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:5),count:4),spacing:5){
                            ForEach(m.people,id:\.self){ n in
                                VStack(spacing:2) {
                                    pill(hoveredPassenger == n ? n : PassengerName.masked(n),m.names.contains(n)){
                                        if m.names.contains(n){m.names.removeAll{$0==n};m.choices[n]=nil}
                                        else{m.names.append(n)}
                                    }
                                    .contentShape(Rectangle())
                                    .onHover { inside in
                                        if inside && !m.showing && !m.login && m.logged {
                                            hoveredPassenger=n
                                        } else if hoveredPassenger==n {
                                            hoveredPassenger=nil
                                        }
                                    }
                                    .help(Text(verbatim:n))
                                    if [.infant,.child,.unknownChild].contains(m.fare(n)) {
                                        Text("儿童").font(.caption).foregroundStyle(Color.accentRail)
                                    }
                                }
                            }
                        }
                        ForEach(m.names,id:\.self){ n in
                            if m.fare(n) == .infant || m.fare(n) == .unknownChild {
                                Picker(PassengerName.masked(n),selection:Binding(get:{m.choices[n] ?? .unset},set:{m.choices[n]=$0})) {
                                    ForEach([PassengerFare.Choice.unset,.seat,.free]+(m.fare(n) == .unknownChild ? [.child]:[]),id:\.self) { option in
                                        Text(option.rawValue).tag(option)
                                    }
                                }.help(Text(verbatim:n))
                            }
                        }
                        if m.names.contains(where:{m.choices[$0] == .free && [.infant,.unknownChild].contains(m.fare($0))}) {
                            Text("不占座儿童不出票，付款后请在铁路 12306 申报。").font(.caption).foregroundStyle(Color.muted)
                        }
                    }
                    Divider()
                    Toggle("无票时提交候补",isOn:$m.standby)
                    if m.standby {
                        Picker("兑现截止",selection:$m.deadline){Text("开车前 6 小时").tag("360");Text("开车前 1 小时").tag("60");Text("开车前 30 分钟").tag("30")}
                        Text("按选择顺序候补首个可用车次和席别，不接受无座。").font(.caption).foregroundStyle(.secondary)
                    }
                }.font(.system(size:13)).padding(16).disabled(m.running || m.busy)
            }
            Divider()
            VStack(alignment:.leading,spacing:9){
            let notice=m.launchNotice
            if let notice { LaunchBanner(notice:notice) }
            if !m.showing && !m.message.isEmpty { Text(m.footerMessage).font(.caption) }
            else if notice==nil && m.logged {
                Text("\(m.selected.count) 趟车次 · \(m.names.count) 位乘车人").font(.system(size:13,weight:.medium)).foregroundStyle(Color.muted).frame(maxWidth:.infinity)
            }
            Button { if m.running {m.showing=true} else {m.start()} } label:{
                Text(m.running ? "查看进度":!m.logged ? "登录":notice?.mixed==false ? "开启定时抢票":"开始抢票").bold().frame(maxWidth:.infinity)
            .frame(height:39).foregroundStyle(.white).font(.system(size:15)).background(Color.solid,in:RoundedRectangle(cornerRadius:9))
            }.buttonStyle(.plain).disabled(m.busy)
            }.padding(.horizontal,20).padding(.vertical,14)
        }.frame(width:272).background(Color.soft)
    }
    func progressRow(_ t:Train)->some View {
        let state=m.progressState(t.id)
        let retrying=m.running && m.batch?.reissuing(t.id,state:state)==true
        let awaitingReceipt=m.stopped && ["submitted","queued","reconciling","checkingRestrictedOrder"].contains(state)
        let label=awaitingReceipt ? "等待已提交订单回执" : ["submitted":"已提交，等待回执","queued":"订单已经提交，系统正在处理中","payment":m.title=="候补已提交" ? "候补待支付":"抢票成功","unknown":"结果待核实","skipped":"已停止发起","autoStopped":"自动终止","accountBlocked":"今日订票受限","failed":"未提交","rejected":"提交未通过","preflightBusy":"未提交","rateLimited":"请求过于频繁","unavailable":"未提交","preparing":"准备预订","waiting":"等待发起","scheduled":"等待起售","reconciling":"正在核对订单","checkingRestrictedOrder":"核对已提交订单","retryWaiting":"等待重试","retryChecking":"刷新余票","soldOut":"未提交","retryUnavailable":"未重试","retryableRejection":"提交未通过"][state] ?? "处理中"
        let failed = !retrying && ["failed","unavailable","rejected","preflightBusy","rateLimited","accountBlocked","retryableRejection","soldOut","retryUnavailable"].contains(state)
        let success=state=="payment"
        let active=m.running && state != "scheduled" && !m.stopped && !failed && !success && !["unknown","skipped","autoStopped","unavailable"].contains(state)
        let tone:Color=success ? .good:failed ? .bad:state=="unknown" ? .amber:active ? .accentRail:.muted
        let pending=state=="autoStopped" && m.states[t.id]=="unknown"
        let info=pending ? "已停止重试，已发出的订单仍需在 12306 核对。" : retrying ? "" : m.details[t.id] ?? ""
        let meta=m.summaries[t.id] ?? ""
        return VStack(alignment:.leading,spacing:6){
            HStack(alignment:.firstTextBaseline,spacing:10){
                Text(t.id).font(.system(size:15,weight:.semibold))
                if !meta.isEmpty {Text(meta).foregroundStyle(Color.muted)}
                Spacer(minLength:2)
                if retrying {
                    TimelineView(.periodic(from:.now,by:0.5)) { tick in
                        Text("正在重新发起...").hidden().overlay(alignment:.leading) {
                            Text(TicketModel.retryLabel(at:tick.date)).foregroundStyle(Color.accentRail)
                        }
                    }
                } else {
                    Text(label).foregroundStyle(tone).multilineTextAlignment(.trailing)
                }
            }
            if active || success {
                GeometryReader{g in
                    ZStack(alignment:.leading) {
                        Color.rule
                        if success {Color.green} else {
                            LinearGradient(colors:[.clear,Color.accentRail,.clear],startPoint:.leading,endPoint:.trailing)
                                .frame(width:g.size.width*0.7)
                                .phaseAnimator([false,true]) {v,end in v.offset(x:g.size.width*(end ? 1 : -0.7))} animation:{_ in .linear(duration:1.5)}
                        }
                    }.clipShape(Capsule())
                }.frame(height:3)
            }
            if !info.isEmpty {Text(info).foregroundStyle(failed ? Color.bad:.muted).fixedSize(horizontal:false,vertical:true)}
        }.font(.system(size:12)).padding(.horizontal,12).padding(.vertical,11)
    }
    var progress:some View {
        let success=m.title.contains("成功") || m.title=="候补已提交"
        let uncertain=m.title.contains("核实")
        let ended=m.stopped && m.title.hasPrefix("已终止")
        let color:Color=ended ? .muted:success ? .good:m.title=="今日订票受限" ? .bad:m.running || uncertain ? .accentRail:.bad
        return VStack(alignment:.leading,spacing:0) {
            HStack(spacing:12) {
                ZStack {
                    RoundedRectangle(cornerRadius:11).fill(color.opacity(0.11)).frame(width:36,height:36)
                    if m.running && !m.globallyStopped && !success {ProgressView().controlSize(.small)}
                    else {Image(systemName:ended ? "stop.fill":success ? "checkmark":uncertain ? "questionmark":"xmark").font(.system(size:17,weight:.semibold)).foregroundStyle(color)}
                }
                VStack(alignment:.leading,spacing:5){
                    Text(m.title).font(.system(size:18,weight:.semibold))
                    Text("第 1 轮 · \(m.selected.count) 趟车次").font(.system(size:12)).foregroundStyle(Color.muted)
                }
            }.padding(.bottom,16)
            if !m.message.isEmpty {Text(m.message).font(.system(size:13)).foregroundStyle(uncertain ? Color.muted:color).fixedSize(horizontal:false,vertical:true).padding(.bottom,12)}
            ScrollView {
                VStack(spacing:0){
                    ForEach(m.selected,id:\.key){t in
                        if t.key != m.selected.first?.key {Divider()}
                        progressRow(t)
                    }
                }.onGeometryChange(for:CGFloat.self){$0.size.height} action:{progressHeight=$0}
            }.scrollBounceBehavior(.basedOnSize).frame(height:min(300,progressHeight))
                .background(Color.soft).clipShape(RoundedRectangle(cornerRadius:10)).overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Color.rule))
            Divider().padding(.horizontal,-22).padding(.top,16)
            HStack {
                if m.running && !m.globallyStopped {Button { m.stop() } label: {
                    Text("终止抢票").padding(.horizontal,10).frame(height:28).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Color.bad)}
                Spacer()
                Button {m.showing=false} label:{Text(m.running ? "收起":"关闭").fontWeight(.semibold).foregroundStyle(.white).frame(width:66,height:28).background(Color.solid,in:RoundedRectangle(cornerRadius:6))}.buttonStyle(.plain)
            }.padding(.vertical,10).font(.system(size:13))
        }.padding(.top,21).padding(.horizontal,22).frame(width:434).background(Color.paper,in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(Color.line).allowsHitTesting(false)).compositingGroup().shadow(color:.black.opacity(0.18),radius:30,y:15)
    }
    var body:some View {
        VStack(spacing:0) {search;Divider();HStack(spacing:0){trains;Divider();settings}}
            .environment(\.timeZone,TicketModel.zone).environment(\.locale,Locale(identifier:"zh_CN"))
            .onChange(of:m.route){ _,_ in m.invalidateOldResults() }
            .task{await m.clock()}
            .onChange(of:m.showing || m.login || !m.logged) { _,_ in hoveredPassenger=nil }
            .onChange(of:m.people) { _,_ in hoveredPassenger=nil }
            .onChange(of:activeState) { _,state in
                if state == .inactive { hoveredPassenger=nil;focus=nil;options.reset([]) }
            }
            .disabled(m.showing)
            .overlay { if m.showing { Color(red:0.09,green:0.14,blue:0.20).opacity(0.22);progress } }
            .font(.system(size:14)).foregroundStyle(Color.ink).tint(Color.accentRail).toggleStyle(RailToggleStyle())
            .sheet(isPresented:$m.login){
                LoginPanel(m:m){ loginAttempt+=1 }
                    .task(id:loginAttempt){ await m.authenticate() }
            }
    }
}

@MainActor final class TicketWindow:NSObject,NSApplicationDelegate,NSWindowDelegate {
    var window:NSWindow!
    var model:TicketModel!
    func applicationDidFinishLaunching(_ notification:Notification) {
        do {
            guard let path=ProcessInfo.processInfo.environment["NIMA_DATA_DIR"],path.hasPrefix("/"),let resources=Bundle.main.resourceURL else {throw RailError("请从快乐马打开火车票抢票。")}
            model=try TicketModel(file:URL(fileURLWithPath:path).appendingPathComponent("pending-order-state"),resources:resources.appendingPathComponent("ui"))
            window=NSWindow(contentRect:NSRect(x:0,y:0,width:1024,height:640),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
            window.contentView=NSHostingView(rootView:TicketView(m:model))
            window.minSize=NSSize(width:995,height:560)
            window.setContentSize(NSSize(width:1024,height:640))
            window.titleVisibility = .hidden;window.titlebarSeparatorStyle = .none
            window.title="火车票抢票";window.delegate=self;window.isReleasedWhenClosed=false
            disableTicketZoom(window)
            window.center();window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        } catch { NSAlert(error:error).runModal();NSApp.terminate(nil) }
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {window?.makeKeyAndOrderFront(nil);return true}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
    func windowShouldZoom(_ window:NSWindow,toFrame newFrame:NSRect)->Bool { false }
    func windowShouldClose(_ sender:NSWindow)->Bool {
        guard model?.running==true else {return true}
        let a=NSAlert();a.messageText="结束抢票任务并退出？";a.informativeText="已提交的请求无法撤回，请在 12306 核对结果。"
        a.addButton(withTitle:"继续等待");a.addButton(withTitle:"退出")
        return a.runModal() == .alertSecondButtonReturn
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        guard let window,window.isVisible else { return .terminateNow }
        return windowShouldClose(window) ? .terminateNow:.terminateCancel
    }
}
let app=NSApplication.shared
let delegate=MainActor.assumeIsolated { TicketWindow() }
app.setActivationPolicy(.accessory)
app.delegate=delegate
app.run()
