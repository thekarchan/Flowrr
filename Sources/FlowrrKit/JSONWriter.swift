import Foundation

/// 确定性的 JSON 输出器：2 空格缩进、键序字典序、`": "` 分隔、UTF-8 原样。
///
/// 不用 `JSONEncoder.prettyPrinted` 的原因：Apple 的输出是 `"key" : value`（冒号前有空格），
/// 且浮点格式不受控。格式规范要求固定的字节形态，才能让 Git diff 稳定。
public enum JSONWriter {
    public static func string(from value: JSONValue) -> String {
        var writer = Buffer()
        writer.write(value, depth: 0)
        return String(decoding: writer.bytes, as: UTF8.self)
    }

    static func encode(_ document: FlowDocument) -> Data {
        var writer = Buffer(capacity: max(256, document.graph.nodes.count * 320 + document.graph.edges.count * 180))
        writer.writeDocument(document)
        writer.bytes.append(0x0A) // trailing newline
        return Data(writer.bytes)
    }

    static func encodeView(_ view: ViewState) -> Data {
        let clamped = view.clamped()
        var writer = Buffer(capacity: 96)
        writer.writeViewState(clamped)
        writer.bytes.append(0x0A)
        return Data(writer.bytes)
    }

    private struct Buffer {
        var bytes: [UInt8]

        private static let spaces: [UInt8] = Array(repeating: 0x20, count: 128)
        private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

        init(capacity: Int = 256) {
            bytes = []
            bytes.reserveCapacity(capacity)
        }

        @inline(__always)
        mutating func append(_ ascii: StaticString) {
            ascii.withUTF8Buffer { bytes.append(contentsOf: $0) }
        }

        @inline(__always)
        mutating func append(_ string: String) {
            var s = string
            s.withUTF8 { bytes.append(contentsOf: $0) }
        }

        @inline(__always)
        mutating func appendIndent(_ depth: Int) {
            let count = depth &* 2
            if count == 0 { return }
            if count <= Self.spaces.count {
                bytes.append(contentsOf: Self.spaces[0..<count])
            } else {
                bytes.append(contentsOf: repeatElement(UInt8(0x20), count: count))
            }
        }

        @inline(__always)
        mutating func appendInt(_ value: Int64) {
            if value == 0 {
                bytes.append(0x30)
                return
            }
            if value < 0 {
                bytes.append(0x2D)
                // Handle Int64.min safely via UInt64
                appendUInt(UInt64(bitPattern: 0 &- value))
            } else {
                appendUInt(UInt64(value))
            }
        }

        @inline(__always)
        private mutating func appendUInt(_ value: UInt64) {
            var v = value
            var buf: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                      UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                      UInt8, UInt8, UInt8, UInt8) = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
            var len = 0
            withUnsafeMutableBytes(of: &buf) { ptr in
                let p = ptr.bindMemory(to: UInt8.self)
                while v > 0 {
                    p[len] = UInt8(0x30 &+ (v % 10))
                    v /= 10
                    len &+= 1
                }
                var i = len &- 1
                while i >= 0 {
                    bytes.append(p[i])
                    i &-= 1
                }
            }
        }

        @inline(__always)
        mutating func appendNumber(_ number: Double) {
            if number == number.rounded(), abs(number) < 1e15 {
                appendInt(Int64(number))
            } else {
                append(String(number))
            }
        }

        mutating func appendEscapedString(_ text: String) {
            bytes.append(0x22) // "
            var s = text
            s.withUTF8 { utf8 in
                var cleanStart = 0
                let count = utf8.count
                var i = 0
                while i < count {
                    let b = utf8[i]
                    if b == 0x22 || b == 0x5C || b < 0x20 {
                        if i > cleanStart {
                            bytes.append(contentsOf: utf8[cleanStart..<i])
                        }
                        switch b {
                        case 0x22: bytes.append(0x5C); bytes.append(0x22) // \"
                        case 0x5C: bytes.append(0x5C); bytes.append(0x5C) // \\
                        case 0x0A: bytes.append(0x5C); bytes.append(0x6E) // \n
                        case 0x0D: bytes.append(0x5C); bytes.append(0x72) // \r
                        case 0x09: bytes.append(0x5C); bytes.append(0x74) // \t
                        default:
                            bytes.append(0x5C); bytes.append(0x75) // \u00xx
                            bytes.append(0x30); bytes.append(0x30)
                            bytes.append(Self.hexDigits[Int(b >> 4)])
                            bytes.append(Self.hexDigits[Int(b & 0x0F)])
                        }
                        cleanStart = i &+ 1
                    }
                    i &+= 1
                }
                if cleanStart < count {
                    bytes.append(contentsOf: utf8[cleanStart..<count])
                }
            }
            bytes.append(0x22) // "
        }

        mutating func write(_ value: JSONValue, depth: Int) {
            switch value {
            case .null:
                append("null")
            case .bool(let flag):
                append(flag ? "true" : "false")
            case .number(let number):
                appendNumber(number)
            case .decimal(let number):
                append(number.description)
            case .string(let text):
                appendEscapedString(text)
            case .array(let items):
                if items.isEmpty {
                    append("[]")
                    return
                }
                append("[\n")
                let childDepth = depth &+ 1
                let lastIndex = items.count &- 1
                for i in 0..<items.count {
                    appendIndent(childDepth)
                    write(items[i], depth: childDepth)
                    if i < lastIndex { bytes.append(0x2C) }
                    bytes.append(0x0A)
                }
                appendIndent(depth)
                bytes.append(0x5D) // ]
            case .object(let dictionary):
                writeObject(dictionary, depth: depth)
            }
        }

        mutating func writeObject(_ dictionary: [String: JSONValue], depth: Int) {
            if dictionary.isEmpty {
                append("{}")
                return
            }
            append("{\n")
            let childDepth = depth &+ 1
            let keys = dictionary.keys.sorted()
            let lastIndex = keys.count &- 1
            for i in 0..<keys.count {
                let key = keys[i]
                appendIndent(childDepth)
                appendEscapedString(key)
                append(": ")
                write(dictionary[key] ?? .null, depth: childDepth)
                if i < lastIndex { bytes.append(0x2C) }
                bytes.append(0x0A)
            }
            appendIndent(depth)
            bytes.append(0x7D) // }
        }

        mutating func writeStringDictionary(_ dictionary: [String: String], depth: Int) {
            if dictionary.isEmpty {
                append("{}")
                return
            }
            append("{\n")
            let childDepth = depth &+ 1
            let keys = dictionary.keys.sorted()
            let lastIndex = keys.count &- 1
            for i in 0..<keys.count {
                let key = keys[i]
                appendIndent(childDepth)
                appendEscapedString(key)
                append(": ")
                appendEscapedString(dictionary[key] ?? "")
                if i < lastIndex { bytes.append(0x2C) }
                bytes.append(0x0A)
            }
            appendIndent(depth)
            bytes.append(0x7D)
        }

        mutating func writeStringArray(_ items: [String], depth: Int) {
            if items.isEmpty {
                append("[]")
                return
            }
            append("[\n")
            let childDepth = depth &+ 1
            let lastIndex = items.count &- 1
            for i in 0..<items.count {
                appendIndent(childDepth)
                appendEscapedString(items[i])
                if i < lastIndex { bytes.append(0x2C) }
                bytes.append(0x0A)
            }
            appendIndent(depth)
            bytes.append(0x5D)
        }

        // MARK: - Direct Canonical FlowDocument & ViewState Encoding

        /// Emits a JSON object merging sorted known fields with optional sorted unknown fields.
        private mutating func writeMergedObject(
            depth: Int,
            unknown: [String: JSONValue]?,
            knownKeys: Set<String>?,
            emitKnown: (inout Buffer, Int, inout Bool, inout ArraySlice<(String, JSONValue)>) -> Void
        ) {
            let extra: [(String, JSONValue)]
            if let unknown, !unknown.isEmpty {
                if let knownKeys {
                    extra = unknown.filter { !knownKeys.contains($0.key) }.sorted { $0.key < $1.key }
                } else {
                    extra = unknown.sorted { $0.key < $1.key }
                }
            } else {
                extra = []
            }
            var extraSlice = extra[...]
            let childDepth = depth &+ 1
            append("{\n")
            var hasEmitted = false
            emitKnown(&self, childDepth, &hasEmitted, &extraSlice)
            while let (k, v) = extraSlice.first {
                extraSlice = extraSlice.dropFirst()
                writeFieldHeader(k, depth: childDepth, hasEmitted: &hasEmitted)
                write(v, depth: childDepth)
            }
            if !hasEmitted {
                // Empty object: rewind "{\n" to "{}"
                bytes.removeLast()
                bytes.append(0x7D)
                return
            }
            bytes.append(0x0A)
            appendIndent(depth)
            bytes.append(0x7D)
        }

        @inline(__always)
        private mutating func writeFieldHeader(_ key: String, depth: Int, hasEmitted: inout Bool) {
            if hasEmitted {
                bytes.append(0x2C)
                bytes.append(0x0A)
            }
            hasEmitted = true
            appendIndent(depth)
            appendEscapedString(key)
            append(": ")
        }

        @inline(__always)
        private mutating func flushUnknownBefore(
            _ key: String,
            depth: Int,
            hasEmitted: inout Bool,
            extra: inout ArraySlice<(String, JSONValue)>
        ) {
            while let (uk, uv) = extra.first, uk < key {
                extra = extra.dropFirst()
                writeFieldHeader(uk, depth: depth, hasEmitted: &hasEmitted)
                write(uv, depth: depth)
            }
        }

        @inline(__always)
        private mutating func beginKnownField(
            _ key: String,
            depth: Int,
            hasEmitted: inout Bool,
            extra: inout ArraySlice<(String, JSONValue)>
        ) {
            if !extra.isEmpty {
                flushUnknownBefore(key, depth: depth, hasEmitted: &hasEmitted, extra: &extra)
            }
            writeFieldHeader(key, depth: depth, hasEmitted: &hasEmitted)
        }

        mutating func writeViewState(_ view: ViewState) {
            append("{\n  \"pan\": {\n    \"x\": ")
            appendNumber(view.pan.x)
            append(",\n    \"y\": ")
            appendNumber(view.pan.y)
            append("\n  },\n  \"zoom\": ")
            appendNumber(view.zoom)
            append("\n}")
        }

        mutating func writeDocument(_ doc: FlowDocument) {
            let unknown = doc.unknownFields
            let hasUnknown = !unknown.isEmpty
            let knownRoot: Set<String>? = hasUnknown
                ? ["version", "id", "meta", "themeId", "layout", "graph", "presentation", "import", "ext"]
                : nil
            writeMergedObject(depth: 0, unknown: hasUnknown ? unknown : nil, knownKeys: knownRoot) { buf, d, emitted, extra in
                buf.beginKnownField("ext", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.writeObject(doc.ext, depth: d)

                buf.beginKnownField("graph", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.writeGraph(doc.graph, depth: d, unknown: unknown["graph"]?.objectValue)

                buf.beginKnownField("id", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendEscapedString(doc.id.uuidString)

                if let importInfo = doc.importInfo {
                    buf.beginKnownField("import", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.writeImportInfo(importInfo, depth: d, unknown: unknown["import"]?.objectValue)
                }

                if let layout = doc.layout {
                    buf.beginKnownField("layout", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.writeLayout(layout, depth: d, unknown: unknown["layout"]?.objectValue)
                }

                if let meta = doc.meta {
                    buf.beginKnownField("meta", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.writeMeta(meta, depth: d, unknown: unknown["meta"]?.objectValue)
                }

                if let presentation = doc.presentation {
                    buf.beginKnownField("presentation", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.writePresentation(presentation, depth: d, unknown: unknown["presentation"]?.objectValue)
                }

                buf.beginKnownField("themeId", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendEscapedString(doc.themeId.rawValue)

                buf.beginKnownField("version", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendInt(Int64(doc.version))
            }
        }

        private mutating func writeMeta(_ meta: Meta, depth: Int, unknown: [String: JSONValue]?) {
            let known: Set<String>? = (unknown?.isEmpty == false) ? ["title", "createdAt"] : nil
            writeMergedObject(depth: depth, unknown: unknown, knownKeys: known) { buf, d, emitted, extra in
                if let createdAt = meta.createdAt {
                    buf.beginKnownField("createdAt", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(createdAt)
                }
                if let title = meta.title {
                    buf.beginKnownField("title", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(title)
                }
            }
        }

        private mutating func writeLayout(_ layout: LayoutSpec, depth: Int, unknown: [String: JSONValue]?) {
            let known: Set<String>? = (unknown?.isEmpty == false) ? ["engine", "direction", "spacing"] : nil
            writeMergedObject(depth: depth, unknown: unknown, knownKeys: known) { buf, d, emitted, extra in
                if let direction = layout.direction {
                    buf.beginKnownField("direction", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(direction.rawValue)
                }
                if let engine = layout.engine {
                    buf.beginKnownField("engine", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(engine.rawValue)
                }
                if let spacing = layout.spacing {
                    buf.beginKnownField("spacing", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendNumber(spacing)
                }
            }
        }

        private mutating func writePresentation(_ pres: Presentation, depth: Int, unknown: [String: JSONValue]?) {
            let known: Set<String>? = (unknown?.isEmpty == false) ? ["order", "notes"] : nil
            writeMergedObject(depth: depth, unknown: unknown, knownKeys: known) { buf, d, emitted, extra in
                if let notes = pres.notes {
                    buf.beginKnownField("notes", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.writeStringDictionary(notes, depth: d)
                }
                if let order = pres.order {
                    buf.beginKnownField("order", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.writeStringArray(order, depth: d)
                }
            }
        }

        private mutating func writeImportInfo(_ info: ImportInfo, depth: Int, unknown: [String: JSONValue]?) {
            let known: Set<String>? = (unknown?.isEmpty == false) ? ["format", "sourceName", "asset"] : nil
            writeMergedObject(depth: depth, unknown: unknown, knownKeys: known) { buf, d, emitted, extra in
                if let asset = info.asset {
                    buf.beginKnownField("asset", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(asset)
                }
                buf.beginKnownField("format", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendEscapedString(info.format)
                if let sourceName = info.sourceName {
                    buf.beginKnownField("sourceName", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(sourceName)
                }
            }
        }

        private mutating func writeGraph(_ graph: Graph, depth: Int, unknown: [String: JSONValue]?) {
            let known: Set<String>? = (unknown?.isEmpty == false) ? ["nodes", "edges", "groups"] : nil
            let edgeUnknowns = unknown?["edges"]?.objectValue
            let groupUnknowns = unknown?["groups"]?.objectValue
            let nodeUnknowns = unknown?["nodes"]?.objectValue

            writeMergedObject(depth: depth, unknown: unknown, knownKeys: known) { buf, d, emitted, extra in
                buf.beginKnownField("edges", depth: d, hasEmitted: &emitted, extra: &extra)
                if graph.edges.isEmpty {
                    buf.append("[]")
                } else {
                    buf.append("[\n")
                    let itemDepth = d &+ 1
                    let last = graph.edges.count &- 1
                    for i in 0..<graph.edges.count {
                        let edge = graph.edges[i]
                        buf.appendIndent(itemDepth)
                        buf.writeEdge(edge, depth: itemDepth, unknown: edgeUnknowns?[edge.id]?.objectValue)
                        if i < last { buf.bytes.append(0x2C) }
                        buf.bytes.append(0x0A)
                    }
                    buf.appendIndent(d)
                    buf.bytes.append(0x5D)
                }

                buf.beginKnownField("groups", depth: d, hasEmitted: &emitted, extra: &extra)
                if graph.groups.isEmpty {
                    buf.append("[]")
                } else {
                    buf.append("[\n")
                    let itemDepth = d &+ 1
                    let last = graph.groups.count &- 1
                    for i in 0..<graph.groups.count {
                        let group = graph.groups[i]
                        buf.appendIndent(itemDepth)
                        buf.writeGroup(group, depth: itemDepth, unknown: groupUnknowns?[group.id]?.objectValue)
                        if i < last { buf.bytes.append(0x2C) }
                        buf.bytes.append(0x0A)
                    }
                    buf.appendIndent(d)
                    buf.bytes.append(0x5D)
                }

                buf.beginKnownField("nodes", depth: d, hasEmitted: &emitted, extra: &extra)
                if graph.nodes.isEmpty {
                    buf.append("[]")
                } else {
                    buf.append("[\n")
                    let itemDepth = d &+ 1
                    let last = graph.nodes.count &- 1
                    for i in 0..<graph.nodes.count {
                        let node = graph.nodes[i]
                        buf.appendIndent(itemDepth)
                        buf.writeNode(node, depth: itemDepth, unknown: nodeUnknowns?[node.id]?.objectValue)
                        if i < last { buf.bytes.append(0x2C) }
                        buf.bytes.append(0x0A)
                    }
                    buf.appendIndent(d)
                    buf.bytes.append(0x5D)
                }
            }
        }

        private mutating func writeNode(_ node: Node, depth: Int, unknown: [String: JSONValue]?) {
            let known: Set<String>? = (unknown?.isEmpty == false)
                ? ["id", "type", "shape", "text", "pos", "size", "widthMode", "parent", "pinned", "style", "meta"]
                : nil
            let pos = node.pos.quantized()
            let size = node.size.quantized()
            writeMergedObject(depth: depth, unknown: unknown, knownKeys: known) { buf, d, emitted, extra in
                buf.beginKnownField("id", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendEscapedString(node.id)

                if let meta = node.meta {
                    buf.beginKnownField("meta", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.writeObject(meta, depth: d)
                }
                if let parent = node.parent {
                    buf.beginKnownField("parent", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(parent)
                }
                if let pinned = node.pinned {
                    buf.beginKnownField("pinned", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.append(pinned ? "true" : "false")
                }

                buf.beginKnownField("pos", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.append("{\n")
                buf.appendIndent(d &+ 1); buf.append("\"x\": "); buf.appendNumber(pos.x); buf.append(",\n")
                buf.appendIndent(d &+ 1); buf.append("\"y\": "); buf.appendNumber(pos.y); buf.bytes.append(0x0A)
                buf.appendIndent(d); buf.bytes.append(0x7D)

                if let shape = node.legacyShape {
                    buf.beginKnownField("shape", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(shape.rawValue)
                }

                buf.beginKnownField("size", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.append("{\n")
                buf.appendIndent(d &+ 1); buf.append("\"h\": "); buf.appendNumber(size.h); buf.append(",\n")
                buf.appendIndent(d &+ 1); buf.append("\"w\": "); buf.appendNumber(size.w); buf.bytes.append(0x0A)
                buf.appendIndent(d); buf.bytes.append(0x7D)

                if let style = node.style {
                    buf.beginKnownField("style", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.writeObject(style, depth: d)
                }

                buf.beginKnownField("text", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendEscapedString(node.text)

                buf.beginKnownField("type", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendEscapedString(node.type.rawValue)

                if let widthMode = node.widthMode {
                    buf.beginKnownField("widthMode", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(widthMode.rawValue)
                }
            }
        }

        private mutating func writeEdge(_ edge: Edge, depth: Int, unknown: [String: JSONValue]?) {
            let known: Set<String>? = (unknown?.isEmpty == false)
                ? ["id", "from", "to", "label", "kind", "arrow", "style"]
                : nil
            writeMergedObject(depth: depth, unknown: unknown, knownKeys: known) { buf, d, emitted, extra in
                if let arrow = edge.arrow {
                    buf.beginKnownField("arrow", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(arrow.rawValue)
                }

                buf.beginKnownField("from", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.writeEndpoint(edge.from, depth: d, unknown: unknown?["from"]?.objectValue)

                buf.beginKnownField("id", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendEscapedString(edge.id)

                if let kind = edge.kind {
                    buf.beginKnownField("kind", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(kind.rawValue)
                }
                if let label = edge.label {
                    buf.beginKnownField("label", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(label)
                }
                if let style = edge.style {
                    buf.beginKnownField("style", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.writeObject(style, depth: d)
                }

                buf.beginKnownField("to", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.writeEndpoint(edge.to, depth: d, unknown: unknown?["to"]?.objectValue)
            }
        }

        private mutating func writeEndpoint(_ ep: Endpoint, depth: Int, unknown: [String: JSONValue]?) {
            let known: Set<String>? = (unknown?.isEmpty == false) ? ["node", "port"] : nil
            writeMergedObject(depth: depth, unknown: unknown, knownKeys: known) { buf, d, emitted, extra in
                buf.beginKnownField("node", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendEscapedString(ep.node)
                if let port = ep.port {
                    buf.beginKnownField("port", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(port.rawValue)
                }
            }
        }

        private mutating func writeGroup(_ group: Group, depth: Int, unknown: [String: JSONValue]?) {
            let known: Set<String>? = (unknown?.isEmpty == false)
                ? ["id", "kind", "title", "children", "bounds"]
                : nil
            writeMergedObject(depth: depth, unknown: unknown, knownKeys: known) { buf, d, emitted, extra in
                if let bounds = group.bounds?.quantized() {
                    buf.beginKnownField("bounds", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.append("{\n")
                    buf.appendIndent(d &+ 1); buf.append("\"h\": "); buf.appendNumber(bounds.h); buf.append(",\n")
                    buf.appendIndent(d &+ 1); buf.append("\"w\": "); buf.appendNumber(bounds.w); buf.append(",\n")
                    buf.appendIndent(d &+ 1); buf.append("\"x\": "); buf.appendNumber(bounds.x); buf.append(",\n")
                    buf.appendIndent(d &+ 1); buf.append("\"y\": "); buf.appendNumber(bounds.y); buf.bytes.append(0x0A)
                    buf.appendIndent(d); buf.bytes.append(0x7D)
                }

                buf.beginKnownField("children", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.writeStringArray(group.children, depth: d)

                buf.beginKnownField("id", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendEscapedString(group.id)

                buf.beginKnownField("kind", depth: d, hasEmitted: &emitted, extra: &extra)
                buf.appendEscapedString(group.kind.rawValue)

                if let title = group.title {
                    buf.beginKnownField("title", depth: d, hasEmitted: &emitted, extra: &extra)
                    buf.appendEscapedString(title)
                }
            }
        }
    }
}
