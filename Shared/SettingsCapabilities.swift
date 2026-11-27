/// What Settings needs to know about Tabber's window readers, which only Tabber can
/// tell: they decide which toggles Settings offers and which notes it shows.
nonisolated struct SettingsCapabilities: Equatable, Sendable {
    /// Whether the private window-server reader loaded, so minimized windows can be
    /// told from ones on other desktops without Accessibility (`WindowSpaces.isAvailable`).
    var canSeparateMinimized: Bool
    /// The private spaces reader's kill switch (`PrefKey.disablePrivateSpaces`), which
    /// decides whether full-screen apps can be told apart.
    var privateSpacesDisabled: Bool
    /// Whether Tabber runs from an Applications folder, the only place *Open at login* can be
    /// turned on from (`LoginItemToggle`). Filled by `SettingsProcess`, which knows where Tabber is.
    var isInApplicationsFolder = false
}

// MARK: - Coding

nonisolated extension SettingsCapabilities: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case canSeparateMinimized, privateSpacesDisabled, isInApplicationsFolder
    }

    init(from decoder: any Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        canSeparateMinimized = try container.decode(Bool.self, forKey: .canSeparateMinimized)
        privateSpacesDisabled = try container.decode(Bool.self, forKey: .privateSpacesDisabled)
        isInApplicationsFolder = try container.decode(Bool.self, forKey: .isInApplicationsFolder)
    }
}
