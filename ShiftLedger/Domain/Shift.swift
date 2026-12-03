import Foundation

struct UnpaidBreak: Equatable {
    let start: Date
    let end: Date
}

enum ShiftValidationError: Error, Equatable {
    case startNotBeforeEnd
    case durationExceedsLimit
    case breakStartNotBeforeEnd
    case breakOutsideShift
    case breakConsumesEntireShift
}

enum ShiftArchiveDisposition: String, Sendable {
    case automatic
    case forceArchived
    case forceActive
}

struct Shift: Equatable, Identifiable {
    static let maximumDuration: TimeInterval = 48 * 60 * 60

    let id: UUID
    let jobID: UUID
    let workTypeID: UUID
    let start: Date
    let end: Date
    let unpaidBreak: UnpaidBreak?
    let archiveDisposition: ShiftArchiveDisposition

    var paidDuration: TimeInterval {
        let totalDuration = end.timeIntervalSince(start)
        let breakDuration = unpaidBreak.map {
            $0.end.timeIntervalSince($0.start)
        } ?? 0

        return totalDuration - breakDuration
    }

    init(
        id: UUID = UUID(),
        jobID: UUID,
        workTypeID: UUID,
        start: Date,
        end: Date,
        unpaidBreak: UnpaidBreak? = nil,
        archiveDisposition: ShiftArchiveDisposition = .automatic
    ) throws(ShiftValidationError) {
        guard start < end else {
            throw ShiftValidationError.startNotBeforeEnd
        }

        let duration = end.timeIntervalSince(start)
        guard duration <= Self.maximumDuration else {
            throw ShiftValidationError.durationExceedsLimit
        }

        if let unpaidBreak {
            guard unpaidBreak.start < unpaidBreak.end else {
                throw ShiftValidationError.breakStartNotBeforeEnd
            }

            guard unpaidBreak.start >= start, unpaidBreak.end <= end else {
                throw ShiftValidationError.breakOutsideShift
            }

            guard unpaidBreak.end.timeIntervalSince(unpaidBreak.start) < duration else {
                throw ShiftValidationError.breakConsumesEntireShift
            }
        }

        self.id = id
        self.jobID = jobID
        self.workTypeID = workTypeID
        self.start = start
        self.end = end
        self.unpaidBreak = unpaidBreak
        self.archiveDisposition = archiveDisposition
    }

    func overlaps(with other: Shift) -> Bool {
        start < other.end && other.start < end
    }
}
