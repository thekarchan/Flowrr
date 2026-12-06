import XCTest
@testable import FlowrrKit

final class CommandRegistryTests: XCTestCase {
    func testSearchFindsChinesePinyinSyllablesAndInitials() throws {
        let command = try XCTUnwrap(CommandRegistry.command(id: "arrange.layout"))
        XCTAssertTrue(command.matches("整理"))
        XCTAssertTrue(command.matches("zheng li bu ju"))
        XCTAssertTrue(command.matches("ZLBJ"))
        XCTAssertTrue(command.matches("arrange"))
        XCTAssertFalse(command.matches("导出"))
    }

    func testPhoneticSearchUsesTheCommandTitle() {
        let zoom = CommandSpec(id: "action", title: "缩放", category: .view) { _ in nil }
        let export = CommandSpec(id: "action", title: "导出", category: .view) { _ in nil }
        XCTAssertTrue(zoom.matches("suofang"))
        XCTAssertFalse(export.matches("suofang"))
        XCTAssertTrue(export.matches("dc"))
        XCTAssertTrue(zoom.matches("sf"))
    }

    func testFuzzySearchMatchesSubsequenceShortcutsAndLocalizedText() throws {
        let process = try XCTUnwrap(CommandRegistry.command(id: "node.create.process"))
        XCTAssertTrue(process.matches("新节"))
        XCTAssertTrue(process.matches("新建 节点"))
        XCTAssertTrue(process.matches("xjjd"))
        XCTAssertTrue(process.matches("pnode", localizedTitle: "Process Node"))

        let duplicate = try XCTUnwrap(CommandRegistry.command(id: "edit.duplicate"))
        XCTAssertTrue(duplicate.matches("⌘D"))
        XCTAssertTrue(duplicate.matches("cmd d"))
        XCTAssertTrue(duplicate.matches("cmd+d"))
        XCTAssertTrue(duplicate.matches("command d"))

        let fit = try XCTUnwrap(CommandRegistry.command(id: "view.fit"))
        XCTAssertTrue(fit.matches("shift cmd 1"))
        XCTAssertTrue(fit.matches("⇧⌘1"))
        XCTAssertTrue(fit.matches("视图"))
        XCTAssertTrue(fit.matches("view", localizedCategory: "View"))

        let edit = try XCTUnwrap(CommandRegistry.command(id: "node.edit"))
        XCTAssertTrue(edit.matches("enter"))
        XCTAssertTrue(edit.matches("return"))

        let delete = try XCTUnwrap(CommandRegistry.command(id: "node.delete"))
        XCTAssertTrue(delete.matches("delete"))
        XCTAssertTrue(delete.matches("backspace"))
    }

    func testCheatsheetSectionsFilterAndOmitEmptyCategories() {
        let allSections = CommandRegistry.cheatsheetSections()
        XCTAssertFalse(allSections.isEmpty)
        for section in allSections {
            XCTAssertFalse(section.commands.isEmpty)
            XCTAssertTrue(section.commands.allSatisfy { !$0.subtitle.isEmpty })
        }

        let layoutSections = CommandRegistry.cheatsheetSections(matching: "zlbj")
        XCTAssertEqual(layoutSections.map(\.category), [.arrange])
        XCTAssertEqual(layoutSections.first?.commands.map(\.id), ["arrange.layout"])

        let shortcutSections = CommandRegistry.cheatsheetSections(matching: "cmd+d")
        XCTAssertEqual(shortcutSections.map(\.category), [.edit])
        XCTAssertEqual(shortcutSections.first?.commands.map(\.id), ["edit.duplicate"])

        let emptySections = CommandRegistry.cheatsheetSections(matching: "不存在的快捷键xyz")
        XCTAssertTrue(emptySections.isEmpty)
    }
    func testCommandIDsAreUnique() {
        let ids = CommandRegistry.all.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "命令 id 不能重复")
    }

    func testNoDuplicateSingleKeys() {
        XCTAssertTrue(CommandRegistry.duplicateSingleKeys().isEmpty, "同一单键不能被两条命令注册")
    }

    func testSingleKeyLookup() {
        XCTAssertEqual(CanvasTool.all, [.node(.actor), .node(.process), .node(.decision), .node(.system), .node(.note), .connect])
        XCTAssertEqual(CommandRegistry.command(forSingleKey: "1")?.id, "node.create.actor")
        XCTAssertEqual(CommandRegistry.command(forSingleKey: "2")?.id, "node.create.process")
        XCTAssertEqual(CommandRegistry.command(forSingleKey: "3")?.id, "node.create.decision")
        XCTAssertEqual(CommandRegistry.command(forSingleKey: "c")?.id, "edge.connect")
        XCTAssertEqual(CommandRegistry.command(forSingleKey: "\t")?.id, "node.advance")
        XCTAssertEqual(CommandRegistry.command(forSingleKey: "\u{7f}")?.id, "node.delete")
        XCTAssertNil(CommandRegistry.command(forSingleKey: "z"))
    }

    func testDeleteDisabledWithoutSelection() {
        let spec = try! XCTUnwrap(CommandRegistry.command(id: "node.delete"))
        XCTAssertFalse(spec.isEnabled(CommandContext(selectionCount: 0)))
        XCTAssertTrue(spec.isEnabled(CommandContext(selectionCount: 1)))
    }

    func testDefaultSelectionIsNotASeparateDrawingTool() {
        XCTAssertNil(CommandRegistry.command(id: "select.tool"))
        XCTAssertNil(CommandRegistry.command(forSingleKey: "v"))
    }

    func testEveryToolbarToolMatchesItsSingleKeyAndCanBeSelectedOnBlankCanvas() throws {
        for tool in CanvasTool.all {
            let spec = try XCTUnwrap(CommandRegistry.command(forSingleKey: tool.shortcut))
            XCTAssertTrue(spec.isEnabled(CommandContext()))
            XCTAssertEqual(spec.effect(CommandContext()), .canvas(tool.intent))
        }
    }

    func testAvailableFiltersByContext() {
        let empty = CommandRegistry.available(in: CommandContext())
        XCTAssertFalse(empty.contains { $0.id == "node.delete" })
        XCTAssertFalse(empty.contains { $0.id == "select.all" }, "没有节点时全选应禁用")
        XCTAssertTrue(empty.contains { $0.id == "view.fit" })
        XCTAssertTrue(empty.contains { $0.id == "view.returnToOrigin" })
        XCTAssertTrue(empty.contains { $0.id == "view.toggleCoordinates" })

        let origin = try? XCTUnwrap(CommandRegistry.command(id: "view.returnToOrigin"))
        XCTAssertEqual(origin?.subtitle, "⇧⌘0")
        XCTAssertEqual(origin?.effect(CommandContext()), .canvas(.returnToOrigin))

        let coords = try? XCTUnwrap(CommandRegistry.command(id: "view.toggleCoordinates"))
        XCTAssertEqual(coords?.effect(CommandContext()), .toggleCoordinates)

        let selected = CommandRegistry.available(in: CommandContext(selectionCount: 1, nodeCount: 3))
        XCTAssertTrue(selected.contains { $0.id == "node.delete" })
        XCTAssertTrue(selected.contains { $0.id == "node.edit" })
        XCTAssertTrue(selected.contains { $0.id == "select.all" })
    }

    func testEffectsMapToCanvasIntents() {
        let context = CommandContext(selectionCount: 1, nodeCount: 2)
        XCTAssertEqual(CommandRegistry.command(id: "node.edit")?.effect(context), .canvas(.editSelection))
        XCTAssertEqual(CommandRegistry.command(id: "node.create.decision")?.effect(context), .canvas(.place(.decision)))
        XCTAssertEqual(CommandRegistry.command(id: "theme.next")?.effect(context), .cycleTheme)
        XCTAssertEqual(CommandRegistry.command(id: "select.all")?.effect(context), .selectAll)
        XCTAssertNil(CommandRegistry.command(id: "view.toggleInspector"))
        XCTAssertEqual(CommandRegistry.command(id: "view.present")?.effect(context), .present)
    }
}
