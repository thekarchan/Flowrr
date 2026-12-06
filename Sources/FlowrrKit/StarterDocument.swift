import Foundation

public extension FlowDocument {
    static var example: FlowDocument {
        let nodes: [Node] = [
            Node(id: "n1", type: .actor, text: FlowrrStrings.text("客户"), pos: Vec2(x: 210, y: 30), size: Size2(w: 130, h: 42)),
            Node(id: "n2", type: .process, text: FlowrrStrings.text("提交订单"), pos: Vec2(x: 210, y: 112), size: Size2(w: 130, h: 42)),
            Node(id: "n3", type: .decision, text: FlowrrStrings.text("库存充足？"), pos: Vec2(x: 198, y: 190), size: Size2(w: 154, h: 70)),
            Node(id: "n4", type: .process, text: FlowrrStrings.text("发起付款"), pos: Vec2(x: 70, y: 300), size: Size2(w: 130, h: 42)),
            Node(id: "n5", type: .process, text: FlowrrStrings.text("通知缺货"), pos: Vec2(x: 350, y: 300), size: Size2(w: 130, h: 42)),
            Node(id: "n6", type: .decision, text: FlowrrStrings.text("付款成功？"), pos: Vec2(x: 58, y: 382), size: Size2(w: 154, h: 70)),
            Node(id: "n7", type: .system, text: FlowrrStrings.text("确认订单"), pos: Vec2(x: 0, y: 492), size: Size2(w: 128, h: 42)),
            Node(id: "n8", type: .process, text: FlowrrStrings.text("提示重试"), pos: Vec2(x: 154, y: 492), size: Size2(w: 128, h: 42))
        ]
        let connections: [(String, String, String?)] = [
            ("n1", "n2", nil), ("n2", "n3", nil), ("n3", "n4", FlowrrStrings.text("是")), ("n3", "n5", FlowrrStrings.text("否")),
            ("n4", "n6", nil), ("n6", "n7", FlowrrStrings.text("是")), ("n6", "n8", FlowrrStrings.text("否"))
        ]
        let edges = connections.enumerated().map { index, connection in
            Edge(id: "e\(index + 1)", from: Endpoint(node: connection.0),
                 to: Endpoint(node: connection.1), label: connection.2)
        }
        return FlowDocument(
            meta: Meta(title: FlowrrStrings.text("示例 · 下单流程"), createdAt: ISO8601DateFormatter().string(from: Date())),
            graph: Graph(nodes: nodes, edges: edges)
        )
    }

    /// 新建文档时的起点：两个节点、一条边，保证打开就有东西可看。
    static var starter: FlowDocument {
        FlowDocument(
            id: UUID(),
            meta: Meta(title: "未命名", createdAt: ISO8601DateFormatter().string(from: Date())),
            themeId: .mono,
            layout: .manual,
            graph: Graph(
                nodes: [
                    Node(id: "n1", type: .actor, text: "用户", pos: Vec2(x: 80, y: 80), size: Size2(w: 96, h: 44)),
                    Node(id: "n2", type: .process, text: "提交订单", pos: Vec2(x: 64, y: 184), size: Size2(w: 128, h: 48))
                ],
                edges: [
                    Edge(id: "e1", from: Endpoint(node: "n1", port: .s), to: Endpoint(node: "n2", port: .n))
                ],
                groups: []
            )
        )
    }
}
