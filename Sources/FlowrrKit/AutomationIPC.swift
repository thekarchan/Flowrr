import CoreFoundation
import CryptoKit
import Foundation

/// Same-login, local document transactions. Names are derived from canonical document paths
/// so the client can detect more than one application instance holding the same document.
public enum AutomationIPC {
    public struct Request: Codable {
        public let operation: FlowrrAutomation.Operation
        public let arguments: FlowrrAutomation.Arguments

        public init(operation: FlowrrAutomation.Operation, arguments: FlowrrAutomation.Arguments) {
            self.operation = operation
            self.arguments = arguments
        }
    }

    public struct Response: Codable {
        public let result: JSONValue?
        public let code: String?
        public let message: String?

        public init(result: JSONValue) {
            self.result = result
            code = nil
            message = nil
        }

        public init(error: Error) {
            result = nil
            code = (error as? AutomationError)?.code ?? "operation_failed"
            message = error.localizedDescription
        }

        public func value() throws -> JSONValue {
            if let result { return result }
            throw AutomationError(code ?? "operation_failed", message ?? "Operation failed.")
        }
    }

    public static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func name(for url: URL) -> CFString {
        let path = canonical(url).path
        let key = SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return "app.flowrr.document.\(getuid()).\(key)" as CFString
    }

    public static func isListening(at url: URL) -> Bool {
        CFMessagePortCreateRemote(nil, name(for: url)) != nil
    }

    public static func message(to url: URL, request: Request) throws -> Response? {
        guard let port = CFMessagePortCreateRemote(nil, name(for: url)) else { return nil }
        let input = try JSONEncoder().encode(request) as CFData
        var output: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(port, 1, input, 2, 8, CFRunLoopMode.defaultMode.rawValue, &output)
        guard status == kCFMessagePortSuccess, let data = output?.takeRetainedValue() else {
            throw AutomationError("document_busy", "The document window did not confirm the transaction. Read its revision before retrying.")
        }
        return try JSONDecoder().decode(Response.self, from: data as Data)
    }

    public final class Listener {
        private var port: CFMessagePort?
        private var source: CFRunLoopSource?
        private let handler: (Request) throws -> JSONValue

        public init(url: URL, handler: @escaping (Request) throws -> JSONValue) throws {
            self.handler = handler
            var context = CFMessagePortContext(version: 0,
                                               info: Unmanaged.passUnretained(self).toOpaque(),
                                               retain: nil, release: nil, copyDescription: nil)
            var nameAlreadyRegistered = DarwinBoolean(false)
            guard let port = CFMessagePortCreateLocal(nil, AutomationIPC.name(for: url), { _, _, data, info in
                guard let data, let info else { return nil }
                let listener = Unmanaged<Listener>.fromOpaque(info).takeUnretainedValue()
                let reply: Response
                do {
                    let request = try JSONDecoder().decode(Request.self, from: data as Data)
                    reply = Response(result: try listener.handler(request))
                } catch {
                    reply = Response(error: error)
                }
                guard let encoded = try? JSONEncoder().encode(reply) else { return nil }
                return Unmanaged.passRetained(encoded as CFData)
            }, &context, &nameAlreadyRegistered), !nameAlreadyRegistered.boolValue,
            let source = CFMessagePortCreateRunLoopSource(nil, port, 0) else {
                throw AutomationError("document_busy", "This document is already registered by another Flowrr window.")
            }
            self.port = port
            self.source = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        deinit {
            if let source { CFRunLoopSourceInvalidate(source) }
            if let port { CFMessagePortInvalidate(port) }
        }
    }
}

