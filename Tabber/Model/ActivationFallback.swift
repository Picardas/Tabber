import Foundation

/// When to retry an activation: immediately through Launch Services if `activate(options:)`
/// wasn't even sent, or after `delay` by retrying activation + Accessibility `makeFrontmost`
/// when a slow already-running app hasn't come forward yet (without sending a reopen event
/// that can open a stray window).
nonisolated struct ActivationFallback: Sendable, Equatable {
    static let delay: Duration = .milliseconds(500)

    /// What to do after `delay` if the activation request was sent.
    enum LaterAction: Sendable, Equatable {
        case none
        case retryActivate
    }

    var target: pid_t
    var frontmostAtCommit: pid_t?
    var ownPID: pid_t

    /// Right after `activate(options:)`: only if the request wasn't even sent.
    func shouldFallBackNow(requestSent: Bool, targetAlive: Bool, hasOtherInstance: Bool) -> Bool {
        !requestSent && isEligible(targetAlive: targetAlive, hasOtherInstance: hasOtherInstance)
    }

    /// After `delay`: only if no app has come forward at all since the commit,
    /// so the user hasn't moved on.
    func laterAction(frontmostNow: pid_t?, targetAlive: Bool) -> LaterAction {
        guard frontmostNow == frontmostAtCommit, frontmostNow != target,
              targetAlive, target != ownPID
        else { return .none }
        return .retryActivate
    }

    /// Another instance with the same bundle ID could be the one Launch Services opens.
    private func isEligible(targetAlive: Bool, hasOtherInstance: Bool) -> Bool {
        targetAlive && target != ownPID && !hasOtherInstance
    }
}
