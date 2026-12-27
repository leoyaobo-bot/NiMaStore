import SwiftUI

enum RailLayout {
    static func columns(_ trains:[Train])->[String] {
        let order=["二等座","一等座","优选一等座","商务座","特等座","硬座","软座","硬卧","软卧","高级软卧","一等卧","二等卧","动卧","无座"]
        let present=Set(trains.flatMap{ t in t.seats.keys.filter(t.offers)+t.standbySeats })
        return order.filter(present.contains)+present.subtracting(order).sorted()
    }
    static func station(_ values:[String],fallback:String)->String {
        if let first=values.first,values.allSatisfy({$0==first}) {return first}
        return fallback
    }
}

struct Skyline:View {
    @Environment(\.colorScheme) private var scheme
    private static func art(_ name:String)->NSImage? {
        Bundle.main.url(forResource:name,withExtension:"png",subdirectory:"ui").flatMap(NSImage.init(contentsOf:))
    }
    private static let day=art("sky-light"),night=art("sky-dark")
    var body:some View {
        let dark=scheme == .dark
        ZStack(alignment:.trailing) {
            dark ? Color(red:0.055,green:0.09,blue:0.15):Color.white
            if let image=dark ? Self.night:Self.day {
                Image(nsImage:image).resizable().frame(width:409)
                    .mask(LinearGradient(colors:[.clear,.black],startPoint:.leading,endPoint:UnitPoint(x:0.32,y:0.5)))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct TicketStub:View {
    @ObservedObject var m:TicketModel
    @Environment(\.colorScheme) private var scheme
    @State private var expanded=false
    private var detail:some View {
        VStack(spacing:0) {
            HStack {
                Text("已选车次").bold()
                Text("\(m.selected.count) 趟").foregroundStyle(Color.muted).font(.caption)
                Spacer()
                Button("完成"){expanded=false}.buttonStyle(.plain).foregroundStyle(Color.accentRail)
            }.padding(.horizontal,16).frame(height:44)
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(m.selected,id:\.key){ t in
                        Divider()
                        HStack(spacing:6){
                            Text(t.id).bold().frame(width:55,alignment:.leading)
                            stop(t.departure,t.from)
                            Image(systemName:"arrow.right").foregroundStyle(Color.muted)
                            stop(Train.nextDay(t.departure,t.arrival,t.duration),t.to)
                            Button {m.toggle(t);if m.selected.isEmpty {expanded=false}} label:{
                                Image(systemName:"xmark.circle.fill").foregroundStyle(Color.muted)
                            }.buttonStyle(.plain).accessibilityLabel("移除"+t.id)
                        }.frame(height:49)
                    }
                }.padding(.horizontal,14)
            }.frame(height:CGFloat(min(8,m.selected.count))*50)
        }.frame(width:316).padding(.bottom,6).presentationBackground(.regularMaterial)
    }
    private func stop(_ time:String,_ name:String)->some View {
        VStack(spacing:1){
            Text(time).monospacedDigit()
            Text(name).font(.caption).foregroundStyle(Color.muted)
        }.lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth:.infinity)
    }
    private var background:some View {
        let dark=scheme == .dark
        return Canvas { ctx,size in
            let w=size.width,h=size.height
            var shape=Path(roundedRect:CGRect(origin:.zero,size:size),cornerRadius:13)
            for x in [CGFloat.zero,w] {shape.addEllipse(in:CGRect(x:x-7,y:86,width:14,height:14))}
            ctx.clip(to:Path(CGRect(origin:.zero,size:size)))
            ctx.clip(to:shape,style:FillStyle(eoFill:true))
            let start=dark ? Color(red:0.13,green:0.30,blue:0.55):Color(red:0.086,green:0.435,blue:0.855)
            let end=dark ? Color(red:0.08,green:0.18,blue:0.38):Color(red:0.08,green:0.25,blue:0.60)
            ctx.fill(shape,with:.linearGradient(Gradient(colors:[start,end]),startPoint:.zero,endPoint:CGPoint(x:w,y:h)))
            for i in 0..<28 {
                let u=CGFloat(i)
                var p=Path()
                p.move(to:CGPoint(x:0,y:89-u))
                p.addCurve(to:CGPoint(x:w,y:4+2.4*u),control1:CGPoint(x:94,y:23+4*u),control2:CGPoint(x:164,y:105-4*u))
                ctx.stroke(p,with:.color(.white.opacity(0.085)),lineWidth:0.5)
            }
            var seam=Path()
            seam.move(to:CGPoint(x:12,y:93));seam.addLine(to:CGPoint(x:w-12,y:93))
            ctx.stroke(seam,with:.color(.white.opacity(0.6)),style:StrokeStyle(lineWidth:0.8,dash:[3,3]))
        }
    }
    private func station(_ s:String)->some View {
        VStack(spacing:3){
            Text(s).font(.system(size:19,weight:.semibold))
            if !s.isEmpty {
                Text(s.applyingTransform(.toLatin,reverse:false)?.folding(options:.diacriticInsensitive,locale:nil).uppercased() ?? "")
                    .font(.system(size:9,weight:.medium)).opacity(0.82)
            }
        }.lineLimit(1).minimumScaleFactor(0.6)
    }
    var body:some View {
        VStack(spacing:0){
            HStack{
                Text(TicketModel.format(m.day,"M 月 d 日")+"  "+TicketModel.weekday(m.day))
                Spacer()
                Button("已选 \(m.selected.count) 趟"){expanded=true}.disabled(m.selected.isEmpty)
            }.font(.system(size:12,weight:.medium)).opacity(0.9).frame(height:37)
            HStack(spacing:6){
                station(RailLayout.station(m.selected.map(\.from),fallback:m.from))
                Image(systemName:"arrow.right").frame(minWidth:16,maxWidth:.infinity).opacity(0.85)
                station(RailLayout.station(m.selected.map(\.to),fallback:m.to))
            }.frame(height:44).padding(.bottom,12)
            HStack(spacing:6){
                if m.selected.isEmpty {Text("请选择车次").font(.callout)}
                ForEach(m.selected.prefix(2),id:\.key){t in
                    Button {m.toggle(t)} label:{
                        HStack(spacing:5){Text(t.id);Image(systemName:"xmark").font(.system(size:9))}
                            .padding(.horizontal,8).frame(height:27).background(.white.opacity(0.16),in:RoundedRectangle(cornerRadius:7))
                    }.accessibilityLabel("移除"+t.id)
                }
                Spacer(minLength:0)
                if m.selected.count>2 {
                    Button {expanded.toggle()} label:{
                        HStack(spacing:3){
                            Text("另 \(m.selected.count-2) 趟")
                            Image(systemName:expanded ? "chevron.up":"chevron.down").font(.system(size:9))
                        }.padding(.horizontal,6).frame(height:27).background(.white.opacity(0.2),in:RoundedRectangle(cornerRadius:7))
                    }
                }
            }.font(.system(size:13,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.75).frame(height:52)
        }.padding(.horizontal,14).foregroundStyle(.white).buttonStyle(.plain).background(background)
         .popover(isPresented:$expanded,arrowEdge:.leading){detail}
    }
}
