import AppKit
import XCTest

final class DocumentQuitReviewTests: XCTestCase {
    @MainActor
    func testCleanDocumentsQuitWithoutReview() {
        let documents = Documents()
        var terminations = 0
        let review = DocumentQuitReview(documents: documents) { terminations += 1 }

        review.requestQuit()

        XCTAssertEqual(terminations, 1)
        XCTAssertEqual(documents.reviewCount, 0)
    }

    @MainActor
    func testCancelKeepsDocumentsOpenAndAllowsAnotherQuit() {
        let documents = Documents()
        documents.edited = true
        let review = DocumentQuitReview(documents: documents) { XCTFail("Canceled review must not quit") }
        let firstReview = expectation(description: "First close review")
        documents.onReview = { firstReview.fulfill() }

        review.requestQuit()
        review.requestQuit()
        XCTAssertEqual(documents.reviewCount, 0, "Defer review outside the Quit action")
        wait(for: [firstReview], timeout: 1)
        XCTAssertEqual(documents.reviewCount, 1)
        documents.finish(didCloseAll: false)

        let secondReview = expectation(description: "Review after cancel")
        documents.onReview = { secondReview.fulfill() }
        review.requestQuit()
        wait(for: [secondReview], timeout: 1)
        XCTAssertEqual(documents.reviewCount, 2)
    }

    @MainActor
    func testApprovalQuitsOnlyAfterCloseReviewCompletes() {
        let documents = Documents()
        documents.edited = true
        let firstReview = expectation(description: "Close review")
        let termination = expectation(description: "Quit after approval")
        documents.onReview = { firstReview.fulfill() }
        var terminations = 0
        let review = DocumentQuitReview(documents: documents) {
            terminations += 1
            termination.fulfill()
        }

        review.requestQuit()
        wait(for: [firstReview], timeout: 1)
        XCTAssertEqual(terminations, 0)
        documents.finish(didCloseAll: true)
        review.requestQuit()
        wait(for: [termination], timeout: 1)
        XCTAssertEqual(terminations, 1)
    }

    @MainActor
    private final class Documents: QuitReviewDocuments {
        var edited = false
        var onReview: (() -> Void)?
        private(set) var reviewCount = 0
        private weak var review: DocumentQuitReview?

        var hasEditedDocuments: Bool { edited }

        func closeAllDocuments(withDelegate delegate: Any?, didCloseAllSelector selector: Selector?,
                               contextInfo: UnsafeMutableRawPointer?) {
            reviewCount += 1
            review = delegate as? DocumentQuitReview
            XCTAssertEqual(selector, #selector(DocumentQuitReview.documentController(_:didCloseAll:contextInfo:)))
            onReview?()
        }

        func finish(didCloseAll: Bool) {
            if didCloseAll { edited = false }
            review?.documentController(NSDocumentController.shared, didCloseAll: didCloseAll, contextInfo: nil)
        }
    }
}
