import AppKit
import FlowrrKit

/// 运行时实时翻译 macOS 主菜单栏（含系统自动生成的 File/Edit/View/Window/Help 及标准菜单项），
/// 保证切换语言后无需重启即可全量统一显示。
@MainActor
enum AppMenuLocalizer {
    private struct Entry {
        let en: String
        let zhHans: String
        let zhHant: String

        func title(for language: FlowrrLanguage) -> String {
            switch language.resolved {
            case .english: en
            case .simplifiedChinese: zhHans
            case .traditionalChinese: zhHant
            case .system: en
            }
        }
    }

    private static let entries: [Entry] = [
        // 顶层系统菜单
        Entry(en: "File", zhHans: "文件", zhHant: "檔案"),
        Entry(en: "Edit", zhHans: "编辑", zhHant: "編輯"),
        Entry(en: "View", zhHans: "显示", zhHant: "顯示"),
        Entry(en: "Window", zhHans: "窗口", zhHant: "視窗"),
        Entry(en: "Help", zhHans: "帮助", zhHant: "輔助說明"),

        // 应用菜单
        Entry(en: "About Flowrr", zhHans: "关于 Flowrr", zhHant: "關於 Flowrr"),
        Entry(en: "Settings…", zhHans: "设置…", zhHant: "設定…"),
        Entry(en: "Preferences…", zhHans: "偏好设置…", zhHant: "偏好設定…"),
        Entry(en: "Services", zhHans: "服务", zhHant: "服務"),
        Entry(en: "Hide Flowrr", zhHans: "隐藏 Flowrr", zhHant: "隱藏 Flowrr"),
        Entry(en: "Hide Others", zhHans: "隐藏其他", zhHant: "隱藏其他"),
        Entry(en: "Show All", zhHans: "全部显示", zhHant: "顯示全部"),
        Entry(en: "Quit Flowrr", zhHans: "退出 Flowrr", zhHant: "結束 Flowrr"),

        // 文件菜单
        Entry(en: "New", zhHans: "新建", zhHant: "新增"),
        Entry(en: "Open…", zhHans: "打开…", zhHant: "開啟…"),
        Entry(en: "Open Recent", zhHans: "打开最近使用", zhHant: "開啟最近使用過的檔案"),
        Entry(en: "Clear Menu", zhHans: "清除菜单", zhHant: "清除選單"),
        Entry(en: "Close", zhHans: "关闭", zhHant: "關閉"),
        Entry(en: "Close All", zhHans: "全部关闭", zhHant: "全部關閉"),
        Entry(en: "Save", zhHans: "存储", zhHant: "儲存"),
        Entry(en: "Save…", zhHans: "存储…", zhHant: "儲存…"),
        Entry(en: "Save As…", zhHans: "存储为…", zhHant: "另存新檔…"),
        Entry(en: "Duplicate", zhHans: "复制", zhHant: "複製"),
        Entry(en: "Rename…", zhHans: "重新命名…", zhHant: "重新命名…"),
        Entry(en: "Move To…", zhHans: "移到…", zhHant: "搬移至…"),
        Entry(en: "Revert To", zhHans: "复原到", zhHant: "回復為"),
        Entry(en: "Page Setup…", zhHans: "页面设置…", zhHant: "頁面設定…"),
        Entry(en: "Print…", zhHans: "打印…", zhHant: "列印…"),

        // 编辑菜单
        Entry(en: "Undo", zhHans: "撤销", zhHant: "還原"),
        Entry(en: "Redo", zhHans: "重做", zhHant: "重做"),
        Entry(en: "Cut", zhHans: "剪切", zhHant: "剪下"),
        Entry(en: "Copy", zhHans: "拷贝", zhHant: "拷貝"),
        Entry(en: "Paste", zhHans: "粘贴", zhHant: "貼上"),
        Entry(en: "Paste and Match Style", zhHans: "粘贴并匹配样式", zhHant: "貼上並符合樣式"),
        Entry(en: "Delete", zhHans: "删除", zhHant: "刪除"),
        Entry(en: "Select All", zhHans: "全选", zhHant: "全選"),
        Entry(en: "Find", zhHans: "查找", zhHant: "尋找"),
        Entry(en: "Find…", zhHans: "查找…", zhHant: "尋找…"),
        Entry(en: "Find and Replace…", zhHans: "查找和替换…", zhHant: "尋找與取代…"),
        Entry(en: "Find Next", zhHans: "查找下一个", zhHant: "尋找下一個"),
        Entry(en: "Find Previous", zhHans: "查找上一个", zhHant: "尋找上一個"),
        Entry(en: "Use Selection for Find", zhHans: "查找所选内容", zhHant: "使用所選範圍尋找"),
        Entry(en: "Jump to Selection", zhHans: "跳到所选内容", zhHant: "跳至所選範圍"),
        Entry(en: "Spelling and Grammar", zhHans: "拼写和语法", zhHant: "拼字與文法"),
        Entry(en: "Substitutions", zhHans: "替换", zhHant: "替代"),
        Entry(en: "Transformations", zhHans: "转换", zhHant: "轉換"),
        Entry(en: "Speech", zhHans: "语音", zhHant: "語音"),
        Entry(en: "Start Dictation…", zhHans: "开始听写…", zhHant: "開始聽寫…"),
        Entry(en: "Emoji & Symbols", zhHans: "表情与符号", zhHant: "表情符號與符號"),

        // 显示菜单
        Entry(en: "Show Toolbar", zhHans: "显示工具栏", zhHant: "顯示工具列"),
        Entry(en: "Hide Toolbar", zhHans: "隐藏工具栏", zhHant: "隱藏工具列"),
        Entry(en: "Customize Toolbar…", zhHans: "自定义工具栏…", zhHant: "自訂工具列…"),
        Entry(en: "Show Sidebar", zhHans: "显示边栏", zhHant: "顯示側邊欄"),
        Entry(en: "Hide Sidebar", zhHans: "隐藏边栏", zhHant: "隱藏側邊欄"),
        Entry(en: "Show Inspector", zhHans: "显示检查器", zhHant: "顯示檢閱器"),
        Entry(en: "Hide Inspector", zhHans: "隐藏检查器", zhHant: "隱藏檢閱器"),
        Entry(en: "Show Tab Bar", zhHans: "显示标签页栏", zhHant: "顯示標籤頁列"),
        Entry(en: "Hide Tab Bar", zhHans: "隐藏标签页栏", zhHant: "隱藏標籤頁列"),
        Entry(en: "Show All Tabs", zhHans: "显示所有标签页", zhHant: "顯示所有標籤頁"),
        Entry(en: "Enter Full Screen", zhHans: "进入全屏幕", zhHant: "進入全螢幕"),
        Entry(en: "Exit Full Screen", zhHans: "退出全屏幕", zhHant: "離開全螢幕"),

        // 窗口菜单
        Entry(en: "Minimize", zhHans: "最小化", zhHant: "縮到最小"),
        Entry(en: "Zoom", zhHans: "缩放", zhHant: "縮放"),
        Entry(en: "Fill", zhHans: "填充", zhHant: "填滿"),
        Entry(en: "Center", zhHans: "居中", zhHant: "置中"),
        Entry(en: "Move & Resize", zhHans: "移动与调整大小", zhHant: "移動與調整大小"),
        Entry(en: "Full Screen Tile", zhHans: "全屏幕平铺", zhHant: "全螢幕並排"),
        Entry(en: "Merge All Windows", zhHans: "合并所有窗口", zhHant: "合併所有視窗"),
        Entry(en: "Move Tab to New Window", zhHans: "将标签页移到新窗口", zhHant: "將標籤頁移至新視窗"),
        Entry(en: "Show Previous Tab", zhHans: "显示上一个标签页", zhHant: "顯示上一個標籤頁"),
        Entry(en: "Show Next Tab", zhHans: "显示下一个标签页", zhHant: "顯示下一個標籤頁"),
        Entry(en: "Bring All to Front", zhHans: "前置全部窗口", zhHant: "將此程式所有視窗移至最前"),

        // 帮助菜单
        Entry(en: "Flowrr Help", zhHans: "Flowrr 帮助", zhHant: "Flowrr 輔助說明"),
    ]

    private static let lookup: [String: Entry] = {
        var map: [String: Entry] = [:]
        for entry in entries {
            map[entry.en] = entry
            map[entry.zhHans] = entry
            map[entry.zhHant] = entry
        }
        return map
    }()

    static func apply(language: FlowrrLanguage) {
        guard let mainMenu = NSApp.mainMenu else { return }
        translate(menu: mainMenu, to: language.resolved)
    }

    static func translate(menu: NSMenu, to language: FlowrrLanguage) {
        if let translated = translatedTitle(for: menu.title, language: language) {
            menu.title = translated
        }
        for item in menu.items {
            if let translated = translatedTitle(for: item.title, language: language) {
                item.title = translated
            }
            if let submenu = item.submenu {
                translate(menu: submenu, to: language)
            }
        }
    }

    static func translatedTitle(for title: String, language: FlowrrLanguage) -> String? {
        if let entry = lookup[title] {
            return entry.title(for: language)
        }
        // 处理带省略号变体（"..." vs "…"）
        let normalized = title.replacingOccurrences(of: "...", with: "…")
        if normalized != title, let entry = lookup[normalized] {
            return entry.title(for: language)
        }
        return nil
    }
}
