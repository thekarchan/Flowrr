import Foundation

/// 管理“长按 ⌘Q 退出”的纯状态机，便于无 UI 单元测试。
public final class HoldToQuitTracker {
    public enum Update: Equatable {
        case idle
        case holding(progress: Double)
        case triggered
    }

    public let requiredDuration: TimeInterval
    private var holdStart: TimeInterval?
    private var didTrigger = false

    public init(requiredDuration: TimeInterval = 2.0) {
        self.requiredDuration = max(0.1, requiredDuration)
    }

    public var isHolding: Bool { holdStart != nil && !didTrigger }

    /// 按下 ⌘Q（重复按键事件不会重置开始时间）。
    @discardableResult
    public func beginHold(at now: TimeInterval) -> Update {
        if didTrigger { return .triggered }
        if holdStart == nil {
            holdStart = now
            return .holding(progress: 0)
        }
        return tick(at: now)
    }

    /// 定时器推进进度；达到阈值时返回 `.triggered`（只触发一次）。
    @discardableResult
    public func tick(at now: TimeInterval) -> Update {
        guard let start = holdStart, !didTrigger else {
            return didTrigger ? .triggered : .idle
        }
        let elapsed = max(0, now - start)
        if elapsed >= requiredDuration {
            didTrigger = true
            holdStart = nil
            return .triggered
        }
        return .holding(progress: min(1, elapsed / requiredDuration))
    }

    /// 松开 Q、松开 ⌘ 或应用失焦时取消长按。
    public func cancel() {
        holdStart = nil
        didTrigger = false
    }
}
