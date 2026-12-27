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
        let field=OutsidePress.Field(frame:NSRect(x:20,y:450,width:110,height:40))
        w.contentView!.addSubview(field)
        field.panel=CGRect(x:0,y:48,width:278,height:200)
        var closes=0
        field.dismiss={closes+=1}
        func click(_ x:CGFloat,_ y:CGFloat) {
            let event=NSEvent.mouseEvent(with:.leftMouseDown,location:field.convert(NSPoint(x:x,y:y),to:nil),modifierFlags:[],timestamp:0,windowNumber:w.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
            NSApp.sendEvent(event)
        }
        click(10,20);click(200,100)
        precondition(closes==0)
        click(200,20);click(15,260)
        precondition(closes==2)
        field.otherField=CGRect(x:160,y:0,width:135,height:40)
        click(200,20)
        precondition(closes==2)
        field.removeFromSuperview()
        disableTicketZoom(w)
        precondition(w.standardWindowButton(.zoomButton)?.isEnabled==false && w.collectionBehavior.contains(.fullScreenNone))
        print("车站候选上下选择、多目的地替换、窗口最大化禁用通过")
    }
}
