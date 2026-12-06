import Foundation
import FlowrrKit

struct MCPServer {
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    let service: AutomationService
    private var negotiatedVersion: String?
    private var initialized = false

    mutating func run() {
        while let line = readLine() {
            if let response = reply(to: Data(line.utf8)), let data = try? JSONEncoder().encode(response) {
                FileHandle.standardOutput.write(data)
                FileHandle.standardOutput.write(Data([10]))
            }
        }
    }

    private mutating func reply(to data: Data) -> JSONValue? {
        let envelope: JSONValue
        do {
            envelope = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            return failure(.null, code: -32700, message: "Malformed JSON.")
        }
        guard case .object(let request) = envelope, request["jsonrpc"] == .string("2.0"),
              let method = request["method"]?.stringValue else {
            return failure(.null, code: -32600, message: "Invalid JSON-RPC request.")
        }
        let id = request["id"]
        if let id {
            switch id {
            case .number, .decimal, .string: break
            default: return failure(.null, code: -32600, message: "Invalid request ID.")
            }
        }
        if method == "notifications/initialized", id == nil {
            initialized = negotiatedVersion != nil
            return nil
        }
        guard let id else { return nil }
        let params: [String: JSONValue]
        switch request["params"] {
        case .object(let object): params = object
        case nil: params = [:]
        default: return failure(id, code: -32602, message: "Expected a params object.")
        }
        if method == "ping" { return success(id, result: .object([:])) }
        if method == "initialize" {
            guard negotiatedVersion == nil, let version = params["protocolVersion"]?.stringValue,
                  case .object = params["capabilities"], case .object = params["clientInfo"] else {
                return failure(id, code: -32602, message: "Invalid or repeated MCP initialization.")
            }
            let selected = Self.versions.contains(version) ? version : Self.versions[0]
            negotiatedVersion = selected
            return success(id, result: .object([
                "protocolVersion": .string(selected), "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string("flowrr"), "version": .string(AutomationService.version)])
            ]))
        }
        guard initialized else { return failure(id, code: -32002, message: "Initialize the MCP session first.") }
        switch method {
        case "tools/list":
            return success(id, result: .object(["tools": .array(FlowrrAutomation.Operation.allCases.map(\.tool))]))
        case "tools/call":
            guard let name = params["name"]?.stringValue, let operation = FlowrrAutomation.Operation(rawValue: name) else {
                return failure(id, code: -32602, message: "Unknown Flowrr tool.")
            }
            let arguments: FlowrrAutomation.Arguments
            switch params["arguments"] {
            case .object(let object): arguments = object
            case nil: arguments = [:]
            default: return failure(id, code: -32602, message: "Expected an arguments object.")
            }
            do {
                let result = try service.run(operation, arguments: arguments)
                return success(id, result: toolResult(result, isError: false))
            } catch {
                return success(id, result: toolResult(automationFailure(error), isError: true))
            }
        default: return failure(id, code: -32601, message: "Unknown method.")
        }
    }

    private func toolResult(_ result: JSONValue, isError: Bool) -> JSONValue {
        var payload: [String: JSONValue] = [
            "isError": .bool(isError),
            "content": .array([.object(["type": .string("text"), "text": .string(JSONWriter.string(from: result))])])
        ]
        if let negotiatedVersion, negotiatedVersion >= "2025-06-18", case .object = result {
            payload["structuredContent"] = result
        }
        return .object(payload)
    }

    private func failure(_ id: JSONValue, code: Int, message: String) -> JSONValue {
        .object(["jsonrpc": .string("2.0"), "id": id,
                 "error": .object(["code": .number(Double(code)), "message": .string(message)])])
    }

    private func success(_ id: JSONValue, result: JSONValue) -> JSONValue {
        .object(["jsonrpc": .string("2.0"), "id": id, "result": result])
    }
}

func automationFailure(_ error: Error) -> JSONValue {
    var issue: [String: JSONValue] = [
        "code": .string((error as? AutomationError)?.code ?? "operation_failed"),
        "message": .string(error.localizedDescription)
    ]
    if let diagnostic = error as? MermaidDiagnostic {
        issue["code"] = .string("invalid_mermaid")
        issue["line"] = .number(Double(diagnostic.line))
        issue["offset"] = .number(Double(diagnostic.range.location))
        issue["length"] = .number(Double(diagnostic.range.length))
    }
    return .object(["error": .object(issue)])
}

func runJSON(_ name: String) -> Never {
    let output: JSONValue
    let status: Int32
    do {
        guard let operation = FlowrrAutomation.Operation(rawValue: name) else {
            throw AutomationError("invalid_operation", "Unknown operation '\(name)'.")
        }
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let arguments = input.isEmpty ? [:] : try JSONDecoder().decode(FlowrrAutomation.Arguments.self, from: input)
        output = try AutomationService().run(operation, arguments: arguments)
        status = 0
    } catch {
        output = automationFailure(error)
        status = 1
    }
    print(JSONWriter.string(from: output))
    exit(status)
}
