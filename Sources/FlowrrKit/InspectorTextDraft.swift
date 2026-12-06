/// A draft owns only text typed into the inspector, independent of canvas edits.
public struct InspectorTextDraft {
    private var id: String?
    private var original = ""
    public var text = ""

    public init() {}

    public var hasChange: Bool { id != nil && text != original }

    public mutating func load(id: String?, text: String) {
        self.id = id
        original = text
        self.text = text
    }

    public mutating func takeChange() -> (id: String, text: String)? {
        guard let id, hasChange else { return nil }
        original = text
        return (id, text)
    }
}
