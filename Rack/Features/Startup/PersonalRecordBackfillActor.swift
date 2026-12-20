import OSLog
import Foundation
import SwiftData

/// Keyed off the main actor by `PersonalRecordBackfillActor`, so the type and its
/// `Hashable` conformance stay `nonisolated`.
private nonisolated struct PersonalRecordKey: Hashable {
    let exerciseID: UUID
    let reps: Int
}

@ModelActor
actor PersonalRecordBackfillActor {
    private static let logger = Logger(
        subsystem: "com.matthewstone.liftly",
        category: "StartupMaintenance"
    )

    /// The initial backfill and later sync repairs use the same pass. Only a successful
    /// backfill marks the migration complete, even if this store is empty.
    /// A nil result means the backfill was already done, so startup should run sync repair.
    @discardableResult
    func backfillIfNeeded(defaults: UserDefaults = .standard) -> Set<UUID>? {
        guard !defaults.bool(forKey: "prBackfillComplete") else { return nil }
        let changed = repairSyncedData()
        guard let changed else { return [] }
        defaults.set(true, forKey: "prBackfillComplete")
        return changed
    }

    /// An import can leave zero, one incorrect, or multiple flags. Inspect all sets in
    /// batches, retaining only the winner and existing flags per exercise and rep count.
    /// Also resolve active-program conflicts in the same save. A fresh context sees
    /// imports that arrived since this actor's previous pass.
    /// Returns changed exercise IDs after saving, or nil on failure.
    @discardableResult
    func repairSyncedData() -> Set<UUID>? {
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        do {
            var winners: [PersonalRecordKey: LoggedSet] = [:]
            var flagged: [PersonalRecordKey: [LoggedSet]] = [:]
            try context.enumerate(FetchDescriptor<LoggedSet>(), batchSize: 500) { set in
                guard let exerciseID = set.exercise?.id else { return }
                let key = PersonalRecordKey(exerciseID: exerciseID, reps: set.reps)
                if isPreferredPersonalRecordCandidate(set, over: winners[key]) {
                    winners[key] = set
                }
                if set.isPersonalRecord { flagged[key, default: []].append(set) }
            }

            var changed: Set<UUID> = []
            for (key, winner) in winners where !winner.isPersonalRecord {
                flagged[key, default: []].append(winner)
            }
            for (key, candidates) in flagged where markPersonalRecord(in: candidates) {
                changed.insert(key.exerciseID)
            }
            try ProgramActivation.reconcile(in: context)
            if context.hasChanges { try context.save() }
            return changed
        } catch {
            context.rollback()
            Self.logger.error("Sync repair failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
