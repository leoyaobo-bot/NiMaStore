import AppKit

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
