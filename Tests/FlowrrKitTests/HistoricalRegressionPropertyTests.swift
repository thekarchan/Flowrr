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

    func testHighPrecisionNumbersAndEntityUnknownFieldsSurviveReorderAndDropOnDelete() throws {
        let exactNumbers = ["9223372036854775807", "9007199254740993", "0.1234567890123456789", "-9223372036854775807"]
        for literal in exactNumbers {
            let raw = """
            {
              "version": 1,
              "id": "FD186E0B-D7A0-406E-9FAA-6B577C7BD22E",
              "exactNum": \(literal),
              "ext": {},
              "graph": {
                "edges": [],
                "groups": [],
                "nodes": [
                  {"id": "n1", "type": "process", "text": "A", "pos": {"x": 0, "y": 0}, "size": {"w": 80, "h": 40}, "xTag": \(literal)},
                  {"id": "n2", "type": "process", "text": "B", "pos": {"x": 100, "y": 0}, "size": {"w": 80, "h": 40}}
                ]
              }
            }
            """
            var doc = try FlowdocJSON.decode(Data(raw.utf8))
            doc.graph.nodes.reverse()
            let reencoded = String(decoding: try FlowdocJSON.encode(doc), as: UTF8.self)
            XCTAssertTrue(reencoded.contains("\"exactNum\": \(literal)"), "literal \(literal)")
            XCTAssertTrue(reencoded.contains("\"xTag\": \(literal)"), "entity literal \(literal)")

            doc.graph.nodes.removeAll { $0.id == "n1" }
            let afterDelete = String(decoding: try FlowdocJSON.encode(doc), as: UTF8.self)
            XCTAssertFalse(afterDelete.contains("\"xTag\""))
            XCTAssertTrue(afterDelete.contains("\"exactNum\": \(literal)"))
        }
    }

    func testFutureDocumentVersionsOpenReadOnlyAndRefuseSaveAcrossVersions() throws {
        for version in [2, 3, 99, 1000] {
            let title = "Future v\(version)"
            let raw = #"{"version":\#(version),"meta":{"title":"\#(title)"},"graph":{"nodes":"incompatible"}}"#
            let wrapper = FileWrapper(regularFileWithContents: Data(raw.utf8))
            XCTAssertThrowsError(try FlowdocPackage.open(wrapper, allowsFutureVersion: false))
            let opened = try FlowdocPackage.open(wrapper, allowsFutureVersion: true)
            XCTAssertEqual(opened.document.version, version)
            XCTAssertEqual(opened.document.meta?.title, title)
            XCTAssertThrowsError(try FlowdocPackage.makeFileWrapper(opened.document, view: .default))
        }
    }

    func testStructurallyAmbiguousDocumentsAreAlwaysRejectedOnOpen() throws {
        // Cross-type duplicate IDs
        let base = FlowDocument.starter
        for dup in [
            Graph(nodes: base.graph.nodes + [base.graph.nodes[0]], edges: [], groups: []),
            Graph(nodes: base.graph.nodes, edges: [Edge(id: "n1", from: Endpoint(node: "n1"), to: Endpoint(node: "n2"))], groups: []),
            Graph(nodes: base.graph.nodes, edges: [], groups: [Group(id: "n1", kind: .group, children: [])])
        ] {
            let encoded = try FlowdocJSON.encode(FlowDocument(graph: dup))
            XCTAssertThrowsError(try FlowdocJSON.decode(encoded))
        }
        // Group cycles of length 1..6
        for cycleLen in 1...6 {
            let groups = (0..<cycleLen).map { i in
                Group(id: "g\(i)", kind: .group, children: ["g\((i + 1) % cycleLen)"])
            }
            let encoded = try FlowdocJSON.encode(FlowDocument(graph: Graph(nodes: base.graph.nodes, edges: [], groups: groups)))
            XCTAssertThrowsError(try FlowdocJSON.decode(encoded), "cycleLen \(cycleLen)")
        }
    }

    func testManualMoveOnlyPinsMovedNodesAndUndoRestoresOriginalPinnedState() {
        let initialStates: [Bool?] = [nil, false, true]
        for initialPinned in initialStates {
            let nodes = (0..<4).map { i in
                Node(id: "n\(i)", type: .process, text: "N\(i)", pos: Vec2(x: Double(i) * 100, y: 0),
                     size: Size2(w: 80, h: 40), pinned: initialPinned)
            }
            for mask in 1..<(1 << 4) {
                var doc = FlowDocument(graph: Graph(nodes: nodes))
                var from: [String: Vec2] = [:]
                var to: [String: Vec2] = [:]
                for i in 0..<4 where (mask & (1 << i)) != 0 {
                    let id = "n\(i)"
                    from[id] = nodes[i].pos
                    to[id] = Vec2(x: nodes[i].pos.x + 20, y: 10)
                }
                let after = GraphOperations.movingManually(to, in: doc.graph)
                let cmd = GraphEdit(name: "Move", before: doc.graph, after: after)
                cmd.apply(to: &doc)
                for i in 0..<4 {
                    let moved = (mask & (1 << i)) != 0
                    XCTAssertEqual(doc.graph.nodes[i].pinned, moved ? true : initialPinned)
                }
                cmd.revert(in: &doc)
                XCTAssertEqual(doc.graph.nodes, nodes)
            }
        }
    }

    func testLayerReorderingNeverChangesPresentationFrameOrder() {
        let n1 = Node(id: "n1", type: .process, text: "A", pos: .zero, size: Size2(w: 80, h: 40))
        let n2 = Node(id: "n2", type: .process, text: "B", pos: Vec2(x: 100, y: 0), size: Size2(w: 80, h: 40))
        let frames = [
            Group(id: "f1", kind: .frame, title: "P1", children: [], bounds: Rect2(x: 0, y: 0, w: 300, h: 200)),
            Group(id: "f2", kind: .frame, title: "P2", children: [], bounds: Rect2(x: 400, y: 0, w: 300, h: 200))
        ]
        let group = Group(id: "g1", kind: .group, title: "G", children: ["n1"])
        let graph = Graph(nodes: [n1, n2], edges: [], groups: [frames[0], group, frames[1]])
        for order in [LayerOrder.front, .back] {
            for selection in [Set(["n1"]), Set(["n2"]), Set(["g1"]), Set(["f1", "n1"])] {
                if let edit = GraphEditing.layerEdit(order, ids: selection, in: graph, name: "Layer") {
                    var doc = FlowDocument(graph: graph)
                    edit.apply(to: &doc)
                    XCTAssertEqual(doc.graph.groups.filter { $0.kind == .frame }.map(\.id), ["f1", "f2"])
                }
            }
        }
    }

    func testEdgeReversalSwapsSourceAndTargetLabelsAcrossAllStyles() throws {
        for arrow in ArrowStyle.allCases {
            for kind in EdgeKind.allCases {
                var edge = Edge(id: "e1", from: Endpoint(node: "n1", port: .e), to: Endpoint(node: "n2", port: .w),
                                label: "mid", kind: kind, arrow: arrow)
                edge.sourceLabel = "src"
                edge.targetLabel = "dst"
                var doc = FlowDocument(graph: Graph(nodes: FlowDocument.starter.graph.nodes, edges: [edge]))
                let cmd = try XCTUnwrap(GraphEditing.reverseEdgeEdit(id: "e1", in: doc.graph, name: "Reverse"))
                cmd.apply(to: &doc)
                let reversed = try XCTUnwrap(doc.graph.edges.first)
                XCTAssertEqual(reversed.from, edge.to)
                XCTAssertEqual(reversed.to, edge.from)
                XCTAssertEqual(reversed.sourceLabel, "dst")
                XCTAssertEqual(reversed.targetLabel, "src")
                XCTAssertEqual(reversed.label, "mid")
                XCTAssertEqual(reversed.effectiveArrow, arrow)
                cmd.revert(in: &doc)
                XCTAssertEqual(doc.graph.edges.first, edge)
            }
        }
    }

    func testConstrainedShapeLabelAreasStayInsideShapeBoundsAcrossAspectRatios() {
        let sizes = [CGSize(width: 80, height: 40), CGSize(width: 200, height: 60), CGSize(width: 120, height: 120)]
        for shape in NodeShape.allCases {
            for size in sizes {
                let rect = CGRect(origin: CGPoint(x: 20, y: 30), size: size)
                let area = shape.labelArea(in: rect)
                if shape == .list {
                    XCTAssertEqual(area.minY, rect.minY - 4, accuracy: 0.01)
                } else {
                    XCTAssertTrue(rect.insetBy(dx: -0.01, dy: -0.01).contains(area), "\(shape) \(size)")
                }
                XCTAssertGreaterThan(area.width, 0)
                XCTAssertGreaterThan(area.height, 0)
            }
        }
    }

    func testMarkdownFrontmatterSafelyEscapesHostileTitles() throws {
        let titles = ["Simple", "A: B # comment", "---\nfoo: bar", "\"quoted\" & 'single'", "流程：审核\t(v2) 🚀"]
        for title in titles {
            var doc = FlowDocument.starter
            doc.meta = Meta(title: title)
            let md = MermaidExporter.markdown(document: doc)
            let titleLine = try XCTUnwrap(md.split(separator: "\n").first { $0.hasPrefix("title: ") })
            let jsonLiteral = String(titleLine.dropFirst("title: ".count))
            let decoded = try JSONDecoder().decode(String.self, from: Data(jsonLiteral.utf8))
            XCTAssertEqual(decoded, title)
        }
    }

    func testMermaidIncrementalRevisingMatchesFullParseAcrossLabelEdits() throws {
        let directions = ["TD", "LR", "RL", "BT"]
        let replacements = ["Updated", "中文标签", "Launch 🚀", "A [b] (c)"]
        for dir in directions {
            let source = "flowchart \(dir)\n  n1[\"Start\"] --> n2{\"Check\"}\n  n2 -->|yes| n3([\"Done\"])\n"
            let parsed = try MermaidSource.parse(source)
            for label in replacements {
                let edited = source.replacingOccurrences(of: "\"Start\"", with: "\"\(label)\"")
                let incremental = try parsed.revising(source, to: edited)
                let full = try MermaidSource.parse(edited)
                XCTAssertEqual(incremental.graph, full.graph, "\(dir) \(label)")
                XCTAssertEqual(incremental.tokens, full.tokens, "\(dir) \(label)")
                XCTAssertEqual(incremental.references.map(\.range), full.references.map(\.range))
            }
        }
    }

    func testCoordinateFormattingNeverEmitsNegativeZero() {
        for value in [-0.0, -1e-9, -1e-7, 0.0, 1e-9, -12.5, 12.5, -100.0, 100.0] {
            let formatted = CanvasCoordinates.formatCoordinate(value)
            XCTAssertNotEqual(formatted, "-0", "value \(value)")
            XCTAssertFalse(formatted.hasPrefix("-0."), "value \(value)")
        }
    }

    func testDraftRecoveryStoreIgnoresStaleSnapshotsAndClearsOnMatchingSave() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DraftRecoveryStore(root: root)
        let original = root.appendingPathComponent("doc.flowdoc")
        var doc1 = FlowDocument.starter
        doc1.graph.nodes[0].text = "Newer"
        var doc2 = FlowDocument.starter
        doc2.graph.nodes[0].text = "Older"
        let pkgNewer = try FlowdocPackage.makeFileWrapper(doc1, view: .default)
        let pkgOlder = try FlowdocPackage.makeFileWrapper(doc2, view: .default)
        let tNew = Date(timeIntervalSince1970: 2_000)
        let tOld = Date(timeIntervalSince1970: 1_000)
        let id = doc1.id
        try store.record(pkgNewer, session: id, title: "Newer", original: original, capturedAt: tNew)
        try store.record(pkgOlder, session: id, title: "Older", original: original, capturedAt: tOld)
        let drafts = try store.availableDrafts()
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts.first?.title, "Newer")
        try FlowdocPackage.write(doc1, view: .default, to: original)
        XCTAssertTrue(try store.availableDrafts().isEmpty)
    }
}
