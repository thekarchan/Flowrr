import Foundation

/// The saved source is an existing v1 extension. Its edge order associates unmarked Mermaid
/// connectors with native identities; the graph remains authoritative.
public struct MermaidCode: Equatable {
    fileprivate static let key = "app.flowrr.mermaid"
    public let text: String
    public let edgeIDs: [String]

    public static func hasSavedSource(in document: FlowDocument) -> Bool {
        document.ext[key] != nil
    }

    public static func generated(for document: FlowDocument) -> Self {
        Self(text: MermaidExporter.mermaid(document: document), edgeIDs: document.graph.edges.map(\.id))
    }

    public init(document: FlowDocument) {
        if case .object(let values) = document.ext[Self.key],
           let text = values["source"]?.stringValue,
           case .array(let ids) = values["edges"] {
            self.text = text
            edgeIDs = ids.compactMap(\.stringValue)
        } else {
            text = MermaidExporter.mermaid(document: document)
            edgeIDs = document.graph.edges.map(\.id)
        }
    }

    private init(text: String, edgeIDs: [String]) {
        self.text = text
        self.edgeIDs = edgeIDs
    }

    public func install(in document: inout FlowDocument) {
        document.ext[Self.key] = .object([
            "source": .string(text), "edges": .array(edgeIDs.map(JSONValue.string))
        ])
    }

    /// Apply only semantic differences, preserving geometry and attributes absent from Mermaid.
    public static func applying(_ text: String, parsed: MermaidSource, to original: FlowDocument,
                                previous: MermaidSource? = nil) throws -> FlowDocument {
        // Fast path: single-node label edit with unchanged graph topology (avoids full Mermaid export when `previous` is provided).
        if let oldSource = previous,
           oldSource.direction == parsed.direction,
           oldSource.graph.nodes.count == parsed.graph.nodes.count,
           oldSource.graph.edges.count == parsed.graph.edges.count,
           oldSource.graph.groups.count == parsed.graph.groups.count,
           oldSource.explicitEdges == parsed.explicitEdges,
           oldSource.graph.edges == parsed.graph.edges,
           oldSource.graph.groups == parsed.graph.groups {
            let savedEdgeIDs: [String]
            if case .object(let values) = original.ext[Self.key],
               case .array(let ids) = values["edges"] {
                savedEdgeIDs = ids.compactMap(\.stringValue)
            } else {
                savedEdgeIDs = original.graph.edges.map(\.id)
            }
            if savedEdgeIDs.count == parsed.graph.edges.count {
                var changedIndex: Int?
                var onlyOneTextEdit = true
                let oldNodesArr = oldSource.graph.nodes
                let newNodesArr = parsed.graph.nodes
                for i in 0..<oldNodesArr.count {
                    let a = oldNodesArr[i]
                    let b = newNodesArr[i]
                    if a.id != b.id || a.shape != b.shape || a.parent != b.parent || a.style != b.style || a.type != b.type {
                        onlyOneTextEdit = false
                        break
                    }
                    if a.text != b.text {
                        if changedIndex != nil {
                            onlyOneTextEdit = false
                            break
                        }
                        changedIndex = i
                    }
                }
                if onlyOneTextEdit {
                    var document = original
                    if let idx = changedIndex {
                        let sourceID = newNodesArr[idx].id
                        if let nativeIdx = document.graph.nodes.firstIndex(where: { $0.id == sourceID }) {
                            document.graph.nodes[nativeIdx].text = newNodesArr[idx].text
                            MermaidCode(text: text, edgeIDs: savedEdgeIDs).install(in: &document)
                            return document
                        }
                    } else {
                        MermaidCode(text: text, edgeIDs: savedEdgeIDs).install(in: &document)
                        return document
                    }
                }
            }
        }

        let code = Self(document: original)
        let oldSource = try previous ?? MermaidSource.parse(code.text)

        let originalGraph = original.graph
        let oldNodes = oldSource.graph.nodesByID
        let nativeNodes = originalGraph.nodesByID
        let nativeGroups = Dictionary(originalGraph.groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let nativeEdges = Dictionary(originalGraph.edges.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let knownIDs = Dictionary(uniqueKeysWithValues: (Array(nativeNodes.keys) + Array(nativeGroups.keys) + Array(nativeEdges.keys))
            .map { (MermaidExporter.identifier($0), $0) })
        func nativeID(_ source: String) -> String { knownIDs[source] ?? source }

        var document = original
        if oldSource.direction != parsed.direction {
            var layout = document.layout ?? .manual
            layout.direction = parsed.direction
            document.layout = layout
        }
        var result = Graph()
        var newNodes: Set<String> = []
        for incoming in parsed.graph.nodes {
            let id = nativeID(incoming.id)
            if var existing = nativeNodes[id] {
                let old = oldNodes[incoming.id]
                if old?.text != incoming.text { existing.text = incoming.text }
                if old?.shape != incoming.shape {
                    existing.shape = incoming.shape
                    if let shape = incoming.shape, [.diamond, .preparation].contains(shape) {
                        existing.type = .decision
                    } else if existing.type == .decision {
                        existing.type = incoming.type
                    }
                }
                if old?.parent != incoming.parent { existing.parent = incoming.parent.map(nativeID) }
                let appearance = MermaidAppearance(style: incoming.style)
                if appearance != MermaidAppearance(style: old?.style) { appearance.install(in: &existing.style) }
                result.nodes.append(existing)
            } else {
                var node = incoming
                node.id = id
                node.parent = incoming.parent.map(nativeID)
                node.size = TextMeasurer.measure(text: node.text)
                newNodes.insert(id)
                result.nodes.append(node)
            }
        }

        struct EdgeKey: Hashable {
            let from: String
            let to: String
            let label: String?
        }
        let oldEdgeIDs = oldSource.graph.edges.indices.map { index in
            code.edgeIDs.indices.contains(index) ? code.edgeIDs[index] : nativeID(oldSource.graph.edges[index].id)
        }
        var matches = [String?](repeating: nil, count: parsed.graph.edges.count)
        var reserved = Set(result.nodes.map(\.id)).union(parsed.graph.groups.map { nativeID($0.id) })
        for index in parsed.explicitEdges.sorted() {
            let id = nativeID(parsed.graph.edges[index].id)
            guard reserved.insert(id).inserted else {
                let range = parsed.references.first { $0.object == .edge(index) }?.range ?? parsed.body
                throw MermaidDiagnostic(line: ((text as NSString).substring(to: range.location).enumeratedLines.last?.number ?? 1),
                                       range: range, message: "Edge ID ‘%@’ conflicts with another object.", arguments: [id])
            }
            matches[index] = id
        }
        for useLabel in [true, false] {
            func key(_ edge: Edge) -> EdgeKey {
                EdgeKey(from: edge.from.node, to: edge.to.node, label: useLabel ? edge.label : nil)
            }
            var available: [EdgeKey: [String]] = [:]
            for (index, edge) in oldSource.graph.edges.enumerated().reversed() where !reserved.contains(oldEdgeIDs[index]) {
                available[key(edge), default: []].append(oldEdgeIDs[index])
            }
            for (index, edge) in parsed.graph.edges.enumerated() where matches[index] == nil {
                let key = key(edge)
                if let id = available[key]?.popLast() {
                    reserved.insert(id)
                    matches[index] = id
                }
            }
        }
        let oldEdgeMap = Dictionary(zip(oldEdgeIDs, oldSource.graph.edges), uniquingKeysWith: { first, _ in first })
        var nextID = 1
        let historical = Set(originalGraph.edges.map(\.id))
        for (index, incoming) in parsed.graph.edges.enumerated() {
            let id: String
            if let match = matches[index] {
                id = match
            } else {
                while reserved.contains("m_edge\(nextID)") || historical.contains("m_edge\(nextID)") { nextID += 1 }
                id = "m_edge\(nextID)"
                reserved.insert(id)
            }
            var edge = nativeEdges[id] ?? incoming
            edge.id = id
            let from = nativeID(incoming.from.node)
            let to = nativeID(incoming.to.node)
            if edge.from.node != from { edge.from = Endpoint(node: from) }
            if edge.to.node != to { edge.to = Endpoint(node: to) }
            if let previous = oldEdgeMap[id] {
                if previous.label != incoming.label { edge.label = incoming.label }
                if previous.effectiveArrow != incoming.effectiveArrow { edge.arrow = incoming.arrow }
                if previous.ornament != incoming.ornament { edge.ornament = incoming.ornament }
                let appearance = MermaidAppearance(style: incoming.style)
                if appearance != MermaidAppearance(style: previous.style) { appearance.install(in: &edge.style) }
            }
            result.edges.append(edge)
        }
        let oldGroups = Dictionary(uniqueKeysWithValues: oldSource.graph.groups.map { ($0.id, $0) })
        for incoming in parsed.graph.groups {
            let id = nativeID(incoming.id)
            if var group = nativeGroups[id] {
                let previous = oldGroups[incoming.id]
                if previous?.title != incoming.title { group.title = incoming.title }
                if previous?.children != incoming.children { group.children = incoming.children.map(nativeID) }
                result.groups.append(group)
            } else {
                var group = incoming
                group.id = id
                group.children = group.children.map(nativeID)
                result.groups.append(group)
            }
        }

        func preserveOrder<T: Identifiable>(_ values: [T], original: [T]) -> [T] where T.ID == String {
            var remaining = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
            return original.compactMap { remaining.removeValue(forKey: $0.id) } + values.filter { remaining[$0.id] != nil }
        }
        let edgeOrder = result.edges.map(\.id)
        if !newNodes.isEmpty {
            if result.nodes.count == newNodes.count {
                let positions = parsed.positions(for: result)
                for index in result.nodes.indices {
                    if let position = positions[result.nodes[index].id] { result.nodes[index].pos = position }
                }
            } else {
                let fixed = result.nodes.filter { !newNodes.contains($0.id) }.map(\.rect.cgRect)
                let extent = fixed.reduce(CGRect.null) { $0.union($1) }
                let across = parsed.direction == .LR
                var offset = across ? extent.minY : extent.minX
                for index in result.nodes.indices where newNodes.contains(result.nodes[index].id) {
                    var node = result.nodes[index]
                    let x = parsed.reversedLayout ? extent.minX - node.size.w - 72 : extent.maxX + 72
                    let y = parsed.reversedLayout ? extent.minY - node.size.h - 72 : extent.maxY + 72
                    node.pos = (across ? Vec2(x: x, y: offset) : Vec2(x: offset, y: y)).quantized()
                    offset += (across ? node.size.h : node.size.w) + 36
                    result.nodes[index] = node
                }
            }
        }

        result.nodes = preserveOrder(result.nodes, original: originalGraph.nodes)
        result.edges = preserveOrder(result.edges, original: originalGraph.edges)
        result.groups = preserveOrder(result.groups, original: originalGraph.groups)
        GraphEdit(name: "Edit Mermaid", before: originalGraph, after: result).apply(to: &document)
        MermaidCode(text: text, edgeIDs: edgeOrder).install(in: &document)
        return document
    }

    public func references(in parsed: MermaidSource, document: FlowDocument) -> [(String, NSRange)] {
        let sourceIDs = document.graph.nodes.map(\.id) + document.graph.groups.map(\.id)
        let native = Dictionary(sourceIDs.map { (MermaidExporter.identifier($0), $0) }, uniquingKeysWith: { first, _ in first })
        return parsed.references.compactMap { reference in
            switch reference.object {
            case .node(let id), .group(let id): return (native[id] ?? id, reference.range)
            case .edge(let index):
                guard edgeIDs.indices.contains(index) else { return nil }
                return (edgeIDs[index], reference.range)
            }
        }
    }

    /// Patch the source at existing object ranges. Whole lines are rewritten only when a
    /// removed object was part of a compound statement.
    public static func updating(_ before: FlowDocument, to after: FlowDocument) throws -> MermaidCode? {
        try projecting(before, to: after)?.code
    }

    public static func projecting(_ before: FlowDocument, to after: FlowDocument, previous: MermaidSource? = nil)
        throws -> (code: MermaidCode, parsed: MermaidSource)? {
        let old = before.graph
        let new = after.graph
        guard old != new || before.layout?.direction != after.layout?.direction else { return nil }

        // Fast path: single-node text edit with unchanged topology, shape, parent, and style.
        if let parsed = previous,
           before.layout?.direction == after.layout?.direction,
           old.nodes.count == new.nodes.count,
           old.edges == new.edges,
           old.groups == new.groups {
            var changedIdx: Int?
            var onlyOneTextEdit = true
            for i in 0..<old.nodes.count {
                let a = old.nodes[i]
                let b = new.nodes[i]
                if a.id != b.id || a.effectiveShape != b.effectiveShape || a.parent != b.parent
                    || MermaidAppearance(style: a.style) != MermaidAppearance(style: b.style) {
                    onlyOneTextEdit = false
                    break
                }
                if a.text != b.text {
                    if changedIdx != nil {
                        onlyOneTextEdit = false
                        break
                    }
                    changedIdx = i
                }
            }
            if onlyOneTextEdit {
                guard let idx = changedIdx else { return nil }
                let node = new.nodes[idx]
                let source = Self(document: before)
                let srcID = MermaidExporter.identifier(node.id)
                var matchedRef: MermaidSource.Reference?
                var defCount = 0
                for ref in parsed.references {
                    if case .node(let refID) = ref.object, refID == srcID, ref.definition {
                        defCount += 1
                        if defCount > 1 { break }
                        matchedRef = ref
                    }
                }
                if defCount == 1, let ref = matchedRef, let labelRange = ref.label {
                    let original = source.text as NSString
                    let escaped = MermaidExporter.escape(node.text).replacingOccurrences(of: "'", with: "#39;")
                    let replacementText: String
                    if ref.jsonLabel {
                        replacementText = JSONWriter.string(from: .string(escaped))
                    } else {
                        let current = original.substring(with: labelRange)
                        let trimmed = current.trimmingCharacters(in: .whitespaces)
                        let quoted = (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
                            || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'"))
                        if quoted {
                            let quote = String(trimmed.prefix(1))
                            let suffix = current.reversed().prefix(while: \.isWhitespace).count
                            replacementText = String(current.prefix(while: \.isWhitespace)) + quote + escaped + quote + String(current.suffix(suffix))
                        } else if escaped.contains(where: { "[]{}()".contains($0) }) {
                            replacementText = "\"" + escaped + "\""
                        } else {
                            replacementText = escaped
                        }
                    }
                    let updated = original.replacingCharacters(in: labelRange, with: replacementText)
                    if updated == source.text { return nil }
                    let revised = try parsed.revising(source.text, to: updated)
                    return (MermaidCode(text: updated, edgeIDs: source.edgeIDs), revised)
                }
            }
        }

        let oldNodes = old.nodesByID
        let newNodes = new.nodesByID
        let oldEdges = Dictionary(uniqueKeysWithValues: old.edges.map { ($0.id, $0) })
        let newEdges = Dictionary(uniqueKeysWithValues: new.edges.map { ($0.id, $0) })
        let oldGroups = Dictionary(uniqueKeysWithValues: old.groups.map { ($0.id, $0) })
        let newGroups = Dictionary(uniqueKeysWithValues: new.groups.map { ($0.id, $0) })
        let changedNodes = Set(new.nodes.compactMap { node -> String? in
            guard let old = oldNodes[node.id], node.text != old.text || node.effectiveShape != old.effectiveShape
                    || node.parent != old.parent else { return nil }
            return node.id
        })
        let nodeStyleChanges = Set(new.nodes.compactMap { node -> String? in
            guard let old = oldNodes[node.id],
                  MermaidAppearance(style: node.style) != MermaidAppearance(style: old.style) else { return nil }
            return node.id
        })
        let changedEdges = Set(new.edges.compactMap { edge -> String? in
            guard let old = oldEdges[edge.id],
                  edge.from.node != old.from.node || edge.to.node != old.to.node || edge.effectiveArrow != old.effectiveArrow
                  || edge.label != old.label || edge.ornament != old.ornament
                  || MermaidAppearance(style: edge.style) != MermaidAppearance(style: old.style) else { return nil }
            return edge.id
        })
        let changedGroups = Set(new.groups.compactMap { group -> String? in
            guard let old = oldGroups[group.id], old.title != group.title || old.children != group.children else { return nil }
            return group.id
        })
        let removed = Set(oldNodes.keys).union(oldEdges.keys).union(oldGroups.keys)
            .subtracting(Set(newNodes.keys).union(newEdges.keys).union(newGroups.keys))
        let added = Set(newNodes.keys).union(newEdges.keys).union(newGroups.keys)
            .subtracting(Set(oldNodes.keys).union(oldEdges.keys).union(oldGroups.keys))
        let changedDirection = before.layout?.direction != after.layout?.direction
        guard !changedNodes.isEmpty || !changedEdges.isEmpty || !changedGroups.isEmpty || !nodeStyleChanges.isEmpty
                || !removed.isEmpty || !added.isEmpty || changedDirection else { return nil }
        let source = Self(document: before)
        let parsed = try previous ?? MermaidSource.parse(source.text)
        let nativeIDs = Dictionary(uniqueKeysWithValues: (Array(oldNodes.keys) + Array(oldGroups.keys) + Array(oldEdges.keys))
            .map { (MermaidExporter.identifier($0), $0) })
        func id(_ object: MermaidSource.Object) -> String {
            switch object {
            case .node(let key), .group(let key): return nativeIDs[key] ?? key
            case .edge(let index): return source.edgeIDs.indices.contains(index) ? source.edgeIDs[index] : parsed.graph.edges[index].id
            }
        }
        let original = source.text as NSString
        let replacement = NSMutableString(string: source.text)
        let newline = source.text.contains("\r\n") ? "\r\n" : "\n"
        let aliases = Dictionary((parsed.graph.nodes.map(\.id) + parsed.graph.groups.map(\.id)).map {
            (nativeIDs[$0] ?? $0, $0)
        }, uniquingKeysWith: { first, _ in first })
        func sourceID(_ id: String) -> String { aliases[id] ?? MermaidExporter.identifier(id) }

        var edits: [(NSRange, String)] = []
        var insertions: [Int: String] = [:]
        func add(_ line: String, before group: String?) {
            let location = group.flatMap { parsed.groupEnds[sourceID($0)] } ?? NSMaxRange(parsed.body)
            var prefix = ""
            if insertions[location] == nil, location > 0, original.character(at: location - 1) != 10,
               original.character(at: location - 1) != 13 { prefix = newline }
            insertions[location, default: ""] += prefix + line + newline
        }
        func parents(_ graph: Graph) -> [String: String] {
            Dictionary(graph.groups.flatMap { group in group.children.map { ($0, group.id) } },
                       uniquingKeysWith: { first, _ in first })
        }
        let oldParents = parents(old)
        let newParents = parents(new)
        var insertedGroups = Set(new.groups.compactMap { group -> String? in
            oldGroups[group.id] == nil || oldParents[group.id] != newParents[group.id] ? group.id : nil
        })
        var pending = Array(insertedGroups)
        while let group = pending.popLast() {
            for child in newGroups[group]?.children ?? [] where newGroups[child] != nil && insertedGroups.insert(child).inserted {
                pending.append(child)
            }
        }
        let deletedGroups = Set(oldGroups.keys).subtracting(newGroups.keys)
        let replacedGroups = deletedGroups.union(insertedGroups)
        let movedNodes = Set(new.nodes.compactMap { node -> String? in
            let oldParent = oldParents[node.id]
            if oldNodes[node.id] == nil { return nil }
            if oldParent != newParents[node.id] || oldParent.map(replacedGroups.contains) == true { return node.id }
            return nil
        })
        for reference in parsed.references {
            if case .group = reference.object, replacedGroups.contains(id(reference.object)) {
                edits.append((original.lineRange(for: reference.range), ""))
            }
        }
        for group in replacedGroups {
            if let end = parsed.groupEnds[sourceID(group)] {
                edits.append((original.lineRange(for: NSRange(location: end, length: 0)), ""))
            }
        }
        var insertedNodes: Set<String> = []
        func writeGroup(_ group: Group, depth: Int) -> [String] {
            let indent = String(repeating: "  ", count: depth)
            var lines = [indent + "subgraph " + MermaidExporter.groupTitle(group, sourceID: sourceID(group.id))]
            for child in group.children {
                if let nested = newGroups[child], insertedGroups.contains(child) {
                    lines += writeGroup(nested, depth: depth + 1)
                } else if let node = newNodes[child], insertedNodes.insert(child).inserted {
                    lines.append(indent + "  " + MermaidExporter.nodeLine(node, sourceID: sourceID(child)))
                }
            }
            lines.append(indent + "end")
            return lines
        }
        for group in new.groups where insertedGroups.contains(group.id) {
            let parent = newParents[group.id]
            if let parent, insertedGroups.contains(parent) { continue }
            let lines = writeGroup(group, depth: parent == nil ? 1 : 2)
            for line in lines { add(line, before: parent) }
        }

        var replacedStatements: [NSRange] = []
        var retainedImplicit = Set<String>()
        var remainingEdges: [(offset: Int, id: String)] = []
        var rebuiltNodes = Set<String>()
        var rebuiltEdges: [String] = []
        for statement in parsed.statements {
            if case .group = statement.objects.first { continue }
            let ids = statement.objects.map(id)
            let rewired = ids.contains { edgeID in
                guard let a = oldEdges[edgeID], let b = newEdges[edgeID] else { return false }
                return a.from.node != b.from.node || a.to.node != b.to.node
            }
            if !removed.isDisjoint(with: ids) || !movedNodes.isDisjoint(with: ids) || rewired {
                replacedStatements.append(statement.range)
                edits.append((statement.range, ""))
                for object in statement.objects {
                    let objectID = id(object)
                    switch object {
                    case .node: if newNodes[objectID] != nil { rebuiltNodes.insert(objectID) }
                    case .edge:
                        if let edge = newEdges[objectID] {
                            add("  " + MermaidExporter.edgeLine(edge, nodeID: sourceID), before: nil)
                            rebuiltEdges.append(edge.id)
                        }
                    case .group: break
                    }
                }
            } else {
                for object in statement.objects {
                    if case .edge = object { remainingEdges.append((statement.range.location, id(object))) }
                    if case .node = object { retainedImplicit.insert(id(object)) }
                }
            }
        }
        var statementIndex = 0
        var definitions = Set<String>()
        var rewrittenConnectors = Set<String>()

        func labelText(_ text: String, at range: NSRange, json: Bool = false, quoteIfNeeded: Bool = false) -> String {
            let escaped = MermaidExporter.escape(text).replacingOccurrences(of: "'", with: "#39;")
            if json { return JSONWriter.string(from: .string(escaped)) }
            let current = original.substring(with: range)
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            let quoted = trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") || trimmed.hasPrefix("'") && trimmed.hasSuffix("'")
            let quote = quoted ? String(trimmed.prefix(1)) : "\""
            if quoted {
                let suffix = current.reversed().prefix(while: \.isWhitespace).count
                return String(current.prefix(while: \.isWhitespace)) + quote + escaped + quote + String(current.suffix(suffix))
            }
            if quoteIfNeeded, escaped.contains(where: { "[]{}()".contains($0) }) {
                return quote + escaped + quote
            }
            return escaped
        }
        for reference in parsed.references {
            let id = id(reference.object)
            while statementIndex < replacedStatements.count,
                  NSMaxRange(replacedStatements[statementIndex]) <= reference.range.location {
                statementIndex += 1
            }
            if statementIndex < replacedStatements.count,
               NSLocationInRange(reference.range.location, replacedStatements[statementIndex]) { continue }
            switch reference.object {
            case .node(let key):
                if reference.definition {
                    definitions.insert(id)
                    if changedNodes.contains(id), let node = newNodes[id] {
                        if let label = reference.label, oldNodes[id]?.effectiveShape == node.effectiveShape {
                            edits.append((label, labelText(node.text, at: label, json: reference.jsonLabel, quoteIfNeeded: true)))
                        } else {
                            edits.append((reference.range, MermaidExporter.nodeLine(node, sourceID: key)))
                        }
                    }
                }
            case .edge:
                if changedEdges.contains(id), let edge = newEdges[id], let old = oldEdges[id],
                   edge.label != old.label || edge.effectiveArrow != old.effectiveArrow || edge.ornament != old.ornament {
                    if let label = reference.label, let text = edge.label, !text.isEmpty,
                       old.effectiveArrow == edge.effectiveArrow, old.ornament == edge.ornament {
                        edits.append((label, labelText(text, at: label)))
                    } else {
                        edits.append((reference.range, MermaidExporter.edgeConnector(edge)))
                        rewrittenConnectors.insert(id)
                    }
                }
            case .group:
                if !replacedGroups.contains(id), changedGroups.contains(id),
                   oldGroups[id]?.title != newGroups[id]?.title, let group = newGroups[id] {
                    edits.append((reference.range, MermaidExporter.groupTitle(group, sourceID: sourceID(id))))
                }
            }
        }
        for node in new.nodes {
            let needsDefinition = added.contains(node.id) || movedNodes.contains(node.id)
                || (!definitions.contains(node.id) && (changedNodes.contains(node.id) || rebuiltNodes.contains(node.id)))
                || (oldNodes[node.id] != nil && !retainedImplicit.contains(node.id) && !definitions.contains(node.id))
            if needsDefinition, !insertedNodes.contains(node.id) {
                let parent = newParents[node.id]
                let indent = parent == nil ? "  " : "    "
                add(indent + MermaidExporter.nodeLine(node, sourceID: sourceID(node.id)), before: parent)
            }
        }
        for edge in new.edges where added.contains(edge.id) {
            add("  " + MermaidExporter.edgeLine(edge, nodeID: sourceID), before: nil)
        }
        if changedDirection, let range = parsed.directionRange {
            edits.append((range, after.layout?.direction == .LR ? "LR" : "TD"))
        }
        // Link-style ordinals follow source order. Keep untouched directives byte-for-byte
        // when order and style are unchanged, including on label-only edits.
        let graphOrderChanged = remainingEdges.map(\.id) != source.edgeIDs || new.edges.contains { added.contains($0.id) }
        let styleChanged = changedEdges.contains { id in
            oldEdges[id]?.ornament != newEdges[id]?.ornament
                || MermaidAppearance(style: oldEdges[id]?.style) != MermaidAppearance(style: newEdges[id]?.style)
        }
        var styledNodes = nodeStyleChanges.union(rebuiltNodes).union(movedNodes)
        for item in parsed.styleStatements {
            let nodeIDs = item.objects.compactMap { object -> String? in
                if case .node = object { return id(object) }
                return nil
            }
            if !removed.isDisjoint(with: nodeIDs) || !nodeStyleChanges.isDisjoint(with: nodeIDs) {
                edits.append((item.range, ""))
                styledNodes.formUnion(nodeIDs)
            }
        }
        for node in new.nodes where added.contains(node.id) || styledNodes.contains(node.id) {
            if let style = MermaidExporter.nodeStyle(node, sourceID: sourceID(node.id)) { add("  " + style, before: nil) }
        }
        if graphOrderChanged || styleChanged {
            for item in parsed.styleStatements where item.objects.contains(where: {
                if case .edge = $0 { return true }
                return false
            }) { edits.append((item.range, "")) }
            let edgeOrder = remainingEdges.map(\.id) + rebuiltEdges + new.edges.map(\.id).filter { added.contains($0) }
            for (index, id) in edgeOrder.enumerated() {
                if let edge = newEdges[id] {
                    for style in MermaidExporter.edgeStylesFor(edge, index: index) { add("  " + style, before: nil) }
                }
            }
        }
        edits += insertions.map { (NSRange(location: $0.key, length: 0), $0.value) }
        for (range, text) in edits.sorted(by: {
            $0.0.location == $1.0.location ? $0.0.length > $1.0.length : $0.0.location > $1.0.location
        }) {
            replacement.replaceCharacters(in: range, with: text)
        }
        let text = replacement as String
        let updated = try parsed.revising(source.text, to: text)
        // Explicit connectors and unchanged ordinal connectors can coexist in one diagram.
        let unmarked = Set(source.edgeIDs.enumerated().compactMap { index, id in
            parsed.explicitEdges.contains(index) ? nil : id
        })
        let remainingUnmarked = remainingEdges.map(\.id).filter {
            unmarked.contains($0) && !rewrittenConnectors.contains($0)
        }
        var nextUnmarked = remainingUnmarked.makeIterator()
        let newNativeIDs = Dictionary(uniqueKeysWithValues: new.edges.map { (MermaidExporter.identifier($0.id), $0.id) })
        let order = updated.graph.edges.enumerated().map { index, edge in
            updated.explicitEdges.contains(index) ? (newNativeIDs[edge.id] ?? edge.id) : nextUnmarked.next() ?? edge.id
        }
        return (Self(text: text, edgeIDs: order), updated)
    }
}

/// Store graph and source in one existing command-stack entry.
public struct MermaidEdit: EditCommand {
    public let name: String
    private let before: FlowDocument
    private let after: FlowDocument

    public init(name: String, before: FlowDocument, after: FlowDocument) {
        self.name = name
        self.before = before
        self.after = after
    }

    public func apply(to document: inout FlowDocument) {
        GraphEditing.preserveIDHistory(of: before.graph, replacingWith: after.graph, in: &document)
        set(after, in: &document)
    }

    public func revert(in document: inout FlowDocument) {
        GraphEditing.preserveIDHistory(of: after.graph, replacingWith: before.graph, in: &document)
        set(before, in: &document)
    }

    private func set(_ snapshot: FlowDocument, in document: inout FlowDocument) {
        document.graph = snapshot.graph
        document.layout = snapshot.layout
        document.ext[MermaidCode.key] = snapshot.ext[MermaidCode.key]
    }
}

public extension MermaidCode {
    /// Three-way merge of disjoint object edits made while code was incomplete.
    static func rebasing(_ text: String, parsed: MermaidSource, from base: FlowDocument, onto current: FlowDocument)
        throws -> FlowDocument {
        let draft = try applying(text, parsed: parsed, to: base)
        func merge<T: Identifiable & Equatable>(_ old: [T], _ intended: [T], _ live: [T]) throws -> [T] where T.ID == String {
            let before = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
            let after = Dictionary(uniqueKeysWithValues: intended.map { ($0.id, $0) })
            let canvas = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
            var result = canvas
            for id in Set(before.keys).union(after.keys) where before[id] != after[id] {
                guard canvas[id] == before[id] || canvas[id] == after[id] else {
                    let message = FlowrrStrings.format("Both editors changed object ‘%@’. The draft was kept.", id)
                    throw AutomationError("edit_conflict", message)
                }
                result[id] = after[id]
            }
            let stable = live.compactMap { result.removeValue(forKey: $0.id) }
            return stable + intended.compactMap { result.removeValue(forKey: $0.id) }
        }
        var merged = current
        merged.graph = try Graph(
            nodes: merge(base.graph.nodes, draft.graph.nodes, current.graph.nodes),
            edges: merge(base.graph.edges, draft.graph.edges, current.graph.edges),
            groups: merge(base.graph.groups, draft.graph.groups, current.graph.groups)
        )
        if draft.layout != base.layout {
            guard current.layout == base.layout || current.layout == draft.layout else {
                throw AutomationError("edit_conflict", FlowrrStrings.text("Both editors changed the layout direction. The draft was kept."))
            }
            merged.layout = draft.layout
        }
        try FlowrrAutomation.ensureValid(merged)
        let mergedCode = try updating(draft, to: merged) ?? MermaidCode(document: draft)
        mergedCode.install(in: &merged)
        return merged
    }
}
