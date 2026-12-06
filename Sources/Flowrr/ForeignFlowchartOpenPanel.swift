import AppKit
import FlowrrKit

@MainActor
final class ForeignFlowchartOpenPanel: NSObject, NSOpenSavePanelDelegate {
    static func chooseFiles() -> [URL] {
        let filter = ForeignFlowchartOpenPanel()
        let panel = NSOpenPanel()
        panel.delegate = filter
        panel.title = L("打开外部流程图…")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        return withExtendedLifetime(filter) {
            panel.runModal() == .OK ? panel.urls : []
        }
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        // Keep folders navigable. A file extension selects the parser, which checks the contents.
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
           values.isDirectory == true {
            return values.isPackage != true
        }
        return FlowchartImportFormat(filenameExtension: url.pathExtension) != nil
    }
}
