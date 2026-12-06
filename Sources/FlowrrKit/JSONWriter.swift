import Foundation

/// 确定性的 JSON 输出器：2 空格缩进、键序字典序、`": "` 分隔、UTF-8 原样。
///
/// 不用 `JSONEncoder.prettyPrinted` 的原因：Apple 的输出是 `"key" : value`（冒号前有空格），
/// 且浮点格式不受控。格式规范要求固定的字节形态，才能让 Git diff 稳定。
public enum JSONWriter {
    public static func string(from value: JSONValue) -> String {
        var output = ""
        render(value, depth: 0, into: &output)
        return output
    }

    private static func render(_ value: JSONValue, depth: Int, into output: inout String) {
        let pad = String(repeating: "  ", count: depth)
        let innerPad = String(repeating: "  ", count: depth + 1)

        switch value {
        case .null:
            output += "null"
        case .bool(let flag):
            output += flag ? "true" : "false"
        case .number(let number):
            if number == number.rounded(), abs(number) < 1e15 {
                output += String(Int(number))
            } else {
                output += String(number)
            }
        case .decimal(let number):
            output += number.description
        case .string(let text):
            output += escape(text)
        case .array(let items):
            if items.isEmpty {
                output += "[]"
                return
            }
            output += "[\n"
            for (index, item) in items.enumerated() {
                output += innerPad
                render(item, depth: depth + 1, into: &output)
                output += index == items.count - 1 ? "\n" : ",\n"
            }
            output += pad + "]"
        case .object(let dictionary):
            if dictionary.isEmpty {
                output += "{}"
                return
            }
            output += "{\n"
            let keys = dictionary.keys.sorted()
            for (index, key) in keys.enumerated() {
                output += innerPad + escape(key) + ": "
                render(dictionary[key] ?? .null, depth: depth + 1, into: &output)
                output += index == keys.count - 1 ? "\n" : ",\n"
            }
            output += pad + "}"
        }
    }

    private static func escape(_ text: String) -> String {
        var output = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output + "\""
    }
}
