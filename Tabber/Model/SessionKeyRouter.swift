/// Pure routing for switcher and session hot-key presses and releases (`SwitcherController`).
nonisolated enum SessionKeyRouter {
    /// What a registered hot key represents: the switcher's own ⌘⇥ / ⌘⇧⇥,
    /// or one of the session keys (`SessionKeys.Action`).
    enum Key: Sendable, Hashable {
        case next
        case previous
        case session(SessionKeys.Action)
    }

    /// What the controller does in response to a hot-key press.
    enum PressEffect: Sendable, Equatable {
        case open(backward: Bool)
        case send(SwitcherState.Event)
        case cancelAndOpenSettings
        case ignore
    }

    /// Routes a hot-key press given whether a switcher session is currently active.
    static func press(_ key: Key, isSessionActive: Bool) -> PressEffect {
        switch key {
        case .next, .previous:
            let backward = key == .previous
            return isSessionActive ? .send(.tabDown(backward: backward)) : .open(backward: backward)
        case let .session(action):
            guard isSessionActive else { return .ignore }
            switch action {
            case .next: return .send(.tabDown(backward: false))
            case .previous: return .send(.tabDown(backward: true))
            case .left, .up: return .send(.arrowDown(by: -1))
            case .right, .down: return .send(.arrowDown(by: 1))
            case .escape: return .send(.cancel)
            case .quit: return .send(.quitSelected)
            case .hide: return .send(.hideSelected)
            case .close: return .send(.closeSelected)
            case .settings: return .cancelAndOpenSettings
            case .swallow: return .ignore
            }
        }
    }

    /// Routes a hot-key release to the session event it triggers, or `nil` when releasing the key does nothing.
    static func release(_ key: Key) -> SwitcherState.Event? {
        switch key {
        case .next, .previous,
             .session(.next), .session(.previous),
             .session(.left), .session(.right), .session(.up), .session(.down):
            .tabUp
        case .session(.escape), .session(.quit), .session(.hide), .session(.close),
             .session(.settings), .session(.swallow):
            nil
        }
    }
}
