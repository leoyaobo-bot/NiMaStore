import SwiftUI

enum LoginDisplay {
    case loading, ready(NSImage), scanned, failed(String)
}

struct LoginPanel:View {
    @ObservedObject var m:TicketModel
    let retry:()->Void

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:9) {
                Image(systemName:"qrcode.viewfinder").font(.system(size:20,weight:.medium))
                    .foregroundStyle(Color.accentRail).accessibilityHidden(true)
                Text("扫码登录").font(.system(size:17,weight:.semibold))
                Spacer()
                Button { m.login=false } label:{
                    Image(systemName:"xmark").font(.system(size:12,weight:.semibold))
                        .foregroundStyle(Color.muted).frame(width:26,height:26)
                        .background(Color.soft,in:Circle())
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭")
            }.padding(.horizontal,20).frame(height:64)

            ZStack {
                switch m.loginDisplay {
                case .ready(let image):
                    RoundedRectangle(cornerRadius:14).fill(.white)
                        .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(Color.rule))
                    Image(nsImage:image).interpolation(.none).resizable().scaledToFit()
                        .frame(width:200,height:200).accessibilityLabel("铁路 12306 登录二维码")
                case .loading:
                    RoundedRectangle(cornerRadius:14).fill(Color.soft)
                    ProgressView().controlSize(.regular).accessibilityLabel("正在获取二维码")
                case .scanned:
                    RoundedRectangle(cornerRadius:14).fill(Color.good.opacity(0.08))
                    VStack(spacing:14) {
                        Image(systemName:"checkmark.circle.fill").font(.system(size:48)).foregroundStyle(Color.good)
                        Text("已扫码").font(.system(size:17,weight:.semibold))
                    }
                case .failed(let reason):
                    RoundedRectangle(cornerRadius:14).fill(Color.soft)
                    VStack(spacing:14) {
                        Image(systemName:"exclamationmark.circle").font(.system(size:32)).foregroundStyle(Color.bad)
                        Text(reason).font(.system(size:13)).multilineTextAlignment(.center).lineLimit(5)
                        Button("重新获取") { m.loginDisplay = .loading; retry() }
                            .buttonStyle(.borderedProminent).tint(Color.solid)
                    }.padding(14)
                }
            }.frame(width:232,height:232)

            Group {
                switch m.loginDisplay {
                case .loading: Text("正在获取二维码…")
                case .ready: Text("打开 **铁路 12306 App** 扫一扫")
                case .scanned: Text("请在手机上确认登录")
                case .failed: Text("登录未完成")
                }
            }.font(.system(size:13)).foregroundStyle(Color.muted).frame(height:56)
        }.frame(width:332,height:352).foregroundStyle(Color.ink).background(Color.paper)
    }
}
