import Foundation
import CoreData

@objc(ShiftEntity)
class ShiftEntity: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var start: Date
    @NSManaged var end: Date
    // Optional accessor lets storage reject corrupt rows without bridging nil to String.
    @NSManaged var archiveDisposition: String?
    @NSManaged var unpaidBreakStart: Date?
    @NSManaged var unpaidBreakEnd: Date?
    @NSManaged var job: JobEntity?
    @NSManaged var workType: WorkTypeEntity?
}
