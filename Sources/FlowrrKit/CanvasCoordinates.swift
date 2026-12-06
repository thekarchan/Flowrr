import CoreGraphics
import Foundation

/// 画布坐标标尺与刻度计算（纯几何，不依赖 NSView）。
public enum CanvasCoordinates {
    public static let rulerThickness: CGFloat = 20

    public struct Tick: Equatable {
        public let value: Double
        public let viewPosition: CGFloat
        public let isMajor: Bool
        public let label: String?

        public init(value: Double, viewPosition: CGFloat, isMajor: Bool, label: String?) {
            self.value = value
            self.viewPosition = viewPosition
            self.isMajor = isMajor
            self.label = label
        }
    }

    /// 根据当前缩放倍率选择“1 / 2 / 5 × 10^n”的人眼友好主刻度步长（文档 pt）。
    public static func majorStep(forZoom zoom: CGFloat, minPixelSpacing: CGFloat = 64) -> Double {
        let safeZoom = max(Double(zoom.isFinite ? zoom : 1), 0.05)
        let target = Double(max(minPixelSpacing, 16)) / safeZoom
        let exponent = floor(log10(target))
        let base = pow(10, exponent)
        let fraction = target / base
        if fraction <= 1 { return base }
        if fraction <= 2 { return 2 * base }
        if fraction <= 5 { return 5 * base }
        return 10 * base
    }

    /// 每个主刻度区间内的子刻度数量。
    public static func minorSubdivisions(forMajorStep step: Double) -> Int {
        guard step > 0, step.isFinite else { return 5 }
        let exponent = floor(log10(step))
        let leading = (step / pow(10, exponent)).rounded()
        return leading == 2 ? 4 : 5
    }

    /// 格式化坐标数字（消除 `-0`，整数不带小数点）。
    public static func formatCoordinate(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let rounded = value.rounded()
        if abs(value - rounded) < 1e-6 {
            let integer = Int(rounded)
            return "\(integer == 0 ? 0 : integer)"
        }
        let normalized = abs(value) < 1e-6 ? 0 : value
        return String(format: "%.1f", normalized)
    }

    /// 生成单条标尺（水平 X 轴或垂直 Y 轴）在可见视图区间 `[viewMin, viewMax]` 内的全部主/次刻度。
    public static func ticks(
        viewMin: CGFloat,
        viewMax: CGFloat,
        pan: CGFloat,
        zoom: CGFloat,
        minPixelSpacing: CGFloat = 64
    ) -> [Tick] {
        guard viewMax > viewMin, zoom > 0, zoom.isFinite, pan.isFinite else { return [] }
        let major = majorStep(forZoom: zoom, minPixelSpacing: minPixelSpacing)
        let subdivisions = minorSubdivisions(forMajorStep: major)
        let minor = major / Double(subdivisions)
        guard minor > 0 else { return [] }

        let docMin = Double((viewMin - pan) / zoom)
        let docMax = Double((viewMax - pan) / zoom)
        let firstIndex = Int(floor(docMin / minor)) - 1
        let lastIndex = Int(ceil(docMax / minor)) + 1
        guard lastIndex >= firstIndex, lastIndex - firstIndex <= 4000 else { return [] }

        var result: [Tick] = []
        result.reserveCapacity(lastIndex - firstIndex + 1)
        for index in firstIndex...lastIndex {
            let value = Double(index) * minor
            let pos = pan + CGFloat(value) * zoom
            if pos < viewMin - 1 || pos > viewMax + 1 { continue }
            let isMajor = index % subdivisions == 0
            let label = isMajor ? formatCoordinate(value) : nil
            result.append(Tick(value: value, viewPosition: pos, isMajor: isMajor, label: label))
        }
        return result
    }

    public static func cornerRect(in bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX, y: bounds.minY, width: rulerThickness, height: rulerThickness)
    }

    public static func horizontalRulerRect(in bounds: CGRect) -> CGRect {
        CGRect(
            x: bounds.minX + rulerThickness,
            y: bounds.minY,
            width: max(0, bounds.width - rulerThickness),
            height: rulerThickness
        )
    }

    public static func verticalRulerRect(in bounds: CGRect) -> CGRect {
        CGRect(
            x: bounds.minX,
            y: bounds.minY + rulerThickness,
            width: rulerThickness,
            height: max(0, bounds.height - rulerThickness)
        )
    }
}
