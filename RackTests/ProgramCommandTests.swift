import Foundation
import SwiftData
import Testing
@testable import Rack

@MainActor
struct ProgramCommandTests {
    private let container: ModelContainer
    private let saves = SaveSwitch(isFailing: true)

    private var context: ModelContext {
        container.mainContext
    }

    init() throws {
        container = try TestStore.makeInMemoryContainer()
    }

    // MARK: Programs

    @Test func failedProgramCreationSavesNothingAndRetryCreatesOne() throws {
        let viewModel = ProgramsViewModel(commandRunner: saves.runner)

        #expect(viewModel.createProgram(name: "Strength", description: "", context: context).isRolledBackSaveFailure)
        #expect(try context.fetch(FetchDescriptor<Program>()).isEmpty)

        saves.isFailing = false
        let program = try viewModel.createProgram(name: "  Strength ", description: " Notes ", context: context).get()

        #expect(program.name == "Strength")
        #expect(program.programDescription == "Notes")
        #expect(try TestStore.savedModels(Program.self, in: container).count == 1)
    }

    @Test func blankProgramNamesAreRejectedBeforeWriting() {
        let viewModel = ProgramsViewModel(commandRunner: saves.runner)

        #expect(viewModel.createProgram(name: "   ", description: "", context: context).failure == .invalidInput)
        #expect(saves.saveAttempts == 0)
    }

    @Test func namesAndDescriptionsDropSurroundingNewlines() throws {
        saves.isFailing = false
        let viewModel = ProgramsViewModel(commandRunner: saves.runner)

        // The description field is multi-line, so Return can leave newlines behind.
        let program = try viewModel.createProgram(name: " PPL\n", description: "Heavy days\n\n", context: context).get()
        #expect(program.name == "PPL")
        #expect(program.programDescription == "Heavy days")
        #expect(viewModel.createProgram(name: "\n\n", description: "", context: context).failure == .invalidInput)

        let workout = try ProgramsViewModel(commandRunner: saves.runner)
            .addWorkout(named: "Push\n", to: program, context: context).get()
        #expect(workout.name == "Push")
        try WorkoutTemplateDetailViewModel(commandRunner: saves.runner)
            .renameWorkout(workout, to: " Pull\n", context: context).get()
        #expect(workout.name == "Pull")
    }

    @Test func theFirstProgramBecomesActiveAndLaterOnesDoNot() throws {
        saves.isFailing = false
        let viewModel = ProgramsViewModel(commandRunner: saves.runner)

        let first = try viewModel.createProgram(name: "First", description: "", context: context).get()
        let second = try viewModel.createProgram(name: "Second", description: "", context: context).get()

        #expect(first.isActive)
        #expect(!second.isActive)
        #expect(try TestStore.savedModels(Program.self, in: container).filter(\.isActive).map(\.name) == ["First"])
    }

    @Test func programListKeepsEveryActiveProgramVisible() throws {
        let older = try Fixtures.savedProgram(in: context, name: "Older", isActive: true)
        let newer = try Fixtures.savedProgram(in: context, name: "Newer", isActive: true)
        let inactive = try Fixtures.savedProgram(in: context, name: "Inactive")

        // Newest first, like ProgramsView's query. Two devices can each activate one.
        let sections = ProgramListSections(programs: [inactive, newer, older])

        #expect(sections.active?.id == newer.id)
        #expect(sections.others.map(\.name) == ["Inactive", "Older"])
    }

    @Test func programListWithoutAnActiveProgramListsEveryProgram() throws {
        let first = try Fixtures.savedProgram(in: context, name: "First")
        let second = try Fixtures.savedProgram(in: context, name: "Second")

        let sections = ProgramListSections(programs: [second, first])

        #expect(sections.active == nil)
        #expect(sections.others.map(\.name) == ["Second", "First"])
    }

    @Test func replacementCreatedDuringUndoBecomesActiveOnlyOnCommit() throws {
        let original = try Fixtures.savedProgram(in: context, isActive: true)
        let batch = DeletionCoordinator(context: context, alertCenter: PersistenceAlertCenter())
        batch.request(original)
        let replacement = try ProgramsViewModel().createProgram(name: "New", description: "", context: context).get()
        #expect(!replacement.isActive)
        batch.commitPendingNow()
        #expect(try TestStore.savedModels(Program.self, in: container).filter(\.isActive).map(\.id) == [replacement.id])
    }

    @Test func undoAndFailedDeleteKeepOriginalActivation() throws {
        let original = try Fixtures.savedProgram(in: context, isActive: true)
        let batch = DeletionCoordinator(context: context, alertCenter: PersistenceAlertCenter(), commandRunner: saves.runner)
        batch.request(original)
        let replacement = try ProgramsViewModel().createProgram(name: "New", description: "", context: context).get()
        batch.undo()
        #expect(original.isActive && !replacement.isActive)
        batch.request(original)
        batch.commitPendingNow()
        #expect(original.isActive && !replacement.isActive)
        #expect(try TestStore.savedModels(Program.self, in: container).filter(\.isActive).map(\.id) == [original.id])
    }

    @Test func activationDuringUndoWinsOverNewestProgram() throws {
        let original = try Fixtures.savedProgram(in: context, isActive: true)
        let chosen = try Fixtures.savedProgram(in: context, name: "Chosen")
        let batch = DeletionCoordinator(context: context, alertCenter: PersistenceAlertCenter())
        batch.request(original)
        let replacement = try ProgramsViewModel().createProgram(name: "New", description: "", context: context).get()
        try ProgramsViewModel().setActive(chosen, context: context).get()
        batch.commitPendingNow()
        #expect(chosen.isActive && !replacement.isActive)
    }

    @Test func activationConflictHasStableWinnerRegardlessOfQueryOrder() async throws {
        let first = try Fixtures.savedProgram(in: context, name: "A", isActive: true)
        let second = try Fixtures.savedProgram(in: context, name: "B", isActive: true)
        first.createdAt = second.createdAt
        try context.save()
        let expected = [first, second].min { $0.id.uuidString < $1.id.uuidString }!
        #expect(ProgramListSections(programs: [first, second]).active == expected)
        #expect(ProgramActivation.selected(in: [second, first]) == expected)
        await AppDataStore.repairAfterImport(PersonalRecordBackfillActor(modelContainer: container))
        #expect(try TestStore.savedModels(Program.self, in: container).filter(\.isActive).map(\.id) == [expected.id])
    }

    @Test func failedProgramEditRestoresTheProgram() throws {
        let program = try Fixtures.savedProgram(in: context, name: "Strength")
        let viewModel = ProgramsViewModel(commandRunner: saves.runner)

        let result = viewModel.updateProgram(program, name: "Hypertrophy", description: "New", context: context)

        #expect(result.isRolledBackSaveFailure)
        #expect(program.name == "Strength")
        #expect(program.programDescription.isEmpty)
        #expect(try TestStore.savedModels(Program.self, in: container).map(\.name) == ["Strength"])
    }

    @Test func failedActivationKeepsThePreviousActiveProgram() throws {
        let current = try Fixtures.savedProgram(in: context, name: "Current", isActive: true)
        let next = try Fixtures.savedProgram(in: context, name: "Next")
        let viewModel = ProgramsViewModel(commandRunner: saves.runner)

        #expect(viewModel.setActive(next, context: context).isRolledBackSaveFailure)
        #expect(current.isActive)
        #expect(!next.isActive)

        saves.isFailing = false
        #expect(viewModel.setActive(next, context: context).failure == nil)
        #expect(!current.isActive)
        #expect(next.isActive)
        #expect(try TestStore.savedModels(Program.self, in: container).filter(\.isActive).map(\.name) == ["Next"])
    }

    @Test func failedProgramDeletionKeepsTheProgramAndItsWorkouts() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Push", "Pull"])

        try deleteAfterUndoWindow { $0.request(program) }
        #expect(saves.saveAttempts == 1)
        #expect(!program.isDeleted)
        #expect(try context.fetch(FetchDescriptor<WorkoutTemplate>()).count == 2)

        saves.isFailing = false
        try deleteAfterUndoWindow { $0.request(program) }
        #expect(try TestStore.savedModels(Program.self, in: container).isEmpty)
        #expect(try TestStore.savedModels(WorkoutTemplate.self, in: container).isEmpty)
    }

    // MARK: Workout days

    @Test func staleOrDuplicateOrdersAreRejectedBeforeSaving() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Push", "Pull"])
        let model = ProgramsViewModel(commandRunner: saves.runner)
        let ids = program.sortedWorkouts.map(\.id)
        for order in [[ids[0]], [ids[0], ids[0]], [ids[1], UUID()]] {
            #expect(model.reorderWorkouts(in: program, orderedIDs: order, context: context).failure == .invalidInput)
        }
        #expect(program.sortedWorkouts.map(\.id) == ids)
        #expect(saves.saveAttempts == 0)
        #expect(!context.hasChanges)
    }

    @Test func failedWorkoutReorderRestoresThePersistedOrder() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Push", "Pull", "Legs"])
        let viewModel = ProgramsViewModel(commandRunner: saves.runner)
        let reversedIDs = program.sortedWorkouts.reversed().map(\.id)

        #expect(viewModel.reorderWorkouts(in: program, orderedIDs: reversedIDs, context: context).isRolledBackSaveFailure)
        #expect(program.sortedWorkouts.map(\.name) == ["Push", "Pull", "Legs"])

        saves.isFailing = false
        #expect(viewModel.reorderWorkouts(in: program, orderedIDs: reversedIDs, context: context).failure == nil)
        #expect(program.sortedWorkouts.map(\.name) == ["Legs", "Pull", "Push"])
        #expect(
            try TestStore.savedModels(WorkoutTemplate.self, in: container)
                .sorted { $0.orderIndex < $1.orderIndex }
                .map(\.name) == ["Legs", "Pull", "Push"]
        )
    }

    @Test func failedWorkoutAdditionAddsNothing() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Push"])
        let viewModel = ProgramsViewModel(commandRunner: saves.runner)

        #expect(viewModel.addWorkout(named: "Pull", to: program, context: context).isRolledBackSaveFailure)
        #expect(program.workoutsList.map(\.name) == ["Push"])
        #expect(try context.fetch(FetchDescriptor<WorkoutTemplate>()).count == 1)

        saves.isFailing = false
        let workout = try viewModel.addWorkout(named: "Pull", to: program, context: context).get()

        #expect(workout.orderIndex == 1)
        #expect(workout.modelContext === context)
        #expect(program.workoutsList.map(\.name).sorted() == ["Pull", "Push"])
        #expect(try TestStore.savedModels(WorkoutTemplate.self, in: container).count == 2)
    }

    @Test func failedWorkoutDeletionKeepsTheDayInItsProgram() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Push", "Pull"])
        let workout = try #require(program.sortedWorkouts.first)

        try deleteAfterUndoWindow { $0.request(workout) }
        #expect(saves.saveAttempts == 1)
        #expect(!workout.isDeleted)
        #expect(workout.program?.id == program.id)
        #expect(program.workoutsList.count == 2)

        saves.isFailing = false
        try deleteAfterUndoWindow { $0.request(workout) }
        #expect(try TestStore.savedModels(WorkoutTemplate.self, in: container).map(\.name) == ["Pull"])
    }

    // MARK: Planned exercises

    @Test func failedExerciseAdditionAddsNothing() throws {
        let workout = try savedWorkout()
        let exercise = try Fixtures.savedExercise(in: context)
        let viewModel = WorkoutTemplateDetailViewModel(commandRunner: saves.runner)

        #expect(viewModel.addExercise(exercise, to: workout, repTargetType: .range, context: context).isRolledBackSaveFailure)
        #expect(workout.plannedExercisesList.isEmpty)
        #expect(try context.fetch(FetchDescriptor<PlannedExercise>()).isEmpty)

        saves.isFailing = false
        let planned = try viewModel.addExercise(exercise, to: workout, repTargetType: .range, context: context).get()

        #expect(planned.repTargetType == .range)
        #expect(planned.modelContext === context)
        #expect(workout.plannedExercisesList.map(\.id) == [planned.id])
        #expect(exercise.plannedExercisesList.map(\.id) == [planned.id])
        #expect(try TestStore.savedModels(PlannedExercise.self, in: container).count == 1)
    }

    @Test func failedExerciseReorderAndRenameRestoreTheWorkout() throws {
        let workout = try savedWorkout(name: "Push")
        let first = try savedPlannedExercise(in: workout, name: "Bench Press", orderIndex: 0)
        let second = try savedPlannedExercise(in: workout, name: "Overhead Press", orderIndex: 1)
        let viewModel = WorkoutTemplateDetailViewModel(commandRunner: saves.runner)

        let reorder = viewModel.reorderExercises(in: workout, orderedIDs: [second.id, first.id], context: context)
        #expect(reorder.isRolledBackSaveFailure)
        #expect(workout.sortedExercises.map(\.id) == [first.id, second.id])

        #expect(viewModel.renameWorkout(workout, to: "Upper", context: context).isRolledBackSaveFailure)
        #expect(workout.name == "Push")
    }

    @Test func failedPlannedExerciseEditRestoresTheTarget() throws {
        let workout = try savedWorkout()
        let planned = try savedPlannedExercise(in: workout, name: "Bench Press", orderIndex: 0, targetWeight: 135)
        let viewModel = WorkoutTemplateDetailViewModel(commandRunner: saves.runner)

        let result = viewModel.updatePlannedExercise(
            planned,
            sets: 5,
            repTargetType: .range,
            exactReps: 5,
            rangeLowerBound: 6,
            rangeUpperBound: 10,
            targetWeight: nil,
            context: context
        )

        #expect(result.isRolledBackSaveFailure)
        #expect(planned.sets == 3)
        #expect(planned.repTargetType == .exact)
        #expect(planned.targetWeight == 135)
    }

    @Test func untouchedTargetWeightKeepsTheExactStoredValue() throws {
        let workout = try savedWorkout()
        let planned = try savedPlannedExercise(in: workout, name: "Bench Press", orderIndex: 0, targetWeight: 100)
        let viewModel = WorkoutTemplateDetailViewModel(commandRunner: saves.runner)
        saves.isFailing = false
        let kilograms = WeightInput(unit: .kg, locale: Locale(identifier: "en_US"))
        let targetWeight = try WeightDraft(input: kilograms, pounds: planned.targetWeight)
            .resolvedPounds(whenBlank: .noWeight)
            .get()

        let result = viewModel.updatePlannedExercise(
            planned,
            sets: 4,
            repTargetType: planned.repTargetType,
            exactReps: planned.exactRepTarget,
            rangeLowerBound: planned.repRange.lowerBound,
            rangeUpperBound: planned.repRange.upperBound,
            targetWeight: targetWeight,
            context: context
        )

        #expect(result.failure == nil)
        #expect(planned.sets == 4)
        #expect(planned.targetWeight == 100)
        #expect(try TestStore.savedModels(PlannedExercise.self, in: container).first?.targetWeight == 100)
    }

    @Test func savingAnUntouchedPlannedExerciseWritesNothing() throws {
        saves.isFailing = false
        let workout = try savedWorkout()
        let planned = try savedPlannedExercise(in: workout, name: "Bench Press", orderIndex: 0, targetWeight: 100)
        let viewModel = WorkoutTemplateDetailViewModel(commandRunner: saves.runner)

        // What the Edit Exercise sheet submits when nothing was changed.
        let result = viewModel.updatePlannedExercise(
            planned,
            sets: planned.sets,
            repTargetType: planned.repTargetType,
            exactReps: planned.exactRepTarget,
            rangeLowerBound: planned.repRange.lowerBound,
            rangeUpperBound: planned.repRange.upperBound,
            targetWeight: planned.targetWeight,
            context: context
        )

        #expect(result.failure == nil)
        #expect(saves.saveAttempts == 0)
        #expect(!context.hasChanges)
    }

    @Test func failedPlannedExerciseDeletionKeepsItInTheWorkout() throws {
        let workout = try savedWorkout()
        let planned = try savedPlannedExercise(in: workout, name: "Bench Press", orderIndex: 0)

        try deleteAfterUndoWindow { $0.request(planned) }
        #expect(saves.saveAttempts == 1)
        #expect(!planned.isDeleted)
        #expect(planned.workoutTemplate?.id == workout.id)

        saves.isFailing = false
        try deleteAfterUndoWindow { $0.request(planned) }
        #expect(try TestStore.savedModels(PlannedExercise.self, in: container).isEmpty)
    }

    // MARK: Exercises

    @Test func failedExerciseCreationSavesNothing() throws {
        let viewModel = CreateExerciseViewModel(commandRunner: saves.runner)

        let failed = viewModel.createExercise(name: "Zercher Squat", muscleGroup: .quads, equipment: .barbell, context: context)
        #expect(failed.isRolledBackSaveFailure)
        #expect(try context.fetch(FetchDescriptor<Exercise>()).isEmpty)

        saves.isFailing = false
        let exercise = try viewModel.createExercise(
            name: " Zercher Squat ",
            muscleGroup: .quads,
            equipment: .barbell,
            context: context
        ).get()

        #expect(exercise.name == "Zercher Squat")
        #expect(try TestStore.savedModels(Exercise.self, in: container).count == 1)
    }

    @Test func duplicateExerciseNamesAreRejectedBeforeSaving() throws {
        let viewModel = CreateExerciseViewModel(commandRunner: saves.runner)
        saves.isFailing = false
        let existing = try Fixtures.savedExercise(in: context, name: "Zercher Squat")

        // Case and surrounding spaces don't make a name different, whatever the equipment.
        let duplicate = viewModel.createExercise(
            name: " zercher squat ", muscleGroup: .quads, equipment: .dumbbell, context: context
        )

        #expect(duplicate.failure == .invalidInput)
        #expect(saves.saveAttempts == 0)
        #expect(!context.hasChanges)
        #expect(try TestStore.savedModels(Exercise.self, in: container).map(\.id) == [existing.id])
        #expect(viewModel.isDuplicateName("ZERCHER SQUAT", among: [existing]))
        #expect(!viewModel.isDuplicateName("Zercher Squat", among: [existing], excluding: existing.id))
    }

    @Test func customExerciseEditsAreValidatedAndRollBackOnFailure() throws {
        let viewModel = CreateExerciseViewModel(commandRunner: saves.runner)
        let custom = try Fixtures.savedExercise(in: context, name: "Zercher Sqaut")
        _ = try Fixtures.savedExercise(in: context, name: "Landmine Press")

        let failed = viewModel.updateExercise(
            custom, name: "Zercher Squat", muscleGroup: .quads, equipment: .barbell, context: context
        )
        #expect(failed.isRolledBackSaveFailure)
        #expect(custom.name == "Zercher Sqaut")
        #expect(custom.muscleGroup == .chest)

        saves.isFailing = false
        #expect(viewModel.updateExercise(
            custom, name: "  ", muscleGroup: .quads, equipment: .barbell, context: context
        ).failure == .invalidInput)
        #expect(viewModel.updateExercise(
            custom, name: " landmine press", muscleGroup: .quads, equipment: .barbell, context: context
        ).failure == .invalidInput)

        try viewModel.updateExercise(
            custom, name: " Zercher Squat ", muscleGroup: .quads, equipment: .barbell, context: context
        ).get()

        let saved = try #require(try TestStore.savedModels(Exercise.self, in: container).first { $0.id == custom.id })
        #expect(saved.name == "Zercher Squat")
        #expect(saved.muscleGroup == .quads)
        #expect(saved.equipment == .barbell)
    }

    @Test func libraryExercisesCantBeEdited() throws {
        saves.isFailing = false
        let viewModel = CreateExerciseViewModel(commandRunner: saves.runner)
        let library = try Fixtures.savedExercise(in: context) // Bench Press, a library entry.

        let result = viewModel.updateExercise(
            library, name: "Flat Bench", muscleGroup: .chest, equipment: .barbell, context: context
        )

        #expect(result.failure == .invalidInput)
        #expect(saves.saveAttempts == 0)
        #expect(library.name == "Bench Press")
    }

    // MARK: Helpers

    /// Deletes the way the app does: a batch request whose Undo window runs out.
    private func deleteAfterUndoWindow(_ request: (DeletionCoordinator) -> Void) throws {
        let batch = DeletionCoordinator(
            context: context,
            alertCenter: PersistenceAlertCenter(),
            commandRunner: saves.runner,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        request(batch)
        batch.expire(generation: try #require(batch.generation))
    }

    private func savedWorkout(name: String = "Push") throws -> WorkoutTemplate {
        let program = try Fixtures.savedProgram(in: context, workoutNames: [name])
        return try #require(program.workoutsList.first)
    }

    private func savedPlannedExercise(
        in workout: WorkoutTemplate,
        name: String,
        orderIndex: Int,
        targetWeight: Double? = nil
    ) throws -> PlannedExercise {
        let exercise = try Fixtures.savedExercise(in: context, name: name)
        let planned = PlannedExercise(exercise: exercise, targetWeight: targetWeight, orderIndex: orderIndex)
        planned.workoutTemplate = workout
        context.insert(planned)
        try context.save()
        return planned
    }
}
