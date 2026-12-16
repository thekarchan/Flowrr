import Foundation
import XCTest
@testable import FlowrrKit

final class RepoContractTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testFlowdocSchemaMatchesModelEnumsAndEncodedDocuments() throws {
        let schemaURL = repoRoot.appendingPathComponent("schema/flowdoc-1.schema.json")
        let schemaData = try Data(contentsOf: schemaURL)
        guard case .object(let root) = try JSONValue.parse(schemaData) else {
            return XCTFail("schema/flowdoc-1.schema.json root must be a JSON object")
        }

        let properties = try XCTUnwrap(object(root["properties"]))
        let defs = try XCTUnwrap(object(root["$defs"]))

        XCTAssertEqual(object(properties["version"])?["const"]?.integerValue, FlowdocJSON.supportedVersion)
        XCTAssertEqual(try enumSet(properties["themeId"]), Set(ThemeID.allCases.map(\.rawValue)))

        let layoutProps = try XCTUnwrap(object(object(properties["layout"])?["properties"]))
        XCTAssertEqual(try enumSet(layoutProps["engine"]), Set(LayoutEngine.allCases.map(\.rawValue)))
        XCTAssertEqual(try enumSet(layoutProps["direction"]), Set(LayoutDirection.allCases.map(\.rawValue)))

        let nodeProps = try XCTUnwrap(object(object(defs["node"])?["properties"]))
        let v1Shapes = Set(NodeShape.allCases.filter { !$0.isExtended }.map(\.rawValue))
        XCTAssertEqual(try enumSet(nodeProps["type"]), Set(NodeType.allCases.map(\.rawValue)))
        XCTAssertEqual(try enumSet(nodeProps["shape"]), v1Shapes)
        XCTAssertEqual(try enumSet(nodeProps["widthMode"]), Set(WidthMode.allCases.map(\.rawValue)))

        let edgeProps = try XCTUnwrap(object(object(defs["edge"])?["properties"]))
        XCTAssertEqual(try enumSet(edgeProps["kind"]), Set(EdgeKind.allCases.map(\.rawValue)))
        XCTAssertEqual(try enumSet(edgeProps["arrow"]), Set(ArrowStyle.allCases.map(\.rawValue)))

        let endpointProps = try XCTUnwrap(object(object(defs["endpoint"])?["properties"]))
        XCTAssertEqual(try enumSet(endpointProps["port"]), Set(Port.allCases.map(\.rawValue)))

        let groupProps = try XCTUnwrap(object(object(defs["group"])?["properties"]))
        XCTAssertEqual(try enumSet(groupProps["kind"]), Set(GroupKind.allCases.map(\.rawValue)))

        // Validate canonical sample, starter document, and every extended shape fallback against v1 schema rules.
        let sampleData = try Data(contentsOf: repoRoot.appendingPathComponent("samples/hello.flowdoc/document.json"))
        try assertConformsToSchema(sampleData, schema: root, label: "samples/hello.flowdoc/document.json")
        try assertConformsToSchema(try FlowdocJSON.encode(FlowDocument.starter), schema: root, label: "FlowDocument.starter")

        let allShapeNodes = NodeShape.allCases.enumerated().map { index, shape in
            Node(
                id: "n\(index + 1)",
                type: shape.placementType,
                shape: shape,
                text: shape.rawValue,
                pos: Vec2(x: Double(index) * 120.3, y: 10.7),
                size: shape.placementSize
            )
        }
        let extendedDoc = FlowDocument(graph: Graph(nodes: allShapeNodes))
        try assertConformsToSchema(try FlowdocJSON.encode(extendedDoc), schema: root, label: "all NodeShape cases")
    }

    func testMarketingVersionAndBuildSettingsStaySynchronized() throws {
        let projectYML = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        let marketingVersion = try firstMatch(
            in: projectYML,
            pattern: #"MARKETING_VERSION:\s*"([0-9]+\.[0-9]+\.[0-9]+)""#,
            description: "MARKETING_VERSION in project.yml"
        )
        let buildNumber = try firstMatch(
            in: projectYML,
            pattern: #"CURRENT_PROJECT_VERSION:\s*"([1-9][0-9]*)""#,
            description: "CURRENT_PROJECT_VERSION in project.yml"
        )
        XCTAssertGreaterThan(Int(buildNumber) ?? 0, 0)

        let settingsView = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Flowrr/SettingsView.swift"),
            encoding: .utf8
        )
        let settingsFallback = try firstMatch(
            in: settingsView,
            pattern: #"CFBundleShortVersionString"\]\s*as\?\s*String\s*\?\?\s*"([0-9]+\.[0-9]+\.[0-9]+)""#,
            description: "fallback version in SettingsView.swift"
        )
        XCTAssertEqual(settingsFallback, marketingVersion, "SettingsView fallback version drifted from project.yml")

        let automationService = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/flowrrctl/AutomationService.swift"),
            encoding: .utf8
        )
        let cliFallback = try firstMatch(
            in: automationService,
            pattern: #"CFBundleShortVersionString[\s\S]*?return\s*"([0-9]+\.[0-9]+\.[0-9]+)""#,
            description: "fallback version in AutomationService.swift"
        )
        XCTAssertEqual(cliFallback, marketingVersion, "AutomationService fallback version drifted from project.yml")

        for plistPath in ["Sources/Flowrr/Info.plist", "Sources/FlowrrQuickLook/Info.plist"] {
            let plistData = try Data(contentsOf: repoRoot.appendingPathComponent(plistPath))
            let plist = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
                "Invalid plist: \(plistPath)"
            )
            XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "$(MARKETING_VERSION)", plistPath)
            XCTAssertEqual(plist["CFBundleVersion"] as? String, "$(CURRENT_PROJECT_VERSION)", plistPath)
        }
    }

    func testReadmeTargetsAndReferencedPathsExist() throws {
        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)
        let makefile = try String(contentsOf: repoRoot.appendingPathComponent("Makefile"), encoding: .utf8)

        let makeTargets = Set(allMatches(in: makefile, pattern: #"(?m)^([A-Za-z0-9_.-]+):"#))
        let referencedTargets = allMatches(in: readme, pattern: #"\bmake\s+([A-Za-z0-9_.-]+)"#)
        XCTAssertFalse(referencedTargets.isEmpty, "README.md should document make targets")
        for target in referencedTargets {
            XCTAssertTrue(makeTargets.contains(target), "README references missing Makefile target: \(target)")
        }

        let referencedPaths = allMatches(in: readme, pattern: #"`([A-Za-z0-9_.-]+/[A-Za-z0-9_./-]*)`"#)
            + allMatches(in: readme, pattern: #"\]\(([^)#:\s]+)\)"#)
        XCTAssertFalse(referencedPaths.isEmpty)
        for path in referencedPaths where !path.hasPrefix("http") {
            let url = repoRoot.appendingPathComponent(path)
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: url.path),
                "README references missing path: \(path)"
            )
        }
    }

    func testSourceCommentsContainNoDanglingExternalSpecReferences() throws {
        let sourcesRoot = repoRoot.appendingPathComponent("Sources")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil))
        let forbiddenPatterns = ["PRD §", "file-format.md"]
        var violations: [String] = []

        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            for pattern in forbiddenPatterns where content.contains(pattern) {
                let relative = fileURL.path.replacingOccurrences(of: repoRoot.path + "/", with: "")
                violations.append("\(relative) contains '\(pattern)'")
            }
        }
        XCTAssertTrue(violations.isEmpty, "Found dangling external doc references:\n\(violations.joined(separator: "\n"))")
    }

    // MARK: - Helpers

    private func assertConformsToSchema(_ data: Data, schema: [String: JSONValue], label: String) throws {
        guard case .object(let doc) = try JSONValue.parse(data) else {
            return XCTFail("\(label): root must be an object")
        }
        let properties = try XCTUnwrap(object(schema["properties"]))
        let defs = try XCTUnwrap(object(schema["$defs"]))

        for requiredKey in stringArray(schema["required"]) {
            XCTAssertNotNil(doc[requiredKey], "\(label): missing required root key '\(requiredKey)'")
        }
        XCTAssertEqual(doc["version"]?.integerValue, 1, "\(label): version must be 1")
        XCTAssertNotNil(doc["id"]?.stringValue.flatMap(UUID.init(uuidString:)), "\(label): id must be a UUID")
        let themeSet = try enumSet(properties["themeId"])
        XCTAssertTrue(themeSet.contains(doc["themeId"]?.stringValue ?? ""), "\(label): invalid themeId")

        let graph = try XCTUnwrap(object(doc["graph"]), "\(label): missing graph")
        let nodes = try XCTUnwrap(array(graph["nodes"]), "\(label): missing graph.nodes")
        let edges = try XCTUnwrap(array(graph["edges"]), "\(label): missing graph.edges")
        let groups = try XCTUnwrap(array(graph["groups"]), "\(label): missing graph.groups")

        let nodeDef = try XCTUnwrap(object(defs["node"]))
        let nodeProps = try XCTUnwrap(object(nodeDef["properties"]))
        let nodeTypes = try enumSet(nodeProps["type"])
        let nodeShapes = try enumSet(nodeProps["shape"])
        let widthModes = try enumSet(nodeProps["widthMode"])
        let nodeIDPattern = try XCTUnwrap(object(nodeProps["id"])?["pattern"]?.stringValue)
        let parentPattern = try XCTUnwrap(array(object(nodeProps["parent"])?["oneOf"])?.compactMap { object($0)?["pattern"]?.stringValue }.first)

        for value in nodes {
            let node = try XCTUnwrap(object(value))
            for key in stringArray(nodeDef["required"]) {
                XCTAssertNotNil(node[key], "\(label): node missing '\(key)'")
            }
            let id = try XCTUnwrap(node["id"]?.stringValue)
            XCTAssertTrue(matches(id, pattern: nodeIDPattern), "\(label): node id '\(id)' fails \(nodeIDPattern)")
            XCTAssertTrue(nodeTypes.contains(node["type"]?.stringValue ?? ""), "\(label): invalid node type")
            if let shape = node["shape"]?.stringValue {
                XCTAssertTrue(nodeShapes.contains(shape), "\(label): node '\(id)' emitted non-v1 shape '\(shape)'")
            }
            if let widthMode = node["widthMode"]?.stringValue {
                XCTAssertTrue(widthModes.contains(widthMode), "\(label): invalid widthMode '\(widthMode)'")
            }
            if let parent = node["parent"]?.stringValue {
                XCTAssertTrue(matches(parent, pattern: parentPattern), "\(label): invalid parent '\(parent)'")
            }
            try assertPoint(node["pos"], label: "\(label).\(id).pos")
            try assertSize(node["size"], label: "\(label).\(id).size")
        }

        let edgeDef = try XCTUnwrap(object(defs["edge"]))
        let edgeProps = try XCTUnwrap(object(edgeDef["properties"]))
        let edgeKinds = try enumSet(edgeProps["kind"])
        let arrowStyles = try enumSet(edgeProps["arrow"])
        let ports = try enumSet(object(object(defs["endpoint"])?["properties"])?["port"])
        let edgeIDPattern = try XCTUnwrap(object(edgeProps["id"])?["pattern"]?.stringValue)

        for value in edges {
            let edge = try XCTUnwrap(object(value))
            for key in stringArray(edgeDef["required"]) {
                XCTAssertNotNil(edge[key], "\(label): edge missing '\(key)'")
            }
            let id = try XCTUnwrap(edge["id"]?.stringValue)
            XCTAssertTrue(matches(id, pattern: edgeIDPattern), "\(label): edge id '\(id)' fails \(edgeIDPattern)")
            if let kind = edge["kind"]?.stringValue {
                XCTAssertTrue(edgeKinds.contains(kind), "\(label): invalid edge kind '\(kind)'")
            }
            if let arrow = edge["arrow"]?.stringValue {
                XCTAssertTrue(arrowStyles.contains(arrow), "\(label): invalid arrow '\(arrow)'")
            }
            for endpointKey in ["from", "to"] {
                let endpoint = try XCTUnwrap(object(edge[endpointKey]))
                XCTAssertNotNil(endpoint["node"]?.stringValue)
                if let port = endpoint["port"]?.stringValue {
                    XCTAssertTrue(ports.contains(port), "\(label): invalid port '\(port)'")
                }
            }
        }

        let groupDef = try XCTUnwrap(object(defs["group"]))
        let groupProps = try XCTUnwrap(object(groupDef["properties"]))
        let groupKinds = try enumSet(groupProps["kind"])
        let groupIDPattern = try XCTUnwrap(object(groupProps["id"])?["pattern"]?.stringValue)

        for value in groups {
            let group = try XCTUnwrap(object(value))
            for key in stringArray(groupDef["required"]) {
                XCTAssertNotNil(group[key], "\(label): group missing '\(key)'")
            }
            let id = try XCTUnwrap(group["id"]?.stringValue)
            XCTAssertTrue(matches(id, pattern: groupIDPattern), "\(label): group id '\(id)' fails \(groupIDPattern)")
            XCTAssertTrue(groupKinds.contains(group["kind"]?.stringValue ?? ""), "\(label): invalid group kind")
            if let bounds = group["bounds"], bounds != .null {
                try assertRect(bounds, label: "\(label).\(id).bounds")
            }
        }
    }

    private func assertPoint(_ value: JSONValue?, label: String) throws {
        let obj = try XCTUnwrap(object(value), "\(label): expected object")
        XCTAssertEqual(Set(obj.keys), ["x", "y"], "\(label): point must only contain x and y")
        for key in ["x", "y"] {
            let number = try XCTUnwrap(obj[key]?.doubleValue, "\(label).\(key)")
            XCTAssertTrue(isHalfStep(number), "\(label).\(key)=\(number) must be a multiple of 0.5")
        }
    }

    private func assertSize(_ value: JSONValue?, label: String) throws {
        let obj = try XCTUnwrap(object(value), "\(label): expected object")
        XCTAssertEqual(Set(obj.keys), ["w", "h"], "\(label): size must only contain w and h")
        for key in ["w", "h"] {
            let number = try XCTUnwrap(obj[key]?.doubleValue, "\(label).\(key)")
            XCTAssertGreaterThan(number, 0, "\(label).\(key) must be > 0")
            XCTAssertTrue(isHalfStep(number), "\(label).\(key)=\(number) must be a multiple of 0.5")
        }
    }

    private func assertRect(_ value: JSONValue?, label: String) throws {
        let obj = try XCTUnwrap(object(value), "\(label): expected object")
        XCTAssertEqual(Set(obj.keys), ["x", "y", "w", "h"], "\(label): rect must only contain x, y, w, h")
        for key in ["x", "y", "w", "h"] {
            let number = try XCTUnwrap(obj[key]?.doubleValue, "\(label).\(key)")
            XCTAssertTrue(isHalfStep(number), "\(label).\(key)=\(number) must be a multiple of 0.5")
            if key == "w" || key == "h" {
                XCTAssertGreaterThan(number, 0, "\(label).\(key) must be > 0")
            }
        }
    }

    private func isHalfStep(_ value: Double) -> Bool {
        abs((value * 2).rounded() - value * 2) < 0.0001
    }

    private func object(_ value: JSONValue?) -> [String: JSONValue]? {
        guard case .object(let dict) = value else { return nil }
        return dict
    }

    private func array(_ value: JSONValue?) -> [JSONValue]? {
        guard case .array(let items) = value else { return nil }
        return items
    }

    private func stringArray(_ value: JSONValue?) -> [String] {
        array(value)?.compactMap(\.stringValue) ?? []
    }

    private func enumSet(_ schemaNode: JSONValue?) throws -> Set<String> {
        let values = try XCTUnwrap(object(schemaNode)?["enum"]).arrayStrings
        XCTAssertFalse(values.isEmpty)
        return Set(values)
    }

    private func matches(_ text: String, pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private struct MissingPatternError: LocalizedError {
        let descriptionText: String
        var errorDescription: String? { "Could not match \(descriptionText)" }
    }

    private func firstMatch(in text: String, pattern: String, description: String) throws -> String {
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            throw MissingPatternError(descriptionText: description)
        }
        return ns.substring(with: match.range(at: 1))
    }

    private func allMatches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.numberOfRanges >= 2 else { return nil }
            return ns.substring(with: match.range(at: 1))
        }
    }
}

private extension JSONValue {
    var arrayStrings: [String] {
        guard case .array(let items) = self else { return [] }
        return items.compactMap(\.stringValue)
    }
}
