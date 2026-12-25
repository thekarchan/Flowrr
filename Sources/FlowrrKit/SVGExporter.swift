import AppKit

/// SVG 导出：文字保留为 `<text>`，形状为矢量路径。
///
/// 与 PNG/PDF 的区别：不保证跨机器字体一致（字体由查看器决定）。
public enum SVGExporter {
    public static func svg(document: FlowDocument, options: ExportOptions = ExportOptions()) -> String {
        let bounds = Exporter.exportBounds(document, options: options)
        let theme = Theme.resolve(document.themeId, appearance: options.appearance)

        var out = ""
        out += "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        out += "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(num(bounds.width))\" height=\"\(num(bounds.height))\""
        out += " viewBox=\"\(num(bounds.minX)) \(num(bounds.minY)) \(num(bounds.width)) \(num(bounds.height))\">\n"
        out += "  <title>\(escape(document.meta?.title ?? "Flowrr"))</title>\n"

        if options.fillBackground {
            let radius = min(max(options.backgroundCornerRadius, 0), min(bounds.width, bounds.height) / 2)
            let cornerAttrs = radius > 0 ? " rx=\"\(num(radius))\" ry=\"\(num(radius))\"" : ""
            out += "  <rect x=\"\(num(bounds.minX))\" y=\"\(num(bounds.minY))\" width=\"\(num(bounds.width))\" height=\"\(num(bounds.height))\"\(cornerAttrs) fill=\"\(color(theme.canvas))\"/>\n"
        }

        // 分组
        let groupBounds = GraphGrouping.bounds(in: document.graph)
        for group in document.graph.groups {
            guard let rect = groupBounds[group.id] else { continue }
            out += "  <g id=\"\(escape(group.id))\">\n"
            out += "    <rect x=\"\(num(rect.minX))\" y=\"\(num(rect.minY))\" width=\"\(num(rect.width))\" height=\"\(num(rect.height))\" rx=\"10\""
            out += " fill=\"\(color(theme.laneFill))\" stroke=\"\(color(theme.groupStroke))\" stroke-width=\"1\" stroke-dasharray=\"6 4\"/>\n"
            if let title = group.title, !title.isEmpty {
                let titleRect = GraphGrouping.titleRect(in: rect)
                out += "    <text x=\"\(num(titleRect.minX))\" y=\"\(num(titleRect.midY + 2))\" font-size=\"11\" font-weight=\"600\""
                out += " fill=\"\(color(theme.groupTitle))\">\(escape(title))</text>\n"
            }
            out += "  </g>\n"
        }

        // 连线
        out += "  <g id=\"edges\" fill=\"none\">\n"
        let nodes = document.graph.nodesByID
        let routes = EdgeGeometry.polylines(in: document.graph)
        for edge in document.graph.edges {
            guard let from = nodes[edge.from.node], let to = nodes[edge.to.node] else { continue }
            let points = routes[edge.id] ?? EdgeGeometry.polyline(for: edge, from: from, to: to, obstacles: document.graph.nodes)
            let middle = EdgeGeometry.midpoint(of: points)
            let appearance = MermaidAppearance(style: edge.style)
            let stroke = color(appearance.color("stroke") ?? theme.edge)
            let width = num(appearance.width ?? 1.2)
            if edge.ornament == .block || edge.ornament == .link {
                let path = EdgeGeometry.blockPath(from: points[0], to: points[points.count - 1],
                                                  arrow: edge.effectiveArrow)
                out += "    <path d=\"\(pathData(path))\" stroke=\"\(stroke)\" stroke-width=\"\(width)\" stroke-linejoin=\"round\"/>\n"
            } else {
                let path = points.map { "\(num($0.x)),\(num($0.y))" }.joined(separator: " ")
                let dash = appearance.dash ?? edge.ornament?.dash ?? []
                let pattern = dash.isEmpty ? "" : " stroke-dasharray=\"\(dash.map(num).joined(separator: " "))\""
                out += "    <polyline points=\"\(path)\" stroke=\"\(stroke)\" stroke-width=\"\(width)\"" + pattern + " stroke-linecap=\"round\" stroke-linejoin=\"round\"/>\n"
                let last = points[points.count - 1]
                if edge.effectiveArrow != .none {
                    let direction = EdgeGeometry.direction(from: points[points.count - 2], to: last)
                    out += "    <polygon points=\"\(arrowPoints(at: last, direction: direction))\" fill=\"\(stroke)\"/>\n"
                }
                if edge.effectiveArrow == .both {
                    let reverse = EdgeGeometry.direction(from: points[1], to: points[0])
                    out += "    <polygon points=\"\(arrowPoints(at: points[0], direction: reverse))\" fill=\"\(stroke)\"/>\n"
                }
            }
            if edge.ornament == .message {
                let icon = EdgeGeometry.messageIcon(at: middle)
                out += "    <path d=\"\(pathData(icon.outline))\" fill=\"\(color(theme.canvas))\" stroke=\"\(stroke)\"/>\n"
                out += "    <path d=\"\(pathData(icon.fold))\" stroke=\"\(stroke)\"/>\n"
            }
            let endpoints = EdgeGeometry.endpointLabelPositions(points)
            for (label, point) in [(edge.label, EdgeGeometry.labelPosition(for: edge, at: middle)),
                                   (edge.sourceLabel, endpoints.source),
                                   (edge.targetLabel, endpoints.target)] {
                guard let label, !label.isEmpty else { continue }
                let labelColor = color(appearance.color("color") ?? theme.edgeLabel)
                let lines = edgeLabelLines(for: label)
                if lines.count <= 1 {
                    out += "    <text x=\"\(num(point.x))\" y=\"\(num(point.y + 4))\" font-size=\"11\" text-anchor=\"middle\""
                    out += " fill=\"\(labelColor)\" stroke=\"\(color(theme.canvas))\" stroke-width=\"3\" paint-order=\"stroke\">\(escape(lines.first ?? label))</text>\n"
                } else {
                    let lineStep: CGFloat = 15
                    let startY = point.y - CGFloat(lines.count - 1) * lineStep / 2 + 4
                    out += "    <text x=\"\(num(point.x))\" y=\"\(num(startY))\" font-size=\"11\" text-anchor=\"middle\""
                    out += " fill=\"\(labelColor)\" stroke=\"\(color(theme.canvas))\" stroke-width=\"3\" paint-order=\"stroke\">"
                    for (idx, line) in lines.enumerated() {
                        let dy = idx == 0 ? "" : " dy=\"\(num(lineStep))\""
                        out += "<tspan x=\"\(num(point.x))\"\(dy)>\(escape(line))</tspan>"
                    }
                    out += "</text>\n"
                }
            }
        }
        out += "  </g>\n"

        // 节点
        out += "  <g id=\"nodes\">\n"
        for node in document.graph.nodes {
            let rect = node.rect.cgRect
            out += "    <g id=\"\(escape(node.id))\">\n"
            if let shape = shapeElement(node: node, rect: rect, theme: theme, nodes: document.graph.nodes) {
                out += "      " + shape + "\n"
            }
            out += textElements(node: node, theme: theme)
            out += "    </g>\n"
        }
        out += "  </g>\n"
        out += "</svg>\n"
        return out
    }

    // MARK: 形状

    private static func shapeElement(node: Node, rect: CGRect, theme: Theme, nodes: [Node]) -> String? {
        let outline: CGPath
        let details: CGPath
        if node.effectiveShape == .note {
            let target = Renderer.speechBubbleTargetRect(for: node, in: nodes)
            outline = Renderer.speechBubblePath(in: rect, pointingAt: target).cgPath
            details = CGMutablePath()
        } else {
            let geometry = ShapeGeometry.make(node.effectiveShape, in: rect)
            outline = geometry.outline
            details = geometry.details
        }
        let colors = theme.nodeColors(for: node.nodeColor, customHex: node.customColorHex, isNote: node.effectiveShape == .note)
        let appearance = MermaidAppearance(style: node.style)
        let fill = node.effectiveShape.drawsFill ? color(appearance.color("fill") ?? colors.fill) : "none"
        let stroke = color(appearance.color("stroke") ?? colors.stroke)
        let width = num(appearance.width ?? 1.15)
        let dash = appearance.dash?.map(num).joined(separator: " ")
        let pattern = dash.map { " stroke-dasharray=\"\($0)\"" } ?? ""
        var elements: [String] = []
        if !outline.isEmpty {
            elements.append("<path d=\"\(pathData(outline))\" fill=\"\(fill)\" stroke=\"\(stroke)\" stroke-width=\"\(width)\"\(pattern) stroke-linejoin=\"round\"/>")
        }
        if !details.isEmpty {
            elements.append("<path d=\"\(pathData(details))\" fill=\"none\" stroke=\"\(stroke)\" stroke-width=\"\(width)\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>")
        }
        return elements.isEmpty ? nil : elements.joined(separator: "\n      ")
    }

    private static func pathData(_ path: CGPath) -> String {
        var commands: [String] = []
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            func point(_ index: Int) -> String {
                "\(num(element.points[index].x)) \(num(element.points[index].y))"
            }
            switch element.type {
            case .moveToPoint: commands.append("M " + point(0))
            case .addLineToPoint: commands.append("L " + point(0))
            case .addQuadCurveToPoint: commands.append("Q " + point(0) + " " + point(1))
            case .addCurveToPoint: commands.append("C " + point(0) + " " + point(1) + " " + point(2))
            case .closeSubpath: commands.append("Z")
            @unknown default: break
            }
        }
        return commands.joined(separator: " ")
    }

    private static func textElements(node: Node, theme: Theme) -> String {
        guard !node.text.isEmpty else { return "" }
        let rect = node.rect.cgRect
        let inset = node.effectiveShape.labelArea(in: rect).insetBy(dx: TextMeasurer.insetX, dy: TextMeasurer.insetY)
        guard inset.width > 1, inset.height > 1 else { return "" }
        let style = node.textStyle
        let appearance = MermaidAppearance(style: node.style)
        let colors = theme.nodeColors(for: node.nodeColor, customHex: node.customColorHex, isNote: node.effectiveShape == .note)
        let textColor = appearance.color("color")
            ?? (node.customColorHex != nil ? theme.contrastingText(on: appearance.color("fill") ?? colors.fill) : theme.nodeText)
        let block = TextLayout.Block(node.text, width: inset.width, style: style)
        let topAligned = node.effectiveShape.alignsLabelToTop
        let origin = block.origin(in: inset, topAligned: topAligned)
        let (anchor, x) = switch block.resolvedAlignment(topAligned: topAligned) {
        case .right: ("end", inset.maxX)
        case .center: ("middle", inset.midX)
        default: ("start", inset.minX)
        }
        let weight = style.face.isBold ? " font-weight=\"700\"" : ""

        var out = ""
        for line in block.lines() where line.baseline <= inset.maxY - origin.y {
            let baseline = origin.y + line.baseline
            let runs = style.runs(for: line.text)
            let wholeLineItalic = runs.count == 1 && runs[0].isItalic
            let italic = wholeLineItalic ? " font-style=\"italic\"" : ""
            let content: String
            if wholeLineItalic || !runs.contains(where: \.isItalic) {
                content = escape(line.text)
            } else {
                content = runs.map { run in
                    let chunk = escape(String(line.text[run.range]))
                    return run.isItalic ? "<tspan font-style=\"italic\">\(chunk)</tspan>" : chunk
                }.joined()
            }
            out += "      <text x=\"\(num(x))\" y=\"\(num(baseline))\" font-size=\"\(num(style.size))\" text-anchor=\"\(anchor)\"\(weight)\(italic)"
            out += " fill=\"\(color(textColor))\">\(content)</text>\n"
        }
        return out
    }

    // MARK: 工具

    private static func edgeLabelLines(for text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    private static func arrowPoints(at point: CGPoint, direction: CGVector) -> String {
        EdgeGeometry.arrowHead(at: point, direction: direction)
            .map { "\(num($0.x)),\(num($0.y))" }
            .joined(separator: " ")
    }

    private static func num(_ value: CGFloat) -> String {
        let rounded = (Double(value) * 100).rounded() / 100
        if let integer = Int(exactly: rounded) { return String(integer) }
        if !rounded.isFinite { return "0" }
        return String(format: "%.2f", rounded)
    }

    static func color(_ color: NSColor) -> String {
        let converted = color.usingColorSpace(.sRGB) ?? color
        let r = Int((converted.redComponent * 255).rounded())
        let g = Int((converted.greenComponent * 255).rounded())
        let b = Int((converted.blueComponent * 255).rounded())
        let a = converted.alphaComponent
        if a >= 0.999 {
            return String(format: "#%02X%02X%02X", r, g, b)
        }
        return String(format: "rgba(%d,%d,%d,%.2f)", r, g, b, a)
    }

    static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
