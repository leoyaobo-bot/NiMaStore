import AppKit

@main enum StationCheck {
    @MainActor static func main() {
        var choices=StationChoices()
        choices.reset(["北京","北京南","北京西"])
        precondition(choices.selected=="北京")
        choices.move(1)
        precondition(choices.selected=="北京南")
        choices.move(-1)
        precondition(choices.selected=="北京")
        choices.move(-1)
        precondition(choices.selected=="北京西")
        precondition(choices.accept("上海、bj")=="上海、北京西")
        choices.reset([])
        choices.move(1)
        precondition(choices.selected==nil)
        _=NSApplication.shared
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:600),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        disableTicketZoom(w)
        precondition(w.standardWindowButton(.zoomButton)?.isEnabled==false && w.collectionBehavior.contains(.fullScreenNone))
        print("车站候选上下选择、多目的地替换、窗口最大化禁用通过")
    }
}
