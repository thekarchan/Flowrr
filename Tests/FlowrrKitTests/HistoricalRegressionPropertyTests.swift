import XCTest
@testable import FlowrrKit

final class HistoricalRegressionPropertyTests: XCTestCase {
    func testFrozenDocumentFormatKeepsUnknownFieldsAndCanonicalizesEveryGeometrySample() throws {
        let coordinates = [-12.75, -0.26, 0.24, 0.25, 1.74, 101.75]
        for shape in NodeShape.allCases {
            for coordinate in coordinates {
                var source = FlowDocument.starter
                source.graph.nodes[0].shape = shape
                source.graph.nodes[0].pos = Vec2(x: coordinate, y: -coordinate)
                source.graph.nodes[0].style = (source.graph.nodes[0].style ?? [:]).merging(["futureStyle": .bool(true)]) { _, new in new }
                let encoder = FlowdocJSON.makeEncoder()
                var root = try JSONDecoder().decode([String: JSONValue].self, from: encoder.encode(source))
                root["futureField"] = .array([.string("🙂"), .number(coordinate)])
                let decoded = try FlowdocJSON.decode(encoder.encode(root))
                let first = try FlowdocJSON.encode(decoded)
                let reopened = try FlowdocJSON.decode(first)
                XCTAssertEqual(try FlowdocJSON.encode(reopened), first)
                XCTAssertEqual(reopened.unknownFields["futureField"], root["futureField"])
                XCTAssertEqual(reopened.graph.nodes[0].pos, source.graph.nodes[0].pos.quantized())
                XCTAssertEqual(reopened.graph.nodes[0].effectiveShape, shape)
                XCTAssertEqual(reopened.graph.nodes[0].style, source.graph.nodes[0].style)
            }
        }
    }

    func testGraphRepairIsIdempotentAcrossCombinationsOfRecoverableIssues() {
        for mask in 0..<16 {
            var source = FlowDocument.starter
            if mask & 1 != 0 { source.graph.edges[0].to.node = "missing" }
            if mask & 2 != 0 {
                source.graph.edges.append(Edge(id: "self", from: Endpoint(node: "n1"), to: Endpoint(node: "n1")))
            }
            if mask & 4 != 0 { source.graph.nodes[0].parent = "missing" }
            if mask & 8 != 0 { source.graph.groups.append(Group(id: "g1", kind: .group, children: ["n2", "missing"])) }
            let (repaired, _) = DocumentValidator.repair(source)
            let (repeated, notes) = DocumentValidator.repair(repaired)
            XCTAssertTrue(DocumentValidator.issues(in: repaired).isEmpty, "mask \(mask)")
            XCTAssertEqual(repeated, repaired)
            XCTAssertTrue(notes.isEmpty)
        }
    }

    func testExplicitArrowSelectionsSurviveEditingAndSaving() throws {
        for arrow in ArrowStyle.allCases {
            for kind in EdgeKind.allCases {
                let source = FlowDocument.starter
                let result = try FlowrrAutomation.edit(.updateEdge, arguments: [
                    "id": .string("e1"), "arrow": .string(arrow.rawValue), "kind": .string(kind.rawValue)
                ], document: source)
                let saved = try FlowdocJSON.decode(FlowdocJSON.encode(result.document))
                let edge = try XCTUnwrap(saved.graph.edges.first)
                XCTAssertEqual(edge.arrow, Optional(arrow))
                XCTAssertEqual(edge.effectiveArrow, arrow)
                XCTAssertEqual(edge.effectiveKind, kind)
            }
        }
    }

    func testReconnectionKeepsFixedEndpointAtTheSamePortForEveryShape() {
        let cursors = [CGPoint(x: -240, y: -280), CGPoint(x: 240, y: 280), CGPoint(x: 0, y: -280)]
        for shape in NodeShape.allCases {
            let fixed = Node(id: "fixed", type: .process, shape: shape, text: "", pos: .zero, size: Size2(w: 100, h: 80))
            for port in CanvasInteraction.cardinalPorts {
                let connection = Edge(id: "e1", from: Endpoint(node: fixed.id, port: port),
                                      to: Endpoint(node: fixed.id, port: port))
                for cursor in cursors {
                    let start = EdgeGeometry.reconnectionPreview(for: connection, movingStart: true, to: cursor, fixedNode: fixed)
                    let end = EdgeGeometry.reconnectionPreview(for: connection, movingStart: false, to: cursor, fixedNode: fixed)
                    XCTAssertEqual(start.first, cursor)
                    XCTAssertEqual(end.last, cursor)
                    XCTAssertEqual(start.last, end.first)
                    XCTAssertNotEqual(start.last, CGPoint(x: fixed.rect.cgRect.midX, y: fixed.rect.cgRect.midY))
                }
            }
        }
    }

    func testViewportNormalizationSurvivesPackageWritesAcrossZoomAndPanValues() throws {
        for zoom in [0, 0.02, 0.1, 1.0, 5.5, 8, 11, Double.nan, .infinity] {
            for pan in [Vec2.zero, Vec2(x: -100.25, y: 33.75), Vec2(x: .infinity, y: 20)] {
                let document = FlowDocument.starter
                let view = ViewState(zoom: zoom, pan: pan)
                let asset = Data("screenshot".utf8)
                let wrapper = try FlowdocPackage.makeFileWrapper(document, view: view, preserving: [
                    "extra": FileWrapper(regularFileWithContents: asset)
                ])
                let opened = try FlowdocPackage.open(wrapper)
                XCTAssertEqual(opened.document, document)
                XCTAssertEqual(opened.view, view.clamped())
                XCTAssertEqual(opened.otherFiles["extra"]?.regularFileContents, asset)
            }
        }
    }

    func testAcceptedDiskRevisionIsOnlyAdvancedByRecognizedOrExplicitlyAllowedWrites() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(FlowdocPackage.documentFileName)
        let original = Data("initial".utf8)
        let state = DocumentDiskState(source: original)
        try original.write(to: url)
        try state.attach(to: folder)
        for index in 0..<12 {
            let prepared = Data("prepared \(index)".utf8)
            let external = Data("external \(index)".utf8)
            try state.prepareWrite(prepared)
            try external.write(to: url, options: .atomic)
            let revision = try XCTUnwrap(state.unrecognizedRevision())
            XCTAssertThrowsError(try state.prepareWrite(prepared))
            XCTAssertEqual(try Data(contentsOf: url), external)
            state.allowRevision(revision)
            try state.prepareWrite(prepared)
            try prepared.write(to: url, options: .atomic)
            XCTAssertNil(try state.unrecognizedRevision())
            XCTAssertTrue(try state.matchesDisk(prepared))
        }
    }
}
