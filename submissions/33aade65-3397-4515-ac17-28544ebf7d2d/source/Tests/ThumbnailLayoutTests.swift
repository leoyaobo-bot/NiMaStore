import AppKit
import SwiftUI

struct ThumbnailLayoutTests {
    @MainActor static func run() {
        for dimensions in [NSSize(width: 4000, height: 1000), NSSize(width: 1000, height: 4000)] {
            let image = NSImage(size: dimensions)
            image.lockFocus()
            NSColor.systemTeal.setFill()
            NSBezierPath(rect: NSRect(origin: .zero, size: dimensions)).fill()
            image.unlockFocus()
            let view = NSHostingView(rootView: ThumbnailCanvas(image: image, sizeLabel: "108 KB"))
            view.frame = NSRect(x: 0, y: 0, width: 110, height: 104)
            view.layoutSubtreeIfNeeded()
            precondition(view.fittingSize.width <= 110, "large image expanded thumbnail minimum width")
            precondition(view.fittingSize.height <= 104, "large image expanded thumbnail minimum height")
        }
        if let output = ProcessInfo.processInfo.environment["MEDIA_LAYOUT_SNAPSHOT"] {
            let images = [NSSize(width: 4000, height: 1000), NSSize(width: 1000, height: 4000)].enumerated().map { index, size -> NSImage in
                let image = NSImage(size: size)
                image.lockFocus()
                (index == 0 ? NSColor.systemTeal : NSColor.systemOrange).setFill()
                NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
                NSColor.white.withAlphaComponent(0.3).setFill()
                for x in stride(from: 0, to: Int(size.width), by: 160) {
                    NSBezierPath(rect: NSRect(x: CGFloat(x), y: 0, width: 60, height: size.height)).fill()
                }
                image.unlockFocus()
                return image
            }
            let grid = LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) {
                ForEach(0..<6) { index in
                    ThumbnailCanvas(image: images[index % 2], sizeLabel: "108 KB")
                        .frame(height: 104).clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }.padding(20).frame(width: 400, height: 280).background(Color.gray.opacity(0.12))
            let hosting = NSHostingView(rootView: grid)
            hosting.frame = NSRect(x: 0, y: 0, width: 400, height: 280)
            hosting.layoutSubtreeIfNeeded()
            let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
        }
        print("ThumbnailLayoutTests: wide and portrait images fit a 110×104 cell")
    }
}
