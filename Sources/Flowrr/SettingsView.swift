import AppKit
import SwiftUI
import FlowrrKit

enum AppAppearance: String, CaseIterable {
    case system, light, dark

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: String {
        switch self {
        case .system: L("跟随系统")
        case .light: L("浅色")
        case .dark: L("深色")
        }
    }
}

@MainActor
final class AppIconManager {
    private static var appearanceObservation: NSKeyValueObservation?

    static func install() {
        apply()
        guard appearanceObservation == nil else { return }
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in
                apply()
            }
        }
    }

    static func apply() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let imageName = isDark ? "AppIconDark" : "AppIconLight"
        NSApp.applicationIconImage = NSImage(named: imageName)
    }
}

struct SettingsView: View {
    @AppStorage("appAppearance") private var appAppearance = AppAppearance.system
    @AppStorage(FlowrrLanguage.preferenceKey) private var appLanguage = FlowrrLanguage.system
    @AppStorage("defaultTheme") private var defaultTheme: String = ThemeID.mono.rawValue
    @AppStorage("showGrid") private var showGrid = true
    @AppStorage("showCoordinates") private var showCoordinates = false
    @AppStorage("snapToGrid") private var snapToGrid = false
    @AppStorage("smartGuides") private var smartGuides = true
    @AppStorage("autosaveSeconds") private var autosaveSeconds = 5
    @AppStorage(ExportPreferences.transparentBackgroundKey) private var exportTransparentBackground = false
    @AppStorage(ExportPreferences.backgroundCornerKey) private var exportBackgroundCorner = ExportBackgroundCorner.rounded
    @AppStorage("defaultEdgeKind") private var defaultEdgeKind = EdgeKind.orthogonal
    @AppStorage("defaultArrowStyle") private var defaultArrowStyle = ArrowStyle.end
    @AppStorage(CanvasPageSetup.storageKey) private var pageSetupStorage = ""
    @AppStorage(MCPConfiguration.rootStorageKey) private var mcpRootPath = ""

    private var pageSetupBinding: Binding<CanvasPageSetup> {
        Binding(
            get: { CanvasPageSetup.decoded(from: pageSetupStorage) },
            set: { pageSetupStorage = $0.encoded() }
        )
    }

    private enum Tab: Hashable {
        case appearance, canvas, files, mcp
    }

    private enum MCPTestStatus: Equatable {
        case idle
        case testing
        case passed(Int)
        case failed(String)
    }

    @State private var selectedTab: Tab = .appearance
    @State private var mcpCopiedFeedback: String?
    @State private var mcpTestStatus: MCPTestStatus = .idle

    var body: some View {
        TabView(selection: $selectedTab) {
            Form {
                Section {
                    Picker(L("语言"), selection: $appLanguage) {
                        Text(L("跟随系统")).tag(FlowrrLanguage.system)
                        Text("简体中文").tag(FlowrrLanguage.simplifiedChinese)
                        Text("繁體中文").tag(FlowrrLanguage.traditionalChinese)
                        Text("English").tag(FlowrrLanguage.english)
                    }
                    Picker(L("应用外观"), selection: $appAppearance) {
                        ForEach(AppAppearance.allCases, id: \.self) { appearance in
                            Text(appearance.title).tag(appearance)
                        }
                    }
                } header: {
                    Text(L("外观"))
                }
                Section {
                    Picker(L("默认主题"), selection: $defaultTheme) {
                        ForEach(ThemeID.allCases, id: \.self) { theme in
                            Text(theme.localizedTitle(language: appLanguage.resolved)).tag(theme.rawValue)
                        }
                    }
                } header: {
                    Text(L("新建文档"))
                } footer: {
                    Text(L("只影响新建文档；已有文档的主题保存在文件里。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(L("外观"), systemImage: "paintbrush") }
            .tag(Tab.appearance)

            Form {
                Section(L("画布")) {
                    Toggle(L("显示网格"), isOn: $showGrid)
                    Toggle(L("显示坐标"), isOn: $showCoordinates)
                    Toggle(L("吸附到网格"), isOn: $snapToGrid)
                    Toggle(L("智能参考线"), isOn: $smartGuides)
                }

                Section {
                    Picker(L("画板尺寸"), selection: Binding(
                        get: { pageSetupBinding.wrappedValue.preset },
                        set: { preset in
                            var next = pageSetupBinding.wrappedValue
                            next.preset = preset
                            pageSetupBinding.wrappedValue = next
                        }
                    )) {
                        Text(L("无限画板")).tag(CanvasPagePreset.infinite)
                        Divider()
                        ForEach(CanvasPagePreset.paperPresets, id: \.self) { preset in
                            let label = preset.dimensionSummary.map { "\(preset.displayName()) (\($0))" } ?? preset.displayName()
                            Text(label).tag(preset)
                        }
                        Divider()
                        Text(L("自定义尺寸")).tag(CanvasPagePreset.custom)
                    }
                    if pageSetupBinding.wrappedValue.preset.isPaper {
                        Picker(L("方向"), selection: Binding(
                            get: { pageSetupBinding.wrappedValue.orientation },
                            set: { orientation in
                                var next = pageSetupBinding.wrappedValue
                                next.orientation = orientation
                                pageSetupBinding.wrappedValue = next
                            }
                        )) {
                            Text(L("纵向")).tag(CanvasPageOrientation.portrait)
                            Text(L("横向")).tag(CanvasPageOrientation.landscape)
                        }
                    }
                    if pageSetupBinding.wrappedValue.preset == .custom {
                        HStack {
                            Text(L("宽度 (pt)"))
                            Spacer()
                            TextField("960", value: Binding(
                                get: { Int(pageSetupBinding.wrappedValue.customWidth) },
                                set: { value in
                                    var next = pageSetupBinding.wrappedValue
                                    next.customWidth = CanvasPageSetup.clampedDimension(Double(value), fallback: next.customWidth)
                                    pageSetupBinding.wrappedValue = next
                                }
                            ), format: .number)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                        }
                        HStack {
                            Text(L("高度 (pt)"))
                            Spacer()
                            TextField("640", value: Binding(
                                get: { Int(pageSetupBinding.wrappedValue.customHeight) },
                                set: { value in
                                    var next = pageSetupBinding.wrappedValue
                                    next.customHeight = CanvasPageSetup.clampedDimension(Double(value), fallback: next.customHeight)
                                    pageSetupBinding.wrappedValue = next
                                }
                            ), format: .number)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                        }
                    }
                } header: {
                    Text(L("背景画板"))
                } footer: {
                    Text(L("超出单页时会自动拼接新画板，选择后会作为下次打开的默认画板尺寸。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section(L("新建连线")) {
                    Picker(L("线路"), selection: $defaultEdgeKind) {
                        Text(L("直线")).tag(EdgeKind.straight)
                        Text(L("正交")).tag(EdgeKind.orthogonal)
                    }
                    Picker(L("箭头"), selection: $defaultArrowStyle) {
                        Text(L("无")).tag(ArrowStyle.none)
                        Text(L("终点")).tag(ArrowStyle.end)
                        Text(L("双向")).tag(ArrowStyle.both)
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(L("画布"), systemImage: "square.grid.3x3") }
            .tag(Tab.canvas)

            Form {
                Section(L("文件")) {
                    Picker(L("自动保存间隔"), selection: $autosaveSeconds) {
                        Text(L("5 秒")).tag(5)
                        Text(L("15 秒")).tag(15)
                        Text(L("30 秒")).tag(30)
                    }
                    .onChange(of: autosaveSeconds) { _, seconds in
                        NSDocumentController.shared.autosavingDelay = TimeInterval(seconds)
                    }
                }
                Section {
                    Toggle(L("默认透明背景"), isOn: $exportTransparentBackground)
                    if !exportTransparentBackground {
                        Picker(L("背景边角"), selection: $exportBackgroundCorner) {
                            Text(L("直角")).tag(ExportBackgroundCorner.square)
                            Text(L("圆角")).tag(ExportBackgroundCorner.rounded)
                        }
                    }
                } header: {
                    Text(L("导出与复制图片"))
                } footer: {
                    Text(L("默认应用于导出图片与“复制为图片”（⇧⌘C）。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section(L("关于")) {
                    LabeledContent(L("版本"), value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.5")
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(L("文件"), systemImage: "doc") }
            .tag(Tab.files)

            mcpSettingsTab
                .tabItem { Label("AI / MCP", systemImage: "sparkles") }
                .tag(Tab.mcp)
        }
        .frame(width: 500, height: 420)
        .preferredColorScheme(appAppearance.colorScheme)
        .environment(\.locale, appLanguage.resolved.locale)
        .onChange(of: appLanguage) { _, language in
            AppLocalization.apply(language)
        }
    }

    private var effectiveMCPRoot: String {
        mcpRootPath.isEmpty ? MCPConfiguration.defaultRootPath() : mcpRootPath
    }

    private var mcpCommandPath: String {
        MCPConfiguration.commandPath()
    }

    private var mcpBinaryAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: mcpCommandPath)
    }

    private var mcpConfigJSON: String {
        MCPConfiguration.configJSON(commandPath: mcpCommandPath, rootPath: effectiveMCPRoot)
    }

    private var mcpSettingsTab: some View {
        Form {
            Section {
                LabeledContent(L("mcp.status")) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(mcpBinaryAvailable ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(mcpBinaryAvailable ? L("mcp.status.ready") : L("mcp.status.missing"))
                    }
                }
                LabeledContent(L("mcp.toolsCount")) {
                    Text("\(FlowrrAutomation.Operation.allCases.count)")
                        .monospacedDigit()
                }
                HStack {
                    Button(L("mcp.testButton")) {
                        runMCPHandshakeTest()
                    }
                    .disabled(!mcpBinaryAvailable || mcpTestStatus == .testing)
                    Spacer()
                    switch mcpTestStatus {
                    case .idle:
                        EmptyView()
                    case .testing:
                        ProgressView()
                            .controlSize(.small)
                    case .passed(let count):
                        Label(L("mcp.testPassed", count), systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    case .failed(let reason):
                        Label(reason, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }
            } header: {
                Text(L("mcp.section.service"))
            }

            Section {
                HStack(spacing: 8) {
                    Text(effectiveMCPRoot)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(L("mcp.chooseFolder")) {
                        chooseMCPRootFolder()
                    }
                }
            } header: {
                Text(L("mcp.section.root"))
            } footer: {
                Text(L("mcp.rootFooter"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(mcpConfigJSON)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))

                HStack(spacing: 8) {
                    Button(L("mcp.copyConfig")) {
                        copyToPasteboard(mcpConfigJSON, message: L("mcp.copied"))
                    }
                    Button(L("mcp.copyCommand")) {
                        let cmd = MCPConfiguration.cliCommand(commandPath: mcpCommandPath, rootPath: effectiveMCPRoot)
                        copyToPasteboard(cmd, message: L("mcp.copied"))
                    }
                    Spacer()
                    if let feedback = mcpCopiedFeedback {
                        Label(feedback, systemImage: "checkmark")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(L("mcp.section.config"))
            }
        }
        .formStyle(.grouped)
    }

    private func chooseMCPRootFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: effectiveMCPRoot, isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            mcpRootPath = url.path
            mcpTestStatus = .idle
        }
    }

    private func copyToPasteboard(_ text: String, message: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        mcpCopiedFeedback = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if mcpCopiedFeedback == message {
                mcpCopiedFeedback = nil
            }
        }
    }

    private func runMCPHandshakeTest() {
        let command = mcpCommandPath
        let root = effectiveMCPRoot
        mcpTestStatus = .testing
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.probeMCPServer(commandPath: command, rootPath: root)
            DispatchQueue.main.async {
                mcpTestStatus = result
            }
        }
    }

    private static func probeMCPServer(commandPath: String, rootPath: String) -> MCPTestStatus {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: commandPath)
        process.arguments = ["mcp", "--root", rootPath]
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = Pipe()

        let requests = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"flowrr-settings","version":"1.0"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
        ].joined(separator: "\n") + "\n"

        do {
            try process.run()
            inputPipe.fileHandleForWriting.write(Data(requests.utf8))
            inputPipe.fileHandleForWriting.closeFile()
            let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            let lines = String(decoding: output, as: UTF8.self).split(separator: "\n")
            for line in lines.reversed() {
                guard let data = line.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      (json["id"] as? Int) == 2,
                      let result = json["result"] as? [String: Any],
                      let tools = result["tools"] as? [[String: Any]] else { continue }
                return .passed(tools.count)
            }
            return .failed(L("mcp.testFailed"))
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
