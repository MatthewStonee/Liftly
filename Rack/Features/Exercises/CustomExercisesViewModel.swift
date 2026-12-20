import Foundation
import Observation
import OSLog
import SwiftData

/// How much a custom exercise is used, which decides whether it can be deleted.
struct ExerciseUsage: Equatable {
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

    func refreshUsage(for exercises: [Exercise], context: ModelContext) {
        var usage: [UUID: ExerciseUsage] = [:]
        for exercise in exercises {
            do {
                usage[exercise.id] = try Self.usage(ofExerciseWithID: exercise.id, in: context)
            } catch {
                Self.logger.error("Failed to count an exercise's uses: \(String(describing: error), privacy: .public)")
            }
        }
        usageByExerciseID = usage
    }

    /// Counts sets with `fetchCount`, so showing usage never loads an exercise's history.
    static func usage(ofExerciseWithID exerciseID: UUID, in context: ModelContext) throws -> ExerciseUsage {
        let setCount = try context.fetchCount(FetchDescriptor<LoggedSet>(
            predicate: #Predicate<LoggedSet> { $0.exercise?.id == exerciseID }
        ))
        let planned = try context.fetch(FetchDescriptor<PlannedExercise>(
            predicate: #Predicate<PlannedExercise> { $0.exercise?.id == exerciseID }
        ))
        return ExerciseUsage(
            setCount: setCount,
            plannedCount: planned.count,
            workoutCount: Set(planned.compactMap { $0.workoutTemplate?.id }).count
        )
    }

    /// Deletes the exercises that are still custom and unused when the Undo window ends.
    /// `DeletionCoordinator` calls this inside its batch command. An exercise that gained a
    /// set or a plan in the meantime, such as through iCloud, is kept.
    static func deleteExercisesInCommand(_ exercises: [Exercise], context: ModelContext) throws {
        for exercise in exercises where !exercise.isDeleted {
            guard !ExerciseLibrary.isLibraryExercise(exercise),
                  try usage(ofExerciseWithID: exercise.id, in: context).isUnused else {
                logger.notice("Kept an exercise that is in the library or now in use.")
                continue
            }
            context.delete(exercise)
        }
    }
}
