import Foundation
import Testing
@testable import Tabber

/// A state with every field set away from its zero value.
private let sampleState = SettingsState(
    shortcut: .safeMode(crashes: 3), isTrusted: true, accessibilityStale: true, accessRequested: true, openAtLogin: .requiresApproval,
    preferences: SettingsPreferences(showMinimized: false, showHidden: true, allDesktops: false, showFullScreen: true,
                                     allWindows: true, restoreOnSwitch: .always, hideAppsWithoutWindows: true,
                                     windowsLayout: .list, backwardShortcut: .key(.init(keyCode: 10, shift: true)),
                                     showMenuBarIcon: true),
    capabilities: SettingsCapabilities(canSeparateMinimized: true, privateSpacesDisabled: true,
                                       isInApplicationsFolder: true),
    received: 7)

/// Every message Tabber sends, one of each kind.
private let messagesToSettings: [MessageToSettings] = [
    .state(sampleState),
    .show(previousApp: PreviousApp(pid: 501, bundleIdentifier: "com.apple.Safari")),
    .show(previousApp: PreviousApp(pid: 77, bundleIdentifier: nil)),
    .show(previousApp: nil),
]

/// Every message Settings sends: each preference with a value of its kind, and the rest.
private let messagesToTabber: [MessageToTabber] = SettingsPreference.allCases.map { preference in
    switch preference.kind {
    case .bool: .set(preference, .bool(true))
    case .restoreMode: .set(preference, .restoreMode(.always))
    case .windowsLayout: .set(preference, .windowsLayout(.list))
    case .backwardShortcut: .set(preference, .backwardShortcut(.key(.init(keyCode: 10, shift: true, control: true))))
    }
} + [.set(.allWindows, .bool(false)), .set(.restoreOnSwitch, .restoreMode(.withOption)),
     .set(.windowsLayout, .windowsLayout(.icons)), .set(.backwardShortcut, .backwardShortcut(.disabled)),
     .retry, .requestAccess, .setOpenAtLogin(true), .setOpenAtLogin(false), .setPaused(true),
     .setPaused(false), .setRecordingShortcut(true), .setRecordingShortcut(false), .quitTabber, .shown]

/// Decodes `json` as `type`, as a line from the pipe.
private func decode<Message: Decodable>(_ type: Message.Type, _ json: String) -> Message? {
    try? SettingsProtocol.decode(type, line: Array(json.utf8))
}

/// `message` encoded and read back, as the other side does.
private func roundTrip<Message: Codable>(_ message: Message) throws -> Message {
    let line = try #require(SettingsProtocol.line(message))
    #expect(line.last == SettingsProtocol.newline)
    #expect(line.filter { $0 == SettingsProtocol.newline }.count == 1)
    return try SettingsProtocol.decode(Message.self, line: line.dropLast())
}

/// The JSON object `message` encodes to.
private func object(_ message: some Encodable) throws -> [String: Any] {
    let line = try #require(SettingsProtocol.line(message))
    return try #require(JSONSerialization.jsonObject(with: Data(line.dropLast())) as? [String: Any])
}

/// `object` as a line of JSON.
private func json(_ object: [String: Any]) throws -> String {
    try #require(String(data: JSONSerialization.data(withJSONObject: object), encoding: .utf8))
}

@Suite struct SettingsProtocolRoundTripTests {
    @Test func everyMessageToSettingsSurvivesTheLine() throws {
        for message in messagesToSettings {
            #expect(try roundTrip(message) == message)
        }
    }

    @Test func everyMessageToTabberSurvivesTheLine() throws {
        for message in messagesToTabber {
            #expect(try roundTrip(message) == message)
        }
    }

    @Test func everyShortcutStatusSurvivesTheLine() throws {
        let all: [ShortcutStatus] = [.starting, .owned, .takenElsewhere, .switchedOff, .untested(major: 28),
                                     .safeMode(crashes: 2), .safeMode(crashes: 5), .unprotected,
                                     .restoreFailed(pausing: false), .restoreFailed(pausing: true)]
        for status in all {
            var state = sampleState
            state.shortcut = status
            #expect(try roundTrip(MessageToSettings.state(state)) == .state(state))
        }
    }

    @Test func everyLoginItemStatusSurvivesTheLine() throws {
        for status in LoginItemStatus.allCases {
            var state = sampleState
            state.openAtLogin = status
            #expect(try roundTrip(MessageToSettings.state(state)) == .state(state))
        }
    }

    /// Settings shows how to fix a stale grant only while Tabber says it looks stale.
    @Test func aStaleGrantSurvivesTheLineEitherWay() throws {
        for stale in [true, false] {
            var state = sampleState
            state.accessibilityStale = stale
            #expect(try roundTrip(MessageToSettings.state(state)) == .state(state))
            let fields = try object(MessageToSettings.state(state))
            #expect((fields["state"] as? [String: Any])?["accessibilityStale"] as? Bool == stale)
        }
    }

    @Test func everyMessageCarriesTheVersion() throws {
        for message in messagesToSettings {
            #expect(try object(message)["version"] as? Int == SettingsProtocol.version)
        }
        for message in messagesToTabber {
            #expect(try object(message)["version"] as? Int == SettingsProtocol.version)
        }
    }

    @Test func aStateIsFarUnderTheLineCap() throws {
        let line = try #require(SettingsProtocol.line(MessageToSettings.state(sampleState)))
        #expect(line.count < 2048)
    }

    @Test func aSetIsTheKeyAndABareValue() throws {
        let set = try object(MessageToTabber.set(.allWindows, .bool(true)))
        #expect(set["type"] as? String == "set")
        #expect(set["key"] as? String == PrefKey.allWindows)
        #expect(set["value"] as? Bool == true)
        let mode = try object(MessageToTabber.set(.restoreOnSwitch, .restoreMode(.always)))
        #expect(mode["value"] as? String == "always")
        let layout = try object(MessageToTabber.set(.windowsLayout, .windowsLayout(.list)))
        #expect(layout["value"] as? String == "list")
        let shortcut = try object(MessageToTabber.set(.backwardShortcut, .backwardShortcut(.key(.init(keyCode: 10)))))
        #expect(shortcut["value"] as? String == "cmd+10")
    }

    @Test func shownIsTheVersionAndTypeAlone() throws {
        let line = try #require(SettingsProtocol.line(MessageToTabber.shown))
        #expect(line == Array(#"{"type":"shown","version":1}"#.utf8) + [SettingsProtocol.newline])
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"shown"}"#) == .shown)
        // It's Settings' answer only: Settings doesn't take it.
        #expect(decode(MessageToSettings.self, #"{"version":1,"type":"shown"}"#) == nil)
    }
}

@Suite struct SettingsProtocolRefusalTests {
    @Test func anotherVersionIsRefused() throws {
        for message in messagesToTabber {
            var fields = try object(message)
            fields["version"] = SettingsProtocol.version + 1
            #expect(decode(MessageToTabber.self, try json(fields)) == nil)
            fields["version"] = nil
            #expect(decode(MessageToTabber.self, try json(fields)) == nil)
        }
        var state = try object(MessageToSettings.state(sampleState))
        state["version"] = 0
        #expect(decode(MessageToSettings.self, try json(state)) == nil)
    }

    @Test func anUnknownTypeIsRefused() {
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"deleteEverything"}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"state"}"#) == nil)
        #expect(decode(MessageToSettings.self, #"{"version":1,"type":"retry"}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1}"#) == nil)
    }

    @Test func anUnknownKeyIsRefusedAtTheTop() throws {
        for message in messagesToTabber {
            var fields = try object(message)
            fields["extra"] = true
            #expect(decode(MessageToTabber.self, try json(fields)) == nil, "\(message)")
        }
        for message in messagesToSettings {
            var fields = try object(message)
            fields["extra"] = 1
            #expect(decode(MessageToSettings.self, try json(fields)) == nil, "\(message)")
        }
    }

    @Test func aKeyOfAnotherTypeIsRefused() {
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"retry","enabled":true}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"quitTabber","key":"switcher.allWindows"}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"shown","enabled":true}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"shown","previousApp":null}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"setOpenAtLogin","enabled":true,"value":true}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"setPaused","enabled":true}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"setPaused","paused":true,"extra":1}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"setPaused","paused":"true"}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"setRecordingShortcut","enabled":true}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"setRecordingShortcut","recording":true,"extra":1}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"setRecordingShortcut","recording":"true"}"#) == nil)
        #expect(decode(MessageToTabber.self, #"{"version":1,"type":"retry","paused":true}"#) == nil)
        #expect(decode(MessageToSettings.self, #"{"version":1,"type":"show","state":{}}"#) == nil)
    }

    @Test func anUnknownKeyIsRefusedInsideTheState() throws {
        let nested = ["shortcut", "preferences", "capabilities"]
        for field in nested {
            var fields = try object(MessageToSettings.state(sampleState))
            var state = try #require(fields["state"] as? [String: Any])
            var inner = try #require(state[field] as? [String: Any])
            inner["extra"] = false
            state[field] = inner
            fields["state"] = state
            #expect(decode(MessageToSettings.self, try json(fields)) == nil, "extra key in \(field)")
        }
        var fields = try object(MessageToSettings.state(sampleState))
        var state = try #require(fields["state"] as? [String: Any])
        state["extra"] = 1
        fields["state"] = state
        #expect(decode(MessageToSettings.self, try json(fields)) == nil)
        var show = try object(MessageToSettings.show(previousApp: PreviousApp(pid: 5, bundleIdentifier: "a.b")))
        var previous = try #require(show["previousApp"] as? [String: Any])
        previous["extra"] = 1
        show["previousApp"] = previous
        #expect(decode(MessageToSettings.self, try json(show)) == nil)
    }

    @Test func aStateMissingAnyFieldIsRefused() throws {
        let complete = try object(MessageToSettings.state(sampleState))
        let state = try #require(complete["state"] as? [String: Any])
        for key in state.keys {
            var fields = complete
            var trimmed = state
            trimmed[key] = nil
            fields["state"] = trimmed
            #expect(decode(MessageToSettings.self, try json(fields)) == nil, "without \(key)")
        }
        let preferences = try #require(state["preferences"] as? [String: Any])
        for key in preferences.keys {
            var fields = complete
            var trimmed = state
            var inner = preferences
            inner[key] = nil
            trimmed["preferences"] = inner
            fields["state"] = trimmed
            #expect(decode(MessageToSettings.self, try json(fields)) == nil, "without preference \(key)")
        }
    }

    @Test func aStatusWithTheWrongDetailIsRefused() {
        let base = #"{"version":1,"type":"state","state":{"accessRequested":false,"accessibilityStale":false,"capabilities":{"canSeparateMinimized":true,"isInApplicationsFolder":true,"privateSpacesDisabled":false},"isTrusted":false,"openAtLogin":"enabled","preferences":{"app.showMenuBarIcon":false,"switcher.allDesktops":true,"switcher.allWindows":false,"switcher.backwardShortcut":"cmd+50","switcher.hideAppsWithoutWindows":false,"switcher.restoreOnSwitch":"withOption","switcher.showFullScreen":true,"switcher.showHidden":true,"switcher.showMinimised":true,"switcher.windowsLayout":"icons"},"received":0,"shortcut":SHORTCUT}}"#
        func state(_ shortcut: String) -> MessageToSettings? {
            decode(MessageToSettings.self, base.replacingOccurrences(of: "SHORTCUT", with: shortcut))
        }
        #expect(state(#"{"case":"owned"}"#) != nil)
        #expect(state(#"{"case":"safeMode","crashes":2}"#) != nil)
        #expect(state(#"{"case":"owned","crashes":2}"#) == nil)
        #expect(state(#"{"case":"safeMode"}"#) == nil)
        #expect(state(#"{"case":"safeMode","crashes":-1}"#) == nil)
        #expect(state(#"{"case":"untested","crashes":2}"#) == nil)
        #expect(state(#"{"case":"melting"}"#) == nil)
        #expect(state(#"{"case":"restoreFailed","pausing":true}"#) != nil)
        #expect(state(#"{"case":"restoreFailed","pausing":false}"#) != nil)
        #expect(state(#"{"case":"restoreFailed"}"#) == nil)
        #expect(state(#"{"case":"restoreFailed","pausing":"yes"}"#) == nil)
        #expect(state(#"{"case":"restoreFailed","pausing":true,"crashes":2}"#) == nil)
        #expect(decode(MessageToSettings.self, base.replacingOccurrences(of: #""received":0"#, with: #""received":-1"#)
            .replacingOccurrences(of: "SHORTCUT", with: #"{"case":"owned"}"#)) == nil)
        #expect(decode(MessageToSettings.self, base.replacingOccurrences(of: #""enabled""#, with: #""maybe""#)
            .replacingOccurrences(of: "SHORTCUT", with: #"{"case":"owned"}"#)) == nil)
    }

    @Test func capabilitiesRoundTripWithTheApplicationsFlag() throws {
        for inApplications in [false, true] {
            let capabilities = SettingsCapabilities(canSeparateMinimized: true, privateSpacesDisabled: false,
                                                    isInApplicationsFolder: inApplications)
            let data = try JSONEncoder().encode(capabilities)
            #expect(try JSONDecoder().decode(SettingsCapabilities.self, from: data) == capabilities)
        }
    }

    @Test func capabilitiesWithoutTheApplicationsFlagAreRefused() {
        let data = Data(#"{"canSeparateMinimized":true,"privateSpacesDisabled":false}"#.utf8)
        #expect((try? JSONDecoder().decode(SettingsCapabilities.self, from: data)) == nil)
    }

    @Test func aPreviousAppNeedsARealPid() {
        #expect(decode(MessageToSettings.self, #"{"version":1,"type":"show","previousApp":{"pid":0}}"#) == nil)
        #expect(decode(MessageToSettings.self, #"{"version":1,"type":"show","previousApp":{"pid":-4}}"#) == nil)
        #expect(decode(MessageToSettings.self, #"{"version":1,"type":"show","previousApp":{"pid":4}}"#)
            == .show(previousApp: PreviousApp(pid: 4, bundleIdentifier: nil)))
    }

    @Test func linesThatArentJSONAreRefused() {
        for line in ["", " ", "null", "[]", "true", "{", #"{"version":"1","type":"retry"}"#] {
            #expect(decode(MessageToTabber.self, line) == nil, "\(line)")
        }
        #expect((try? SettingsProtocol.decode(MessageToTabber.self, line: [0xFF, 0xFE])) == nil)
    }

    @Test func aLineOverTheCapIsRefusedEvenIfItDecodes() {
        let padding = String(repeating: " ", count: SettingsProtocol.maxLineBytes)
        let line = #"{"version":1,"type":"retry"}"# + padding
        #expect(decode(MessageToTabber.self, line) == nil)
        let fits = #"{"version":1,"type":"retry"}"#
            + String(repeating: " ", count: SettingsProtocol.maxLineBytes - 28)
        #expect(fits.utf8.count == SettingsProtocol.maxLineBytes)
        #expect(decode(MessageToTabber.self, fits) == .retry)
    }

    @Test func aMessageOverTheCapIsntSent() {
        let state = MessageToSettings.show(previousApp: PreviousApp(
            pid: 1, bundleIdentifier: String(repeating: "x", count: SettingsProtocol.maxLineBytes)))
        #expect(SettingsProtocol.line(state) == nil)
    }
}

/// Why a line was refused, as logged publicly: where and what kind, never a value.
@Suite struct SettingsProtocolRefusalReasonTests {
    /// The reason `line` is refused as a `MessageToTabber`, or nil if it decodes.
    private func reason(_ line: String) -> String? {
        do {
            _ = try SettingsProtocol.decode(MessageToTabber.self, line: Array(line.utf8))
            return nil
        } catch {
            return SettingsProtocol.refusal(error)
        }
    }

    @Test func aReasonNamesTheKindAndTheKeys() {
        #expect(reason("not json") == "dataCorrupted")
        #expect(reason(#"{"version":2,"type":"retry"}"#) == "dataCorrupted at version")
        #expect(reason(#"{"version":1,"type":"retry","extra":1}"#) == "dataCorrupted at extra")
        #expect(reason(#"{"version":1}"#) == "keyNotFound at type")
        #expect(reason(#"{"version":1,"type":"setOpenAtLogin","enabled":"yes"}"#) == "typeMismatch at enabled")
        #expect(reason(#"{"version":1,"type":"retry"}"#) == nil)
    }

    @Test func noValueFromTheLineIsInAReason() throws {
        let secret = "hunter2-secret"
        let lines = [
            #"{"version":1,"type":"set","key":"switcher.allWindows","value":"\#(secret)"}"#,
            #"{"version":1,"type":"set","key":"\#(secret)","value":true}"#,
            #"{"version":1,"type":"\#(secret)"}"#,
            #"{"version":"\#(secret)","type":"retry"}"#,
            #"{"version":1,"type":"setOpenAtLogin","enabled":"\#(secret)"}"#,
            "\(secret) not json",
            #"{"version":1,"type":"retry",""#,
        ]
        for line in lines {
            let refused = try #require(reason(line), "\(line)")
            #expect(!refused.contains(secret), "\(refused)")
            #expect(!refused.contains("hunter"), "\(refused)")
        }
        // The decoder's own description quotes the line; it's left out.
        let quoted = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unexpected \(secret)"))
        #expect(SettingsProtocol.refusal(quoted) == "dataCorrupted")
    }

    @Test func aKeyNameFromTheLineIsCleanedAndCapped() {
        let long = String(repeating: "k", count: 100)
        #expect(reason(#"{"version":1,"type":"retry","\#(long)":1}"#) == "dataCorrupted at " + String(repeating: "k", count: 40) + "…")
        #expect(reason(#"{"version":1,"type":"retry","a b\n%{public}@":1}"#) == "dataCorrupted at a?b???public??")
        let deep = DecodingError.typeMismatch(Int.self, .init(codingPath: (0..<9).map { AnyCodingKey("k\($0)") },
                                                              debugDescription: ""))
        #expect(SettingsProtocol.refusal(deep) == "typeMismatch at ….k3.k4.k5.k6.k7.k8")
        #expect(SettingsProtocol.refusal(CocoaError(.fileNoSuchFile)) == "notDecoded")
    }
}

/// Settings may change only its own preferences, each with a value of its type.
@Suite struct SettingsWhitelistTests {
    @Test func theWhitelistIsExactlySettingsPreferences() {
        let whitelist = Set(SettingsPreference.allCases.map(\.rawValue))
        #expect(whitelist == [PrefKey.showMinimized, PrefKey.showHidden, PrefKey.allDesktops, PrefKey.showFullScreen,
                              PrefKey.allWindows, PrefKey.restoreOnSwitch, PrefKey.hideAppsWithoutWindows,
                              PrefKey.windowsLayout, PrefKey.backwardShortcut, PrefKey.showMenuBarIcon])
    }

    @Test func everyListedKeyDecodes() {
        for preference in SettingsPreference.allCases {
            let value = switch preference.kind {
            case .bool: "true"
            case .restoreMode: #""always""#
            case .windowsLayout: #""list""#
            case .backwardShortcut: #""cmd+10""#
            }
            let line = #"{"version":1,"type":"set","key":"\#(preference.rawValue)","value":\#(value)}"#
            #expect(decode(MessageToTabber.self, line) != nil, "\(preference)")
        }
    }

    @Test func noOtherStoredKeyCanBeSet() {
        let others = ["switcher.includeOtherSpaces", PrefKey.disablePrivateSpaces, PrefKey.disableAXWindowID,
                      PrefKey.disableAXRemoteWindows, "switcher.disableKeptElements", PrefKey.disableScrollTap,
                      PrefKey.disableModifierCommit, PrefKey.disableWindowTags, PrefKey.disableTakeover,
                      PrefKey.disableCalendarIcon, PrefKey.disableDockGlass, PrefKey.calendarIconPending,
                      PrefKey.dockGlassPending, PrefKey.savedNativeSwitcherState,
                      PrefKey.savedWindowCycleHotKeyState, PrefKey.appRunning,
                      PrefKey.recentCrashes, PrefKey.hasLaunched, PrefKey.notifiedUntestedMajor,
                      PrefKey.accessRequested, "NSWindow Frame Settings", "showMinimised", ""]
        for key in others {
            for value in ["true", "false", "1", #""always""#] {
                let line = #"{"version":1,"type":"set","key":"\#(key)","value":\#(value)}"#
                #expect(decode(MessageToTabber.self, line) == nil, "\(key) = \(value)")
            }
        }
    }

    @Test func aValueOfTheWrongTypeIsRefused() {
        for preference in SettingsPreference.allCases {
            let wrong = switch preference.kind {
            case .bool: [#""true""#, "1", "0", "null", #""always""#, "[]"]
            case .restoreMode: ["true", "1", "null", #""sometimes""#, #""Always""#, #""""#]
            case .windowsLayout: ["true", "1", "null", #""grid""#, #""Icons""#, #""""#]
            case .backwardShortcut: ["true", "1", "null", #""50""#, #""cmd+48""#, #""cmd+999""#, #""""#]
            }
            for value in wrong {
                let line = #"{"version":1,"type":"set","key":"\#(preference.rawValue)","value":\#(value)}"#
                #expect(decode(MessageToTabber.self, line) == nil, "\(preference) = \(value)")
            }
            #expect(decode(MessageToTabber.self, #"{"version":1,"type":"set","key":"\#(preference.rawValue)"}"#) == nil)
        }
    }

    @Test func eachValueFitsOnlyItsKind() {
        for preference in SettingsPreference.allCases {
            #expect(SettingsValue.bool(true).fits(preference) == (preference.kind == .bool))
            #expect(SettingsValue.restoreMode(.always).fits(preference) == (preference.kind == .restoreMode))
            #expect(SettingsValue.windowsLayout(.list).fits(preference) == (preference.kind == .windowsLayout))
            #expect(SettingsValue.backwardShortcut(.default).fits(preference) == (preference.kind == .backwardShortcut))
        }
    }

    @Test func everyPreferenceCanBeSetAndReadBack() {
        var preferences = SettingsPreferences.defaults
        for preference in SettingsPreference.allCases {
            let value: SettingsValue = switch preferences[preference] {
            case let .bool(isOn): .bool(!isOn)
            case let .restoreMode(mode): .restoreMode(mode == .always ? .withOption : .always)
            case let .windowsLayout(style): .windowsLayout(style == .list ? .icons : .list)
            case let .backwardShortcut(shortcut): .backwardShortcut(shortcut == .default ? .disabled : .default)
            }
            let fitted = preferences.set(value, for: preference)
            #expect(fitted)
            #expect(preferences[preference] == value)
            let wrong: SettingsValue = preference.kind == .bool ? .restoreMode(.always) : .bool(true)
            let misfitted = preferences.set(wrong, for: preference)
            #expect(!misfitted)
            #expect(preferences[preference] == value)
        }
    }

    @Test func theDefaultsAreTheRegisteredOnes() {
        let defaults = SettingsPreferences.defaults
        #expect(defaults.showMinimized == PrefDefault.showMinimized)
        #expect(defaults.showHidden == PrefDefault.showHidden)
        #expect(defaults.allDesktops == PrefDefault.allDesktops)
        #expect(defaults.showFullScreen == PrefDefault.showFullScreen)
        #expect(defaults.allWindows == PrefDefault.allWindows)
        #expect(defaults.restoreOnSwitch == PrefDefault.restoreOnSwitch)
        #expect(defaults.hideAppsWithoutWindows == PrefDefault.hideAppsWithoutWindows)
        #expect(!defaults.hideAppsWithoutWindows)
        #expect(defaults.windowsLayout == PrefDefault.windowsLayout)
        #expect(defaults.backwardShortcut == PrefDefault.backwardShortcut)
        #expect(defaults.showMenuBarIcon == PrefDefault.showMenuBarIcon)
        #expect(!defaults.showMenuBarIcon)
    }

    @Test func theStoredValuesAreReadByKey() {
        let store = MemoryStore()
        store.values = [PrefKey.showMinimized: false, PrefKey.showHidden: true, PrefKey.allDesktops: false,
                        PrefKey.showFullScreen: true, PrefKey.allWindows: true, PrefKey.restoreOnSwitch: "always",
                        PrefKey.hideAppsWithoutWindows: true, PrefKey.windowsLayout: "list",
                        PrefKey.backwardShortcut: "cmd+10", PrefKey.showMenuBarIcon: true]
        let read = SettingsPreferences(bool: { store.values[$0] as? Bool ?? false },
                                       string: { store.values[$0] as? String })
        #expect(read == SettingsPreferences(showMinimized: false, showHidden: true, allDesktops: false,
                                            showFullScreen: true, allWindows: true, restoreOnSwitch: .always,
                                            hideAppsWithoutWindows: true, windowsLayout: .list,
                                            backwardShortcut: .key(.init(keyCode: 10)), showMenuBarIcon: true))
        store.values[PrefKey.restoreOnSwitch] = "sometimes"
        store.values[PrefKey.windowsLayout] = "grid"
        store.values[PrefKey.backwardShortcut] = "cmd+999"
        let unknown = SettingsPreferences(bool: { store.values[$0] as? Bool ?? false },
                                          string: { store.values[$0] as? String })
        #expect(unknown.restoreOnSwitch == .withOption)
        #expect(unknown.windowsLayout == .icons)
        #expect(unknown.backwardShortcut == .default)
    }

    @Test func aChangeIsStoredUnderItsKeyAsTheSwitcherReadsIt() {
        let store = MemoryStore()
        #expect(SettingsPreferences.store(.bool(true), for: .allWindows, in: store))
        #expect(SettingsPreferences.store(.restoreMode(.always), for: .restoreOnSwitch, in: store))
        #expect(SettingsPreferences.store(.windowsLayout(.list), for: .windowsLayout, in: store))
        #expect(SettingsPreferences.store(.backwardShortcut(.key(.init(keyCode: 10, shift: true))),
                                          for: .backwardShortcut, in: store))
        #expect(store.values[PrefKey.allWindows] as? Bool == true)
        #expect(store.values[PrefKey.restoreOnSwitch] as? String == RestoreMode.always.rawValue)
        #expect(store.values[PrefKey.windowsLayout] as? String == WindowsLayoutStyle.list.rawValue)
        #expect(store.values[PrefKey.backwardShortcut] as? String == "cmd+shift+10")
        #expect(!SettingsPreferences.store(.bool(true), for: .restoreOnSwitch, in: store))
        #expect(!SettingsPreferences.store(.bool(true), for: .windowsLayout, in: store))
        #expect(!SettingsPreferences.store(.bool(true), for: .backwardShortcut, in: store))
        #expect(store.values[PrefKey.restoreOnSwitch] as? String == RestoreMode.always.rawValue)
        #expect(store.values[PrefKey.windowsLayout] as? String == WindowsLayoutStyle.list.rawValue)
        #expect(store.values[PrefKey.backwardShortcut] as? String == "cmd+shift+10")
        #expect(store.values.count == 4)
    }
}

/// Which controls Settings grays out: one that only matters with another setting, never by
/// changing what's stored.
@Suite struct SettingsAvailabilityTests {
    @Test func includeWindowlessAppsIsAvailableInBothModes() {
        var preferences = SettingsPreferences.defaults
        #expect(preferences.isAvailable(.hideAppsWithoutWindows))
        preferences.set(.bool(true), for: .hideAppsWithoutWindows)
        preferences.set(.bool(true), for: .allWindows)
        #expect(preferences.isAvailable(.hideAppsWithoutWindows))
        #expect(preferences.hideAppsWithoutWindows)
        preferences.set(.bool(false), for: .allWindows)
        #expect(preferences.isAvailable(.hideAppsWithoutWindows))
        #expect(preferences.hideAppsWithoutWindows)
    }

    @Test func windowsLayoutIsGrayedOutInAppsMode() {
        var preferences = SettingsPreferences.defaults
        #expect(!preferences.isAvailable(.windowsLayout))
        preferences.set(.windowsLayout(.list), for: .windowsLayout)
        preferences.set(.bool(true), for: .allWindows)
        #expect(preferences.isAvailable(.windowsLayout))
        #expect(preferences.windowsLayout == .list)
        preferences.set(.bool(false), for: .allWindows)
        #expect(!preferences.isAvailable(.windowsLayout))
        #expect(preferences.windowsLayout == .list, "the stored value is kept while it's grayed out")
    }

    @Test func restoreWindowsFollowsMinimizedWindows() {
        var preferences = SettingsPreferences.defaults
        preferences.set(.bool(false), for: .showMinimized)
        #expect(!preferences.isAvailable(.restoreOnSwitch))
        preferences.set(.bool(true), for: .showMinimized)
        #expect(preferences.isAvailable(.restoreOnSwitch))
    }

    @Test func restoreWindowsIsGrayedOutInWindowsMode() {
        var preferences = SettingsPreferences.defaults
        preferences.set(.bool(true), for: .showMinimized)
        preferences.set(.restoreMode(.always), for: .restoreOnSwitch)
        preferences.set(.bool(true), for: .allWindows)
        #expect(!preferences.isAvailable(.restoreOnSwitch))
        #expect(preferences.restoreOnSwitch == .always, "the stored value is kept while it's grayed out")
        preferences.set(.bool(false), for: .allWindows)
        #expect(preferences.isAvailable(.restoreOnSwitch))
        #expect(preferences.restoreOnSwitch == .always)
    }

    @Test func theOtherControlsAreAlwaysAvailable() {
        let always: [SettingsPreference] = [.showMinimized, .showHidden, .allDesktops, .showFullScreen, .allWindows,
                                            .hideAppsWithoutWindows, .backwardShortcut, .showMenuBarIcon]
        for allWindows in [false, true] {
            for showMinimized in [false, true] {
                var preferences = SettingsPreferences.defaults
                preferences.allWindows = allWindows
                preferences.showMinimized = showMinimized
                for preference in always {
                    #expect(preferences.isAvailable(preference))
                }
            }
        }
    }
}
