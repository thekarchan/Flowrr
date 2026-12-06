import XCTest
@testable import FlowrrKit

final class MCPConfigTests: XCTestCase {
    func testConfigJSONProducesValidMCPServersPayload() throws {
        let command = "/Applications/Flowrr.app/Contents/MacOS/flowrrctl"
        let root = "/Users/tester/My Diagrams"
        let json = MCPConfiguration.configJSON(commandPath: command, rootPath: root)

        let data = try XCTUnwrap(json.data(using: .utf8))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let servers = try XCTUnwrap(object["mcpServers"] as? [String: Any])
        let flowrr = try XCTUnwrap(servers["flowrr"] as? [String: Any])
        XCTAssertEqual(flowrr["command"] as? String, command)
        XCTAssertEqual(flowrr["args"] as? [String], ["mcp", "--root", root])
    }

    func testCommandPathResolvesInsideAppBundle() {
        let appURL = URL(fileURLWithPath: "/Applications/Flowrr.app")
        XCTAssertEqual(
            MCPConfiguration.commandPath(for: appURL),
            "/Applications/Flowrr.app/Contents/MacOS/flowrrctl"
        )
    }

    func testCLICommandQuotesPathsWithSpaces() {
        let cmd = MCPConfiguration.cliCommand(
            commandPath: "/Applications/Flowrr.app/Contents/MacOS/flowrrctl",
            rootPath: "/Users/tester/My Docs"
        )
        XCTAssertEqual(
            cmd,
            "'/Applications/Flowrr.app/Contents/MacOS/flowrrctl' mcp --root '/Users/tester/My Docs'"
        )
    }
}
