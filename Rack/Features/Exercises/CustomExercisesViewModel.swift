import Foundation
import Observation
import OSLog
import SwiftData

/// How much a custom exercise is used, which decides whether it can be deleted.
nonisolated struct ExerciseUsage: Equatable, Sendable {
    var setCount = 0
    var plannedCount = 0
    /// Workout days that plan the exercise. A day can plan it more than once.
    var workoutCount = 0

    /// Deleting is offered only when nothing refers to the exercise, so no logged set or
    /// workout plan ever loses its exercise.
    var isUnused: Bool { setCount == 0 && plannedCount == 0 }

    /// Such as "12 sets · 2 workouts", or "Not used".
    var summary: String {
        var parts: [String] = []
        if setCount > 0 { parts.append("\(setCount) \(setCount == 1 ? "set" : "sets")") }
        if workoutCount > 0 { parts.append("\(workoutCount) \(workoutCount == 1 ? "workout" : "workouts")") }
        if parts.isEmpty { return isUnused ? "Not used" : "In use" }
        return parts.joined(separator: " · ")
    }
}

/// Settings ▸ My Exercises: which exercises people created, and when one can be deleted.
@Observable
final class CustomExercisesViewModel {
    private static let logger = Logger(subsystem: "com.matthewstone.liftly", category: "Exercises")

    /// Usage of the listed exercises by ID. An exercise without an entry is still loading,
    /// so it can't be deleted yet.
    private(set) var usageByExerciseID: [UUID: ExerciseUsage] = [:]

    /// The exercises people created, in the given order, leaving out library entries and
    /// any waiting out their Undo window.
    func customExercises(_ exercises: [Exercise], hiding coordinator: DeletionCoordinator?) -> [Exercise] {
        exercises.filter { !ExerciseLibrary.isLibraryExercise($0) && coordinator?.isPending($0) != true }
    }

    /// SwiftUI cancels superseded refreshes when the list changes or a save arrives.
    func refreshUsage(for exercises: [Exercise], context: ModelContext) async {
        let ids = Set(exercises.map(\.id))
        usageByExerciseID = [:]
        guard !ids.isEmpty else { return }
        do {
            let usage = try await Self.loadUsage(for: ids, in: context.container)
            guard !Task.isCancelled else { return }
            usageByExerciseID = usage
        } catch {
            guard !Task.isCancelled else { return }
            Self.logger.error("Failed to count exercise uses: \(String(describing: error), privacy: .public)")
        }
    }

    /// Count only the requested exercises, in bounded batches off the main actor.
    /// Multiple plans on one workout day count separately but share one day.
    @concurrent
    private static func loadUsage(for ids: Set<UUID>, in container: ModelContainer) async throws -> [UUID: ExerciseUsage] {
        let context = ModelContext(container)
        let exerciseIDs = Array(ids)
        var usage = Dictionary(uniqueKeysWithValues: ids.map { ($0, ExerciseUsage()) })
        var days: [UUID: Set<UUID>] = [:]
        let sets = FetchDescriptor<LoggedSet>(predicate: #Predicate { item in
            if let exercise = item.exercise { exerciseIDs.contains(exercise.id) } else { false }
        })
        try context.enumerate(sets, batchSize: 500) { set in
            try Task.checkCancellation()
            if let id = set.exercise?.id { usage[id]?.setCount += 1 }
        }
        let plans = FetchDescriptor<PlannedExercise>(predicate: #Predicate { item in
            if let exercise = item.exercise { exerciseIDs.contains(exercise.id) } else { false }
        })
        try context.enumerate(plans, batchSize: 500) { plan in
            try Task.checkCancellation()
            guard let id = plan.exercise?.id else { return }
            usage[id]?.plannedCount += 1
            if let day = plan.workoutTemplate?.id, days[id, default: []].insert(day).inserted {
                usage[id]?.workoutCount += 1
            }
        }
        return usage
    }

    /// Always recheck the writing context, including changes in this same batch.
    private static func isUnused(_ id: UUID, in context: ModelContext) throws -> Bool {
        let sets = FetchDescriptor<LoggedSet>(predicate: #Predicate { $0.exercise?.id == id })
        guard try context.fetchCount(sets) == 0 else { return false }
        let plans = FetchDescriptor<PlannedExercise>(predicate: #Predicate { $0.exercise?.id == id })
        return try context.fetchCount(plans) == 0
    }

    /// Deletes the exercises that are still custom and unused when the Undo window ends.
    /// `DeletionCoordinator` calls this inside its batch command. An exercise that gained a
    /// set or a plan in the meantime, such as through iCloud, is kept.
    static func deleteExercisesInCommand(_ exercises: [Exercise], context: ModelContext) throws {
        for exercise in exercises where !exercise.isDeleted {
            guard !ExerciseLibrary.isLibraryExercise(exercise),
                  try isUnused(exercise.id, in: context) else {
                logger.notice("Kept an exercise that is in the library or now in use.")
                continue
            }
            context.delete(exercise)
        }
    }
}
