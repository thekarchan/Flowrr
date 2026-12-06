import AppKit

@MainActor
protocol QuitReviewDocuments {
    var hasEditedDocuments: Bool { get }
    func closeAllDocuments(withDelegate delegate: Any?, didCloseAllSelector: Selector?,
                           contextInfo: UnsafeMutableRawPointer?)
}

extension NSDocumentController: QuitReviewDocuments {}

/// Lets document sheets finish on the normal event loop before AppKit starts quitting.
@MainActor
final class DocumentQuitReview: NSObject {
    private let documents: any QuitReviewDocuments
    private let terminate: () -> Void
    private var reviewing = false

    init(documents: any QuitReviewDocuments, terminate: @escaping () -> Void) {
        self.documents = documents
        self.terminate = terminate
    }

    func requestQuit() {
        guard !reviewing else { return }
        guard documents.hasEditedDocuments else {
            terminate()
            return
        }
        reviewing = true
        RunLoop.main.perform(inModes: [.default]) { [self] in
            documents.closeAllDocuments(
                withDelegate: self,
                didCloseAllSelector: #selector(documentController(_:didCloseAll:contextInfo:)),
                contextInfo: nil
            )
        }
    }

    @objc func documentController(_ controller: NSDocumentController, didCloseAll: Bool,
                                  contextInfo: UnsafeMutableRawPointer?) {
        guard didCloseAll else {
            reviewing = false
            return
        }
        RunLoop.main.perform(inModes: [.default]) { [self] in
            reviewing = false
            requestQuit()
        }
    }
}
