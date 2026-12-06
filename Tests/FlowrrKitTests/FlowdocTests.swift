import XCTest
@testable import FlowrrKit

final class FlowdocTests: XCTestCase {
    private var sampleURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("samples/hello.flowdoc")
    }

    func testDecodeSample() throws {
        let (document, view) = try FlowdocPackage.read(from: sampleURL)
        XCTAssertEqual(document.version, 1)
        XCTAssertEqual(document.themeId, .mono)
        XCTAssertEqual(document.graph.nodes.count, 4)
        XCTAssertEqual(document.graph.edges.count, 3)
        XCTAssertEqual(document.graph.groups.count, 1)
        XCTAssertEqual(view.zoom, 1)
        XCTAssertEqual(DocumentValidator.issues(in: document), [])
    }

    /// 样例文件必须就是编码器输出的规范字节；否则说明格式漂移了。
    func testSampleIsCanonical() throws {
        let (document, _) = try FlowdocPackage.read(from: sampleURL)
        let canonical = try FlowdocJSON.encode(document)
        let onDisk = try Data(contentsOf: sampleURL.appendingPathComponent("document.json"))
        XCTAssertEqual(onDisk, canonical, "samples/hello.flowdoc/document.json 不是规范形态，跑 flowrrctl canonicalize")
    }

    func testRoundTripIsStable() throws {
        let (document, _) = try FlowdocPackage.read(from: sampleURL)
        let first = try FlowdocJSON.encode(document)
        let decoded = try FlowdocJSON.decode(first)
        let second = try FlowdocJSON.encode(decoded)
        XCTAssertEqual(first, second, "编码 → 解码 → 编码 必须逐字节一致")
        XCTAssertEqual(decoded, document.quantized(), "往返不能丢字段")
    }

    func testKeysAreSorted() throws {
        let (document, _) = try FlowdocPackage.read(from: sampleURL)
        let data = try FlowdocJSON.encode(document)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))

        // 顶层键 = 恰好两个空格缩进的行（嵌套是 4+ 空格）
        let keys: [String] = text
            .split(separator: "\n")
            .compactMap { line -> String? in
                guard line.hasPrefix("  \""), let colon = line.range(of: "\": ") else { return nil }
                let keyStart = line.index(line.startIndex, offsetBy: 3)
                return String(line[keyStart..<colon.lowerBound])
            }

        XCTAssertFalse(keys.isEmpty)
        XCTAssertEqual(keys, keys.sorted(), "顶层键必须按字典序，diff 才稳定")
        XCTAssertTrue(text.hasSuffix("\n"), "文件必须以换行结尾")
    }

    func testCoordinatesAreQuantizedOnWrite() throws {
        var document = FlowDocument.starter
        document.graph.nodes[0].pos = Vec2(x: 10.3, y: 10.8)
        let data = try FlowdocJSON.encode(document)
        let decoded = try FlowdocJSON.decode(data)
        XCTAssertEqual(decoded.graph.nodes[0].pos, Vec2(x: 10.5, y: 11))
    }

    func testUnknownTopLevelKeysArePreserved() throws {
        let original = """
        {
          "version": 1,
          "id": "FD186E0B-D7A0-406E-9FAA-6B577C7BD22E",
          "futureField": "in the root",
          "largeInteger": 9223372036854775807,
          "preciseDecimal": 0.1234567890123456789,
          "ext": { "futureField": "in ext" },
          "graph": {
            "futureGraphField": false,
            "edges": [],
            "groups": [],
            "nodes": [
              {"id": "n1", "type": "process", "text": "Before", "parent": null,
               "pos": {"x": 0, "y": 0}, "size": {"w": 80, "h": 40},
               "futureNodeField": {"text": "belongs to n1"} },
              {"id": "n2", "type": "process", "text": "", "pos": {"x": 0, "y": 80},
               "size": {"w": 80, "h": 40}}
            ]
          }
        }
        """
        var document = try FlowdocJSON.decode(Data(original.utf8))
        document.graph.nodes.reverse()
        document.graph.nodes[1].text = "After"
        var encoded = try FlowdocJSON.encode(document)
        let output = String(decoding: encoded, as: UTF8.self)
        XCTAssertTrue(output.contains("\"largeInteger\": 9223372036854775807"))
        XCTAssertTrue(output.contains("\"preciseDecimal\": 0.1234567890123456789"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(root["futureField"] as? String, "in the root")
        XCTAssertEqual((root["ext"] as? [String: String])?["futureField"], "in ext")
        let graph = try XCTUnwrap(root["graph"] as? [String: Any])
        XCTAssertEqual(graph["futureGraphField"] as? Bool, false)
        let nodes = try XCTUnwrap(graph["nodes"] as? [[String: Any]])
        XCTAssertNil(nodes[0]["futureNodeField"])
        XCTAssertEqual(nodes[1]["futureNodeField"] as? [String: String], ["text": "belongs to n1"])
        XCTAssertEqual(nodes[1]["text"] as? String, "After")
        XCTAssertNil(nodes[1]["parent"])

        document.graph.nodes.removeLast()
        encoded = try FlowdocJSON.encode(document)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("futureNodeField"))
    }

    func testStructurallyAmbiguousFilesAreRejected() throws {
        var document = FlowDocument.starter
        document.graph.nodes.append(document.graph.nodes[0])
        XCTAssertThrowsError(try FlowdocJSON.decode(FlowdocJSON.encode(document)))
        _ = LayeredLayout.positions(for: document.graph)

        document = .starter
        document.graph.groups = [
            Group(id: "g1", kind: .group, children: ["g2"]),
            Group(id: "g2", kind: .group, children: ["g1"])
        ]
        XCTAssertTrue(DocumentValidator.issues(in: document).contains { $0.kind == .groupCycle })
        XCTAssertThrowsError(try FlowdocJSON.decode(FlowdocJSON.encode(document)))

        document.graph.groups = [Group(id: "n1", kind: .group, children: [])]
        XCTAssertThrowsError(try FlowdocJSON.decode(FlowdocJSON.encode(document)))
    }

    func testValidationDetectsDanglingEdge() {
        var document = FlowDocument.starter
        document.graph.edges.append(Edge(id: "e9", from: Endpoint(node: "n1"), to: Endpoint(node: "n404")))
        let issues = DocumentValidator.issues(in: document)
        XCTAssertTrue(issues.contains { $0.kind == .danglingEdge })
    }

    func testRepairRemovesDanglingEdge() {
        var document = FlowDocument.starter
        document.graph.edges.append(Edge(id: "e9", from: Endpoint(node: "n1"), to: Endpoint(node: "n404")))
        let (repaired, notes) = DocumentValidator.repair(document)
        XCTAssertEqual(repaired.graph.edges.count, 1)
        XCTAssertFalse(notes.isEmpty)
    }

    func testCommandStackUndoRedo() {
        var document = FlowDocument.starter
        let stack = CommandStack()
        let from = ["n1": Vec2(x: 80, y: 80)]
        let to = ["n1": Vec2(x: 200, y: 300)]

        stack.execute(MoveNodes(from: from, to: to), on: &document)
        XCTAssertEqual(document.graph.node("n1")?.pos, Vec2(x: 200, y: 300))
        XCTAssertTrue(stack.canUndo)

        stack.undo(on: &document)
        XCTAssertEqual(document.graph.node("n1")?.pos, Vec2(x: 80, y: 80))
        XCTAssertTrue(stack.canRedo)

        stack.redo(on: &document)
        XCTAssertEqual(document.graph.node("n1")?.pos, Vec2(x: 200, y: 300))
    }

    func testCommandStackRespectsLimit() {
        var document = FlowDocument.starter
        let stack = CommandStack(limit: 2)
        for index in 0..<5 {
            let value = Double(index)
            stack.execute(
                MoveNodes(from: ["n1": Vec2(x: value, y: 0)], to: ["n1": Vec2(x: value + 1, y: 0)]),
                on: &document
            )
        }
        XCTAssertEqual(stack.undoStack.count, 2)
    }

    func testPackageRoundTripOnDisk() throws {
        let (document, view) = try FlowdocPackage.read(from: sampleURL)
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("flowdoc")
        defer { try? FileManager.default.removeItem(at: temp) }

        try FlowdocPackage.write(document, view: view, to: temp)
        let (reloaded, reloadedView) = try FlowdocPackage.read(from: temp)
        XCTAssertEqual(reloaded, document.quantized())
        XCTAssertEqual(reloadedView.zoom, view.zoom)
    }

    /// 覆盖 SwiftUI FileDocument 实际走的路径：FileWrapper（包）读写。
    func testFileWrapperRoundTrip() throws {
        let source = try FileWrapper(url: sampleURL, options: [])
        let (document, view) = try FlowdocPackage.read(from: source)
        XCTAssertEqual(document.graph.nodes.count, 4)

        let rebuilt = try FlowdocPackage.makeFileWrapper(document, view: view)
        XCTAssertTrue(rebuilt.isDirectory)
        let (reloaded, reloadedView) = try FlowdocPackage.read(from: rebuilt)
        XCTAssertEqual(reloaded, document)
        XCTAssertEqual(reloadedView.zoom, view.zoom)
    }

    func testPackagePreservesExtraFilesAndNonDefaultViewportOnReplacement() throws {
        let (document, _) = try FlowdocPackage.read(from: sampleURL)
        let viewport = ViewState(zoom: 1.7, pan: Vec2(x: 24, y: -52))
        let resource = Data([1, 2, 3])
        let extraFiles = [
            FlowdocPackage.assetsDirectoryName: FileWrapper(directoryWithFileWrappers: [
                "asset.bin": FileWrapper(regularFileWithContents: resource)
            ]),
            "future.txt": FileWrapper(regularFileWithContents: resource)
        ]
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("flowdoc")
        defer { try? FileManager.default.removeItem(at: url) }
        try FlowdocPackage.write(document, view: .default, to: url, preserving: extraFiles)
        try FlowdocPackage.write(document, view: viewport, to: url)
        let reread = try FlowdocPackage.open(FileWrapper(url: url, options: .immediate))
        XCTAssertEqual(reread.document, document)
        XCTAssertEqual(reread.view, viewport)
        XCTAssertEqual(reread.otherFiles["future.txt"]?.regularFileContents, resource)
        XCTAssertEqual(reread.otherFiles["assets"]?.fileWrappers?["asset.bin"]?.regularFileContents, resource)
    }

    func testFutureVersionOpensForViewingEvenWhenKnownFieldsHaveChanged() throws {
        let data = Data(#"{"version":99,"meta":{"title":"Future"},"graph":{"nodes":"incompatible"}}"#.utf8)
        let wrapper = FileWrapper(regularFileWithContents: data)
        XCTAssertThrowsError(try FlowdocPackage.open(wrapper))
        let view = try FlowdocPackage.open(wrapper, allowsFutureVersion: true)
        XCTAssertEqual(view.document.version, 99)
        XCTAssertEqual(view.document.meta?.title, "Future")
        XCTAssertThrowsError(try FlowdocPackage.makeFileWrapper(view.document, view: .default))
    }

    func testDeleteNodesRemovesIncidentEdges() {
        var document = FlowDocument.starter
        let before = document.graph
        let after = GraphOperations.deleting(nodeIDs: ["n1"], in: before)

        XCTAssertNil(after.node("n1"))
        XCTAssertTrue(after.edges.isEmpty, "删节点必须连带删掉它的连线")

        let edit = GraphEdit(name: "删除节点", before: before, after: after)
        edit.apply(to: &document)
        XCTAssertNil(document.graph.node("n1"))
        edit.revert(in: &document)
        XCTAssertEqual(document.graph, before, "撤销必须完整恢复")
    }

    func testUnsupportedVersionIsRejected() throws {
        var document = FlowDocument.starter
        document.version = 99
        let data = try FlowdocJSON.encode(document)
        XCTAssertThrowsError(try FlowdocJSON.decode(data)) { error in
            guard case FlowdocError.unsupportedVersion = error else {
                return XCTFail("应抛出 unsupportedVersion，实际：\(error)")
            }
        }
    }
}
