import AppKit

public enum ExportBackgroundCorner: String, CaseIterable, Codable, Sendable {
    case square
    case rounded

    public var cornerRadius: CGFloat {
        switch self {
        case .square: 0
        case .rounded: 16
        }
    }
}

public struct ExportOptions {
    public var scale: CGFloat
    public var padding: CGFloat
    public var appearance: Appearance
    public var fillBackground: Bool
    public var backgroundCornerRadius: CGFloat
    public var includeVisualExtent: Bool

    public init(
        scale: CGFloat = 2,
        padding: CGFloat = 32,
        appearance: Appearance = .light,
        fillBackground: Bool = true,
        backgroundCornerRadius: CGFloat = 0,
        includeVisualExtent: Bool = false
    ) {
        self.scale = scale
        self.padding = padding
        self.appearance = appearance
        self.fillBackground = fillBackground
        self.backgroundCornerRadius = backgroundCornerRadius
        self.includeVisualExtent = includeVisualExtent
    }
}

public enum ExportError: LocalizedError {
    case contextUnavailable
    case encodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .contextUnavailable: return FlowrrStrings.text("无法创建导出上下文")
        case .encodingFailed(let what):
            return FlowrrStrings.format("export.encodingError", fallback: "%@ 编码失败", FlowrrStrings.text(what))
        }
    }
}

/// 导出：内容包围盒 + 内边距 = 页面。
public enum Exporter {
    public static func exportBounds(_ document: FlowDocument, padding: CGFloat = 32) -> CGRect {
        exportBounds(content: document.contentBounds, padding: padding)
    }

    static func exportBounds(_ document: FlowDocument, options: ExportOptions) -> CGRect {
        let content = options.includeVisualExtent
            ? Renderer.visualBounds(of: document, appearance: options.appearance) : document.contentBounds
        return exportBounds(content: content, padding: options.padding)
    }

    private static func exportBounds(content: CGRect, padding: CGFloat) -> CGRect {
        let bounds = content.insetBy(dx: -padding, dy: -padding)
        return CGRect(
            x: bounds.minX,
            y: bounds.minY,
            width: ceil(bounds.width * 2) / 2,
            height: ceil(bounds.height * 2) / 2
        )
    }

    /// 矢量 PDF：文本仍是文本（可选中）。
    public static func pdf(
        document: FlowDocument, options: ExportOptions = ExportOptions(), paginateFrames: Bool = false
    ) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data) else {
            throw ExportError.contextUnavailable
        }
        guard let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw ExportError.contextUnavailable
        }
        if paginateFrames {
            for page in PresentationPage.pages(in: document) {
                let bounds = exportBounds(content: page.bounds, padding: options.padding)
                drawPDFPage(page.content(in: document), options: options, bounds: bounds, context: context,
                            clip: page.frameID == nil ? nil : page.bounds)
            }
        } else {
            drawPDFPage(document, options: options, bounds: exportBounds(document, options: options),
                        context: context, clip: nil)
        }
        context.closePDF()
        return data as Data
    }

    private static func drawPDFPage(
        _ document: FlowDocument, options: ExportOptions, bounds: CGRect,
        context: CGContext, clip: CGRect?
    ) {
        var mediaBox = CGRect(origin: .zero, size: bounds.size)
        let geometry = Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size)
        context.beginPDFPage([kCGPDFContextMediaBox as String: geometry] as CFDictionary)
        render(document: document, options: options, bounds: bounds, context: context, clip: clip, selectableText: true)
        context.endPDFPage()
    }

    /// 位图 PNG：按 scale 输出（2x / 3x）。
    public static func png(document: FlowDocument, options: ExportOptions = ExportOptions()) throws -> Data {
        let bounds = exportBounds(document, options: options)
        let scale = max(options.scale, 1)
        guard let pixelWidth = Int(exactly: (bounds.width * scale).rounded()),
              let pixelHeight = Int(exactly: (bounds.height * scale).rounded()),
              pixelWidth > 0, pixelHeight > 0,
              pixelWidth <= 16_384, pixelHeight <= 16_384,
              pixelWidth * pixelHeight <= 64_000_000 else {
            throw ExportError.encodingFailed("PNG 尺寸过大或无效")
        }
        return try bitmap(width: pixelWidth, height: pixelHeight, size: bounds.size) { context in
            render(document: document, options: options, bounds: bounds, context: context)
        }
    }

    public static func thumbnail(document: FlowDocument) throws -> Data {
        let dimension = 512
        let bounds = CGRect(x: 0, y: 0, width: dimension, height: dimension)
        let transform = CanvasTransform.fit(content: document.contentBounds, in: bounds.size, padding: 24)
        return try bitmap(width: dimension, height: dimension, size: bounds.size) { context in
            render(document: document, options: ExportOptions(), bounds: bounds, context: context, transform: transform)
        }
    }

    /// Quick Look renders the saved graph, including packages without a cached thumbnail.
    public static func previewPDF(at url: URL) throws -> Data {
        let (document, _) = try FlowdocPackage.read(from: url)
        return try pdf(document: document, options: ExportOptions(includeVisualExtent: true))
    }

    private static func bitmap(
        width: Int, height: Int, size: CGSize, draw: (CGContext) -> Void
    ) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw ExportError.contextUnavailable
        }
        rep.size = size

        guard let base = NSGraphicsContext(bitmapImageRep: rep) else {
            throw ExportError.contextUnavailable
        }
        draw(base.cgContext)

        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw ExportError.encodingFailed("PNG")
        }
        return data
    }

    // MARK: 私有

    private static func render(
        document: FlowDocument,
        options: ExportOptions,
        bounds: CGRect,
        context: CGContext,
        transform: CanvasTransform = CanvasTransform(),
        clip: CGRect? = nil,
        selectableText: Bool = false
    ) {
        let theme = Theme.resolve(document.themeId, appearance: options.appearance)

        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)

        let graphics = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        if options.fillBackground {
            let radius = min(max(options.backgroundCornerRadius, 0), min(bounds.width, bounds.height) / 2)
            let backgroundPath = radius > 0
                ? NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
                : NSBezierPath(rect: bounds)
            if radius > 0 {
                backgroundPath.addClip()
            }
            theme.canvas.setFill()
            backgroundPath.fill()
        }
        if let clip { context.clip(to: clip) }

        Renderer.draw(
            document: document,
            theme: theme,
            selection: [],
            transform: transform,
            in: bounds,
            fillBackground: false,
            selectableText: selectableText
        )

        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }
}
