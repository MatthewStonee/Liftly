import SwiftData
import Foundation

/// A workout as a whole. Nothing creates sessions yet: Quick Log saves each set on its own,
/// so every `LoggedSet.session` is `nil`. The model stays in the schema because CloudKit
/// schema changes must be additive.
@Model
final class WorkoutSession {
    var id: UUID = UUID()
    var startedAt: Date = Date()
    var completedAt: Date?
    var notes: String = ""

    var workoutTemplate: WorkoutTemplate?

    @Relationship(deleteRule: .cascade, inverse: \LoggedSet.session)
    var loggedSets: [LoggedSet]? = []

    init(workoutTemplate: WorkoutTemplate? = nil) {
        self.id = UUID()
        self.startedAt = Date()
        self.completedAt = nil
        self.notes = ""
        self.workoutTemplate = workoutTemplate
    }
}

@Model
final class LoggedSet {
    var id: UUID = UUID()
    var reps: Int = 0
    var weight: Double = 0
    var completedAt: Date = Date()
    var isPersonalRecord: Bool = false

    var exercise: Exercise?
    var session: WorkoutSession?

    init(exercise: Exercise, reps: Int, weight: Double) {
        self.id = UUID()
        self.reps = reps
        self.weight = weight
        self.completedAt = Date()
        self.isPersonalRecord = false
        self.exercise = exercise
    }

    var volume: Double {
        weight * Double(reps)
    }
}
