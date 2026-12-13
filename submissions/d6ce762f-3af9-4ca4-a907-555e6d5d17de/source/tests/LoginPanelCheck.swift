import SwiftUI

@main enum LoginPanelCheck {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let model=try TicketModel(file:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),resources:URL(fileURLWithPath:"ui"))
        func measure()->CGSize { NSHostingView(rootView:LoginPanel(m:model,retry:{})).fittingSize }
        let loading=measure()
        model.loginDisplay = .ready(NSImage(size:NSSize(width:199,height:199)))
        let ready=measure()
        guard loading==ready else {print("扫码弹窗尺寸变化",loading,ready);exit(1)}
        for state:LoginDisplay in [.scanned,.failed("建立购票会话网络异常，请重新获取二维码。"),.loading] {
            model.loginDisplay=state
            precondition(measure()==ready)
        }
        print("加载、出码、已扫码、失败、再次加载尺寸一致",ready)
    }
}
