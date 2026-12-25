import AppKit
import XCTest
@testable import FlowrrKit

final class ThemeTests: XCTestCase {
    func testTextAndDiagramBoundariesMeetContrastTargets() throws {
        for id in ThemeID.allCases {
            for appearance in [Appearance.light, .dark] {
                for increased in [false, true] {
                    let theme = Theme.resolve(id, appearance: appearance, increasedContrast: increased)
                    let inactive = Theme.resolve(id, appearance: appearance, increasedContrast: increased,
                                                 isEmphasized: false)
                    let lane = try composite(theme.laneFill, over: theme.canvas)
                    let status = "\(id) \(appearance), increasedContrast=\(increased)"
                    let strictBoundary = id == .contrast || increased
                    let edgeColor = try XCTUnwrap(theme.edge.usingColorSpace(.sRGB))
                    XCTAssertEqual(edgeColor.alphaComponent, 1, accuracy: 0.001, "Edges should stay opaque to avoid dark overlap artifacts (\(status))")

                    for background in [theme.canvas, lane, theme.nodeFill, theme.noteFill] {
                        if strictBoundary {
                            XCTAssertGreaterThanOrEqual(try contrast(theme.nodeStroke, on: background), 3, status)
                        } else {
                            XCTAssertGreaterThanOrEqual(try contrast(theme.nodeStroke, on: background), 1.3, status)
                        }
                        XCTAssertGreaterThanOrEqual(try contrast(theme.selection, on: background), 3, status)
                        XCTAssertGreaterThanOrEqual(try contrast(inactive.selection, on: background), 3, status)
                        XCTAssertGreaterThanOrEqual(try contrast(theme.nodeText, on: background), 4.5, status)
                    }
                    XCTAssertGreaterThanOrEqual(try contrast(theme.edge, on: lane), strictBoundary ? 3 : 2.3, status)
                    XCTAssertGreaterThanOrEqual(try contrast(theme.groupTitle, on: lane), 4.5, status)
                    XCTAssertGreaterThanOrEqual(try contrast(theme.edgeLabel, on: theme.edgeLabelBackground), 4.5, status)
                    for color in NodeColor.allCases {
                        let style = theme.nodeColors(for: color)
                        let colorStatus = "\(status) color=\(color.rawValue)"
                        if strictBoundary {
                            XCTAssertGreaterThanOrEqual(try contrast(style.stroke, on: theme.canvas), 3, colorStatus)
                            XCTAssertGreaterThanOrEqual(try contrast(style.stroke, on: style.fill), 3, colorStatus)
                        } else {
                            XCTAssertGreaterThanOrEqual(try contrast(style.stroke, on: style.fill), 1.3, colorStatus)
                        }
                        XCTAssertGreaterThanOrEqual(try contrast(theme.nodeText, on: style.fill), 4.5, colorStatus)
                    }
                }
            }
        }
    }

    func testSelectionAdjustsLowContrastSystemTintsAndKeepsVisibleTints() throws {
        let light = Theme.resolve(.paper, appearance: .light)
        let dark = Theme.resolve(.mono, appearance: .dark)
        let yellow = NSColor(srgbRed: 1, green: 0.85, blue: 0.06, alpha: 1)
        let navy = NSColor(srgbRed: 0.1, green: 0.15, blue: 0.4, alpha: 1)
        for (accent, theme) in [(yellow, light), (navy, dark)] {
            let selection = Theme.contrastingAccent(accent, canvas: theme.canvas, fill: theme.nodeFill,
                                                    ink: theme.nodeText)
            XCTAssertGreaterThanOrEqual(try contrast(selection, on: theme.canvas), 3)
            XCTAssertGreaterThanOrEqual(try contrast(selection, on: theme.nodeFill), 3)
            XCTAssertNotEqual(selection, theme.nodeText)
        }
        XCTAssertEqual(Theme.contrastingAccent(navy, canvas: light.canvas, fill: light.nodeFill,
                                               ink: light.nodeText), navy)
    }

    func testCustomNodeColorRoundTripsAndDerivesReadableBorderAndText() throws {
        var document = FlowDocument.starter
        document.graph.nodes[0].nodeColor = .blue
        document.graph.nodes[0].customColorHex = "#ffd6e0"
        XCTAssertEqual(document.graph.nodes[0].customColorHex, "#FFD6E0")
        XCTAssertEqual(document.graph.nodes[0].nodeColor, .default)

        let decoded = try FlowdocJSON.decode(FlowdocJSON.encode(document))
        XCTAssertEqual(decoded.graph.nodes[0].customColorHex, "#FFD6E0")

        let theme = Theme.resolve(.mono, appearance: .light)
        let lightCustom = theme.nodeColors(for: .default, customHex: "#FFD6E0")
        XCTAssertEqual(Theme.hexString(for: lightCustom.fill), "#FFD6E0")
        XCTAssertGreaterThanOrEqual(try contrast(theme.contrastingText(on: lightCustom.fill), on: lightCustom.fill), 4.5)

        let darkCustom = theme.nodeColors(for: .default, customHex: "#1E293B")
        XCTAssertGreaterThanOrEqual(try contrast(theme.contrastingText(on: darkCustom.fill), on: darkCustom.fill), 4.5)

        document.graph.nodes[0].nodeColor = .green
        XCTAssertNil(document.graph.nodes[0].customColorHex)
        XCTAssertEqual(document.graph.nodes[0].nodeColor, .green)
    }

    private func contrast(_ color: NSColor, on background: NSColor) throws -> CGFloat {
        let text = try luminance(composite(color, over: background))
        let base = try luminance(background)
        return (max(text, base) + 0.05) / (min(text, base) + 0.05)
    }

    private func composite(_ color: NSColor, over background: NSColor) throws -> NSColor {
        let foreground = try XCTUnwrap(color.usingColorSpace(.sRGB))
        let background = try XCTUnwrap(background.usingColorSpace(.sRGB))
        let opacity = foreground.alphaComponent
        return NSColor(srgbRed: foreground.redComponent * opacity + background.redComponent * (1 - opacity),
                       green: foreground.greenComponent * opacity + background.greenComponent * (1 - opacity),
                       blue: foreground.blueComponent * opacity + background.blueComponent * (1 - opacity), alpha: 1)
    }

    private func luminance(_ color: NSColor) throws -> CGFloat {
        let rgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
}
