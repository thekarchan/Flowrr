import AppKit
import SwiftUI
import UniformTypeIdentifiers
import FlowrrKit
import OSLog

struct DocumentView: View {
    @Binding var document: FlowdocDocument
    let fileURL: URL?
    @State private var canvasActions = CanvasActions()
    @State private var codeWorkspace = CodeWorkspace()
    @State private var editFeedback: String?
    @State private var feedbackTask: Task<Void, Never>?
    @State private var workspaceLayout: WorkspaceLayout
    @State private var codePaneWidth: Double
    @State private var undoRelay = UndoRelay()
    @State private var selection: Set<String> = []
    @State private var activeTool: CanvasTool?
    @State private var zoom: Double
    @State private var viewport: ViewState
    @State private var canvasSize: CGSize = .zero
    @State private var floatingBarSize: CGSize = CGSize(width: 220, height: 34)

    @State private var showPalette = false
    @State private var showCheatsheet = false
    @State private var showCustomPagePopover = false
    @State private var customWidthDraft = ""
    @State private var customHeightDraft = ""
    @SceneStorage("showShapeLibrary") private var showShapeLibrary = true
    @SceneStorage("shapeLibraryWidth") private var shapeLibraryWidth = Double(ShapeLibraryView.defaultWidth)
    @State private var interactionHint: CanvasNSView.InteractionHint = .idle
    @State private var editingNodeState: CanvasNSView.EditingNodeState?
    @State private var showImportReport: Bool
    @State private var externalRevision: DocumentDiskState.Revision?
    @State private var showExternalChanges = false
    @State private var editedSession: UUID?
    @State private var query = ""
    @State private var cheatsheetQuery = ""
    @State private var changingFileLocation = false
    @State private var highlighted = 0
    @FocusState private var paletteFocused: Bool
    @FocusState private var cheatsheetSearchFocused: Bool

    @Environment(\.undoManager) private var undoManager
    @Environment(\.newDocument) private var newDocument
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.controlActiveState) private var controlActiveState
    @AppStorage("showGrid") private var showGrid = true
    @AppStorage("showCoordinates") private var showCoordinates = false
    @AppStorage("snapToGrid") private var snapToGrid = false
    @AppStorage("smartGuides") private var smartGuides = true
    @AppStorage("autosaveSeconds") private var autosaveSeconds = 5
    @AppStorage("appAppearance") private var appAppearance = AppAppearance.system
    @AppStorage(FlowrrLanguage.preferenceKey) private var appLanguage = FlowrrLanguage.system
    @AppStorage("defaultEdgeKind") private var defaultEdgeKind = EdgeKind.orthogonal
    @AppStorage("defaultArrowStyle") private var defaultArrowStyle = ArrowStyle.end
    @AppStorage(CanvasPageSetup.storageKey) private var pageSetupStorage = ""

    private var pageSetup: CanvasPageSetup {
        CanvasPageSetup.decoded(from: pageSetupStorage)
    }

    private func updatePageSetup(_ setup: CanvasPageSetup) {
        pageSetupStorage = setup.encoded()
    }

    private func openCustomPageEditor() {
        let current = pageSetup
        let reference = current.pageSize ?? Size2(w: current.customWidth, h: current.customHeight)
        customWidthDraft = "\(Int(reference.w.rounded()))"
        customHeightDraft = "\(Int(reference.h.rounded()))"
        showCustomPagePopover = true
    }
    private static let recoveryLog = Logger(subsystem: "app.flowrr.Flowrr", category: "Recovery")

    init(document: Binding<FlowdocDocument>, fileURL: URL?) {
        _document = document
        self.fileURL = fileURL
        let initialViewport = document.wrappedValue.viewport.state ?? .default
        _zoom = State(initialValue: initialViewport.zoom)
        _viewport = State(initialValue: initialViewport)
        _showImportReport = State(initialValue: document.wrappedValue.importReport?.warnings.isEmpty == false)
        let preferences = UserDefaults.standard.dictionary(forKey: Self.editorPreferencesKey(document.wrappedValue.flow.id))
        _workspaceLayout = State(initialValue: (preferences?["layout"] as? String).flatMap(WorkspaceLayout.init(rawValue:)) ?? .canvas)
        _codePaneWidth = State(initialValue: preferences?["width"] as? Double ?? 380)
    }

    private static func editorPreferencesKey(_ id: UUID) -> String { "Flowrr.editor.preferences.\(id.uuidString)" }

    private func saveEditorPreferences() {
        UserDefaults.standard.set(["layout": workspaceLayout.rawValue, "width": codePaneWidth],
                                  forKey: Self.editorPreferencesKey(document.flow.id))
    }

    var body: some View {
        Group {
            if document.isFutureVersion {
                readOnlyDocument
                    .navigationTitle(document.flow.meta?.title ?? L("只读文档"))
            } else {
                editor
            }
        }
        .frame(minWidth: 960, minHeight: 540)
        .preferredColorScheme(appAppearance.colorScheme)
        .environment(\.locale, appLanguage.resolved.locale)
        .task(id: DiskWatch(url: fileURL, state: ObjectIdentifier(document.diskState))) {
            await watchDocumentOnDisk()
        }
        .task(id: RecoveryWatch(session: document.recoverySession, url: fileURL, seconds: autosaveSeconds)) {
            await recordDrafts()
        }
        .onAppear {
            NSDocumentController.shared.autosavingDelay = TimeInterval(max(1, autosaveSeconds))
            if fileURL != nil {
                FlowrrStartup.didOpenSavedDocument()
            }
        }
        .onChange(of: document.flow) { _, value in
            editedSession = document.recoverySession
            if workspaceLayout != .canvas || codeWorkspace.draftBase != nil || codeWorkspace.hasPreparation {
                let recheck = codeWorkspace.draftBase != nil && codeWorkspace.editor?.hasMarkedText() != true
                codeWorkspace.update(value, selection: selection)
                if recheck { codeChanged(codeWorkspace.text, recordInput: false) }
            }
        }
        .onChange(of: selection) { _, value in
            if workspaceLayout != .canvas {
                codeWorkspace.update(document.flow, selection: value, reveal: true)
            }
        }
        .onChange(of: workspaceLayout, initial: true) { _, layout in
            saveEditorPreferences()
            guard layout != .canvas, !document.isFutureVersion else { return }
            codeWorkspace.update(document.flow, selection: selection)
            if codeWorkspace.draftBase != nil { codeChanged(codeWorkspace.text, recordInput: false) }
        }
        .onChange(of: codePaneWidth) { _, _ in saveEditorPreferences() }
        .onChange(of: fileURL) { _, _ in
            externalRevision = nil
            showExternalChanges = false
        }
        .onDisappear { flushDraft() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            flushDraft()
        }
        .alert(L("磁盘上的文档已更改"), isPresented: $showExternalChanges, presenting: externalRevision) { revision in
            if revision != .missing {
                Button(L("重新载入"), role: .destructive) { openDiskVersion(inNewWindow: false) }
                Button(L("在新窗口比较")) { openDiskVersion(inNewWindow: true) }
            }
            Button(L("保留当前版本")) { keepCurrentVersion(over: revision) }
            Button(L("稍后处理"), role: .cancel) {}
        } message: { revision in
            Text(revision == .missing
                 ? L("原文件已移除。保留当前版本后，可继续保存当前编辑。")
                 : L("重新载入会让当前窗口切换到磁盘版本。也可以在独立窗口查看磁盘版本。"))
        }
    }

    private struct RecoveryWatch: Equatable {
        let session: UUID
        let url: URL?
        let seconds: Int
    }

    private func recoveryDocument() -> FlowdocDocument? {
        if document.isFutureVersion { return nil }
        var snapshot = document
        if let textDraft = canvasActions.view?.textDraft(in: snapshot.flow) {
            snapshot.flow = textDraft
        } else if editedSession != snapshot.recoverySession {
            return nil
        }
        return snapshot
    }

    private func recordDrafts() async {
        let interval = Duration.seconds(max(1, autosaveSeconds))
        let url = fileURL
        var recorded: FlowDocument?
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: interval)
                guard let snapshot = recoveryDocument(), snapshot.flow != recorded else { continue }
                let capturedAt = Date.now
                try await Task.detached { try snapshot.recordRecovery(original: url, capturedAt: capturedAt) }.value
                if let url, snapshot.flow == document.flow {
                    try await flushAutosave(snapshot, at: url)
                }
                recorded = snapshot.flow
            } catch is CancellationError {
                return
            } catch {
                Self.recoveryLog.error("Draft recovery write failed: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    private func flushAutosave(_ snapshot: FlowdocDocument, at url: URL) async throws {
        let disk = snapshot.diskState
        let needsSave = try await Task.detached {
            guard try disk.unrecognizedRevision() == nil else { return false }
            return try !disk.matchesDisk(FlowdocJSON.encode(snapshot.flow))
        }.value
        try Task.checkCancellation()
        guard needsSave, !changingFileLocation, document.flow == snapshot.flow, document.diskState === disk,
              let native = nativeDocument(at: url), let type = native.fileType else { return }
        // Save through NSDocument so the package write, file coordination and
        // document change count stay in the same transaction as a manual save.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            native.save(to: url, ofType: type, for: .autosaveInPlaceOperation) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    private func flushDraft() {
        guard let snapshot = recoveryDocument() else { return }
        do {
            try snapshot.recordRecovery(original: fileURL, capturedAt: .now)
        } catch {
            Self.recoveryLog.error("Draft recovery write failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    private struct DiskWatch: Equatable {
        let url: URL?
        let state: ObjectIdentifier
    }

    private func runAutomation(_ request: AutomationIPC.Request, at url: URL) throws -> JSONValue {
        let current = document.flow
        guard !document.isFutureVersion else {
            throw AutomationError("unsupported_version", "The document was created by a newer version of Flowrr.")
        }
        let bytes = try FlowdocJSON.encode(current)
        let view = document.viewport.state ?? .default
        let revision = FlowrrAutomation.revision(of: bytes)
        if request.operation == .read {
            return try FlowrrAutomation.snapshot(current, view: view, revision: revision, location: "app")
        }
        guard request.operation.mutation else { throw AutomationError("invalid_operation", "Expected a document edit.") }
        guard try document.diskState.unrecognizedRevision() == nil else {
            throw AutomationError("revision_conflict", "Resolve the disk change in the Flowrr window before editing.")
        }
        guard request.arguments["expected_revision"] == .string(revision) else {
            throw AutomationError("revision_conflict", "The live document has changed. Read its current revision.")
        }
        guard canvasActions.view?.textDraft(in: current) == nil else {
            throw AutomationError("document_busy", "Finish editing the canvas text before applying the transaction.")
        }
        let outcome = try FlowrrAutomation.edit(request.operation, arguments: request.arguments.filter { $0.key != "expected_revision" },
                                                document: current)
        let nextRevision = FlowrrAutomation.revision(of: try FlowdocJSON.encode(outcome.document))
        if outcome.document != current {
            let command = MermaidEdit(name: "AI Edit", before: current, after: outcome.document)
            undoRelay.commit(command, binding: $document.flow, undoManager: undoManager ?? nativeDocument(at: url)?.undoManager)
            showFeedback(L("AI edit applied"))
        }
        return .object(["result": outcome.result, "revision": .string(nextRevision), "location": .string("app")])
    }

    private func watchDocumentOnDisk() async {
        let state = document.diskState
        let url = fileURL
        do {
            try await Task.detached { try state.attach(to: url) }.value
        } catch {
            return
        }
        guard let url else { return }
        let listener: AutomationIPC.Listener?
        do {
            listener = try AutomationIPC.Listener(url: url) { request in
                try runAutomation(request, at: url)
            }
        } catch {
            listener = nil
            Self.recoveryLog.error("Could not register the document for local automation: \(error.localizedDescription, privacy: .public)")
        }
        defer { withExtendedLifetime(listener) {} }
        while !Task.isCancelled {
            if !changingFileLocation,
               canvasActions.view?.window?.isKeyWindow == true || codeWorkspace.editor?.window?.isKeyWindow == true {
                do {
                    let revision = try await Task.detached { try state.unrecognizedRevision() }.value
                    if !Task.isCancelled, revision != externalRevision {
                        externalRevision = revision
                        showExternalChanges = revision != nil
                    }
                } catch {
                    // An unavailable volume still blocks writes through the disk state.
                }
            }
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
        }
    }

    private func openDiskVersion(inNewWindow: Bool) {
        guard let fileURL else { return }
        do {
            let version = try FlowdocDocument(wrapper: FileWrapper(url: fileURL, options: .immediate))
            if inNewWindow {
                newDocument(FlowdocDocument(copying: version))
            } else {
                flushDraft()
                if let native = nativeDocument(at: fileURL), let fileType = native.fileType {
                    try native.revert(toContentsOf: fileURL, ofType: fileType)
                } else {
                    try version.diskState.attach(to: fileURL)
                    undoManager?.removeAllActions()
                    document = version
                }
                selection = []
                let nextViewport = version.viewport.state ?? .default
                zoom = nextViewport.zoom
                viewport = nextViewport
                externalRevision = nil
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func keepCurrentVersion(over revision: DocumentDiskState.Revision) {
        guard let fileURL else { return }
        do {
            guard try document.diskState.unrecognizedRevision() == revision else { return }
            if let native = nativeDocument(at: fileURL) {
                if revision == .missing {
                    native.fileModificationDate = nil
                } else {
                    native.fileModificationDate = try fileURL.resourceValues(forKeys: [.contentModificationDateKey])
                        .contentModificationDate
                }
            }
            document.diskState.allowRevision(revision)
            externalRevision = nil
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func nativeDocument(at url: URL) -> NSDocument? {
        if let document = canvasActions.view?.window?.windowController?.document as? NSDocument,
           document.fileURL == url {
            return document
        }
        return NSDocumentController.shared.document(for: url)
    }

    private func editFileTitle() {
        guard !changingFileLocation,
              let window = canvasActions.view?.window ?? codeWorkspace.editor?.window,
              window.attachedSheet == nil,
              let native = (window.windowController?.document as? NSDocument) ?? fileURL.flatMap(nativeDocument(at:))
        else { return }
        canvasActions.view?.prepareForPaneChange()

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.flowdoc]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = true
        panel.nameFieldStringValue = documentTitle
        if let url = native.fileURL {
            panel.title = L("file.title.edit")
            panel.directoryURL = url.deletingLastPathComponent()
        }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let destination = panel.url else { return }
            changingFileLocation = true
            Task { @MainActor in
                defer { changingFileLocation = false }
                do {
                    try await saveOrMove(native, to: destination.standardizedFileURL)
                } catch {
                    native.presentError(error)
                }
            }
        }
    }

    @MainActor
    private func saveOrMove(_ native: NSDocument, to destination: URL) async throws {
        if let other = NSDocumentController.shared.document(for: destination), other !== native {
            throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteFileExists.rawValue,
                          userInfo: [NSLocalizedDescriptionKey: L("file.destination.open")])
        }

        let type = native.fileType ?? UTType.flowdoc.identifier
        if let original = native.fileURL?.standardizedFileURL {
            let disk = document.diskState
            if try await Task.detached(operation: { try disk.unrecognizedRevision() }).value != nil {
                throw DocumentDiskError.changedOutsideApp
            }

            let current = document.flow
            let hasChanges = try await Task.detached {
                try !disk.matchesDisk(FlowdocJSON.encode(current))
            }.value
            if native.isDocumentEdited || hasChanges || original == destination {
                try await native.save(to: original, ofType: type, for: .saveOperation)
            }
            if original != destination {
                try await native.move(to: destination)
            }
        } else {
            try await native.save(to: destination, ofType: type, for: .saveAsOperation)
        }
    }

    private var readOnlyDocument: some View {
        VStack(spacing: 16) {
            if let data = document.previewData
                ?? (document.flow.graph.nodes.isEmpty ? nil : try? Exporter.thumbnail(document: document.flow)),
               let image = NSImage(data: data) {
                Label(L("ro.version", document.flow.version), systemImage: "lock")
                    .font(.headline)
                Text(L("请使用更新版本的 Flowrr 编辑此文档。"))
                    .foregroundStyle(.secondary)
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 512, maxHeight: 512)
                    .accessibilityLabel(L("文档预览"))
            } else {
                ContentUnavailableView(
                    L("ro.version", document.flow.version),
                    systemImage: "lock",
                    description: Text(L("请使用更新版本的 Flowrr 编辑此文档。"))
                )
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var workspace: some View {
        Group {
            if workspaceLayout == .split {
                HSplitView {
                    canvasPane
                        .layoutPriority(1)
                    codePane
                        .frame(minWidth: 270, idealWidth: codePaneWidth)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                            if width >= 270, abs(codePaneWidth - width) >= 1 { codePaneWidth = width }
                        }
                }
            } else if workspaceLayout.showsCanvas {
                canvasPane
            } else {
                codePane
            }
        }
        .overlay(alignment: .bottom) {
            if let editFeedback {
                Text(editFeedback)
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 42)
                    .allowsHitTesting(false)
                    .zIndex(2)
                    .transition(
                        reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity
                                .combined(with: .scale(scale: 0.94, anchor: .bottom))
                                .combined(with: .offset(y: 6)),
                            removal: .opacity
                                .combined(with: .scale(scale: 0.97, anchor: .bottom))
                                .combined(with: .offset(y: 4))
                        )
                    )
            }
        }
        .animation(
            reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.24, dampingFraction: 0.86),
            value: editFeedback != nil
        )
        .background {
            DetachedEditor(isPresented: workspaceLayout.detached,
                           title: (document.flow.meta?.title ?? L("未命名")) + " — "
                               + L(workspaceLayout == .detachedCanvas ? "Canvas" : "Mermaid"),
                           frameName: "Flowrr.Editor.\(document.flow.id.uuidString).\(workspaceLayout.rawValue)",
                           undoManager: undoManager,
                           content: {
                               if workspaceLayout == .detachedCanvas {
                                   AnyView(VStack(spacing: 0) {
                                       HStack {
                                           Spacer()
                                           Button { setEditorLayout(.split) } label: {
                                               Label(L("Merge Editors"), systemImage: "rectangle.split.2x1")
                                           }
                                           .buttonStyle(.borderless)
                                       }
                                       .padding(.horizontal, 12)
                                       .frame(height: 32)
                                       Divider()
                                       canvasPane
                                   }.preferredColorScheme(appAppearance.colorScheme))
                               } else {
                                   AnyView(codePane.preferredColorScheme(appAppearance.colorScheme))
                               }
                           }, merge: { setEditorLayout(.split) })
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    private var canvasPane: some View {
        CollapsibleSidebarSplitView(
            isExpanded: showShapeLibrary,
            sidebarWidth: $shapeLibraryWidth,
            minWidth: ShapeLibraryView.minWidth,
            defaultWidth: ShapeLibraryView.defaultWidth,
            maxWidth: ShapeLibraryView.maxWidth
        ) {
            ShapeLibraryView(
                selected: activeTool,
                choose: { tool in
                    canvasActions.view?.chooseTool(tool)
                },
                dragHandler: ToolDragHandler(
                    onDrag: { tool, windowPoint in
                        canvasActions.view?.updateExternalToolDrag(tool, windowPoint: windowPoint)
                    },
                    onDrop: { tool, windowPoint in
                        canvasActions.view?.finishExternalToolDrag(tool, windowPoint: windowPoint)
                    },
                    onCancel: {
                        canvasActions.view?.cancelExternalToolDrag()
                    }
                )
            )
        } content: {
            canvasContent
        }
    }

    private var codePane: some View {
        MermaidEditor(workspace: codeWorkspace, onChange: { codeChanged($0) }, onSelect: { ids in
            guard codeWorkspace.draftBase == nil else { return }
            selection = ids
            canvasActions.view?.revealSelection(ids)
        }, onUndo: { redo in
            if let value = codeWorkspace.historyText(redo: redo) {
                codeChanged(value, recordInput: false)
            } else if redo {
                undoManager?.redo()
            } else {
                undoManager?.undo()
            }
        }, onDiscard: {
            codeWorkspace.discardDraft(document: document.flow)
        }, onCopy: { image in
            copySelection(image: image, fromEditor: true)
        }, onMerge: workspaceLayout.detached ? { setEditorLayout(.split) } : nil)
    }

    private func codeChanged(_ text: String, recordInput: Bool = true) {
        codeWorkspace.change(text, document: { document.flow }, commit: { command in
            undoRelay.commit(command, binding: $document.flow, undoManager: undoManager)
        }, recordInput: recordInput)
    }

    private func setEditorLayout(_ layout: WorkspaceLayout) {
        canvasActions.view?.prepareForPaneChange()
        workspaceLayout = layout
    }

    private func copySelection(image: Bool, fromEditor: Bool) -> Bool {
        let ids: Set<String>
        if fromEditor {
            guard let editor = codeWorkspace.editor, !editor.hasMarkedText() else { return false }
            ids = codeWorkspace.ids(at: editor.selectedRange())
        } else {
            ids = selection
        }
        guard !ids.isEmpty else { return false }
        var fragment = document.flow
        fragment.graph = GraphOperations.selectedGraph(ids, in: fragment.graph)
        do {
            let appearance = NSApp.keyWindow?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            let written = try image
                ? GraphPasteboard.writeImage(fragment, appearance: appearance == .darkAqua ? .dark : .light)
                : GraphPasteboard.writeCode(fragment)
            if written { showFeedback(L(image ? "Image copied" : "Mermaid copied")) }
            return written
        } catch {
            showFeedback(error.localizedDescription)
            return false
        }
    }

    private func showFeedback(_ text: String) {
        editFeedback = text
        feedbackTask?.cancel()
        if let window = NSApp.keyWindow {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        feedbackTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { editFeedback = nil }
        }
    }

    private var canvasContent: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                CanvasHost(
                    flow: $document.flow,
                    selection: $selection,
                    activeTool: $activeTool,
                    actions: canvasActions,
                    initialViewport: document.viewport.state,
                    options: CanvasOptions(
                        showGrid: showGrid, showCoordinates: showCoordinates, snapToGrid: snapToGrid, smartGuides: smartGuides,
                        defaultEdgeKind: defaultEdgeKind, defaultArrowStyle: defaultArrowStyle,
                        pageSetup: pageSetup
                    ),
                    apply: applyCommand,
                    windowActivated: restoreOverlayFocus,
                    escapeOverlay: dismissOverlay,
                    viewportChanged: updateViewport,
                    toggleGrid: { showGrid.toggle() },
                    interactionHintChanged: { interactionHint = $0 },
                    editingNodeChanged: { editingNodeState = $0 },
                    feedback: showFeedback,
                    copySelection: { image in _ = copySelection(image: image, fromEditor: false) }
                )
                .id(ObjectIdentifier(document.diskState))
                .frame(minWidth: 320, minHeight: 320)

                if showFloatingBar {
                    let bar = FloatingActionBar(
                        flow: document.flow,
                        selection: selection,
                        editingNode: editingNodeState,
                        liveText: { id in canvasActions.view?.liveEditingText(for: id) },
                        apply: applyCommand,
                        onCanvasIntent: { intent in
                            canvasActions.view?.perform(.canvas(intent))
                        }
                    )
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        if size.width > 0, size.height > 0 { floatingBarSize = size }
                    }

                    if let center = anchoredTextBarCenter {
                        bar
                            .position(center)
                            .zIndex(1)
                            .transition(
                                reduceMotion
                                ? .opacity
                                : .asymmetric(
                                    insertion: .opacity
                                        .combined(with: .scale(scale: 0.94))
                                        .combined(with: .offset(y: 5)),
                                    removal: .opacity
                                        .combined(with: .scale(scale: 0.96))
                                )
                            )
                    } else {
                        bar
                            .padding(.top, showCoordinates ? 28 : 12)
                            .zIndex(1)
                            .transition(
                                reduceMotion
                                ? .opacity
                                : .asymmetric(
                                    insertion: .opacity
                                        .combined(with: .scale(scale: 0.94, anchor: .top))
                                        .combined(with: .offset(y: -5)),
                                    removal: .opacity
                                        .combined(with: .scale(scale: 0.97, anchor: .top))
                                )
                            )
                    }
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                if size.width > 0, size.height > 0 { canvasSize = size }
            }
            .animation(
                reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.22, dampingFraction: 0.86),
                value: showFloatingBar
            )
            .animation(
                reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.22, dampingFraction: 0.88),
                value: editingNodeState != nil
            )
            Divider()
            canvasStatus
        }
    }

    private var canvasStatus: some View {
        HStack(spacing: 10) {
            Text(canvasStatusText)
                .lineLimit(1)
                .monospacedDigit()
                .layoutPriority(1)
            Spacer(minLength: 4)
            if showGrid {
                Button(L("网格"), systemImage: "square.grid.3x3") { showGrid = false }
                    .help(L("隐藏网格"))
            }
            if showCoordinates {
                Button(L("坐标"), systemImage: "ruler") { showCoordinates = false }
                    .help(L("隐藏坐标"))
            }
            if snapToGrid {
                Button(L("吸附"), systemImage: "magnet") { snapToGrid = false }
                    .help(L("吸附到网格"))
            }
            Button(L("status.palette")) { togglePalette() }
                .help(L("命令面板"))
            Divider()
                .frame(height: 12)
                .accessibilityHidden(true)
            pageSizeMenu
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .fixedSize()
                .popover(isPresented: $showCustomPagePopover, arrowEdge: .top) {
                    customPageSizePopover
                }
            Divider()
                .frame(height: 12)
                .accessibilityHidden(true)
            zoomMenu
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .fixedSize()
        }
        .buttonStyle(StatusStripButtonStyle())
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var pageSizeLabel: String {
        let current = pageSetup
        guard let size = current.pageSize else { return L("无限画板") }
        let layout = CanvasPageLayout.layout(
            pageSize: size,
            contentBounds: CanvasPageLayout.contentBounds(for: document.flow.graph)
        )
        let base: String
        switch current.preset {
        case .infinite:
            base = L("无限画板")
        case .custom:
            base = "\(Int(size.w))×\(Int(size.h))"
        default:
            let orient = current.orientation == .landscape ? " \(L("横向"))" : ""
            base = "\(current.preset.displayName())\(orient)"
        }
        return layout.pageCount > 1 ? "\(base) ×\(layout.pageCount)" : base
    }

    private var pageSizeMenu: some View {
        let current = pageSetup
        return Menu {
            Button {
                updatePageSetup(CanvasPageSetup(
                    preset: .infinite, orientation: current.orientation,
                    customWidth: current.customWidth, customHeight: current.customHeight
                ))
            } label: {
                if current.preset == .infinite {
                    Label(L("无限画板"), systemImage: "checkmark")
                } else {
                    Text(L("无限画板"))
                }
            }
            Divider()
            ForEach(CanvasPagePreset.paperPresets, id: \.self) { preset in
                let label = preset.dimensionSummary.map { "\(preset.displayName()) (\($0))" } ?? preset.displayName()
                Button {
                    updatePageSetup(CanvasPageSetup(
                        preset: preset, orientation: current.orientation,
                        customWidth: current.customWidth, customHeight: current.customHeight
                    ))
                } label: {
                    if current.preset == preset {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
            if current.preset.isPaper {
                Divider()
                Button {
                    updatePageSetup(CanvasPageSetup(
                        preset: current.preset, orientation: .portrait,
                        customWidth: current.customWidth, customHeight: current.customHeight
                    ))
                } label: {
                    if current.orientation == .portrait {
                        Label(L("纵向"), systemImage: "checkmark")
                    } else {
                        Text(L("纵向"))
                    }
                }
                Button {
                    updatePageSetup(CanvasPageSetup(
                        preset: current.preset, orientation: .landscape,
                        customWidth: current.customWidth, customHeight: current.customHeight
                    ))
                } label: {
                    if current.orientation == .landscape {
                        Label(L("横向"), systemImage: "checkmark")
                    } else {
                        Text(L("横向"))
                    }
                }
            }
            Divider()
            Button {
                openCustomPageEditor()
            } label: {
                if current.preset == .custom {
                    Label(L("自定义尺寸…"), systemImage: "checkmark")
                } else {
                    Text(L("自定义尺寸…"))
                }
            }
        } label: {
            Label(pageSizeLabel, systemImage: current.isPaged ? "doc" : "rectangle.dashed")
                .labelStyle(.titleAndIcon)
                .monospacedDigit()
        }
        .accessibilityLabel(L("画板尺寸"))
        .help(L("画板尺寸"))
    }

    private var customPageSizePopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("自定义画板尺寸"))
                .font(.headline)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("宽度 (pt)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("960", text: $customWidthDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 84)
                        .onSubmit { applyCustomPageSize() }
                }
                Button {
                    let temp = customWidthDraft
                    customWidthDraft = customHeightDraft
                    customHeightDraft = temp
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .buttonStyle(.borderless)
                .padding(.top, 16)
                .help(L("交换宽高"))
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("高度 (pt)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("640", text: $customHeightDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 84)
                        .onSubmit { applyCustomPageSize() }
                }
            }
            Text(L("超出单页时会自动拼接新画板。"))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("取消")) { showCustomPagePopover = false }
                    .keyboardShortcut(.cancelAction)
                Button(L("应用")) { applyCustomPageSize() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 244)
    }

    private func applyCustomPageSize() {
        let current = pageSetup
        let w = Double(customWidthDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? current.customWidth
        let h = Double(customHeightDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? current.customHeight
        updatePageSetup(CanvasPageSetup(
            preset: .custom,
            orientation: current.orientation,
            customWidth: w,
            customHeight: h
        ))
        showCustomPagePopover = false
    }

    private var zoomMenu: some View {
        Menu {
            Button {
                canvasActions.view?.perform(.canvas(.fit))
            } label: {
                Label(L("适应画布"), systemImage: "arrow.up.left.and.arrow.down.right")
            }
            Button {
                canvasActions.view?.perform(.canvas(.returnToOrigin))
            } label: {
                Label(L("回到坐标原点"), systemImage: "scope")
            }
            Button {
                canvasActions.view?.perform(.canvas(.zoomActual))
            } label: {
                Label(L("实际大小"), systemImage: "1.magnifyingglass")
            }
            Divider()
            Button {
                canvasActions.view?.perform(.canvas(.zoomBy(1.25)))
            } label: {
                Label(L("放大"), systemImage: "plus.magnifyingglass")
            }
            Button {
                canvasActions.view?.perform(.canvas(.zoomBy(0.8)))
            } label: {
                Label(L("缩小"), systemImage: "minus.magnifyingglass")
            }
        } label: {
            Text(String(format: "%.0f%%", zoom * 100))
                .monospacedDigit()
        }
        .accessibilityLabel(L("画布缩放"))
        .help(L("画布缩放"))
    }

    private var canvasStatusText: String {
        switch interactionHint {
        case .placing: L("status.placing")
        case .choosingSource: L("status.source")
        case .choosingTarget: L("status.target")
        case .panning: L("status.panning")
        case .idle:
            if !selection.isEmpty {
                L("status.selection", selection.count)
            } else {
                L("status.counts", document.flow.graph.nodes.count, document.flow.graph.edges.count)
            }
        }
    }

    private var documentTitle: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? document.flow.meta?.title ?? L("未命名")
    }

    private var editor: some View {
        workspace
            .overlay {
                if showPalette {
                    palette
                        .zIndex(3)
                        .transition(
                            reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .opacity
                                    .combined(with: .scale(scale: 0.96, anchor: .top))
                                    .combined(with: .offset(y: -6)),
                                removal: .opacity
                                    .combined(with: .scale(scale: 0.98, anchor: .top))
                            )
                        )
                }
            }
            .animation(
                reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.23, dampingFraction: 0.88),
                value: showPalette
            )
            .background {
                DocumentToolbar(
                    state: .init(language: appLanguage.resolved, documentTitle: documentTitle,
                                 theme: document.flow.themeId,
                                 showGrid: showGrid, showCoordinates: showCoordinates, snapToGrid: snapToGrid, smartGuides: smartGuides,
                                 pageSetup: pageSetup,
                                 shapeLibraryVisible: showShapeLibrary,
                                 hasImportReport: document.importReport != nil,
                                 hasDiskChange: externalRevision != nil)
                ) { action in
                    switch action {
                    case .toggleShapeLibrary:
                        showShapeLibrary.toggle()
                        if !showPalette {
                            DispatchQueue.main.async { canvasActions.view?.focusCanvas() }
                        }
                    case .editFileTitle: editFileTitle()
                    case .document(let command): runDocumentAction(command)
                    case .showImportReport: showImportReport = true
                    case .showDiskChange: showExternalChanges = true
                    }
                }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            }
            .sheet(isPresented: $showCheatsheet, onDismiss: {
                cheatsheetQuery = ""
                if !showPalette { canvasActions.view?.focusCanvas() }
            }) {
                cheatsheet
            }
            .navigationTitle(documentTitle)
            .sheet(isPresented: $showImportReport) {
                if let report = document.importReport { importReportView(report) }
            }
            .focusedSceneValue(\.flowrrAction, runDocumentAction)
            .focusedSceneValue(\.flowrrTheme, document.flow.themeId)
            .focusedSceneValue(\.flowrrSelection, !selection.isEmpty)
            .focusedSceneValue(\.flowrrWorkspaceLayout, workspaceLayout)
    }

    private var showFloatingBar: Bool {
        !selection.isEmpty && activeTool == nil && !showPalette
    }

    private var anchoredTextBarCenter: CGPoint? {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return nil }
        let selectedNodes = document.flow.graph.nodes.filter { selection.contains($0.id) }
        guard let first = selectedNodes.first else { return nil }
        guard editingNodeState != nil || selectedNodes.allSatisfy({ $0.effectiveShape.isTextShape }) else { return nil }
        let docRect = selectedNodes.dropFirst().reduce(first.rect.cgRect) { $0.union($1.rect.cgRect) }
        let transform = CanvasTransform(zoom: CGFloat(viewport.zoom), pan: CGPoint(x: viewport.pan.x, y: viewport.pan.y))
        let origin = transform.viewPoint(docRect.origin)
        let viewRect = CGRect(
            x: origin.x,
            y: origin.y,
            width: docRect.width * transform.zoom,
            height: docRect.height * transform.zoom
        )
        let rulerInset: CGFloat = showCoordinates ? 28 : 12
        return CanvasInteraction.floatingBarCenter(
            for: viewRect,
            barSize: floatingBarSize,
            in: canvasSize,
            topInset: rulerInset,
            leadingInset: rulerInset
        )
    }

    private func updateViewport(_ viewport: ViewState) {
        document.viewport.update(viewport)
        if self.viewport != viewport { self.viewport = viewport }
        if zoom != viewport.zoom { zoom = viewport.zoom }
    }

    private func importReportView(_ report: ImportReport) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("导入报告"))
                    .font(.headline)
                Text(report.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            List {
                ForEach(report.notices.indices, id: \.self) { index in
                    Label(report.notices[index], systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
                ForEach(report.issues.indices, id: \.self) { index in
                    let issue = report.issues[index]
                    HStack(spacing: 10) {
                        Label(issue.message, systemImage: "exclamationmark.triangle")
                        Spacer()
                        if let id = issue.nodeID, document.flow.graph.node(id) != nil {
                            Button(L("定位")) {
                                showImportReport = false
                                canvasActions.view?.select(nodeID: id)
                            }
                            .controlSize(.small)
                            .accessibilityLabel(L("ax.reveal", id))
                        }
                    }
                }
            }
            .listStyle(.inset)

            Divider()

            HStack {
                Spacer()
                Button(L("关闭")) { showImportReport = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 520, height: 360)
    }

    private func runDocumentAction(_ action: DocumentAction) {
        switch action {
        case .togglePalette: togglePalette()
        case .fit: canvasActions.view?.perform(.canvas(.fit))
        case .returnToOrigin: canvasActions.view?.perform(.canvas(.returnToOrigin))
        case .zoomActual: canvasActions.view?.perform(.canvas(.zoomActual))
        case .zoomIn: canvasActions.view?.perform(.canvas(.zoomBy(1.25)))
        case .zoomOut: canvasActions.view?.perform(.canvas(.zoomBy(0.8)))
        case .present: PresentationController.shared.present(document: document.flow)
        case .layout: canvasActions.view?.perform(.canvas(.layout))
        case .cheatsheet: toggleCheatsheet()
        case .export(let kind): export(kind)
        case .duplicate:
            if !(NSApp.keyWindow?.firstResponder is NSTextView) {
                canvasActions.view?.perform(.canvas(.duplicate))
            }
        case .copyAsImage, .copyAsCode:
            let fromEditor = NSApp.keyWindow?.firstResponder is MermaidTextView
            if fromEditor || !(NSApp.keyWindow?.firstResponder is NSTextView) {
                _ = copySelection(image: action.isImageCopy, fromEditor: fromEditor)
            }
        case .editorLayout(let layout): setEditorLayout(layout)
        case .toggleGrid: showGrid.toggle()
        case .toggleCoordinates: showCoordinates.toggle()
        case .toggleSnapToGrid: snapToGrid.toggle()
        case .toggleSmartGuides: smartGuides.toggle()
        case .setTheme(let theme): setTheme(theme)
        case .setPageSetup(let setup): updatePageSetup(setup)
        case .customizePageSize: openCustomPageEditor()
        case .align(let axis): canvasActions.view?.perform(.canvas(.align(axis)))
        case .distribute(let axis): canvasActions.view?.perform(.canvas(.distribute(axis)))
        case .group(let kind): canvasActions.view?.perform(.canvas(.group(kind)))
        case .ungroup: canvasActions.view?.perform(.canvas(.ungroup))
        }
    }

    // MARK: 命令面板

    private var commandContext: CommandContext {
        CommandContext(
            selectionCount: selection.count,
            selectedNodeCount: document.flow.graph.nodes.lazy.filter { selection.contains($0.id) }.count,
            selectedGroupCount: document.flow.graph.groups.lazy.filter { selection.contains($0.id) }.count,
            nodeCount: document.flow.graph.nodes.count,
            edgeCount: document.flow.graph.edges.count
        )
    }

    private var filtered: [CommandSpec] {
        CommandRegistry.all.filter {
            $0.matches(query, localizedTitle: L($0.title), localizedCategory: L($0.category.rawValue))
        }
    }

    private var filteredCheatsheetSections: [CheatsheetSection] {
        CommandRegistry.cheatsheetSections(
            matching: cheatsheetQuery,
            localizedTitle: { L($0.title) },
            localizedCategory: { L($0.rawValue) }
        )
    }

    @ViewBuilder
    private func transientSurface<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let radius: CGFloat = 14
        let borderOpacity = colorSchemeContrast == .increased ? 0.28 : 0.10
        if reduceTransparency {
            content()
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(max(borderOpacity, 0.18)), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.16), radius: 18, y: 6)
        } else if #available(macOS 26.0, *) {
            content()
                .glassEffect(.regular, in: .rect(cornerRadius: radius))
                .shadow(color: .black.opacity(0.16), radius: 20, y: 8)
        } else {
            content()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.20), radius: 22, y: 8)
        }
    }

    @ViewBuilder
    private func shortcutBadge(_ shortcut: String, highlighted: Bool = false, prominent: Bool = false) -> some View {
        if !shortcut.isEmpty {
            Text(shortcut)
                .font(.system(size: prominent ? 13.5 : 12, weight: .medium, design: .monospaced))
                .foregroundStyle(
                    highlighted
                    ? Color(nsColor: .alternateSelectedControlTextColor)
                    : (prominent ? Color.primary.opacity(0.92) : Color.primary.opacity(0.78))
                )
                .padding(.horizontal, prominent ? 8 : 6)
                .padding(.vertical, prominent ? 3.5 : 2.5)
                .background(
                    highlighted
                    ? Color.white.opacity(0.22)
                    : Color.primary.opacity(colorSchemeContrast == .increased ? 0.18 : (prominent ? 0.10 : 0.07)),
                    in: RoundedRectangle(cornerRadius: prominent ? 6 : 5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: prominent ? 6 : 5, style: .continuous)
                        .strokeBorder(
                            highlighted ? Color.clear : Color.primary.opacity(prominent ? 0.16 : 0.08),
                            lineWidth: 0.75
                        )
                )
        }
    }

    private var palette: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { closePalette() }
                    .accessibilityHidden(true)

                transientSurface {
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextField(L("搜索命令…"), text: $query)
                                .textFieldStyle(.plain)
                                .font(.body)
                                .focused($paletteFocused)
                                .onSubmit { runHighlighted() }
                                .onKeyPress(.downArrow) { moveHighlight(1); return .handled }
                                .onKeyPress(.upArrow) { moveHighlight(-1); return .handled }
                                .onKeyPress(.escape) { closePalette(); return .handled }
                                .onChange(of: query) { _, _ in
                                    highlighted = filtered.firstIndex { $0.isEnabled(commandContext) } ?? 0
                                }
                            if !query.isEmpty {
                                Button {
                                    query = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("取消"))
                            } else {
                                shortcutBadge("Esc")
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)

                        Divider()

                        ScrollViewReader { proxy in
                            ScrollView {
                                if filtered.isEmpty {
                                    Text(L("没有符合的命令"))
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 28)
                                } else {
                                    LazyVStack(spacing: 2) {
                                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, spec in
                                            let enabled = spec.isEnabled(commandContext)
                                            let isHighlighted = enabled && index == highlighted
                                            let emphasizedHighlight = isHighlighted && controlActiveState != .inactive
                                            Button {
                                                run(spec)
                                            } label: {
                                                HStack(spacing: 10) {
                                                    Image(systemName: commandSymbol(for: spec))
                                                        .frame(width: 18)
                                                        .accessibilityHidden(true)
                                                    Text(L(spec.title))
                                                        .font(.body)
                                                    Spacer(minLength: 12)
                                                    Text(L(spec.category.rawValue))
                                                        .font(.caption)
                                                        .foregroundStyle(
                                                            emphasizedHighlight
                                                            ? Color(nsColor: .alternateSelectedControlTextColor).opacity(0.82)
                                                            : (isHighlighted ? Color.secondary : Color.secondary.opacity(0.8))
                                                        )
                                                    shortcutBadge(spec.subtitle, highlighted: emphasizedHighlight)
                                                }
                                                .foregroundStyle(emphasizedHighlight ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                        .fill(
                                                            isHighlighted
                                                            ? Color(nsColor: controlActiveState == .inactive
                                                                    ? .unemphasizedSelectedContentBackgroundColor
                                                                    : .selectedContentBackgroundColor)
                                                            : Color.clear
                                                        )
                                                )
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(!enabled)
                                            .opacity(enabled ? 1 : 0.45)
                                            .onHover { hovering in
                                                if hovering, enabled { highlighted = index }
                                            }
                                            .id(index)
                                        }
                                    }
                                    .padding(6)
                                }
                            }
                            .onChange(of: highlighted) { _, index in
                                proxy.scrollTo(index)
                            }
                        }
                        .frame(maxHeight: min(324, max(180, geometry.size.height - 160)))

                        Divider()
                        Text(L("palette.keyboardHelp"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                    .frame(width: min(520, max(0, geometry.size.width - 32)))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .padding(.top, min(56, geometry.size.height / 10))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L("命令面板"))
            }
        }
    }

    // MARK: 速查卡

    private var cheatsheet: some View {
        let sections = filteredCheatsheetSections
        return VStack(alignment: .leading, spacing: 0) {
            Label(L("快捷键速查"), systemImage: "keyboard")
                .font(.headline)
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 12)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField(L("搜索快捷键…"), text: $cheatsheetQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .focused($cheatsheetSearchFocused)
                    .onKeyPress(.escape) {
                        if !cheatsheetQuery.isEmpty {
                            cheatsheetQuery = ""
                        } else {
                            showCheatsheet = false
                        }
                        return .handled
                    }
                if !cheatsheetQuery.isEmpty {
                    Button {
                        cheatsheetQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("取消"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                Color.primary.opacity(colorSchemeContrast == .increased ? 0.10 : 0.05),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorSchemeContrast == .increased ? 0.24 : 0.08),
                        lineWidth: 1
                    )
            )
            .padding(.horizontal, 18)
            .padding(.bottom, 14)

            Divider()

            ScrollView {
                if sections.isEmpty {
                    Text(L("没有符合的快捷键"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(L(section.category.rawValue))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(section.commands) { spec in
                                    HStack(spacing: 12) {
                                        Text(L(spec.title))
                                            .font(.body)
                                        Spacer(minLength: 12)
                                        shortcutBadge(spec.subtitle, prominent: true)
                                    }
                                }
                            }
                        }
                    }
                    .padding(18)
                }
            }

            Divider()

            Button(L("关闭")) { showCheatsheet = false }
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(14)
        }
        .frame(width: 440, height: 480)
        .onAppear {
            cheatsheetQuery = ""
            DispatchQueue.main.async {
                cheatsheetSearchFocused = true
            }
        }
    }

    private func commandSymbol(for spec: CommandSpec) -> String {
        switch spec.effect(commandContext) {
        case .canvas(.place(let type)): CanvasToolsView.symbol(for: .node(type))
        case .canvas(.connect): "arrow.up.right"
        case .canvas(.placeShape): "square.on.circle"
        case .canvas(.fit): "arrow.up.left.and.arrow.down.right"
        case .canvas(.returnToOrigin): "scope"
        case .canvas(.zoomActual): "1.magnifyingglass"
        case .canvas(.zoomBy(let factor)): factor > 1 ? "plus.magnifyingglass" : "minus.magnifyingglass"
        case .canvas(.editSelection): "pencil"
        case .canvas(.deleteSelection): "trash"
        case .canvas(.advance): "arrow.turn.down.right"
        case .canvas(.layout): "point.3.connected.trianglepath.dotted"
        case .canvas(.align): "align.horizontal.center"
        case .canvas(.distribute): "distribute.horizontal.center"
        case .canvas(.group(let kind)): kind == .frame ? "rectangle.on.rectangle" : "square.stack"
        case .canvas(.ungroup): "square.on.square"
        case .canvas(.duplicate): "plus.square.on.square"
        case .canvas(.clearSelection), .clearSelection: "xmark"
        case .selectAll: "selection.pin.in.out"
        case .cycleTheme: "paintpalette"
        case .toggleGrid: "square.grid.3x3"
        case .toggleCoordinates: "ruler"
        case .present: "play.rectangle"
        case .showCheatsheet: "keyboard"
        case nil: "command"
        }
    }

    private func togglePalette() {
        if showPalette {
            closePalette()
            return
        }
        showCheatsheet = false
        showPalette = true
        query = ""
        highlighted = filtered.firstIndex { $0.isEnabled(commandContext) } ?? 0
        restoreOverlayFocus()
    }

    private func restoreOverlayFocus() {
        if showPalette { paletteFocused = false }
        DispatchQueue.main.async {
            if showPalette { paletteFocused = true }
        }
    }

    private func closePalette() {
        showPalette = false
        paletteFocused = false
        canvasActions.view?.focusCanvas()
    }

    private func dismissOverlay() -> Bool {
        if showPalette {
            closePalette()
            return true
        }
        return false
    }

    private func moveHighlight(_ delta: Int) {
        let results = filtered
        let enabled = results.indices.filter { results[$0].isEnabled(commandContext) }
        guard !enabled.isEmpty else { return }
        let index = enabled.firstIndex(of: highlighted) ?? 0
        highlighted = enabled[(index + delta + enabled.count) % enabled.count]
    }

    private func runHighlighted() {
        let results = filtered
        if results.indices.contains(highlighted), results[highlighted].isEnabled(commandContext) {
            run(results[highlighted])
        } else if let result = results.first(where: { $0.isEnabled(commandContext) }) {
            run(result)
        }
    }

    private func run(_ spec: CommandSpec) {
        let context = commandContext
        guard spec.isEnabled(context), let effect = spec.effect(context) else { return }
        closePalette()

        switch effect {
        case .canvas(let intent):
            canvasActions.view?.perform(.canvas(intent))
        case .selectAll:
            selection = Set(document.flow.graph.nodes.map(\.id))
        case .clearSelection:
            selection = []
        case .cycleTheme:
            cycleTheme()
        case .toggleGrid:
            showGrid.toggle()
        case .toggleCoordinates:
            showCoordinates.toggle()
        case .present:
            PresentationController.shared.present(document: document.flow)
        case .showCheatsheet:
            toggleCheatsheet()
        }
    }

    private func toggleCheatsheet() {
        if showPalette { closePalette() }
        showCheatsheet.toggle()
    }

    private func export(_ kind: ExportKind) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [kind.contentType]
        panel.canCreateDirectories = true
        let name = document.flow.meta?.title ?? L("未命名")
        panel.nameFieldStringValue = "\(name).\(kind.ext)"

        let scope = NSPopUpButton()
        scope.addItem(withTitle: L("全部内容"))
        if !selection.isEmpty {
            scope.addItem(withTitle: L("选中内容"))
            scope.lastItem?.tag = 1
        }
        if kind == .pdf, PresentationPage.pages(in: document.flow).first?.frameID != nil {
            scope.addItem(withTitle: L("按页面分页"))
            scope.lastItem?.tag = 2
        }
        let scale = NSPopUpButton()
        scale.addItems(withTitles: ["2×", "3×"])
        let transparent = NSButton(checkboxWithTitle: L("透明背景"), target: nil, action: nil)
        transparent.state = ExportPreferences.transparentBackground() ? .on : .off
        let cornerLabel = NSTextField(labelWithString: L("背景边角"))
        let corner = NSPopUpButton()
        corner.addItems(withTitles: [L("直角"), L("圆角")])
        corner.selectItem(at: ExportPreferences.backgroundCorner() == .rounded ? 1 : 0)
        let accessoryController = ExportPanelAccessoryController(
            transparentButton: transparent,
            cornerLabel: cornerLabel,
            cornerPopup: corner
        )
        var gridRows: [[NSView]] = []
        if scope.numberOfItems > 1 {
            gridRows.append([NSTextField(labelWithString: L("范围")), scope])
        }
        if kind == .png {
            gridRows.append([NSTextField(labelWithString: L("倍率")), scale])
        }
        if kind != .markdown {
            gridRows.append(gridRows.isEmpty ? [transparent] : [NSGridCell.emptyContentView, transparent])
            gridRows.append([cornerLabel, corner])
        }
        if !gridRows.isEmpty {
            let grid = NSGridView(views: gridRows)
            grid.rowSpacing = 8
            grid.columnSpacing = 8
            grid.yPlacement = .center
            if grid.numberOfColumns > 1 {
                grid.column(at: 0).xPlacement = .trailing
                grid.column(at: 1).xPlacement = .leading
            }
            let wrapper = NSStackView(views: [grid])
            wrapper.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
            wrapper.setFrameSize(wrapper.fittingSize)
            panel.accessoryView = wrapper
        }

        let response = withExtendedLifetime(accessoryController) { panel.runModal() }
        guard response == .OK, let url = panel.url else { return }
        do {
            var exported = document.flow
            if scope.selectedItem?.tag == 1 {
                exported.graph = GraphOperations.selectedGraph(selection, in: exported.graph)
            }
            let appearance = canvasActions.view.map(Appearance.current(in:)) ?? .light
            let fillBackground = transparent.state != .on
            let selectedCorner: ExportBackgroundCorner = corner.indexOfSelectedItem == 1 ? .rounded : .square
            let options = ExportOptions(
                scale: scale.indexOfSelectedItem == 1 ? 3 : 2,
                appearance: appearance,
                fillBackground: fillBackground,
                backgroundCornerRadius: fillBackground ? selectedCorner.cornerRadius : 0
            )
            let data: Data
            switch kind {
            case .pdf:
                data = try Exporter.pdf(document: exported, options: options, paginateFrames: scope.selectedItem?.tag == 2)
            case .png:
                data = try Exporter.png(document: exported, options: options)
            case .svg:
                data = Data(SVGExporter.svg(document: exported, options: options).utf8)
            case .markdown:
                data = Data(MermaidExporter.markdown(document: exported).utf8)
            }
            try data.write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func applyCommand(_ command: EditCommand) {
        if command is MoveNodes || command is SetDocumentTheme || command is SetDocumentTitle {
            undoRelay.commit(command, binding: $document.flow, undoManager: undoManager)
            return
        }
        let before = document.flow
        var after = before
        command.apply(to: &after)
        if (workspaceLayout != .canvas || MermaidCode.hasSavedSource(in: before)),
           after.graph != before.graph || after.layout?.direction != before.layout?.direction {
            do {
                if let projection = try MermaidCode.projecting(before, to: after, previous: codeWorkspace.parsedSource(for: before)) {
                    projection.code.install(in: &after)
                    codeWorkspace.prepare(projection.parsed, text: projection.code.text)
                    undoRelay.commit(MermaidEdit(name: command.name, before: before, after: after),
                                     binding: $document.flow, undoManager: undoManager)
                    return
                }
            } catch {
                // Keep the native edit. An explicit status preserves the source for recovery.
                codeWorkspace.protectSource(MermaidCode(document: before).text, document: before)
                codeWorkspace.projectionError = error.localizedDescription
                MermaidCode.generated(for: after).install(in: &after)
                undoRelay.commit(MermaidEdit(name: command.name, before: before, after: after),
                                 binding: $document.flow, undoManager: undoManager)
                showFeedback(error.localizedDescription)
                return
            }
        }
        undoRelay.commit(command, binding: $document.flow, undoManager: undoManager)
    }

    private func setTheme(_ theme: ThemeID) {
        guard theme != document.flow.themeId else { return }
        applyCommand(SetDocumentTheme(from: document.flow.themeId, to: theme, name: L("切换主题")))
    }

    private func cycleTheme() {
        let all = ThemeID.allCases
        guard let index = all.firstIndex(of: document.flow.themeId) else { return }
        setTheme(all[(index + 1) % all.count])
    }
}

private struct StatusStripButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed || hovered ? .primary : .secondary)
            .onHover { hovered = $0 }
    }
}

private final class ExportPanelAccessoryController: NSObject {
    private let transparentButton: NSButton
    private let cornerLabel: NSTextField
    private let cornerPopup: NSPopUpButton

    init(transparentButton: NSButton, cornerLabel: NSTextField, cornerPopup: NSPopUpButton) {
        self.transparentButton = transparentButton
        self.cornerLabel = cornerLabel
        self.cornerPopup = cornerPopup
        super.init()
        transparentButton.target = self
        transparentButton.action = #selector(transparentChanged)
        updateCornerAvailability()
    }

    @objc private func transparentChanged() {
        updateCornerAvailability()
    }

    private func updateCornerAvailability() {
        let enabled = transparentButton.state != .on
        cornerPopup.isEnabled = enabled
        cornerLabel.textColor = enabled ? .labelColor : .disabledControlTextColor
    }
}
