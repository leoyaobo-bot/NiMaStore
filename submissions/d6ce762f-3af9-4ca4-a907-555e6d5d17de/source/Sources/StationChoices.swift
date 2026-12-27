import SwiftUI

struct StationChoices {
    private(set) var items=[String]()
    private(set) var index=0
    var selected:String? { items.isEmpty ? nil:items[index] }

    mutating func reset(_ matches:[String]) {
        items=matches
        index=0
    }
    mutating func move(_ step:Int) {
        guard !items.isEmpty else { return }
        index=(index+step+items.count)%items.count
    }
    func accept(_ text:String)->String {
        guard let selected else { return text }
        return Self.replacingLast(text,with:selected)
    }
    static func replacingLast(_ text:String,with station:String)->String {
        guard let end=text.lastIndex(where:{"、,，".contains($0)}) else { return station }
        return String(text[...end])+station
    }
}

@MainActor func disableTicketZoom(_ window:NSWindow) {
    window.collectionBehavior.insert(.fullScreenNone)
    window.standardWindowButton(.zoomButton)?.isEnabled=false
}

// The station menu is an in-window overlay. Keep the original event so that
// clicking another field or a button also performs that action.
struct OutsidePress:NSViewRepresentable {
    var panel:CGRect = .zero
    var otherField:CGRect = .zero
    let dismiss:()->Void
    final class Field:NSView {
        override var isFlipped:Bool {true}
        override func hitTest(_ point:NSPoint)->NSView? {nil}
        var panel=CGRect.zero
        var otherField=CGRect.zero
        var dismiss:()->Void={}
        private var monitor:Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {NSEvent.removeMonitor(monitor);self.monitor=nil}
            guard window != nil else {return}
            monitor=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]){ [weak self] event in
                guard let self,let window=self.window,event.window===window else {return event}
                let point=self.convert(event.locationInWindow,from:nil)
                guard !self.bounds.contains(point), !self.panel.contains(point) else {return event}
                if self.otherField.contains(point) {return event}
                self.dismiss()
                return event
            }
        }
    }
    func makeNSView(context:Context)->Field {Field()}
    func updateNSView(_ view:Field,context:Context) {
        view.panel=panel
        view.otherField=otherField
        view.dismiss=dismiss
    }
}
