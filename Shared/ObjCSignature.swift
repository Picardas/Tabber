import Foundation
import ObjectiveC

/// Checks an Objective-C method's type signature before a private method is
/// called through `objc_msgSend`, so a changed signature means a fallback, not a crash.
nonisolated enum ObjCSignature {
    /// Strips leading Objective-C type qualifiers (`r` const, `n` in, `N` inout,
    /// `o` out, `O` bycopy, `R` byref, `V` oneway) while preserving internal encodings
    /// such as `^{CGColor=}`.
    static func stripQualifiers(_ encoding: String) -> String {
        String(encoding.drop { "rnNoORV".contains($0) })
    }

    /// The method's return type encoding with leading Objective-C qualifiers stripped.
    static func returnType(of method: Method) -> String {
        type(method_copyReturnType(method))
    }

    /// The method's argument type encoding at `index` (0 = self, 1 = _cmd, 2+ = explicit
    /// arguments), with leading Objective-C qualifiers stripped, or nil if out of range.
    static func argumentType(of method: Method, at index: UInt32) -> String? {
        guard index < method_getNumberOfArguments(method),
              let argument = method_copyArgumentType(method, index)
        else { return nil }
        return type(argument)
    }

    /// Whether instance method `selector` on `cls` returns and takes exactly these type
    /// encodings (after self and _cmd), e.g. "@" for an object, "q" for NSInteger, "Q" for
    /// NSUInteger. Leading type qualifiers such as `r` (const) are ignored.
    static func matches(_ cls: AnyClass, _ selector: Selector, returns: String, arguments: [String]) -> Bool {
        matches(class_getInstanceMethod(cls, selector), returns: [returns], arguments: arguments.map { [$0] })
    }

    /// Whether instance method `selector` on `cls` returns one of `returns` and takes
    /// arguments (after self and _cmd) each matching its allowed encoding set.
    /// Leading type qualifiers such as `r` (const) are ignored.
    static func matches(_ cls: AnyClass, _ selector: Selector, returns: Set<String>, arguments: [Set<String>]) -> Bool {
        matches(class_getInstanceMethod(cls, selector), returns: returns, arguments: arguments)
    }

    /// Whether class method `selector` on `cls` returns and takes exactly these type
    /// encodings (after self and _cmd). Leading type qualifiers such as `r` (const) are ignored.
    static func matchesClassMethod(_ cls: AnyClass, _ selector: Selector, returns: String, arguments: [String]) -> Bool {
        matches(class_getClassMethod(cls, selector), returns: [returns], arguments: arguments.map { [$0] })
    }

    private static func matches(_ method: Method?, returns: Set<String>, arguments: [Set<String>]) -> Bool {
        guard let method,
              method_getNumberOfArguments(method) == UInt32(arguments.count + 2),
              returns.contains(returnType(of: method))
        else { return false }
        for (index, expected) in arguments.enumerated() {
            guard let actual = argumentType(of: method, at: UInt32(index + 2)),
                  expected.contains(actual)
            else { return false }
        }
        return true
    }

    private static func type(_ pointer: UnsafeMutablePointer<CChar>) -> String {
        defer { free(pointer) }
        return stripQualifiers(String(cString: pointer))
    }
}
