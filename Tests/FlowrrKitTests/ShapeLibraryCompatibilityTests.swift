import XCTest
@testable import FlowrrKit

final class ShapeLibraryCompatibilityTests: XCTestCase {
    func testMarkdownActorUsesThePortableActorSyntax() {
        let actor = Node(id: "n1", type: .actor, shape: .actor, text: "Reviewer",
                         pos: .zero, size: Size2(w: 88, h: 136))
        let document = FlowDocument(graph: Graph(nodes: [actor]))
        XCTAssertTrue(MermaidExporter.mermaid(document: document).contains("n1([\"Reviewer\"])"))
    }

    func testEveryLibraryLabelIsPresentInAllThreeCatalogs() throws {
        let categories = ShapeCategory.allCases.map(\.titleKey)
        let shapes = NodeShape.allCases.flatMap { [$0.titleKey, $0.detailKey] }
        let lineStyles = EdgeOrnament.allCases.map(\.titleKey)
        let labels = ["library.title", "library.show", "library.hide", "library.lineStyle", "library.lineStyle.solid",
                      "connector.help", "edge.appearance", "edge.arrow.direction", "library.label.source", "library.label.target",
                      "library.endpointLabels", "library.textBox.sample", "library.list.sample"]
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Flowrr/Resources")
        for language in ["en", "zh-Hans", "zh-Hant"] {
            let data = try Data(contentsOf: resources.appendingPathComponent("\(language).lproj/Localizable.strings"))
            let catalog = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: String])
            let missing = (categories + shapes + lineStyles + labels).filter { catalog[$0]?.isEmpty != false }
            XCTAssertTrue(missing.isEmpty, "\(language): \(missing)")
        }
    }
}
