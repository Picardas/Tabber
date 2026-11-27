import os

/// Every logger in Tabber, its helpers and Tabber Settings: one subsystem, the release bundle ID in
/// every build, and a category per type (TabberGuard's and TabberCalendarIcon's are their names).
extension Logger {
    nonisolated init(category: String) {
        self.init(subsystem: "com.picardas.Tabber", category: category)
    }
}
