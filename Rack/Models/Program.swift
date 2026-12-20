import SwiftData
import Foundation

enum PlannedRepTargetType: String, Codable, CaseIterable {
    case exact
    case range
    case failure

    var title: String {
        switch self {
        case .exact:
            return "Exact"
        case .range:
            return "Range"
        case .failure:
            return "Failure"
        }
    }

    var settingsPreview: String {
        switch self {
        case .exact:
            return "\(PlannedRepTargetDefaults.exactReps) reps"
        case .range:
            return "\(PlannedRepTargetDefaults.rangeLowerBound)–\(PlannedRepTargetDefaults.rangeUpperBound) reps"
        case .failure:
            return "To failure"
        }
    }
}

@Model
final class Program {
    var id: UUID = UUID()
    var name: String = ""
    var programDescription: String = ""
    var createdAt: Date = Date()
    var isActive: Bool = false

    @Relationship(deleteRule: .cascade, inverse: \WorkoutTemplate.program)
    var workouts: [WorkoutTemplate]? = []

    init(name: String, description: String = "") {
        self.id = UUID()
        self.name = name
        self.programDescription = description
        self.createdAt = Date()
        self.isActive = false
    }

    var workoutsList: [WorkoutTemplate] {
        workouts ?? []
    }

    var sortedWorkouts: [WorkoutTemplate] {
        SiblingOrder.sorted(workoutsList)
    }
}

@Model
final class WorkoutTemplate {
    var id: UUID = UUID()
    var name: String = ""
    var orderIndex: Int = 0
    var createdAt: Date = Date()

    var program: Program?

    @Relationship(deleteRule: .cascade, inverse: \PlannedExercise.workoutTemplate)
    var plannedExercises: [PlannedExercise]? = []

    @Relationship(deleteRule: .nullify, inverse: \WorkoutSession.workoutTemplate)
    var sessions: [WorkoutSession]? = []

    init(name: String, orderIndex: Int = 0) {
        self.id = UUID()
        self.name = name
        self.orderIndex = orderIndex
        self.createdAt = Date()
    }

    var plannedExercisesList: [PlannedExercise] {
        plannedExercises ?? []
    }

    var sortedExercises: [PlannedExercise] {
        SiblingOrder.sorted(plannedExercisesList)
    }
}

@Model
final class PlannedExercise {
    var id: UUID = UUID()
    var sets: Int = 3
    var reps: Int = 8
    var repTargetTypeRaw: String = PlannedRepTargetType.exact.rawValue
    var repRangeLowerBound: Int = PlannedRepTargetDefaults.rangeLowerBound
    var repRangeUpperBound: Int = PlannedRepTargetDefaults.rangeUpperBound
    var targetWeight: Double?
    var orderIndex: Int = 0

    var exercise: Exercise?
    var workoutTemplate: WorkoutTemplate?

    init(
        exercise: Exercise,
        sets: Int = 3,
        reps: Int = PlannedRepTargetDefaults.exactReps,
        repTargetType: PlannedRepTargetType = .exact,
        repRangeLowerBound: Int = PlannedRepTargetDefaults.rangeLowerBound,
        repRangeUpperBound: Int = PlannedRepTargetDefaults.rangeUpperBound,
        targetWeight: Double? = nil,
        orderIndex: Int = 0
    ) {
        self.id = UUID()
        self.sets = sets
        self.reps = reps
        self.repTargetTypeRaw = repTargetType.rawValue
        self.repRangeLowerBound = repRangeLowerBound
        self.repRangeUpperBound = repRangeUpperBound
        self.targetWeight = targetWeight
        self.orderIndex = orderIndex
        self.exercise = exercise
        normalizeRepTarget()
    }

    nonisolated var repTargetType: PlannedRepTargetType {
        PlannedRepTargetType(rawValue: repTargetTypeRaw) ?? .exact
    }

    nonisolated var exactRepTarget: Int { max(1, reps) }

    nonisolated var repRange: ClosedRange<Int> {
        Self.normalizedRange(lower: repRangeLowerBound, upper: repRangeUpperBound)
    }

    private nonisolated static func normalizedRange(lower: Int, upper: Int) -> ClosedRange<Int> {
        let start = max(1, lower)
        return start...max(start, upper)
    }

    /// Used by new plans and by the maintenance actor repairing imported values.
    nonisolated func normalizeRepTarget() {
        configureRepTarget(repTargetType, exactReps: reps,
                           rangeLowerBound: repRangeLowerBound, rangeUpperBound: repRangeUpperBound)
    }

    nonisolated func configureRepTarget(
        _ type: PlannedRepTargetType,
        exactReps: Int,
        rangeLowerBound: Int,
        rangeUpperBound: Int
    ) {
        let range = Self.normalizedRange(lower: rangeLowerBound, upper: rangeUpperBound)
        setIfChanged(\.repTargetTypeRaw, type.rawValue)
        setIfChanged(\.reps, max(1, exactReps))
        setIfChanged(\.repRangeLowerBound, range.lowerBound)
        setIfChanged(\.repRangeUpperBound, range.upperBound)
    }

    /// SwiftData counts assigning an equal value as a change, so an untouched form would
    /// still save and sync. Write only values that differ.
    private nonisolated func setIfChanged<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<PlannedExercise, Value>,
        _ value: Value
    ) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }
}
