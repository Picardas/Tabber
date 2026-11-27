import Foundation
import ObjectiveC
import Testing
@testable import Tabber

@Suite struct ObjCSignatureTests {
    // -[NSArray objectAtIndex:] returns an object and takes an NSUInteger ("Q").
    private let objectAtIndex = NSSelectorFromString("objectAtIndex:")

    @Test func aMatchingSignaturePasses() {
        #expect(ObjCSignature.matches(NSArray.self, objectAtIndex, returns: "@", arguments: ["Q"]))
    }

    @Test func aWrongSignedIntegerFails() {
        #expect(!ObjCSignature.matches(NSArray.self, objectAtIndex, returns: "@", arguments: ["q"]))
    }

    @Test func aWrongCountOrReturnFails() {
        #expect(!ObjCSignature.matches(NSArray.self, objectAtIndex, returns: "@", arguments: ["Q", "@"]))
        #expect(!ObjCSignature.matches(NSArray.self, objectAtIndex, returns: "v", arguments: ["Q"]))
    }

    @Test func aMissingMethodFails() {
        #expect(!ObjCSignature.matches(NSArray.self, NSSelectorFromString("noSuchMethod:"), returns: "@", arguments: ["@"]))
    }

    @Test func stripQualifiersStripsOnlyLeadingObjCQualifiers() {
        #expect(ObjCSignature.stripQualifiers("r*") == "*")
        #expect(ObjCSignature.stripQualifiers("r^{CGColor=}") == "^{CGColor=}")
        #expect(ObjCSignature.stripQualifiers("rnNoORV@") == "@")
        #expect(ObjCSignature.stripQualifiers("Vv") == "v")
        // Internal and trailing characters matching qualifier letters must be preserved.
        #expect(ObjCSignature.stripQualifiers("^{CGColor=}") == "^{CGColor=}")
        #expect(ObjCSignature.stripQualifiers("{CGRect={CGPoint=dd}{CGSize=dd}}") == "{CGRect={CGPoint=dd}{CGSize=dd}}")
        #expect(ObjCSignature.stripQualifiers("^r") == "^r")
        #expect(ObjCSignature.stripQualifiers("{Foo=R}") == "{Foo=R}")
        #expect(ObjCSignature.stripQualifiers("") == "")
        #expect(ObjCSignature.stripQualifiers("rN") == "")
    }

    @Test func matchesClassMethodChecksClassMethodsOnly() {
        let arrayWithObject = NSSelectorFromString("arrayWithObject:")
        let stringWithUTF8 = NSSelectorFromString("stringWithUTF8String:")

        #expect(ObjCSignature.matchesClassMethod(NSArray.self, arrayWithObject, returns: "@", arguments: ["@"]))
        // +[NSString stringWithUTF8String:] takes `const char *` ("r*"); qualifier is stripped.
        #expect(ObjCSignature.matchesClassMethod(NSString.self, stringWithUTF8, returns: "@", arguments: ["*"]))
        // Wrong return type, wrong argument type, wrong arity, missing method, and instance-only method fail.
        #expect(!ObjCSignature.matchesClassMethod(NSArray.self, arrayWithObject, returns: "v", arguments: ["@"]))
        #expect(!ObjCSignature.matchesClassMethod(NSArray.self, arrayWithObject, returns: "@", arguments: ["Q"]))
        #expect(!ObjCSignature.matchesClassMethod(NSArray.self, arrayWithObject, returns: "@", arguments: ["@", "@"]))
        #expect(!ObjCSignature.matchesClassMethod(NSArray.self, NSSelectorFromString("noSuchClassMethod:"), returns: "@", arguments: ["@"]))
        #expect(!ObjCSignature.matchesClassMethod(NSArray.self, objectAtIndex, returns: "@", arguments: ["Q"]))
    }

    @Test func matchesWithSetsAllowsMultipleCandidateEncodings() {
        let containsObject = NSSelectorFromString("containsObject:")
        // BOOL encodes as "B" or "c" depending on ABI.
        #expect(ObjCSignature.matches(NSArray.self, containsObject, returns: ["B", "c"], arguments: [["@"]]))
        #expect(ObjCSignature.matches(NSArray.self, objectAtIndex, returns: ["@"], arguments: [["q", "Q"]]))

        #expect(!ObjCSignature.matches(NSArray.self, containsObject, returns: ["d", "f"], arguments: [["@"]]))
        #expect(!ObjCSignature.matches(NSArray.self, objectAtIndex, returns: ["@"], arguments: [["d", "f"]]))
        #expect(!ObjCSignature.matches(NSArray.self, objectAtIndex, returns: [], arguments: [["Q"]]))
        #expect(!ObjCSignature.matches(NSArray.self, objectAtIndex, returns: ["@"], arguments: [[]]))
        #expect(!ObjCSignature.matches(NSArray.self, objectAtIndex, returns: ["@"], arguments: [["Q"], ["@"]]))
    }

    @Test func returnTypeAndArgumentTypeExposeStrippedEncodings() throws {
        let method = try #require(class_getInstanceMethod(NSArray.self, objectAtIndex))
        #expect(ObjCSignature.returnType(of: method) == "@")
        #expect(ObjCSignature.argumentType(of: method, at: 0) == "@")
        #expect(ObjCSignature.argumentType(of: method, at: 1) == ":")
        #expect(ObjCSignature.argumentType(of: method, at: 2) == "Q")
        #expect(ObjCSignature.argumentType(of: method, at: 3) == nil)

        // -[NSString UTF8String] returns `const char *` ("r*"), stripped to "*".
        let utf8Method = try #require(class_getInstanceMethod(NSString.self, NSSelectorFromString("UTF8String")))
        #expect(ObjCSignature.returnType(of: utf8Method) == "*")
        #expect(ObjCSignature.argumentType(of: utf8Method, at: 2) == nil)
    }
}
