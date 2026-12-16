import AppKit
import FlowrrKit
import SwiftUI

struct DocumentToolbar: NSViewRepresentable {
    struct State: Equatable {
        let language: FlowrrLanguage
        let documentTitle: String
        let theme: ThemeID
        let showGrid: Bool
        let showCoordinates: Bool
        let snapToGrid: Bool
        let smartGuides: Bool
        let pageSetup: CanvasPageSetup
        let shapeLibraryVisible: Bool
        let hasImportReport: Bool
        let hasDiskChange: Bool

        init(
            language: FlowrrLanguage,
            documentTitle: String,
            theme: ThemeID,
            showGrid: Bool = true,
            showCoordinates: Bool = false,
            snapToGrid: Bool = false,
            smartGuides: Bool = true,
            pageSetup: CanvasPageSetup = .infinite,
            shapeLibraryVisible: Bool,
            hasImportReport: Bool,
            hasDiskChange: Bool
        ) {
            self.language = language
            self.documentTitle = documentTitle
            self.theme = theme
            self.showGrid = showGrid
            self.showCoordinates = showCoordinates
            self.snapToGrid = snapToGrid
            self.smartGuides = smartGuides
            self.pageSetup = pageSetup
            self.shapeLibraryVisible = shapeLibraryVisible
            self.hasImportReport = hasImportReport
            self.hasDiskChange = hasDiskChange
        }
    }

    enum Action {
        case toggleShapeLibrary
        case editFileTitle
        case document(DocumentAction)
        case showImportReport
        case showDiskChange
    }

    let state: State
    let send: (Action) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(state: state, send: send) }

    func makeNSView(context: Context) -> WindowAnchor {
        let view = WindowAnchor()
        view.windowChanged = { [weak coordinator = context.coordinator] window in coordinator?.attach(to: window) }
        return view
    }

    func updateNSView(_ view: WindowAnchor, context: Context) {
        context.coordinator.update(state, send: send)
    }

    static func dismantleNSView(_ view: WindowAnchor, coordinator: Coordinator) {
        view.windowChanged = nil
        coordinator.attach(to: nil)
    }

    final class WindowAnchor: NSView {
        var windowChanged: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?(window)
        }
    }

    final class Coordinator: NSObject, NSToolbarDelegate {
        private enum Item {
            static let shapeLibrary = NSToolbarItem.Identifier("Flowrr.ShapeLibrary")
            static let title = NSToolbarItem.Identifier("Flowrr.DocumentTitle")
            static let more = NSToolbarItem.Identifier("Flowrr.More")
            static let disk = NSToolbarItem.Identifier("Flowrr.DiskChange")
        }

        private var state: State
        private var send: (Action) -> Void
        private weak var window: NSWindow?
        private var previousToolbar: NSToolbar?
        private var previousTitleVisibility: NSWindow.TitleVisibility = .visible
        private var titleVisibilityObservation: NSKeyValueObservation?
        private var isDetaching = false

        private lazy var toolbar: NSToolbar = {
            let toolbar = NSToolbar(identifier: "Flowrr.DocumentToolbar")
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            toolbar.centeredItemIdentifiers = [Item.title]
            return toolbar
        }()

        init(state: State, send: @escaping (Action) -> Void) {
            self.state = state
            self.send = send
        }

        func attach(to window: NSWindow?) {
            guard self.window !== window else { return }
            titleVisibilityObservation?.invalidate()
            titleVisibilityObservation = nil
            if let former = self.window, former.toolbar === toolbar {
                isDetaching = true
                former.toolbar = previousToolbar
                former.titleVisibility = previousTitleVisibility
                isDetaching = false
            }
            self.window = window
            previousToolbar = window?.toolbar
            if let window {
                previousTitleVisibility = window.titleVisibility
                window.toolbarStyle = .unified
                window.titleVisibility = .hidden
                window.toolbar = toolbar
                // SwiftUI 的 .navigationTitle / DocumentGroup 更新可能会重新把 titleVisibility 改回 .visible，
                // 这里监听并在绑定期间强制保持隐藏，避免左侧出现重复标题。
                titleVisibilityObservation = window.observe(\.titleVisibility, options: [.new]) { [weak self] observed, _ in
                    guard let self, !self.isDetaching, self.window === observed, observed.toolbar === self.toolbar,
                          observed.titleVisibility != .hidden else { return }
                    observed.titleVisibility = .hidden
                }
            }
        }

        deinit {
            titleVisibilityObservation?.invalidate()
        }

        func update(_ state: State, send: @escaping (Action) -> Void) {
            self.send = send
            if let window, window.toolbar === toolbar, window.titleVisibility != .hidden {
                window.titleVisibility = .hidden
            }
            guard state != self.state else { return }
            let oldState = self.state
            self.state = state
            guard window != nil else { return }
            let languageChanged = oldState.language != state.language
            let canvasOptionsChanged = oldState.theme != state.theme
                || oldState.showGrid != state.showGrid
                || oldState.showCoordinates != state.showCoordinates
                || oldState.snapToGrid != state.snapToGrid
                || oldState.smartGuides != state.smartGuides
                || oldState.pageSetup != state.pageSetup
            if languageChanged || oldState.shapeLibraryVisible != state.shapeLibraryVisible,
               let library = toolbar.items.first(where: { $0.itemIdentifier == Item.shapeLibrary }) {
                configureShapeLibrary(library)
            }
            if languageChanged || oldState.documentTitle != state.documentTitle,
               let title = toolbar.items.first(where: { $0.itemIdentifier == Item.title }) {
                configureTitle(title)
            }
            if oldState.hasDiskChange != state.hasDiskChange {
                if state.hasDiskChange {
                    toolbar.insertItem(withItemIdentifier: Item.disk, at: toolbar.items.count)
                } else if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == Item.disk }) {
                    toolbar.removeItem(at: index)
                }
            }
            if languageChanged || canvasOptionsChanged
                || oldState.hasImportReport != state.hasImportReport,
                let more = toolbar.items.first(where: { $0.itemIdentifier == Item.more }) as? NSMenuToolbarItem {
                configureMore(more)
            }
            if languageChanged, let disk = toolbar.items.first(where: { $0.itemIdentifier == Item.disk }) {
                configureDisk(disk)
            }
        }

        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            let items = [Item.shapeLibrary, .flexibleSpace, Item.title, .flexibleSpace, Item.more]
            return state.hasDiskChange ? items + [Item.disk] : items
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [Item.shapeLibrary, .flexibleSpace, Item.title, Item.more, Item.disk]
        }

        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
            switch identifier {
            case Item.shapeLibrary:
                let item = NSToolbarItem(itemIdentifier: identifier)
                item.isNavigational = true
                item.target = self
                item.action = #selector(toggleShapeLibrary)
                configureShapeLibrary(item)
                return item
            case Item.title:
                let item = NSToolbarItem(itemIdentifier: identifier)
                item.visibilityPriority = .high
                configureTitle(item)
                return item
            case Item.more:
                let item = NSMenuToolbarItem(itemIdentifier: identifier)
                item.showsIndicator = false
                configureMore(item)
                return item
            case Item.disk:
                let item = NSToolbarItem(itemIdentifier: identifier)
                item.target = self
                item.action = #selector(showDiskChange)
                configureDisk(item)
                return item
            default:
                return nil
            }
        }

        private func configureTitle(_ item: NSToolbarItem) {
            let editTitle = text("file.title.edit")
            let title = TitleButton(title: state.documentTitle, help: editTitle) { [weak self] in
                self?.send(.editFileTitle)
            }
            if let host = item.view as? NSHostingView<TitleButton> {
                host.rootView = title
            } else {
                let host = NSHostingView(rootView: title)
                host.sizingOptions = [.intrinsicContentSize]
                item.view = host
            }
            item.label = state.documentTitle
            item.toolTip = editTitle
            item.menuFormRepresentation = menuItem(editTitle, action: .editFileTitle)
        }

        private func configureShapeLibrary(_ item: NSToolbarItem) {
            configureSidebar(item, title: text(state.shapeLibraryVisible ? "library.hide" : "library.show"),
                             symbol: "sidebar.leading")
        }

        private func configureSidebar(_ item: NSToolbarItem, title: String, symbol name: String) {
            item.label = title
            item.toolTip = title
            item.image = symbol(name, title: title)?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        }

        private func configureMore(_ item: NSMenuToolbarItem) {
            item.label = text("更多")
            item.toolTip = item.label
            item.image = symbol("ellipsis", title: item.label)
            let themes = ThemeID.allCases.map { theme in
                menuItem(theme.localizedTitle(language: state.language), selected: theme == state.theme,
                         action: .document(.setTheme(theme)))
            }
            let currentPage = state.pageSetup
            var pageItems: [NSMenuItem] = [
                menuItem(text("无限画板"), selected: currentPage.preset == .infinite,
                         action: .document(.setPageSetup(CanvasPageSetup(
                            preset: .infinite, orientation: currentPage.orientation,
                            customWidth: currentPage.customWidth, customHeight: currentPage.customHeight
                         )))),
                .separator()
            ]
            for preset in CanvasPagePreset.paperPresets {
                let label = preset.dimensionSummary.map { "\(preset.displayName(language: state.language)) (\($0))" }
                    ?? preset.displayName(language: state.language)
                pageItems.append(menuItem(
                    label,
                    selected: currentPage.preset == preset,
                    action: .document(.setPageSetup(CanvasPageSetup(
                        preset: preset, orientation: currentPage.orientation,
                        customWidth: currentPage.customWidth, customHeight: currentPage.customHeight
                    )))
                ))
            }
            if currentPage.preset.isPaper {
                pageItems.append(.separator())
                pageItems.append(menuItem(
                    text("纵向"), selected: currentPage.orientation == .portrait,
                    action: .document(.setPageSetup(CanvasPageSetup(
                        preset: currentPage.preset, orientation: .portrait,
                        customWidth: currentPage.customWidth, customHeight: currentPage.customHeight
                    )))
                ))
                pageItems.append(menuItem(
                    text("横向"), selected: currentPage.orientation == .landscape,
                    action: .document(.setPageSetup(CanvasPageSetup(
                        preset: currentPage.preset, orientation: .landscape,
                        customWidth: currentPage.customWidth, customHeight: currentPage.customHeight
                    )))
                ))
            }
            pageItems.append(.separator())
            let customLabel = currentPage.preset == .custom
                ? "\(text("自定义尺寸…")) (\(Int(currentPage.customWidth))×\(Int(currentPage.customHeight)))"
                : text("自定义尺寸…")
            pageItems.append(menuItem(customLabel, selected: currentPage.preset == .custom,
                                      action: .document(.customizePageSize)))

            let exports: [(String, ExportKind)] = [("PDF…", .pdf), ("PNG…", .png), ("SVG…", .svg), ("Markdown…", .markdown)]
            var items = [
                menuItem(text("整理布局"), symbol: "point.3.connected.trianglepath.dotted", action: .document(.layout)),
                menuItem(text("全屏预览"), symbol: "play.rectangle", action: .document(.present)),
                .separator(),
                submenu(text("画布主题"), items: themes),
                submenu(text("画板尺寸"), items: pageItems),
                menuItem(text("显示网格"), selected: state.showGrid, action: .document(.toggleGrid)),
                menuItem(text("显示坐标"), selected: state.showCoordinates, action: .document(.toggleCoordinates)),
                menuItem(text("吸附到网格"), selected: state.snapToGrid, action: .document(.toggleSnapToGrid)),
                menuItem(text("智能参考线"), selected: state.smartGuides, action: .document(.toggleSmartGuides)),
                .separator(),
                submenu(text("导出"), symbol: "square.and.arrow.up",
                        items: exports.map { menuItem($0.0, action: .document(.export($0.1))) }),
                .separator(),
                menuItem(text("快捷键速查"), symbol: "keyboard", action: .document(.cheatsheet))
            ]
            if state.hasImportReport {
                items.append(menuItem(text("导入报告"), symbol: "doc.text.magnifyingglass", action: .showImportReport))
            }
            item.menu = menu(items)
        }

        private func configureDisk(_ item: NSToolbarItem) {
            item.label = text("磁盘有变更")
            item.toolTip = text("磁盘上的文档已更改")
            item.image = symbol("exclamationmark.triangle.fill", title: item.label)
        }

        private func text(_ key: String) -> String { FlowrrStrings.text(key, language: state.language) }

        private func symbol(_ name: String?, title: String) -> NSImage? {
            name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: title) }
        }

        private func menu(_ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for item in items { menu.addItem(item) }
            return menu
        }

        private func submenu(_ title: String, symbol: String? = nil, items: [NSMenuItem]) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.image = self.symbol(symbol, title: title)
            item.submenu = menu(items)
            return item
        }

        private func menuItem(_ title: String, symbol: String? = nil, selected: Bool = false,
                              enabled: Bool = true, action: Action) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(performMenuAction(_:)), keyEquivalent: "")
            item.image = self.symbol(symbol, title: title)
            item.target = self
            item.state = selected ? .on : .off
            item.isEnabled = enabled
            item.representedObject = action
            return item
        }

        @objc private func performMenuAction(_ item: NSMenuItem) {
            if let action = item.representedObject as? Action { send(action) }
        }

        @objc private func toggleShapeLibrary() { send(.toggleShapeLibrary) }
        @objc private func showDiskChange() { send(.showDiskChange) }
    }

    private struct TitleButton: View {
        let title: String
        let help: String
        let edit: () -> Void

        var body: some View {
            Button(action: edit) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: 320)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .fixedSize()
            .buttonStyle(.borderless)
            .accessibilityLabel(title)
            .accessibilityHint(help)
            .help(help)
        }
    }

}
