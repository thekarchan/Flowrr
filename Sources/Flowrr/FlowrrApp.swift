import AppKit
import FlowrrKit
import SwiftUI

@main
enum FlowrrEntryPoint {
    @MainActor static func main() {
        AppLocalization.prepareForLaunch()
        if #available(macOS 15.0, *) {
            FlowrrApp.main()
        } else {
            FlowrrLegacyApp.main()
        }
    }
}

@available(macOS 15.0, *)
private struct FlowrrApp: App {
    @NSApplicationDelegateAdaptor(FlowrrStartup.self) private var startup

    var body: some Scene {
        flowrrDocuments.defaultLaunchBehavior(.suppressed)
        flowrrSettings
    }
}

private struct FlowrrLegacyApp: App {
    @NSApplicationDelegateAdaptor(FlowrrStartup.self) private var startup

    var body: some Scene {
        flowrrDocuments
        flowrrSettings
    }
}

@MainActor
private var flowrrDocuments: some Scene {
    DocumentGroup(newDocument: FlowdocDocument()) { configuration in
        DocumentView(document: configuration.$document, fileURL: configuration.fileURL)
    }
    .defaultSize(width: 1100, height: 760)
    .windowResizability(.contentMinSize)
    .commands { FlowrrCommands() }
}

@MainActor
private var flowrrSettings: some Scene {
    Settings { SettingsView() }
}

final class FlowrrStartup: NSObject, NSApplicationDelegate {
    private static weak var current: FlowrrStartup?
    private weak var launchUntitledDocument: NSDocument?
    private var launchDeadline: Date = .distantPast
    @MainActor private lazy var quitReview = DocumentQuitReview(documents: NSDocumentController.shared) {
        NSApp.terminate(nil)
    }
    @MainActor private lazy var holdToQuit = HoldToQuitMonitor { [weak self] in
        self?.quitReview.requestQuit()
    }
    private var languageObserver: NSObjectProtocol?

    override init() {
        super.init()
        Self.current = self
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    @MainActor static func requestQuit() {
        // 键盘 ⌘Q 由 HoldToQuitMonitor 接管（需长按 2 秒），菜单点击立即退出。
        if NSApp.currentEvent?.type == .keyDown { return }
        current?.quitReview.requestQuit()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        holdToQuit.install()
        installLanguageObserver()
        AppIconManager.install()
        DispatchQueue.main.async {
            AppMenuLocalizer.apply(language: FlowrrLanguage.current)
        }
        let isDefaultLaunch = (notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool) ?? true
        guard isDefaultLaunch else { return }
        launchDeadline = Date().addingTimeInterval(2.0)
        // Let incoming file-open events register their documents before opening a canvas.
        DispatchQueue.main.async {
            if #available(macOS 15.0, *) {
                self.openInitialCanvas(trackLaunchPlaceholder: true)
            } else {
                self.openInitialCanvas(closeLaunchPanel: true, trackLaunchPlaceholder: true)
            }
        }
    }

    static func didOpenSavedDocument() {
        DispatchQueue.main.async {
            guard let startup = current, Date() < startup.launchDeadline,
                  let placeholder = startup.launchUntitledDocument else { return }
            startup.launchUntitledDocument = nil
            guard placeholder.fileURL == nil, !placeholder.isDocumentEdited,
                  !placeholder.windowControllers.contains(where: { $0.window?.firstResponder is NSTextView })
            else { return }
            placeholder.close()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, NSDocumentController.shared.documents.isEmpty {
            openInitialCanvas()
            return false
        }
        return true
    }

    private func installLanguageObserver() {
        guard languageObserver == nil else { return }
        languageObserver = NotificationCenter.default.addObserver(
            forName: FlowrrLanguage.didChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                let language = FlowrrLanguage.current
                // 等待 SwiftUI 本轮 Commands 刷新后再同步翻译系统菜单栏与窗口内容。
                DispatchQueue.main.async {
                    AppMenuLocalizer.apply(language: language)
                    for window in NSApp.windows {
                        window.contentView?.needsDisplay = true
                        Self.invalidateCanvasViews(in: window.contentView)
                    }
                }
            }
        }
    }

    @MainActor
    private static func invalidateCanvasViews(in view: NSView?) {
        guard let view else { return }
        if view is CanvasNSView { view.needsDisplay = true }
        for subview in view.subviews { invalidateCanvasViews(in: subview) }
    }

    private func openInitialCanvas(closeLaunchPanel: Bool = false, trackLaunchPlaceholder: Bool = false) {
        let controller = NSDocumentController.shared
        guard controller.documents.isEmpty else { return }
        if closeLaunchPanel, let panel = NSApp.windows.first(where: { $0.isVisible && $0 is NSOpenPanel }) as? NSOpenPanel {
            panel.cancel(nil)
        }
        if trackLaunchPlaceholder {
            do {
                launchUntitledDocument = try controller.openUntitledDocumentAndDisplay(true)
            } catch {
                controller.presentError(error)
            }
        } else {
            controller.newDocument(nil)
        }
    }
}

private struct FlowrrCommands: Commands {
    @AppStorage(FlowrrLanguage.preferenceKey) private var appLanguage = FlowrrLanguage.system
    @FocusedValue(\.flowrrAction) private var action
    @FocusedValue(\.flowrrTheme) private var activeTheme
    @FocusedValue(\.flowrrSelection) private var hasSelection
    @FocusedValue(\.flowrrWorkspaceLayout) private var workspaceLayout
    @Environment(\.newDocument) private var newDocument

    var body: some Commands {
        let _ = appLanguage
        CommandGroup(replacing: .appTermination) {
            Button(L("Quit Flowrr"), action: FlowrrStartup.requestQuit)
                .keyboardShortcut("q", modifiers: .command)
        }

        CommandGroup(before: .sidebar) {
            item(L("命令面板"), .togglePalette)
                .keyboardShortcut("k", modifiers: .command)
            Divider()
        }

        CommandGroup(after: .sidebar) {
            Menu(L("Editors")) {
                ForEach(WorkspaceLayout.allCases, id: \.self) { layout in
                    Button { action?(.editorLayout(layout)) } label: {
                        if workspaceLayout == layout { Label(L(layout.title), systemImage: "checkmark") }
                        else { Text(L(layout.title)) }
                    }
                    .disabled(action == nil)
                }
            }
            item(L("Toggle Code Editor"), .editorLayout(workspaceLayout == .split ? .canvas : .split))
                .keyboardShortcut("e", modifiers: [.command, .option])
            Divider()
            item(L("显示或隐藏网格"), .toggleGrid)
            item(L("显示或隐藏坐标"), .toggleCoordinates)

            Divider()

            item(L("适应画布"), .fit)
                .keyboardShortcut("1", modifiers: [.shift, .command])
            item(L("回到坐标原点"), .returnToOrigin)
                .keyboardShortcut("0", modifiers: [.shift, .command])
            item(L("实际大小"), .zoomActual)
                .keyboardShortcut("0", modifiers: .command)
            item(L("放大"), .zoomIn)
                .keyboardShortcut("+", modifiers: .command)
            item(L("缩小"), .zoomOut)
                .keyboardShortcut("-", modifiers: .command)

            Divider()

            Menu(L("画布主题")) {
                ForEach(ThemeID.allCases, id: \.self) { theme in
                    Button {
                        action?(.setTheme(theme))
                    } label: {
                        if activeTheme == theme {
                            Label(theme.localizedTitle(), systemImage: "checkmark")
                        } else {
                            Text(theme.localizedTitle())
                        }
                    }
                    .disabled(action == nil)
                }
            }

            Divider()

            item(L("全屏预览"), .present)
                .keyboardShortcut("f", modifiers: [.shift, .command])
        }

        CommandMenu(L("排列")) {
            item(L("整理布局"), .layout)
                .keyboardShortcut("l", modifiers: .command)

            Divider()

            item(L("新建分组"), .group(.group))
                .keyboardShortcut("g", modifiers: .command)
            item(L("新建泳道"), .group(.lane))
            item(L("新建页面"), .group(.frame))
            item(L("取消分组"), .ungroup)
                .keyboardShortcut("g", modifiers: [.shift, .command])

            Divider()

            Menu(L("对齐")) {
                item(L("左对齐"), .align(.left))
                item(L("水平居中"), .align(.centerX))
                item(L("右对齐"), .align(.right))
                Divider()
                item(L("顶对齐"), .align(.top))
                item(L("垂直居中"), .align(.centerY))
                item(L("底对齐"), .align(.bottom))
            }

            Menu(L("等距分布")) {
                item(L("水平等距"), .distribute(.horizontal))
                item(L("垂直等距"), .distribute(.vertical))
            }
        }

        CommandGroup(after: .newItem) {
            Button(L("打开示例")) { newDocument(FlowdocDocument(example: true)) }
            Button(L("打开外部流程图…"), action: openForeignFlowcharts)
                .keyboardShortcut("o", modifiers: [.shift, .command])
            Button(L("恢复草稿…"), action: recoverDraft)
        }

        CommandGroup(after: .pasteboard) {
            editItem(L("复制所选对象"), .duplicate)
                .keyboardShortcut("d", modifiers: .command)
            editItem(L("复制为图形（PNG / SVG）"), .copyAsImage)
                .keyboardShortcut("c", modifiers: [.shift, .command])
            editItem(L("Copy as Mermaid"), .copyAsCode)
                .keyboardShortcut("c", modifiers: [.option, .command])
        }

        CommandGroup(replacing: .help) {
            item(L("快捷键速查"), .cheatsheet)
                .keyboardShortcut("/", modifiers: .command)
        }

        CommandGroup(after: .importExport) {
            item(L("导出 PDF…"), .export(.pdf))
                .keyboardShortcut("e", modifiers: [.shift, .command])
            item(L("导出 PNG…"), .export(.png))
            item(L("导出 SVG…"), .export(.svg))
            item(L("导出 Markdown（Mermaid）…"), .export(.markdown))
        }
    }

    private func item(_ title: String, _ command: DocumentAction) -> some View {
        Button(title) { action?(command) }
            .disabled(action == nil)
    }

    private func editItem(_ title: String, _ command: DocumentAction) -> some View {
        Button(title) {
            if let code = NSApp.keyWindow?.firstResponder as? MermaidTextView {
                if case .duplicate = command { return }
                _ = code.onCopy?(command.isImageCopy)
            } else if let canvas = NSApp.keyWindow?.firstResponder as? CanvasNSView {
                if case .duplicate = command { canvas.perform(.canvas(.duplicate)) }
                else { canvas.onCopySelection?(command.isImageCopy) }
            } else {
                action?(command)
            }
        }
        .disabled(editDisabled(command))
    }

    private func editDisabled(_ command: DocumentAction) -> Bool {
        if let code = NSApp.keyWindow?.firstResponder as? MermaidTextView {
            if case .duplicate = command { return true }
            return code.hasMarkedText() || code.selectionIDs.isEmpty
        }
        if let canvas = NSApp.keyWindow?.firstResponder as? CanvasNSView { return canvas.selection.isEmpty }
        return action == nil || hasSelection != true || NSApp.keyWindow?.firstResponder is NSTextView
    }

    private func openForeignFlowcharts() {
        for url in ForeignFlowchartOpenPanel.chooseFiles() {
            guard let format = FlowchartImportFormat(filenameExtension: url.pathExtension) else { continue }
            do {
                let imported = try format.read(Data(contentsOf: url), sourceName: url.lastPathComponent)
                let document = try FlowdocDocument(imported: imported)
                newDocument(document)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func recoverDraft() {
        do {
            let drafts = try DraftRecoveryStore.applicationStore().availableDrafts()
            let alert = NSAlert()
            guard !drafts.isEmpty else {
                alert.messageText = L("没有待恢复的草稿")
                alert.runModal()
                return
            }
            alert.messageText = L("恢复草稿")
            alert.informativeText = L("草稿会在新文档中打开。")
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 27), pullsDown: false)
            for (index, draft) in drafts.enumerated() {
                let date = draft.savedAt.formatted(.dateTime.year().month().day().hour().minute()
                    .locale(FlowrrLanguage.current.locale))
                picker.addItem(withTitle: "\(index + 1). \(draft.title) · \(date)")
            }
            alert.accessoryView = picker
            alert.addButton(withTitle: L("打开"))
            alert.addButton(withTitle: L("取消"))
            guard alert.runModal() == .alertFirstButtonReturn, drafts.indices.contains(picker.indexOfSelectedItem) else {
                return
            }
            let url = drafts[picker.indexOfSelectedItem].packageURL
            let recovered = try FlowdocDocument(wrapper: FileWrapper(url: url, options: .immediate))
            newDocument(FlowdocDocument(copying: recovered, titleSuffix: L("（恢复）")))
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
