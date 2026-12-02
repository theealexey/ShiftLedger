import Foundation

enum ArchivedJobHistoryStrings {
    static var searchJobs: String { String(localized: "archive.jobs.search") }
    static var noMatchingJobs: String { String(localized: "archive.jobs.noMatches") }
    static var restore: String { String(localized: "archive.restore.action") }
    static var restoreTitle: String { String(localized: "archive.restore.title") }
    static var catalogFailed: String { String(localized: "archive.history.restore.catalogFailed") }
    static var restoreFailed: String { String(localized: "archive.restore.failed") }
    static func restoreMessage(_ name: String) -> String {
        String(format: String(localized: "archive.restore.message"), name)
    }

    static var compactTitle: String { String(localized: "archive.history.compactTitle", table: "Localizable") }
    static var title: String { String(localized: "archive.history.title", table: "Localizable") }
    static var jobsTitle: String { String(localized: "archive.jobs.title", table: "Localizable") }
    static var readOnly: String { String(localized: "archive.readOnly", table: "Localizable") }
    static var total: String { String(localized: "archive.total", table: "Localizable") }
    static var count: String { String(localized: "archive.count", table: "Localizable") }
    static var emptyJobs: String { String(localized: "archive.jobs.empty", table: "Localizable") }
    static var emptyHistory: String { String(localized: "archive.history.empty", table: "Localizable") }
    static var errorTitle: String { String(localized: "archive.error.title", table: "Localizable") }
    static var errorMessage: String { String(localized: "archive.error.message", table: "Localizable") }
}
