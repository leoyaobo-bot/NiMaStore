import SwiftUI

extension Train {
    static func nextDay(_ start:String,_ end:String,_ length:String)->String {
        func minutes(_ time:String)->Int {
            let p=time.split(separator:":").compactMap{Int($0)}
            return p.count==2 ? p[0]*60+p[1]:0
        }
        let days=(minutes(start)+minutes(length))/1440
        return days>0 ? end+" +\(days)":end
    }
}

extension Color {
    private static func pair(_ light:Int,_ dark:Int)->Color {
        Color(nsColor:NSColor(name:nil){ appearance in
            let rgb=appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? dark:light
            return NSColor(srgbRed:CGFloat(rgb>>16)/255,green:CGFloat((rgb>>8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1)
        })
    }
    static let paper=pair(0xffffff,0x1e1e20), soft=pair(0xf5f5f7,0x29292c), chrome=pair(0xf2f2f4,0x2c2c2e)
    static let ink=pair(0x202124,0xeeeeef), muted=pair(0x5f6066,0xb8b8bf), line=pair(0xd4d4d9,0x454549)
    static let rule=pair(0xebebee,0x303033), chosen=pair(0xe4effd,0x273b54), accentRail=pair(0x065cb7,0x8bbdff)
    static let solid=pair(0x0868ca,0x1765b6), stock=pair(0x246548,0x9dd4b3), amber=pair(0x805417,0xe4bc87)
    static let good=pair(0x08793a,0x63e890), bad=pair(0xab3730,0xffa69f)
}
extension View {
    func railBox(_ fill:Color = .paper, height:CGFloat=31)->some View {
        frame(height:height).background(fill,in:RoundedRectangle(cornerRadius:6))
            .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(Color.line))
    }
}
struct RailCheck:View {
    let on:Bool
    var mixed=false
    var body:some View {
        RoundedRectangle(cornerRadius:5).fill(on || mixed ? Color.accentRail:Color.clear)
            .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(on || mixed ? Color.clear:Color.muted,lineWidth:1.3))
            .overlay { if on || mixed {Image(systemName:mixed ? "minus":"checkmark").font(.system(size:11,weight:.heavy)).foregroundStyle(.white)} }
            .frame(width:16,height:16)
    }
}

struct RailToggleStyle:ToggleStyle {
    func makeBody(configuration:Configuration)->some View {
        Button { configuration.isOn.toggle() } label:{
            HStack(spacing:7){RailCheck(on:configuration.isOn);configuration.label}
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(configuration.isOn ? "已选":"未选")
    }
}
