import AppKit
import FlowrrKit
import Foundation

func benchmarkMermaid(document: FlowDocument) throws {
    guard let node = document.graph.nodes.dropFirst(document.graph.nodes.count / 2).first else { return }
    let source = MermaidExporter.mermaid(document: document)
    let old = try MermaidSource.parse(source)
    let edited = source.replacingOccurrences(of: "\"\(node.text)\"", with: "\"\(node.text) revised\"")
    let parsed = try old.revising(source, to: edited)
    let applied = try MermaidCode.applying(edited, parsed: parsed, to: document, previous: old)
    var canvas = document
    if let index = canvas.graph.indexOfNode[node.id] { canvas.graph.nodes[index].text += " revised" }
    let cue = "flowchart TD\n  n"
    let view = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let appearance = Theme.resolve(document.themeId, appearance: .light)
    let cache = Renderer.Cache()
    let bitmap = CGContext(data: nil, width: Int(view.width), height: Int(view.height), bitsPerComponent: 8,
                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    var measurements: [String: [Double]] = [:]

    func measure<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = try work()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        measurements[name, default: []].append(elapsed)
        return result
    }

    for _ in 0..<11 {
        _ = try measure("parse full") { try MermaidSource.parse(source) }
        let revision = try measure("parse label") { try old.revising(source, to: edited) }
        let updated = try measure("merge label") { try MermaidCode.applying(edited, parsed: revision, to: document, previous: old) }
        guard updated.graph.node(node.id)?.text == applied.graph.node(node.id)?.text else {
            throw AutomationError("benchmark_mismatch", "The edited label did not reach the graph.")
        }
        _ = try measure("canvas patch") { try MermaidCode.projecting(document, to: canvas, previous: old) }
        _ = measure("autocomplete") {
            MermaidEditorTools.completions(cue, at: cue.utf16.count, nodes: document.graph.nodes, explicit: false)
        }
        if let bitmap {
            measure("viewport draw") {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
                Renderer.draw(document: updated, theme: appearance, selection: [], transform: CanvasTransform(),
                              in: view, cache: cache)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    print("Mermaid: \(source.utf16.count) UTF-16 characters, 10 samples after warm-up")
    for (name, values) in measurements.sorted(by: { $0.key < $1.key }) {
        let sorted = values.dropFirst().sorted()
        let median = (sorted[4] + sorted[5]) / 2
        print(String(format: "  %-18@ median %7.2f ms   max %7.2f ms", name as NSString, median, sorted[9]))
    }
}
