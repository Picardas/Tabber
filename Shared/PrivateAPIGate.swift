/// The one order every private-API gate checks in: the kill switch,
/// then the macOS version, then the symbol, then the gate's own extras. Each gate keeps its
/// own `supportedMajors`, on purpose: widening one is re-checked alone.
nonisolated enum PrivateAPIGate {
    /// What stopped a gate, the first in the order.
    enum Block: Equatable, Sendable {
        case disabled, untestedMacOS, missingSymbol
    }

    /// Nil when none blocks. `symbol` is asked only once the kill switch and the version
    /// pass, so a lookup (`dlsym`) still runs only on a checked macOS with the switch off.
    static func order(killSwitch: Bool, osSupported: Bool, symbol: @autoclosure () -> Bool = true) -> Block? {
        if killSwitch { return .disabled }
        guard osSupported else { return .untestedMacOS }
        return symbol() ? nil : .missingSymbol
    }
}
