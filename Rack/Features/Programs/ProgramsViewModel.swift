import Foundation
import SwiftData

struct ProgramsViewModel {
    private let commandRunner: PersistenceCommandRunner

    init(commandRunner: PersistenceCommandRunner = PersistenceCommandRunner()) {
        self.commandRunner = commandRunner
    }

    /// Creates a program. When no program is active, the new one becomes active, so a
    /// new user's first program shows up in Progress right away.
    func createProgram(
        name: String,
        description: String,
        context: ModelContext
    ) -> Result<Program, PersistenceCommandError> {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return .failure(.invalidInput) }
        let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)

        return commandRunner.perform(in: context) { context in
            let activeCount = try context.fetchCount(
                FetchDescriptor<Program>(predicate: #Predicate<Program> { program in
                    program.isActive
                })
            )
            let program = Program(name: trimmedName, description: trimmedDescription)
            program.isActive = activeCount == 0
            context.insert(program)
            return program
        }
    }

    func updateProgram(
        _ program: Program,
        name: String,
        description: String,
        context: ModelContext
    ) -> Result<Void, PersistenceCommandError> {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return .failure(.invalidInput) }
        guard !program.isDeleted else { return .failure(.unavailable) }
        let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)

        return commandRunner.perform(in: context) { _ in
            if program.name != trimmedName {
                program.name = trimmedName
            }
            if program.programDescription != trimmedDescription {
                program.programDescription = trimmedDescription
            }
        }
    }

    func reorderWorkouts(
        in program: Program,
        orderedIDs: [UUID],
        context: ModelContext
    ) -> Result<Void, PersistenceCommandError> {
        guard !program.isDeleted else { return .failure(.unavailable) }
        return SiblingOrder.reorder(program.workoutsList, orderedIDs: orderedIDs, in: context, using: commandRunner)
    }

    func addWorkout(
        named name: String,
        to program: Program,
        context: ModelContext
    ) -> Result<WorkoutTemplate, PersistenceCommandError> {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return .failure(.invalidInput) }
        guard !program.isDeleted else { return .failure(.unavailable) }

        return commandRunner.performInsert(in: context) { context in
            context.reloadRelationships(of: program, [\.workouts])
        } _: { insertionContext in
            guard let insertionProgram = try insertionContext.existingModel(program) else {
                throw PersistenceCommandError.unavailable
            }
            SiblingOrder.normalize(insertionProgram.workoutsList)
            let workout = WorkoutTemplate(name: trimmedName, orderIndex: insertionProgram.workoutsList.count)
            workout.program = insertionProgram
            insertionContext.insert(workout)
            return workout
        }
    }

    func setActive(_ program: Program, context: ModelContext) -> Result<Void, PersistenceCommandError> {
        guard !program.isDeleted else { return .failure(.unavailable) }

        return commandRunner.perform(in: context) { context in
            try ProgramActivation.activate(program, in: context)
        }
    }
}

// Screen projections exclude pending deletions. Writes and Live Activity snapshots
// still use the complete persisted relationships until the batch commits.
extension Program {
    @MainActor func visibleWorkouts(hiding coordinator: DeletionCoordinator?) -> [WorkoutTemplate] {
        workoutsList.filter { coordinator?.isPending($0) != true }
    }
}

extension WorkoutTemplate {
    @MainActor func visibleExercises(hiding coordinator: DeletionCoordinator?) -> [PlannedExercise] {
        plannedExercisesList.filter { coordinator?.isPending($0) != true }
    }
}

/// The day and exercise counts a program shows. Items waiting out their Undo window
/// are left out, so the numbers match the rows on screen.
struct ProgramCounts: Equatable {
    let days: Int
    let exercises: Int

    init(_ program: Program, hiding coordinator: DeletionCoordinator?) {
        let visibleDays = program.visibleWorkouts(hiding: coordinator)
        days = visibleDays.count
        exercises = visibleDays.reduce(0) { total, day in
            total + day.visibleExercises(hiding: coordinator).count
        }
    }

    var daysText: String { "\(days) \(days == 1 ? "Day" : "Days")" }
    var exercisesText: String { "\(exercises) \(exercises == 1 ? "Exercise" : "Exercises")" }

    /// For VoiceOver labels, such as "3 days, 1 exercise".
    var spokenSummary: String { "\(daysText.lowercased()), \(exercisesText.lowercased())" }
}

/// How the Programs list arranges its programs: the active program leads, and every
/// other program is listed below it. More than one program can be active after iCloud
/// merges activations made on two devices; the extra ones stay in the list.
struct ProgramListSections {
    let active: Program?
    let others: [Program]

    init(programs: [Program]) {
        let active = ProgramActivation.selected(in: programs)
        self.active = active
        others = programs.filter { $0.id != active?.id }
    }
}

enum ProgramActivation {
    /// Preserve the Programs tab's newest-first rule even when imports arrive
    /// in a different order on each device. Equal timestamps break ties by ID.
    nonisolated static func selected(in programs: [Program]) -> Program? {
        programs.filter(\.isActive).min(by: preferred)
    }

    private nonisolated static func preferred(_ lhs: Program, _ rhs: Program) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    /// Only the deletion commit chooses a successor. Undo and failed saves keep
    /// the original selection, and an explicit switch during Undo takes priority.
    static func replaceDeletedActive(_ deleting: [Program], in context: ModelContext) throws {
        guard deleting.contains(where: \.isActive) else { return }
        let deletedIDs = deleting.map(\.id)
        let candidates = try context.fetch(FetchDescriptor<Program>(
            predicate: #Predicate { !deletedIDs.contains($0.id) }
        ))
        if selected(in: candidates) == nil {
            candidates.min(by: preferred)?.isActive = true
        }
    }

    nonisolated static func reconcile(in context: ModelContext) throws {
        let active = try context.fetch(FetchDescriptor<Program>(predicate: #Predicate { $0.isActive }))
        guard active.count > 1, let winner = selected(in: active) else { return }
        for program in active where program.id != winner.id { program.isActive = false }
    }

    /// Makes `program` the only active program.
    static func activate(_ program: Program, in context: ModelContext) throws {
        let activePrograms = try context.fetch(
            FetchDescriptor<Program>(predicate: #Predicate<Program> { program in
                program.isActive
            })
        )

        for candidate in activePrograms where candidate.id != program.id {
            candidate.isActive = false
        }

        if !program.isActive {
            program.isActive = true
        }
    }
}
