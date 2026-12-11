import SwiftUI
import FlowrrKit

final class CanvasActions {
    weak var view: CanvasNSView?
}

/// 撤销桥：把 `CommandStack` 的命令接进 NSUndoManager（⌘Z 由系统菜单驱动）。
final class UndoRelay: NSObject {
    private var binding: Binding<FlowDocument>?
    private weak var undoManager: UndoManager?

    func commit(_ command: EditCommand, binding: Binding<FlowDocument>, undoManager: UndoManager?) {
        self.binding = binding
        self.undoManager = undoManager
        if let undoManager, undoManager.levelsOfUndo == 0 { undoManager.levelsOfUndo = 200 }

        var document = binding.wrappedValue
        command.apply(to: &document)
        binding.wrappedValue = document
        registerUndo(command)
    }

    private func registerUndo(_ command: EditCommand) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { relay in
            relay.perform(command, undo: true)
        }
        undoManager.setActionName(L(command.name))
    }

    private func perform(_ command: EditCommand, undo: Bool) {
        guard let binding else { return }
        var document = binding.wrappedValue
        if undo {
            command.revert(in: &document)
        } else {
            command.apply(to: &document)
        }
        binding.wrappedValue = document

        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { relay in
            relay.perform(command, undo: !undo)
        }
        undoManager.setActionName(L(command.name))
    }
}

struct CanvasHost: NSViewRepresentable {
    @Binding var flow: FlowDocument
    @Binding var selection: Set<String>
    @Binding var activeTool: CanvasTool?
    let actions: CanvasActions
    let initialViewport: ViewState?
    let options: CanvasOptions
    let apply: (EditCommand) -> Void
    let windowActivated: () -> Void
    let escapeOverlay: () -> Bool
    let viewportChanged: (ViewState) -> Void
    let toggleGrid: () -> Void
    let interactionHintChanged: (CanvasNSView.InteractionHint) -> Void
    let editingNodeChanged: (CanvasNSView.EditingNodeState?) -> Void
    let feedback: (String) -> Void
    let copySelection: (Bool) -> Void

    func makeNSView(context: Context) -> CanvasNSView {
        let view = CanvasNSView()
        actions.view = view
        view.fitOnFirstLayout = initialViewport == nil
        view.options = options
        view.flow = flow
        view.viewState = initialViewport ?? .default
        view.selection = selection

        configureCallbacks(for: view)
        return view
    }

    func updateNSView(_ nsView: CanvasNSView, context: Context) {
        actions.view = nsView
        if nsView.options != options { nsView.options = options }
        if nsView.flow != flow { nsView.flow = flow }
        if nsView.selection != selection {
            nsView.selection = selection
        }
        configureCallbacks(for: nsView)
    }

    private func configureCallbacks(for view: CanvasNSView) {
        view.onSelectionChange = { selection = $0 }
        view.onToolChange = { activeTool = $0 }
        view.onViewStateChange = viewportChanged
        view.onCommand = apply
        view.onWindowActivation = windowActivated
        view.onEscapeOverlay = escapeOverlay
        view.onToggleGrid = toggleGrid
        view.onInteractionHintChange = interactionHintChanged
        view.onEditingNodeChange = editingNodeChanged
        view.onFeedback = feedback
        view.onCopySelection = copySelection
    }
}
