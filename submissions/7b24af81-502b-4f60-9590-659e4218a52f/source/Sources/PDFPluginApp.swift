import AppKit
import SwiftUI

@main
struct PDFPluginApp: App {
    @NSApplicationDelegateAdaptor(PDFPluginDelegate.self) private var delegate

    var body: some Scene {
        Window(L10n.text("PDF转换工具"), id: "pdf-conversion") {
            PDFConversionView(model: delegate.model)
        }
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
    }
}

@MainActor
final class PDFPluginDelegate: NSObject, NSApplicationDelegate {
    let model = PDFConversionModel()

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        model.importing || model.exporting ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) { model.cleanUp() }
}
