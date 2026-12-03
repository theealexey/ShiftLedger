import Foundation

struct ShiftArchivePolicy {
    private let monthStart: Date
    private let now: Date

    private let automaticArchivingEnabled: Bool

    init?(timeZone: TimeZone, now: Date, automaticArchivingEnabled: Bool = true) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let month = calendar.dateInterval(of: .month, for: now) else { return nil }
        monthStart = month.start
        self.now = now
        self.automaticArchivingEnabled = automaticArchivingEnabled
    }

    func isArchived(_ shift: Shift) -> Bool {
        switch shift.archiveDisposition {
        case .forceArchived: true
        case .forceActive: false
        case .automatic: automaticArchivingEnabled && shift.start < monthStart && shift.end <= now
        }
    }
}
