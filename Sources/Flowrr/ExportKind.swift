import FlowrrKit
import Foundation
import UniformTypeIdentifiers

enum ExportPreferences {
    static let transparentBackgroundKey = "exportTransparentBackground"
    static let backgroundCornerKey = "exportBackgroundCorner"

    static func transparentBackground(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: transparentBackgroundKey) as? Bool ?? false
    }

    static func backgroundCorner(in defaults: UserDefaults = .standard) -> ExportBackgroundCorner {
        guard let raw = defaults.string(forKey: backgroundCornerKey),
              let corner = ExportBackgroundCorner(rawValue: raw) else {
            return .rounded
        }
        return corner
    }

    static func copyImageOptions(
        appearance: Appearance,
        transparentBackground: Bool = ExportPreferences.transparentBackground(),
        backgroundCorner: ExportBackgroundCorner = ExportPreferences.backgroundCorner()
    ) -> ExportOptions {
        let fillBackground = !transparentBackground
        return ExportOptions(
            padding: fillBackground ? 24 : 2,
            appearance: appearance,
            fillBackground: fillBackground,
            backgroundCornerRadius: fillBackground ? backgroundCorner.cornerRadius : 0,
            includeVisualExtent: true
        )
    }
}

enum ExportKind {
    case pdf, png, svg, markdown

    var ext: String {
        switch self {
        case .pdf: return "pdf"
        case .png: return "png"
        case .svg: return "svg"
        case .markdown: return "md"
        }
    }

    var contentType: UTType {
        switch self {
        case .pdf: return .pdf
        case .png: return .png
        case .svg: return .svg
        case .markdown: return UTType(filenameExtension: "md") ?? .plainText
        }
    }
}
