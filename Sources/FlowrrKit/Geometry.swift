import CoreGraphics
import Foundation

/// 文档坐标点（单位 pt，y 向下）。
public struct Vec2: Codable, Equatable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = Vec2(x: 0, y: 0)

    /// 量化到 0.5pt 网格（二进制可精确表示，避免浮点噪声进 diff）。
    public func quantized(_ step: Double = 0.5) -> Vec2 {
        Vec2(x: (x / step).rounded() * step, y: (y / step).rounded() * step)
    }

    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }

    public static func + (lhs: Vec2, rhs: Vec2) -> Vec2 { Vec2(x: lhs.x + rhs.x, y: lhs.y + rhs.y) }
    public static func - (lhs: Vec2, rhs: Vec2) -> Vec2 { Vec2(x: lhs.x - rhs.x, y: lhs.y - rhs.y) }
}

public struct Size2: Codable, Equatable, Hashable {
    public var w: Double
    public var h: Double

    public init(w: Double, h: Double) {
        self.w = w
        self.h = h
    }

    public var cgSize: CGSize { CGSize(width: w, height: h) }

    public func quantized(_ step: Double = 0.5) -> Size2 {
        Size2(w: (w / step).rounded() * step, h: (h / step).rounded() * step)
    }
}

public struct Rect2: Codable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var cgRect: CGRect { CGRect(x: x, y: y, width: w, height: h) }

    public func quantized(_ step: Double = 0.5) -> Rect2 {
        Rect2(
            x: (x / step).rounded() * step,
            y: (y / step).rounded() * step,
            w: (w / step).rounded() * step,
            h: (h / step).rounded() * step
        )
    }
}

/// 视口状态：只进 `view.json`，不进 `document.json`。
public struct ViewState: Codable, Equatable {
    public var zoom: Double
    public var pan: Vec2

    public init(zoom: Double = 1, pan: Vec2 = .zero) {
        self.zoom = zoom
        self.pan = pan
    }

    public static let `default` = ViewState()

    public func clamped() -> ViewState {
        ViewState(
            zoom: zoom.isFinite ? min(max(zoom, 0.1), 8) : 1,
            pan: pan.x.isFinite && pan.y.isFinite ? pan : .zero
        )
    }
}

/// 视图 ↔ 文档坐标变换：view = pan + doc * zoom。
public struct CanvasTransform: Equatable {
    public var zoom: CGFloat
    public var pan: CGPoint

    public init(zoom: CGFloat = 1, pan: CGPoint = .zero) {
        self.zoom = zoom
        self.pan = pan
    }

    public func viewPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: pan.x + p.x * zoom, y: pan.y + p.y * zoom)
    }

    public func documentPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - pan.x) / zoom, y: (p.y - pan.y) / zoom)
    }

    /// 让内容居中铺满视图。
    public static func fit(content: CGRect, in size: CGSize, padding: CGFloat = 48) -> CanvasTransform {
        guard content.width > 0, content.height > 0, size.width > 0, size.height > 0 else {
            return CanvasTransform()
        }
        let available = CGSize(
            width: max(size.width - padding * 2, 1),
            height: max(size.height - padding * 2, 1)
        )
        let scale = min(available.width / content.width, available.height / content.height, 2)
        let zoom = max(scale, 0.1)
        let pan = CGPoint(
            x: (size.width - content.width * zoom) / 2 - content.minX * zoom,
            y: (size.height - content.height * zoom) / 2 - content.minY * zoom
        )
        return CanvasTransform(zoom: zoom, pan: pan)
    }

    /// 将指定文档坐标点置于视图中心（默认回到坐标原点 `(0, 0)`）。
    public static func centered(on point: CGPoint = .zero, in size: CGSize, zoom: CGFloat = 1) -> CanvasTransform {
        let clampedZoom = zoom.isFinite ? min(max(zoom, 0.1), 8) : 1
        return CanvasTransform(
            zoom: clampedZoom,
            pan: CGPoint(
                x: size.width / 2 - point.x * clampedZoom,
                y: size.height / 2 - point.y * clampedZoom
            )
        )
    }

    /// 将指定文档坐标点对齐到视图左上角（默认回到原点 `(0, 0)`，可传入标尺内边距）。
    public static func alignedTopLeft(
        at point: CGPoint = .zero,
        inset: CGPoint = .zero,
        zoom: CGFloat = 1
    ) -> CanvasTransform {
        let clampedZoom = zoom.isFinite ? min(max(zoom, 0.1), 8) : 1
        return CanvasTransform(
            zoom: clampedZoom,
            pan: CGPoint(
                x: inset.x - point.x * clampedZoom,
                y: inset.y - point.y * clampedZoom
            )
        )
    }
}
