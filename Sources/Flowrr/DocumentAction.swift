import FlowrrKit
import SwiftUI

enum DocumentAction {
    case togglePalette, fit, returnToOrigin, zoomActual, zoomIn, zoomOut, present, layout
    case cheatsheet, duplicate, copyAsImage, copyAsCode
    case editorLayout(WorkspaceLayout)
    case toggleGrid, toggleCoordinates, toggleSnapToGrid, toggleSmartGuides
    case setTheme(ThemeID)
    case setPageSetup(CanvasPageSetup)
    case customizePageSize
    case align(AlignAxis)
    case distribute(DistributionAxis)
    case group(GroupKind)
    case ungroup
    case export(ExportKind)

    var isImageCopy: Bool {
        if case .copyAsImage = self { return true }
        return false
    }
}

private struct DocumentActionKey: FocusedValueKey {
    typealias Value = (DocumentAction) -> Void
}

private struct DocumentThemeKey: FocusedValueKey {
    typealias Value = ThemeID
}

extension FocusedValues {
    var flowrrAction: ((DocumentAction) -> Void)? {
        get { self[DocumentActionKey.self] }
        set { self[DocumentActionKey.self] = newValue }
    }

    var flowrrTheme: ThemeID? {
        get { self[DocumentThemeKey.self] }
        set { self[DocumentThemeKey.self] = newValue }
    }
}

private struct DocumentSelectionKey: FocusedValueKey {
    typealias Value = Bool
}

private struct WorkspaceLayoutKey: FocusedValueKey {
    typealias Value = WorkspaceLayout
}

extension FocusedValues {
    var flowrrSelection: Bool? {
        get { self[DocumentSelectionKey.self] }
        set { self[DocumentSelectionKey.self] = newValue }
    }

    var flowrrWorkspaceLayout: WorkspaceLayout? {
        get { self[WorkspaceLayoutKey.self] }
        set { self[WorkspaceLayoutKey.self] = newValue }
    }
}
