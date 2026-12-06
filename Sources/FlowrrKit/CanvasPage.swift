import CoreGraphics
import Foundation

public enum CanvasPageOrientation: String, CaseIterable, Codable, Equatable, Hashable {
    case portrait
    case landscape
}

public enum CanvasPagePreset: String, CaseIterable, Codable, Equatable, Hashable {
    case infinite
    case a4
    case a3
    case a5
    case b5
    case letter
    case legal
    case custom

    /// 标准打印纸张列表（不含无限与自定义）。
    public static let paperPresets: [CanvasPagePreset] = [.a4, .a3, .a5, .b5, .letter, .legal]

    /// 72 pt/in 下的纵向标准尺寸；无限或自定义返回 nil。
    public var portraitSize: Size2? {
        switch self {
        case .a4: Size2(w: 595, h: 842)
        case .a3: Size2(w: 842, h: 1191)
        case .a5: Size2(w: 420, h: 595)
        case .b5: Size2(w: 499, h: 709)
        case .letter: Size2(w: 612, h: 792)
        case .legal: Size2(w: 612, h: 1008)
        case .infinite, .custom: nil
        }
    }

    public var isPaper: Bool { portraitSize != nil }

    public var dimensionSummary: String? {
        switch self {
        case .a4: "210 × 297 mm"
        case .a3: "297 × 420 mm"
        case .a5: "148 × 210 mm"
        case .b5: "176 × 250 mm"
        case .letter: "8.5 × 11 in"
        case .legal: "8.5 × 14 in"
        case .infinite, .custom: nil
        }
    }

    public func displayName(language: FlowrrLanguage = .current) -> String {
        switch self {
        case .infinite: FlowrrStrings.text("无限画板", language: language)
        case .a4: "A4"
        case .a3: "A3"
        case .a5: "A5"
        case .b5: "B5"
        case .letter: "US Letter"
        case .legal: "US Legal"
        case .custom: FlowrrStrings.text("自定义尺寸", language: language)
        }
    }
}

public struct CanvasPageSetup: Codable, Equatable, Hashable {
    public static let storageKey = "canvasPageSetup"
    public static let minCustomDimension: Double = 200
    public static let maxCustomDimension: Double = 10_000
    public static let defaultCustomWidth: Double = 960
    public static let defaultCustomHeight: Double = 640

    public static let infinite = CanvasPageSetup(preset: .infinite)

    public var preset: CanvasPagePreset
    public var orientation: CanvasPageOrientation
    public var customWidth: Double
    public var customHeight: Double

    public init(
        preset: CanvasPagePreset = .infinite,
        orientation: CanvasPageOrientation = .portrait,
        customWidth: Double = defaultCustomWidth,
        customHeight: Double = defaultCustomHeight
    ) {
        self.preset = preset
        self.orientation = orientation
        self.customWidth = Self.clampedDimension(customWidth, fallback: Self.defaultCustomWidth)
        self.customHeight = Self.clampedDimension(customHeight, fallback: Self.defaultCustomHeight)
    }

    public var pageSize: Size2? {
        switch preset {
        case .infinite:
            return nil
        case .custom:
            return Size2(
                w: Self.clampedDimension(customWidth, fallback: Self.defaultCustomWidth),
                h: Self.clampedDimension(customHeight, fallback: Self.defaultCustomHeight)
            )
        default:
            guard let base = preset.portraitSize else { return nil }
            return orientation == .landscape ? Size2(w: base.h, h: base.w) : base
        }
    }

    public var isPaged: Bool { pageSize != nil }

    public static func clampedDimension(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value.rounded(), minCustomDimension), maxCustomDimension)
    }

    public func encoded() -> String {
        guard let data = try? JSONEncoder().encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }

    public static func decoded(from raw: String) -> CanvasPageSetup {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(CanvasPageSetup.self, from: data) else {
            return .infinite
        }
        return CanvasPageSetup(
            preset: decoded.preset,
            orientation: decoded.orientation,
            customWidth: decoded.customWidth,
            customHeight: decoded.customHeight
        )
    }
}

public struct CanvasPageTile: Equatable {
    public let col: Int
    public let row: Int
    public let index: Int
    public let rect: CGRect

    public init(col: Int, row: Int, index: Int, rect: CGRect) {
        self.col = col
        self.row = row
        self.index = index
        self.rect = rect
    }
}

/// 根据单页尺寸与当前内容包围盒计算自动拼接的多页画板网格。
public struct CanvasPageLayout: Equatable {
    private static let maxAxisSpan = 60

    public let pageSize: Size2
    public let minCol: Int
    public let maxCol: Int
    public let minRow: Int
    public let maxRow: Int

    public var columns: Int { maxCol - minCol + 1 }
    public var rows: Int { maxRow - minRow + 1 }
    public var pageCount: Int { columns * rows }

    public var sheetBounds: CGRect {
        CGRect(
            x: CGFloat(minCol) * pageSize.w,
            y: CGFloat(minRow) * pageSize.h,
            width: CGFloat(columns) * pageSize.w,
            height: CGFloat(rows) * pageSize.h
        )
    }

    public var tiles: [CanvasPageTile] {
        var result: [CanvasPageTile] = []
        result.reserveCapacity(pageCount)
        var idx = 1
        for row in minRow...maxRow {
            for col in minCol...maxCol {
                let rect = CGRect(
                    x: CGFloat(col) * pageSize.w,
                    y: CGFloat(row) * pageSize.h,
                    width: pageSize.w,
                    height: pageSize.h
                )
                result.append(CanvasPageTile(col: col, row: row, index: idx, rect: rect))
                idx += 1
            }
        }
        return result
    }

    public static func layout(pageSize: Size2, contentBounds: CGRect?) -> CanvasPageLayout {
        let w = max(1, CGFloat(pageSize.w))
        let h = max(1, CGFloat(pageSize.h))
        guard let bounds = contentBounds, !bounds.isNull, !bounds.isEmpty else {
            return CanvasPageLayout(pageSize: pageSize, minCol: 0, maxCol: 0, minRow: 0, maxRow: 0)
        }
        let epsilon: CGFloat = 0.001
        var minCol = min(0, Int(floor(bounds.minX / w)))
        var maxCol = max(0, Int(floor((bounds.maxX - epsilon) / w)))
        var minRow = min(0, Int(floor(bounds.minY / h)))
        var maxRow = max(0, Int(floor((bounds.maxY - epsilon) / h)))

        if maxCol - minCol + 1 > maxAxisSpan {
            minCol = max(minCol, -maxAxisSpan / 2)
            maxCol = min(maxCol, minCol + maxAxisSpan - 1)
        }
        if maxRow - minRow + 1 > maxAxisSpan {
            minRow = max(minRow, -maxAxisSpan / 2)
            maxRow = min(maxRow, minRow + maxAxisSpan - 1)
        }
        return CanvasPageLayout(pageSize: pageSize, minCol: minCol, maxCol: maxCol, minRow: minRow, maxRow: maxRow)
    }

    /// 计算画布图元（节点与分组）的整体包围盒，用于触发自动拼接。
    public static func contentBounds(for graph: Graph, extra: CGRect? = nil) -> CGRect? {
        var bounds = CGRect.null
        for node in graph.nodes {
            bounds = bounds.union(node.rect.cgRect)
        }
        for rect in GraphGrouping.bounds(in: graph).values {
            bounds = bounds.union(rect)
        }
        if let extra, !extra.isNull, !extra.isEmpty {
            bounds = bounds.union(extra)
        }
        return bounds.isNull ? nil : bounds
    }
}
