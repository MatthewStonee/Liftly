import Foundation
import SwiftData

enum LoggedSetChange {
    static let didCommit = Notification.Name("LiftlyLoggedSetsDidCommit")
    static let exerciseIDsKey = "exerciseIDs"
    static let removedSetsKey = "removedSets"

    /// - Parameter removedSets: Whether the change deleted sets. A screen that still
    ///   holds those sets must drop them right away, even while it's covered.
    static func publish(exerciseIDs: Set<UUID>, removedSets: Bool = false) {
        guard !exerciseIDs.isEmpty else { return }
        NotificationCenter.default.post(
            name: didCommit,
            object: nil,
            userInfo: [exerciseIDsKey: exerciseIDs, removedSetsKey: removedSets]
        )
    }

    static func affects(_ exerciseID: UUID, notification: Notification) -> Bool {
        (notification.userInfo?[exerciseIDsKey] as? Set<UUID>)?.contains(exerciseID) == true
    }

    static func removedSets(_ notification: Notification) -> Bool {
        notification.userInfo?[removedSetsKey] as? Bool == true
    }
}

extension ProgressViewModel {
    /// Logs a set and updates personal record flags for its rep count in the same save.
    func logSet(
        for exercise: Exercise,
        reps: Int,
        weight: Double,
        completedAt: Date,
        context: ModelContext
    ) -> Result<LoggedSet, PersistenceCommandError> {
        guard Self.isValidSetInput(reps: reps, weight: weight) else { return .failure(.invalidInput) }
        guard !exercise.isDeleted else { return .failure(.unavailable) }

        let result = commandRunner.performInsert(in: context) { context in
            context.reloadRelationships(of: exercise, [\.loggedSets])
        } _: { insertionContext in
            guard let insertionExercise = try insertionContext.existingModel(exercise) else {
                throw PersistenceCommandError.unavailable
            }
            let existingSets = try Self.loggedSets(for: insertionExercise.id, repCounts: [reps], in: insertionContext)
            let set = LoggedSet(exercise: insertionExercise, reps: reps, weight: weight)
            set.completedAt = completedAt
            insertionContext.insert(set)
            markPersonalRecord(in: existingSets + [set])
            return set
        }
        if case .success = result { LoggedSetChange.publish(exerciseIDs: [exercise.id]) }
        return result
    }

    /// Edits a set and updates personal record flags for its old and new rep counts
    /// in the same save.
    func updateSet(
        _ set: LoggedSet,
        reps: Int,
        weight: Double,
        completedAt: Date,
        context: ModelContext
    ) -> Result<Void, PersistenceCommandError> {
        guard Self.isValidSetInput(reps: reps, weight: weight) else { return .failure(.invalidInput) }
        guard !set.isDeleted, let exercise = set.exercise else { return .failure(.unavailable) }

        let result = commandRunner.perform(in: context) { context in
            let originalReps = set.reps
            var exerciseSets = try Self.loggedSets(for: exercise.id, repCounts: [originalReps, reps], in: context)
            if !exerciseSets.contains(where: { $0.id == set.id }) {
                exerciseSets.append(set)
            }

            if set.weight != weight {
                set.weight = weight
            }
            if set.reps != reps {
                set.reps = reps
            }
            if set.completedAt != completedAt {
                set.completedAt = completedAt
            }

            // A set that moves to another rep count doesn't keep its record status.
            if originalReps != reps, set.isPersonalRecord {
                set.isPersonalRecord = false
            }
            Self.recalculatePersonalRecords(in: exerciseSets)
            return context.hasChanges
        }
        if case .success(true) = result { LoggedSetChange.publish(exerciseIDs: [exercise.id]) }
        return result.map { _ in }
    }

    /// Deletes sets and promotes the next personal record for each affected rep count.
    /// `DeletionCoordinator` calls this inside its batch command, so every requested set
    /// and its PR flags save together.
    @discardableResult
    static func deleteSetsInCommand(_ sets: [LoggedSet], context: ModelContext) throws -> Set<UUID> {
        let liveSets = sets.filter { !$0.isDeleted }
        let removedIDs = Set(liveSets.map(\.id))
        var affected: [UUID: Set<Int>] = [:]
        for set in liveSets {
            if let id = set.exercise?.id { affected[id, default: []].insert(set.reps) }
            context.delete(set)
        }
        for (exerciseID, repCounts) in affected {
            let remaining = try loggedSets(for: exerciseID, repCounts: repCounts, in: context)
                .filter { !removedIDs.contains($0.id) }
            recalculatePersonalRecords(in: remaining)
        }
        return Set(affected.keys)
    }

    private static func isValidSetInput(reps: Int, weight: Double) -> Bool {
        reps > 0 && weight.isFinite && weight >= 0
    }

    /// Logging touches one rep count, editing at most two. A batch deletion can
    /// affect several, but still needs only one query per exercise.
    private static func loggedSets(
        for exerciseID: UUID, repCounts: Set<Int>, in context: ModelContext
    ) throws -> [LoggedSet] {
        let counts = Array(repCounts)
        return try context.fetch(FetchDescriptor<LoggedSet>(
            predicate: #Predicate { set in
                set.exercise?.id == exerciseID && counts.contains(set.reps)
            }
        ))
    }

    private static func recalculatePersonalRecords(in sets: [LoggedSet]) {
        for bucket in Dictionary(grouping: sets, by: \.reps).values {
            markPersonalRecord(in: bucket)
        }
    }
}
