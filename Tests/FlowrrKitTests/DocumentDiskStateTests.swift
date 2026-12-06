import XCTest
@testable import FlowrrKit

final class DocumentDiskStateTests: XCTestCase {
    func testExternalReplacementBlocksWriteUntilExplicitlyAccepted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(FlowdocPackage.documentFileName)
        let original = Data("original".utf8)
        let firstSave = Data("local save".utf8)
        let external = Data("Git checkout".utf8)
        try original.write(to: url)

        let state = DocumentDiskState(source: original)
        try state.attach(to: folder)
        XCTAssertTrue(try state.matchesDisk(original))
        XCTAssertFalse(try state.matchesDisk(firstSave))
        try state.prepareWrite(firstSave)
        try firstSave.write(to: url, options: .atomic)
        XCTAssertNil(try state.unrecognizedRevision())
        try external.write(to: url, options: .atomic)
        XCTAssertTrue(try state.matchesDisk(external))
        XCTAssertFalse(try state.matchesDisk(firstSave))
        let changed = try XCTUnwrap(state.unrecognizedRevision())
        XCTAssertThrowsError(try state.prepareWrite(firstSave))

        state.allowRevision(changed)
        try state.prepareWrite(firstSave)
        try firstSave.write(to: url, options: .atomic)
        XCTAssertNil(try state.unrecognizedRevision())

        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(try state.matchesDisk(firstSave))
        XCTAssertEqual(try state.unrecognizedRevision(), .missing)
        XCTAssertThrowsError(try state.prepareWrite(firstSave))
    }
}
