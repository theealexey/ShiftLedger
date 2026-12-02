import Foundation

struct ArchivedJobHistoryQuery {
    enum SnapshotError: Error {
        case invalidTimeZone
        case inconsistentRows
    }

    let timeZone: TimeZone
    private let content: ArchivedJobHistoryContent
    private let rowsByID: [UUID: ArchivedJobHistoryContent.Row]
    private let workTypeNames: [UUID: String]
    private var searchDates: ShiftHistoryQuery.SearchDates?
    private(set) var query = ShiftHistoryQuery()
    private(set) var visible: [ArchivedJobHistoryContent.Row] = []

    init(content: ArchivedJobHistoryContent, now: Date) throws {
        guard let timeZone = TimeZone(identifier: content.identity.timeZoneIdentifier) else {
            throw SnapshotError.invalidTimeZone
        }
        var rowsByID: [UUID: ArchivedJobHistoryContent.Row] = [:]
        for row in content.rows {
            guard rowsByID.updateValue(row, forKey: row.id) == nil else {
                throw SnapshotError.inconsistentRows
            }
        }
        var breakdownIDs = Set<UUID>()
        for breakdown in content.breakdowns {
            let shift = breakdown.shift
            guard shift.jobID == content.identity.id, breakdownIDs.insert(shift.id).inserted,
                  rowsByID[shift.id]?.contribution == breakdown.basePay else {
                throw SnapshotError.inconsistentRows
            }
        }
        guard rowsByID.count == breakdownIDs.count else { throw SnapshotError.inconsistentRows }
        self.timeZone = timeZone
        self.content = content
        self.rowsByID = rowsByID
        workTypeNames = content.workTypeOptions.reduce(into: [:]) { $0[$1.id] = $1.name }
        try apply(query, now: now)
    }

    mutating func refreshRelativeDates(now: Date) -> Bool {
        guard query.dates == .thisMonth else { return false }
        let previous = visible
        guard (try? apply(query, now: now)) != nil else { return false }
        return visible != previous
    }

    mutating func apply(_ query: ShiftHistoryQuery, now: Date) throws {
        if query.hasSearch, searchDates == nil {
            searchDates = .init(history: content.breakdowns, timeZone: timeZone, locale: content.locale)
        }
        let results = try query.results(
            content.breakdowns, now: now, timeZone: timeZone, workTypeNames: workTypeNames,
            searchDates: searchDates, locale: content.locale
        )
        visible = try results.map {
            guard let row = rowsByID[$0.shift.id] else { throw SnapshotError.inconsistentRows }
            return row
        }
        self.query = query
    }
}
