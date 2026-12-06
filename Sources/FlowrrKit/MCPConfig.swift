import Foundation

/// 生成用于 AI 客户端接入 Flowrr 本地 MCP 服务的配置与命令。
public enum MCPConfiguration {
    public static let rootStorageKey = "mcpWorkspaceRoot"

    public static func defaultRootPath() -> String {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path
            ?? NSHomeDirectory()
    }

    public static func commandPath(for bundleURL: URL = Bundle.main.bundleURL) -> String {
        bundleURL.appendingPathComponent("Contents/MacOS/flowrrctl").path
    }

    public static func configJSON(commandPath: String, rootPath: String) -> String {
        let payload: [String: Any] = [
            "mcpServers": [
                "flowrr": [
                    "command": commandPath,
                    "args": ["mcp", "--root", rootPath]
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    public static func cliCommand(commandPath: String, rootPath: String) -> String {
        "\(shellQuoted(commandPath)) mcp --root \(shellQuoted(rootPath))"
    }

    private static func shellQuoted(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }
}
