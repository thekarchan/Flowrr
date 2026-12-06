import AppKit
import FlowrrKit
import UniformTypeIdentifiers

enum GraphPasteboard {
    private static let graphType = NSPasteboard.PasteboardType("app.flowrr.graph")

    static func write(_ graph: Graph, to pasteboard: NSPasteboard = .general) throws -> Bool {
        let data = try GraphClipboard.encode(graph)
        let text = graph.nodes.isEmpty ? graph.groups.compactMap(\.title) : graph.nodes.map(\.text)
        let item = NSPasteboardItem()
        item.setData(data, forType: graphType)
        item.setString(text.joined(separator: "\n"), forType: .string)
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    static func nativeGraph(from pasteboard: NSPasteboard = .general) -> Graph? {
        guard let data = pasteboard.data(forType: graphType),
              let graph = try? GraphClipboard.decode(data), !graph.nodes.isEmpty || !graph.groups.isEmpty else { return nil }
        return graph
    }

    static func hasContent(in pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.availableType(from: [graphType, .string]) != nil
    }

    static func read(from pasteboard: NSPasteboard = .general) -> (graph: Graph, isMermaid: Bool)? {
        try? content(from: pasteboard)
    }

    static func content(from pasteboard: NSPasteboard = .general) throws -> (graph: Graph, isMermaid: Bool)? {
        if let graph = nativeGraph(from: pasteboard) { return (graph, false) }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return nil }
        if MermaidSource.looksLikeMermaid(text) {
            return (try MermaidSource.parse(text).document().graph, true)
        }
        let node = Node(id: "n1", type: .process, shape: .text, text: text, pos: .zero,
                        size: TextMeasurer.measure(text: text))
        return (Graph(nodes: [node]), false)
    }

    static func writeCode(_ document: FlowDocument, to pasteboard: NSPasteboard = .general) throws -> Bool {
        let code = MermaidExporter.mermaid(document: document)
        _ = try MermaidSource.parse(code)
        pasteboard.clearContents()
        return pasteboard.setString(code, forType: .string)
    }

    static func writeImage(
        _ document: FlowDocument,
        appearance: Appearance,
        transparentBackground: Bool = ExportPreferences.transparentBackground(),
        backgroundCorner: ExportBackgroundCorner = ExportPreferences.backgroundCorner(),
        to pasteboard: NSPasteboard = .general
    ) throws -> Bool {
        let options = ExportPreferences.copyImageOptions(
            appearance: appearance,
            transparentBackground: transparentBackground,
            backgroundCorner: backgroundCorner
        )
        let item = NSPasteboardItem()
        item.setData(try Exporter.png(document: document, options: options), forType: .png)
        item.setData(Data(SVGExporter.svg(document: document, options: options).utf8),
                     forType: NSPasteboard.PasteboardType(UTType.svg.identifier))
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}
