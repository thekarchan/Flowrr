import AppKit

/// Geometry in document coordinates, shared by the canvas, palette and vector exports.
struct ShapeGeometry {
    let outline = CGMutablePath()
    let details = CGMutablePath()

    static func roundRectCornerRadius(in rect: CGRect) -> CGFloat {
        let shortSide = min(rect.width, rect.height)
        return min(Renderer.cornerRadius, shortSide * 0.22)
    }

    static func make(_ shape: NodeShape, in bounds: CGRect) -> ShapeGeometry {
        let geometry = Self()
        let outline = geometry.outline
        let details = geometry.details
        let rect: CGRect
        if shape == .circle || shape == .square {
            let side = min(bounds.width, bounds.height)
            rect = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        } else {
            rect = bounds
        }

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        func move(_ x: CGFloat, _ y: CGFloat) { outline.move(to: point(x, y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { outline.addLine(to: point(x, y)) }
        func curve(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) {
            outline.addCurve(to: point(x, y), control1: point(a, b), control2: point(c, d))
        }
        @discardableResult
        func polygon(_ points: [(CGFloat, CGFloat)]) -> [CGPoint] {
            let vertices = points.map(point)
            let trimLimit = min(5, rect.width * 0.075, rect.height * 0.075)

            func trim(from vertex: CGPoint, toward neighbor: CGPoint, by distance: CGFloat) -> CGPoint {
                let length = hypot(neighbor.x - vertex.x, neighbor.y - vertex.y)
                let fraction = length > 0 ? distance / length : 0
                return CGPoint(x: vertex.x + (neighbor.x - vertex.x) * fraction,
                               y: vertex.y + (neighbor.y - vertex.y) * fraction)
            }

            var roundedVertices: [CGPoint] = []
            for index in vertices.indices {
                let vertex = vertices[index]
                let previous = vertices[(index + vertices.count - 1) % vertices.count]
                let next = vertices[(index + 1) % vertices.count]
                let distance = min(trimLimit, hypot(vertex.x - previous.x, vertex.y - previous.y) / 4,
                                   hypot(vertex.x - next.x, vertex.y - next.y) / 4)
                let entry = trim(from: vertex, toward: previous, by: distance)
                let exit = trim(from: vertex, toward: next, by: distance)
                if index == 0 { outline.move(to: entry) }
                else { outline.addLine(to: entry) }
                outline.addQuadCurve(to: exit, control: vertex)
                // Seams that meet a corner attach to the midpoint of its rounded outline.
                roundedVertices.append(CGPoint(x: vertex.x + ((entry.x - vertex.x) + (exit.x - vertex.x)) / 4,
                                               y: vertex.y + ((entry.y - vertex.y) + (exit.y - vertex.y)) / 4))
            }
            outline.closeSubpath()
            return roundedVertices
        }
        func mark(_ points: (CGFloat, CGFloat)...) {
            details.addLines(between: points.map(point))
        }

        switch shape {
        case .rect, .square:
            outline.addRect(rect)
        case .ellipse, .circle:
            outline.addEllipse(in: rect)
        case .roundRect:
            let radius = Self.roundRectCornerRadius(in: rect)
            outline.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
        case .stadium:
            let radius = min(rect.width / 2, rect.height / 2)
            outline.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
        case .diamond:
            polygon([(0.5, 0), (1, 0.5), (0.5, 1), (0, 0.5)])
        case .note:
            outline.addPath(Renderer.speechBubblePath(in: rect).cgPath)
        case .triangle:
            polygon([(0, 0), (1, 0.5), (0, 1)])
        case .cloud:
            move(0.12, 0.73)
            curve(0.13, 0.35, -0.03, 0.72, -0.04, 0.42)
            curve(0.40, 0.16, 0.09, 0.16, 0.28, 0.04)
            curve(0.68, 0.17, 0.47, 0.01, 0.61, 0.01)
            curve(0.87, 0.38, 0.82, 0.10, 0.94, 0.22)
            curve(0.88, 0.74, 1.05, 0.40, 1.03, 0.70)
            curve(0.59, 0.85, 0.87, 0.93, 0.71, 0.98)
            curve(0.32, 0.86, 0.53, 0.99, 0.37, 0.99)
            curve(0.12, 0.73, 0.20, 0.94, 0.09, 0.84)
            outline.closeSubpath()
        case .cube:
            let corners = polygon([(0, 0), (0.79, 0), (1, 0.23), (1, 1), (0.21, 1), (0, 0.77)])
            let junction = point(0.21, 0.23)
            details.addLines(between: [corners[0], junction, corners[2]])
            details.addLines(between: [junction, corners[4]])
        case .trapezoid:
            polygon([(0.18, 0), (0.82, 0), (1, 1), (0, 1)])
        case .manualOperation:
            polygon([(0, 0), (1, 0), (0.82, 1), (0.18, 1)])
        case .predefinedProcess:
            outline.addRect(rect)
            mark((0.12, 0), (0.12, 1))
            mark((0.88, 0), (0.88, 1))
        case .data:
            polygon([(0.16, 0), (1, 0), (0.84, 1), (0, 1)])
        case .preparation:
            polygon([(0.19, 0), (0.81, 0), (1, 0.5), (0.81, 1), (0.19, 1), (0, 0.5)])
        case .database:
            move(0, 0.17)
            curve(1, 0.17, 0, -0.05, 1, -0.05)
            line(1, 0.83)
            curve(0, 0.83, 1, 1.05, 0, 1.05)
            outline.closeSubpath()
            details.move(to: point(0, 0.17))
            details.addCurve(to: point(1, 0.17), control1: point(0, 0.39), control2: point(1, 0.39))
        case .document, .multiDocument:
            let multiple = shape == .multiDocument
            let right: CGFloat = multiple ? 0.81 : 1
            let top: CGFloat = multiple ? 0.22 : 0
            move(0, top)
            line(right, top)
            line(right, 0.85)
            curve(0, 0.94, right * 0.55, 0.68, right * 0.38, 1.12)
            outline.closeSubpath()
            if multiple {
                mark((0.10, top), (0.10, 0.11), (0.90, 0.11), (0.90, 0.74), (right, 0.74))
                mark((0.20, 0.11), (0.20, 0), (1, 0), (1, 0.63), (0.90, 0.63))
            }
        case .internalStorage:
            outline.addRect(rect)
            mark((0.19, 0), (0.19, 1))
            mark((0, 0.22), (1, 0.22))
        case .step:
            polygon([(0, 0), (0.79, 0), (1, 0.5), (0.79, 1), (0, 1), (0.21, 0.5)])
        case .tape:
            move(0, 0.17)
            curve(1, 0.17, 0.36, 0.69, 0.67, -0.35)
            line(1, 0.83)
            curve(0, 0.83, 0.65, 0.31, 0.34, 1.35)
            outline.closeSubpath()
        case .foldedNote:
            let corners = polygon([(0, 0), (0.67, 0), (1, 0.29), (1, 1), (0, 1)])
            details.addLines(between: [corners[1], point(0.67, 0.29), corners[2]])
        case .card:
            polygon([(0.27, 0), (1, 0), (1, 1), (0, 1), (0, 0.23)])
        case .wedgeCallout:
            polygon([(0, 0), (1, 0), (1, 0.72), (0.49, 0.72), (0.24, 1),
                     (0.31, 0.72), (0, 0.72)])
        case .actor:
            let head = CGRect(x: rect.midX - rect.height * 0.105, y: rect.minY,
                              width: rect.height * 0.21, height: rect.height * 0.21)
            details.addEllipse(in: head)
            mark((0.5, 0.21), (0.5, 0.51))
            mark((0.19, 0.29), (0.81, 0.29))
            mark((0.19, 0.74), (0.5, 0.51), (0.81, 0.74))
        case .orGate, .andGate:
            move(0, 0)
            curve(1, 0.5, 0.72, 0, 1, 0.22)
            curve(0, 1, 1, 0.78, 0.72, 1)
            if shape == .orGate { curve(0, 0, 0.34, 0.71, 0.34, 0.29) }
            outline.closeSubpath()
        case .storedData:
            move(0.22, 0)
            line(1, 0)
            curve(1, 1, 0.72, 0.28, 0.72, 0.72)
            line(0.22, 1)
            curve(0.22, 0, -0.07, 0.72, -0.07, 0.28)
            outline.closeSubpath()
        case .container, .verticalContainer, .horizontalContainer, .list:
            outline.addRect(rect)
            if shape == .verticalContainer || shape == .list {
                let y = min(0.5, (shape == .list ? 26 : 40) / rect.height)
                mark((0, y), (1, y))
            }
            if shape == .horizontalContainer {
                let x = min(0.28, 64 / rect.width)
                mark((x, 0), (x, 1))
            }
        case .text, .textBox, .listItem:
            break
        case .manualInput:
            polygon([(0, 0.27), (1, 0), (1, 1), (0, 1)])
        case .offPage:
            polygon([(0, 0), (1, 0), (1, 0.65), (0.5, 1), (0, 0.65)])
        case .display:
            move(0, 0.5)
            line(0.22, 0)
            line(0.76, 0)
            curve(0.76, 1, 1.08, 0.12, 1.08, 0.88)
            line(0.22, 1)
            outline.closeSubpath()
        case .merge:
            polygon([(0, 0), (1, 0), (0.5, 1)])
        }
        return geometry
    }
}

public extension NodeShape {
    var isContainer: Bool {
        self == .container || self == .verticalContainer || self == .horizontalContainer
    }

    var alignsLabelToTop: Bool { self == .list || self == .textBox }

    var drawsFill: Bool { !isContainer && self != .list }

    /// Whether the shape's safe label area is smaller than its bounding box.
    var hasConstrainedLabelArea: Bool {
        switch self {
        case .rect, .roundRect, .square, .note, .container, .list, .text, .textBox, .listItem:
            false
        default:
            true
        }
    }

    /// Preferred outer width cap when auto-wrapping text in shapes with sloped or curved sides.
    var autoWrapOuterWidthLimit: Double? {
        switch self {
        case .diamond: 220
        case .ellipse, .cloud: 240
        default: nil
        }
    }

    /// Usable label area before the common text padding.
    func labelArea(in rect: CGRect) -> CGRect {
        let unit: CGRect
        switch self {
        case .diamond: unit = CGRect(x: 0.155, y: 0.22, width: 0.69, height: 0.56)
        case .ellipse: unit = CGRect(x: 0.14, y: 0.14, width: 0.72, height: 0.72)
        case .circle:
            let side = min(rect.width, rect.height)
            let square = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
            return CGRect(
                x: square.minX + 0.14 * side,
                y: square.minY + 0.14 * side,
                width: 0.72 * side,
                height: 0.72 * side
            )
        case .stadium:
            let dx = min(rect.height * 0.24, rect.width * 0.20)
            return CGRect(x: rect.minX + dx, y: rect.minY, width: max(1, rect.width - dx * 2), height: rect.height)
        case .cloud: unit = CGRect(x: 0.16, y: 0.22, width: 0.68, height: 0.56)
        case .trapezoid, .manualOperation: unit = CGRect(x: 0.18, y: 0.02, width: 0.64, height: 0.96)
        case .data: unit = CGRect(x: 0.16, y: 0, width: 0.68, height: 1)
        case .preparation: unit = CGRect(x: 0.19, y: 0, width: 0.62, height: 1)
        case .document: unit = CGRect(x: 0, y: 0, width: 1, height: 0.80)
        case .tape: unit = CGRect(x: 0, y: 0.28, width: 1, height: 0.44)
        case .foldedNote: unit = CGRect(x: 0, y: 0.26, width: 1, height: 0.74)
        case .card: unit = CGRect(x: 0, y: 0.22, width: 1, height: 0.78)
        case .actor: unit = CGRect(x: 0, y: 0.71, width: 1, height: 0.29)
        case .verticalContainer:
            return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(40, rect.height * 0.5))
        case .list:
            // 让列表首行标题在 26pt 顶栏内垂直居中，并与下方条目清晰分隔。
            return CGRect(x: rect.minX, y: rect.minY - 4, width: rect.width, height: rect.height + 4)
        case .horizontalContainer:
            return CGRect(x: rect.minX, y: rect.minY, width: min(64, rect.width * 0.28), height: rect.height)
        case .multiDocument: unit = CGRect(x: 0, y: 0.21, width: 0.81, height: 0.67)
        case .internalStorage, .cube: unit = CGRect(x: 0.19, y: 0.21, width: 0.81, height: 0.79)
        case .database, .manualInput: unit = CGRect(x: 0.1, y: 0.24, width: 0.8, height: 0.64)
        case .wedgeCallout, .offPage: unit = CGRect(x: 0, y: 0, width: 1, height: 0.72)
        case .triangle: unit = CGRect(x: 0, y: 0.25, width: 0.58, height: 0.5)
        case .merge: unit = CGRect(x: 0.18, y: 0, width: 0.64, height: 0.57)
        case .orGate, .andGate, .step, .storedData, .display, .predefinedProcess:
            unit = CGRect(x: 0.18, y: 0, width: 0.64, height: 1)
        default: return rect
        }
        return CGRect(x: rect.minX + unit.minX * rect.width, y: rect.minY + unit.minY * rect.height,
                      width: unit.width * rect.width, height: unit.height * rect.height)
    }
}
