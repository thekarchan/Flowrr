import Foundation
import XCTest
@testable import FlowrrKit

final class AutomationTests: XCTestCase {
    private typealias Operation = FlowrrAutomation.Operation
    private typealias Object = [String: JSONValue]

    func testCLITransactionsAndExports() throws {
        try withDirectory { directory in
            let file = directory.appendingPathComponent("Example.flowdoc")
            let path = JSONValue.string(file.path)
            var response = try successful("create", [
                "path": path, "source": .string("flowchart LR\nA[\"Start\"] --> B[\"End\"]\n")
            ])
            XCTAssertEqual(response["nodes"], .number(2))
            let duplicateDestination = try call("create", ["path": path])
            XCTAssertEqual(duplicateDestination.code, "destination_exists")

            func update(_ action: Operation, _ fields: Object) throws -> JSONValue? {
                var args = fields
                args["path"] = path
                args["expected_revision"] = try XCTUnwrap(response["revision"])
                response = try successful(action.rawValue, args)
                return response["result"]
            }

            let added = try update(.addNode, ["id": .string("C"), "type": .string("decision"), "text": .string("Ready?")])
            XCTAssertEqual(try object(try XCTUnwrap(added))["id"], .string("C"))
            _ = try update(.updateNode, ["id": .string("C"), "x": .number(30), "y": .number(100),
                                         "color": .string("green"), "style": .object(["custom": .string("retained")])])
            _ = try update(.addEdge, ["id": .string("ab"), "from": .string("B"), "to": .string("C")])
            _ = try update(.updateEdge, ["id": .string("ab"), "arrow": .string("both"), "label": .string("Ready"),
                                         "reverse": .bool(true), "ornament": .string("curve")])
            _ = try update(.duplicate, ["ids": .array([.string("C")])])
            let group = try update(.group, ["action": .string("create"), "ids": .array([.string("B"), .string("C")]),
                                           "title": .string("Phase")])
            let groupID = try XCTUnwrap(try object(try XCTUnwrap(group))["id"])
            _ = try update(.group, ["action": .string("update"), "id": groupID, "title": .string("Phase 2")])
            _ = try update(.group, ["action": .string("ungroup"), "id": groupID])
            _ = try update(.layout, ["direction": .string("TB")])

            let before = try Data(contentsOf: file.appendingPathComponent(FlowdocPackage.documentFileName))
            let revision = try XCTUnwrap(response["revision"])
            let rollback = try call("batch", [
                "path": path, "expected_revision": revision,
                "operations": .array([
                    step(.deleteNode, ["id": .string("A")]),
                    step(.updateNode, ["id": .string("missing"), "text": .string("not committed")])
                ])
            ])
            XCTAssertEqual(rollback.code, "object_not_found")
            XCTAssertEqual(try Data(contentsOf: file.appendingPathComponent(FlowdocPackage.documentFileName)), before)
            _ = try update(.batch, ["operations": .array([
                step(.deleteEdge, ["id": .string("ab")]),
                step(.deleteNode, ["id": .string("A")])
            ])])
            XCTAssertEqual(try call("delete_node", ["path": path, "id": .string("B"),
                                                    "expected_revision": revision]).code, "revision_conflict")
            XCTAssertEqual(try call("add_node", ["path": path, "expected_revision": try XCTUnwrap(response["revision"]),
                                                "type": .string("unknown"), "text": .string("X")]).code, "invalid_arguments")

            let read = try successful("read", ["path": path])
            let document = try FlowrrAutomation.decode(FlowDocument.self, from: XCTUnwrap(read["document"]))
            XCTAssertNil(document.graph.node("A"))
            XCTAssertEqual(document.graph.node("C")?.style?["custom"], .string("retained"))
            XCTAssertTrue(document.graph.edges.isEmpty)
            let search = try successful("search", ["path": path, "query": .string("Ready"), "type": .string("decision")])
            let found = try FlowrrAutomation.decode(Graph.self, from: .object(search))
            XCTAssertEqual(found.nodes.count, 2)
            XCTAssertEqual(try successful("validate", ["path": path])["valid"], .bool(true))
            XCTAssertEqual(try successful("validate", ["source": .string("flowchart TD\nA -->")])["valid"], .bool(false))

            let signatures = ["png": Data([137, 80, 78, 71]), "svg": Data("<?xml".utf8),
                              "pdf": Data("%PDF".utf8), "mmd": Data("flowchart".utf8), "md": Data("---".utf8)]
            for (format, signature) in signatures {
                let output = directory.appendingPathComponent("export.\(format)")
                _ = try successful("export", ["path": path, "output": .string(output.path)])
                XCTAssertTrue(try Data(contentsOf: output).starts(with: signature), format)
                XCTAssertEqual(try call("export", ["path": path, "output": .string(output.path)]).code, "destination_exists")
            }
            let uploaded = directory.appendingPathComponent("Imported.flowdoc")
            let source = directory.appendingPathComponent("export.md")
            XCTAssertEqual(try successful("import", ["input": .string(source.path), "path": .string(uploaded.path)])["nodes"],
                           .number(3))
            XCTAssertEqual(try call("open", ["path": .string(directory.appendingPathComponent("missing.flowdoc").path)]).status, 1)
        }
    }

    func testMCPDiscoveryCallingToolsAndRootScope() throws {
        try withDirectory { directory in
            let messages: [Object] = [
                rpc(1, "initialize", ["protocolVersion": .string("2025-11-25"), "capabilities": .object([:]),
                                      "clientInfo": .object(["name": .string("FlowrrTests"), "version": .string("1")])]),
                ["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")],
                rpc(2, "tools/list"),
                rpc(3, "tools/call", ["name": .string("create"),
                                      "arguments": .object(["path": .string("New.flowdoc"), "source": .string("flowchart TD\nA\n")])]),
                rpc(4, "tools/call", ["name": .string("read"), "arguments": .object(["path": .string("New.flowdoc")])]),
                rpc(5, "tools/call", ["name": .string("read"), "arguments": .object(["path": .string("../outside.flowdoc")])]),
                rpc(6, "tools/call", ["name": .string("create"), "arguments": .object(["path": .string("New.flowdoc")])]),
                rpc(7, "ping")
            ]
            let input = try messages.map {
                String(decoding: try JSONEncoder().encode($0), as: UTF8.self)
            }.joined(separator: "\n") + "\n"
            let output = try launch(["mcp", "--root", directory.path], input: Data(input.utf8))
            XCTAssertEqual(output.status, 0)
            let lines = output.data.split(separator: 10)
            let replies = try lines.map { try JSONDecoder().decode(Object.self, from: Data($0)) }
            XCTAssertEqual(replies.compactMap { $0["id"]?.integerValue }, Array(1...7))
            let listed = try object(try XCTUnwrap(replies[1]["result"]))
            XCTAssertEqual(listed["tools"], .array(Operation.allCases.map(\.tool)))
            for index in [2, 3] {
                let call = try object(try XCTUnwrap(replies[index]["result"]))
                XCTAssertEqual(call["isError"], .bool(false))
            }
            for (index, code) in [(4, "path_outside_root"), (5, "destination_exists")] {
                let call = try object(try XCTUnwrap(replies[index]["result"]))
                XCTAssertEqual(call["isError"], .bool(true))
                let content = try object(try XCTUnwrap(call["structuredContent"]))
                XCTAssertEqual(try object(try XCTUnwrap(content["error"]))["code"], .string(code))
            }
        }
    }

    func testConcurrentUpdatesDoNotClobberOneAnother() throws {
        try withDirectory { directory in
            let url = directory.appendingPathComponent("Concurrent.flowdoc")
            let path = JSONValue.string(url.path)
            let base = try successful("create", ["path": path, "source": .string("flowchart TD\nA[\"Original\"]\n")])
            let revision = try XCTUnwrap(base["revision"])
            let requests = ["First", "Second"].map { title in
                Data(JSONWriter.string(from: .object([
                    "id": .string("A"), "path": path, "expected_revision": revision, "text": .string(title)
                ])).utf8)
            }
            let processes = try requests.map { try start(["json", "update_node"], input: $0) }
            let results = processes.map { process, output in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return (process.terminationStatus, data)
            }
            XCTAssertEqual(results.map(\.0).sorted(), [0, 1])
            let failure = try XCTUnwrap(results.first { $0.0 == 1 })
            XCTAssertEqual(errorCode(try JSONDecoder().decode(Object.self, from: failure.1)), "revision_conflict")
        }
    }

    private func step(_ operation: Operation, _ fields: Object) -> JSONValue {
        .object(["operation": .string(operation.rawValue), "arguments": .object(fields)])
    }

    private func rpc(_ id: Int, _ method: String, _ params: Object = [:]) -> Object {
        ["id": .number(Double(id)), "jsonrpc": .string("2.0"), "method": .string(method), "params": .object(params)]
    }

    private func successful(_ operation: String, _ fields: Object) throws -> Object {
        let response = try call(operation, fields)
        XCTAssertEqual(response.status, 0, "\(operation): \(response.body)")
        return response.body
    }

    private func call(_ operation: String, _ fields: Object) throws -> (status: Int32, body: Object, code: String?) {
        let output = try launch(["json", operation], input: JSONEncoder().encode(fields))
        let body = try JSONDecoder().decode(Object.self, from: output.data)
        return (output.status, body, errorCode(body))
    }

    private func errorCode(_ response: Object) -> String? {
        guard case .object(let error) = response["error"] else { return nil }
        return error["code"]?.stringValue
    }

    private func object(_ value: JSONValue) throws -> Object {
        guard case .object(let object) = value else { throw AutomationError("test", "Expected an object.") }
        return object
    }

    private func launch(_ arguments: [String], input: Data) throws -> (status: Int32, data: Data) {
        let (process, output) = try start(arguments, input: input)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }

    private func start(_ arguments: [String], input: Data) throws -> (Process, Pipe) {
        let process = Process()
        process.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("flowrrctl")
        process.arguments = arguments
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: input)
        try stdin.fileHandleForWriting.close()
        return (process, stdout)
    }

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }
}
