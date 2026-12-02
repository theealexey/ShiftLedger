import Foundation

struct ShiftArchivePolicy {
    private let monthStart: Date
    private let now: Date

    init?(timeZone: TimeZone, now: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let month = calendar.dateInterval(of: .month, for: now) else { return nil }
        monthStart = month.start
        self.now = now
    }

    func isArchived(_ shift: Shift) -> Bool {
        shift.start < monthStart && shift.end <= now
    }
}
