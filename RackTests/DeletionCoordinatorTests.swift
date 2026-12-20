import Combine
import Foundation
import Observation
import SwiftData
import Testing
@testable import Rack

@MainActor
private final class ManualDeletionClock {
    var date = Date(timeIntervalSince1970: 2_000_000_000)
    func advance(_ seconds: TimeInterval) { date.addTimeInterval(seconds) }
}

@MainActor
struct DeletionCoordinatorTests {
    private let container: ModelContainer
    private let clock = ManualDeletionClock()
    private let alerts = PersistenceAlertCenter()

    private var context: ModelContext { container.mainContext }

    init() throws {
        container = try TestStore.makeInMemoryContainer()
    }

    private func coordinator(runner: PersistenceCommandRunner = PersistenceCommandRunner()) -> DeletionCoordinator {
        DeletionCoordinator(
            context: context,
            alertCenter: alerts,
            commandRunner: runner,
            now: { clock.date },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
    }

    @Test func consecutiveDeletesRestartAndStaleTimerCannotCommit() throws {
        let first = try Fixtures.savedProgram(in: context, name: "First")
        let second = try Fixtures.savedProgram(in: context, name: "Second")
        let batch = coordinator()

        batch.request(first)
        let oldGeneration = try #require(batch.generation)
        batch.request(first)
        #expect(batch.pendingCount == 1)
        #expect(batch.generation == oldGeneration)
        clock.advance(3)
        batch.request(second)
        #expect(batch.pendingCount == 2)
        #expect(batch.generation != oldGeneration)
        batch.expire(generation: oldGeneration)
        #expect(try TestStore.savedModels(Program.self, in: container).count == 2)

        batch.undo()
        #expect(batch.pendingCount == 0)
        #expect(try TestStore.savedModels(Program.self, in: container).count == 2)
    }

    @Test func inactivePauseAndResumeRetainsBatch() throws {
        let program = try Fixtures.savedProgram(in: context)
        let batch = coordinator()
        batch.request(program)
        let oldGeneration = try #require(batch.generation)
        clock.advance(1)
        batch.setActive(false)
        clock.advance(60)
        batch.expire(generation: oldGeneration)
        #expect(try TestStore.savedModels(Program.self, in: container).count == 1)

        batch.setActive(true)
        let resumedGeneration = try #require(batch.generation)
        batch.expire(generation: resumedGeneration)
        #expect(try TestStore.savedModels(Program.self, in: container).isEmpty)
    }

    @Test func backgroundCommitsThePausedBatch() throws {
        let exercise = try Fixtures.savedExercise(in: context)
        let exerciseID = exercise.id
        let record = try Fixtures.savedSet(for: exercise, reps: 5, weight: 100, daysAgo: 1, isPersonalRecord: true, in: context)
        let runnerUp = try Fixtures.savedSet(for: exercise, reps: 5, weight: 90, daysAgo: 2, isPersonalRecord: false, in: context)
        let program = try Fixtures.savedProgram(in: context)
        let batch = coordinator()
        var notified = false
        let token = NotificationCenter.default.addObserver(
            forName: LoggedSetChange.didCommit, object: nil, queue: nil
        ) { notification in
            if LoggedSetChange.affects(exerciseID, notification: notification) { notified = true }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        batch.request(program)
        batch.request(record)
        // The app becomes inactive, then moves to the background.
        batch.setActive(false)
        batch.commitPendingNow()

        #expect(batch.pendingCount == 0)
        #expect(!batch.showsToast)
        #expect(try TestStore.savedModels(Program.self, in: container).isEmpty)
        #expect(try TestStore.savedModels(LoggedSet.self, in: container).map(\.id) == [runnerUp.id])
        #expect(runnerUp.isPersonalRecord)
        #expect(notified)

        // Returning to the foreground finds nothing left to resume.
        batch.setActive(true)
        #expect(batch.generation == nil)
    }

    @Test func failedBackgroundCommitRestoresItemsAndQueuesTheAlert() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Push"])
        let saves = SaveSwitch(isFailing: true)
        let batch = coordinator(runner: saves.runner)

        batch.request(program)
        batch.setActive(false)
        batch.commitPendingNow()

        #expect(saves.saveAttempts == 1)
        #expect(batch.pendingCount == 0)
        #expect(!program.isDeleted)
        #expect(try TestStore.savedModels(Program.self, in: container).count == 1)
        #expect(try TestStore.savedModels(WorkoutTemplate.self, in: container).count == 1)
        #expect(alerts.currentAlert?.title == "Couldn't Delete Items")
    }

    @Test func backgroundWithNothingPendingDoesNotSave() {
        let saves = SaveSwitch()
        let batch = coordinator(runner: saves.runner)

        batch.setActive(false)
        batch.commitPendingNow()

        #expect(saves.saveAttempts == 0)
        #expect(alerts.currentAlert == nil)
    }

    @Test func undoWhileInactiveDoesNotLeaveFutureBatchesPaused() throws {
        let program = try Fixtures.savedProgram(in: context)
        let batch = coordinator()
        batch.request(program)
        batch.setActive(false)
        batch.undo()
        batch.setActive(true)
        #expect(!batch.isPaused)

        batch.request(program)
        batch.expire(generation: try #require(batch.generation))
        #expect(try TestStore.savedModels(Program.self, in: container).isEmpty)
    }

    @Test func requestsWhileInactiveWaitForResume() throws {
        let program = try Fixtures.savedProgram(in: context)
        let batch = coordinator()
        batch.setActive(false)
        batch.request(program)
        batch.expire(generation: try #require(batch.generation))
        #expect(try TestStore.savedModels(Program.self, in: container).count == 1)
        batch.setActive(true)
        batch.expire(generation: try #require(batch.generation))
        #expect(try TestStore.savedModels(Program.self, in: container).isEmpty)
    }

    @Test func parentChildRequestsCollapseAndMixedBatchCommits() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Push"])
        let workout = try #require(program.workoutsList.first)
        let exercise = try Fixtures.savedExercise(in: context)
        let planned = PlannedExercise(exercise: exercise)
        planned.workoutTemplate = workout
        context.insert(planned)
        try context.save()
        let set = try Fixtures.savedSet(for: exercise, reps: 5, weight: 100, daysAgo: 1, isPersonalRecord: true, in: context)
        let batch = coordinator()

        batch.request(planned)
        batch.request(workout)
        batch.request(program)
        #expect(batch.pendingCount == 1)
        batch.request(set)
        #expect(batch.pendingCount == 2)
        batch.expire(generation: try #require(batch.generation))

        #expect(try TestStore.savedModels(Program.self, in: container).isEmpty)
        #expect(try TestStore.savedModels(WorkoutTemplate.self, in: container).isEmpty)
        #expect(try TestStore.savedModels(PlannedExercise.self, in: container).isEmpty)
        #expect(try TestStore.savedModels(LoggedSet.self, in: container).isEmpty)
    }

    @Test func pendingSetKeepsPRAndCommitPromotesSessionlessSet() throws {
        let exercise = try Fixtures.savedExercise(in: context)
        let oldPR = try Fixtures.savedSet(for: exercise, reps: 5, weight: 200, daysAgo: 1, isPersonalRecord: true, in: context)
        let next = try Fixtures.savedSet(for: exercise, reps: 5, weight: 190, daysAgo: 2, isPersonalRecord: false, in: context)
        let otherReps = try Fixtures.savedSet(for: exercise, reps: 8, weight: 100, daysAgo: 2, isPersonalRecord: true, in: context)
        let batch = coordinator()

        batch.request(oldPR)
        #expect(oldPR.isPersonalRecord)
        #expect(!next.isPersonalRecord)
        batch.undo()
        #expect(oldPR.isPersonalRecord)

        batch.request(oldPR)
        batch.expire(generation: try #require(batch.generation))
        #expect(next.session == nil)
        #expect(next.isPersonalRecord)
        #expect(otherReps.isPersonalRecord)
        #expect(try TestStore.savedModels(LoggedSet.self, in: container).count == 2)
    }

    // MARK: Custom exercises

    @Test func onlyUnusedCustomExercisesAreDeleted() throws {
        let unused = try Fixtures.savedExercise(in: context, name: "Zercher Squat")
        let logged = try Fixtures.savedExercise(in: context, name: "Landmine Press")
        _ = try Fixtures.savedSet(for: logged, reps: 5, weight: 100, daysAgo: 1, isPersonalRecord: true, in: context)
        let library = try Fixtures.savedExercise(in: context) // Bench Press, a library entry.
        var fetched: [DeletionCoordinator.FetchKind] = []
        let batch = DeletionCoordinator(
            context: context, alertCenter: alerts,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            onFetch: { fetched.append($0) }
        )

        // My Exercises offers deletion only for unused custom exercises; the commit checks again.
        batch.request(unused)
        batch.request(logged)
        batch.request(library)
        batch.expire(generation: try #require(batch.generation))

        #expect(fetched == [.requestedExercises])
        #expect(Set(try TestStore.savedModels(Exercise.self, in: container).map(\.id)) == [logged.id, library.id])
        #expect(try TestStore.savedModels(LoggedSet.self, in: container).count == 1)
        #expect(alerts.currentAlert == nil)
    }

    @Test func exerciseDeletionNamesItsToastAndCanBeUndone() throws {
        let first = try Fixtures.savedExercise(in: context, name: "Zercher Squat")
        let second = try Fixtures.savedExercise(in: context, name: "Landmine Press")
        let batch = coordinator()

        batch.request(first)
        #expect(batch.toastMessage == "Exercise deleted")
        batch.request(second)
        #expect(batch.toastMessage == "2 exercises deleted")
        #expect(batch.isPending(first) && batch.isPending(second))
        batch.undo()

        #expect(!batch.isPending(first))
        #expect(try TestStore.savedModels(Exercise.self, in: container).count == 2)
    }

    @Test func exerciseThatGainsAPlanDuringUndoIsKept() throws {
        let exercise = try Fixtures.savedExercise(in: context, name: "Zercher Squat")
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Legs"])
        let workout = try #require(program.workoutsList.first)
        let batch = coordinator()

        batch.request(exercise)
        // Planned during the Undo window, here or on another device.
        _ = try WorkoutTemplateDetailViewModel()
            .addExercise(exercise, to: workout, repTargetType: .exact, context: context)
            .get()
        batch.expire(generation: try #require(batch.generation))

        #expect(try TestStore.savedModels(Exercise.self, in: container).map(\.id) == [exercise.id])
        #expect(try TestStore.savedModels(PlannedExercise.self, in: container).count == 1)
    }

    @Test func myExercisesListsCustomExercisesWithTheirUsage() async throws {
        let library = try Fixtures.savedExercise(in: context) // Bench Press, a library entry.
        let custom = try Fixtures.savedExercise(in: context, name: "Zercher Squat")
        let pending = try Fixtures.savedExercise(in: context, name: "Landmine Press")
        _ = try Fixtures.savedSet(for: custom, reps: 5, weight: 100, daysAgo: 1, isPersonalRecord: true, in: context)
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Legs"])
        let workout = try #require(program.workoutsList.first)
        // Planned twice on one day still counts as one workout.
        for _ in 0..<2 {
            _ = try WorkoutTemplateDetailViewModel()
                .addExercise(custom, to: workout, repTargetType: .exact, context: context)
                .get()
        }
        let batch = coordinator()
        batch.request(pending)
        let viewModel = CustomExercisesViewModel()

        let listed = viewModel.customExercises([library, custom, pending], hiding: batch)
        await viewModel.refreshUsage(for: listed, context: context)

        #expect(listed.map(\.id) == [custom.id])
        let usage = try #require(viewModel.usageByExerciseID[custom.id])
        #expect(usage == ExerciseUsage(setCount: 1, plannedCount: 2, workoutCount: 1))
        #expect(usage.summary == "1 set · 1 workout")
        #expect(!usage.isUnused)
        #expect(ExerciseUsage().summary == "Not used")
    }

    @Test func batchedUsageSeparatesExercisesAndCountsPartialPlansOnDisk() async throws {
        let directory = try TestStore.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TestStore.makeOnDiskContainer(at: directory.appending(path: "Usage.store"))
        let context = store.mainContext
        let first = try Fixtures.savedExercise(in: context, name: "Zercher Squat")
        let second = try Fixtures.savedExercise(in: context, name: "Landmine Press")
        let unused = try Fixtures.savedExercise(in: context, name: "Cable Raise")
        let omitted = try Fixtures.savedExercise(in: context)
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Day A", "Day B"])
        for day in program.sortedWorkouts {
            let plan = PlannedExercise(exercise: first)
            plan.workoutTemplate = day
            context.insert(plan)
        }
        // A plan still syncing its day keeps the exercise in use.
        context.insert(PlannedExercise(exercise: second))
        for exercise in [first, first, omitted] {
            context.insert(LoggedSet(exercise: exercise, reps: 5, weight: 100))
        }
        try context.save()

        let model = CustomExercisesViewModel()
        await model.refreshUsage(for: [first, second, unused], context: context)
        #expect(model.usageByExerciseID == [
            first.id: ExerciseUsage(setCount: 2, plannedCount: 2, workoutCount: 2),
            second.id: ExerciseUsage(plannedCount: 1),
            unused.id: ExerciseUsage()
        ])
        #expect(model.usageByExerciseID[second.id]?.isUnused == false)
        await model.refreshUsage(for: [], context: context)
        #expect(model.usageByExerciseID.isEmpty)
    }

    @Test func failedBatchRestoresVisibilityAndPersistedModels() throws {
        let program = try Fixtures.savedProgram(in: context)
        let saves = SaveSwitch(isFailing: true)
        let batch = coordinator(runner: saves.runner)
        batch.request(program)
        batch.expire(generation: try #require(batch.generation))

        #expect(batch.pendingCount == 0)
        #expect(try TestStore.savedModels(Program.self, in: container).count == 1)
        #expect(alerts.currentAlert?.title == "Couldn't Delete Items")
    }

    @Test func frontmostAlertHostPresentsAndAlertsWaitForAcknowledgment() {
        let root = UUID(), sheet = UUID(), nestedSheet = UUID()
        alerts.registerHost(root)
        alerts.registerHost(sheet)
        alerts.registerHost(nestedSheet)
        #expect(alerts.activeHostID == nestedSheet)
        alerts.unregisterHost(nestedSheet)
        #expect(alerts.activeHostID == sheet)
        alerts.registerHost(root) // Reappearing moves a host back to the top.
        #expect(alerts.hostIDs == [sheet, root])
        alerts.unregisterHost(root)
        #expect(alerts.activeHostID == sheet)

        let first = PersistenceAlert(title: "Couldn't Delete Items", error: .failed("first"))
        let second = PersistenceAlert(title: "Couldn't Delete Items", error: .failed("second"))
        alerts.report(first)
        alerts.report(second)
        alerts.unregisterHost(sheet) // A sheet torn down mid-alert doesn't acknowledge it.
        #expect(alerts.activeHostID == nil)
        #expect(alerts.currentAlert == first)
        alerts.registerHost(root)
        #expect(alerts.currentAlert == first)
        alerts.dismiss(first)
        #expect(alerts.currentAlert == second)
        alerts.dismiss(second)
        #expect(alerts.currentAlert == nil)
    }

    @Test func emptyProgramDeletionFetchesOnlyRequestedPrograms() throws {
        let program = try Fixtures.savedProgram(in: context)
        var fetched: [DeletionCoordinator.FetchKind] = []
        let batch = DeletionCoordinator(
            context: context, alertCenter: alerts,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            onFetch: { fetched.append($0) }
        )
        batch.request(program)
        batch.expire(generation: try #require(batch.generation))
        #expect(fetched == [.requestedPrograms])
        #expect(try TestStore.savedModels(Program.self, in: container).isEmpty)
    }

    @Test func missingRequestedItemDoesNotBlockTheBatch() throws {
        let first = try Fixtures.savedProgram(in: context, name: "First")
        let second = try Fixtures.savedProgram(in: context, name: "Second")
        let batch = coordinator()
        batch.request(first)
        batch.request(second)
        context.delete(first)
        try context.save()
        batch.expire(generation: try #require(batch.generation))
        #expect(try TestStore.savedModels(Program.self, in: container).isEmpty)
        #expect(alerts.currentAlert == nil)
    }

    @Test func batchNormalizesOnlySurvivingSiblings() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["One", "Two", "Three"])
        let other = try Fixtures.savedProgram(in: context, workoutNames: ["Other"])
        let middle = program.sortedWorkouts[1]
        let batch = coordinator()
        batch.request(middle)
        batch.expire(generation: try #require(batch.generation))
        #expect(program.sortedWorkouts.map(\.orderIndex) == [0, 1])
        #expect(other.sortedWorkouts.map(\.orderIndex) == [0])
        #expect(try TestStore.savedModels(WorkoutTemplate.self, in: container).count == 3)
    }

    @Test func failedMixedBatchRollsBackRowsOrderAndRecords() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["One", "Two", "Three"])
        let exercise = try Fixtures.savedExercise(in: context)
        let record = try Fixtures.savedSet(
            for: exercise, reps: 5, weight: 200, daysAgo: 1,
            isPersonalRecord: true, in: context
        )
        let runnerUp = try Fixtures.savedSet(
            for: exercise, reps: 5, weight: 180, daysAgo: 2,
            isPersonalRecord: false, in: context
        )
        let saves = SaveSwitch(isFailing: true)
        let batch = coordinator(runner: saves.runner)
        batch.request(program.sortedWorkouts[1])
        batch.request(record)
        batch.expire(generation: try #require(batch.generation))

        #expect(saves.saveAttempts == 1)
        #expect(try TestStore.savedModels(WorkoutTemplate.self, in: container).count == 3)
        #expect(try TestStore.savedModels(LoggedSet.self, in: container).count == 2)
        #expect(program.sortedWorkouts.map(\.orderIndex) == [0, 1, 2])
        #expect(record.isPersonalRecord)
        #expect(!runnerUp.isPersonalRecord)
        #expect(alerts.currentAlert?.title == "Couldn't Delete Items")
    }

    @Test func batchNotifiesOnlyAfterSuccessfulSetDeletion() throws {
        let exercise = try Fixtures.savedExercise(in: context)
        let record = try Fixtures.savedSet(
            for: exercise, reps: 5, weight: 100, daysAgo: 1,
            isPersonalRecord: true, in: context
        )
        let runnerUp = try Fixtures.savedSet(
            for: exercise, reps: 5, weight: 90, daysAgo: 2,
            isPersonalRecord: false, in: context
        )
        let exerciseID = exercise.id
        var notifications = 0
        let token = NotificationCenter.default.addObserver(
            forName: LoggedSetChange.didCommit, object: nil, queue: nil
        ) { notification in
            if LoggedSetChange.affects(exerciseID, notification: notification) {
                notifications += 1
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let saves = SaveSwitch(isFailing: true)
        let failedBatch = coordinator(runner: saves.runner)
        failedBatch.request(record)
        failedBatch.expire(generation: try #require(failedBatch.generation))
        #expect(notifications == 0)
        #expect(!runnerUp.isPersonalRecord)

        saves.isFailing = false
        let retriedBatch = coordinator(runner: saves.runner)
        retriedBatch.request(record)
        retriedBatch.expire(generation: try #require(retriedBatch.generation))
        #expect(notifications == 1)
        #expect(runnerUp.isPersonalRecord)
    }

    @Test func duplicateIndexesNormalizeOnAddAndSurviveMiddleDeletion() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["One", "Two", "Three"])
        let ordered = program.sortedWorkouts
        ordered[0].orderIndex = 7
        ordered[1].orderIndex = 7
        ordered[2].orderIndex = 20
        try context.save()

        let model = ProgramsViewModel()
        let added = try model.addWorkout(named: "Four", to: program, context: context).get()
        #expect(program.sortedWorkouts.map(\.orderIndex) == [0, 1, 2, 3])
        #expect(added.orderIndex == 3)

        let middle = program.sortedWorkouts[1]
        let batch = coordinator()
        batch.request(middle)
        batch.expire(generation: try #require(batch.generation))
        #expect(program.sortedWorkouts.map(\.orderIndex) == [0, 1, 2])
        let afterDelete = try model.addWorkout(named: "Five", to: program, context: context).get()
        #expect(afterDelete.orderIndex == 3)
        #expect(program.sortedWorkouts.map(\.orderIndex) == [0, 1, 2, 3])
        #expect(try TestStore.savedModels(WorkoutTemplate.self, in: container).count == 4)
    }

    @Test func addingDuringPendingDeletionKeepsHiddenSiblingPosition() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["One", "Two"])
        let batch = coordinator()
        batch.request(program.sortedWorkouts[0])
        let added = try ProgramsViewModel().addWorkout(named: "Three", to: program, context: context).get()
        #expect(added.orderIndex == 2)
        batch.undo()
        #expect(program.sortedWorkouts.map(\.name) == ["One", "Two", "Three"])
    }

    @Test func plannedExerciseIndexesNormalizeWhenAdding() throws {
        let program = try Fixtures.savedProgram(in: context, workoutNames: ["Push"])
        let workout = try #require(program.workoutsList.first)
        let exercise = try Fixtures.savedExercise(in: context)
        let first = PlannedExercise(exercise: exercise, orderIndex: 9)
        first.workoutTemplate = workout
        context.insert(first)
        let second = PlannedExercise(exercise: exercise, orderIndex: 9)
        second.workoutTemplate = workout
        context.insert(second)
        try context.save()

        let added = try WorkoutTemplateDetailViewModel()
            .addExercise(exercise, to: workout, repTargetType: .exact, context: context).get()
        #expect(added.orderIndex == 2)
        #expect(workout.sortedExercises.map(\.orderIndex) == [0, 1, 2])
    }

    @Test func reorderedIndexesPersistAfterReopening() throws {
        let directory = try TestStore.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "Liftly.store")

        do {
            let disk = try TestStore.makeOnDiskContainer(at: storeURL)
            let diskContext = disk.mainContext
            let program = try Fixtures.savedProgram(in: diskContext, workoutNames: ["One", "Two", "Three"])
            let reversed = program.sortedWorkouts.reversed().map(\.id)
            #expect(ProgramsViewModel().reorderWorkouts(in: program, orderedIDs: reversed, context: diskContext).failure == nil)
        }

        let reopened = try TestStore.makeOnDiskContainer(at: storeURL)
        let workouts = try reopened.mainContext.fetch(FetchDescriptor<WorkoutTemplate>())
        #expect(SiblingOrder.sorted(workouts).map(\.name) == ["Three", "Two", "One"])
        #expect(SiblingOrder.sorted(workouts).map(\.orderIndex) == [0, 1, 2])
    }

    @Test func reorderMovePlacesSourcesBeforeTheDestination() {
        let ids = [1, 2, 3, 4]
        #expect(SiblingOrder.moving([1], before: 4, in: ids) == [2, 3, 1, 4])
        #expect(SiblingOrder.moving([4], before: 1, in: ids) == [4, 1, 2, 3])
        #expect(SiblingOrder.moving([1], before: nil, in: ids) == [2, 3, 4, 1])
        #expect(SiblingOrder.moving([2], before: 3, in: ids) == ids) // Dropped where it started.
        // Several items keep the order they were picked in, and duplicates count once.
        #expect(SiblingOrder.moving([4, 1, 4], before: 3, in: ids) == [2, 4, 1, 3])
        // A destination that is moving too means before the next item that stays.
        #expect(SiblingOrder.moving([1, 2], before: 2, in: ids) == [1, 2, 3, 4])
        #expect(SiblingOrder.moving([3, 4], before: 4, in: ids) == [1, 2, 3, 4])
        // Sync removed the dragged item or the destination: save nothing.
        #expect(SiblingOrder.moving([9], before: 1, in: ids) == nil)
        #expect(SiblingOrder.moving([1], before: 9, in: ids) == nil)
        #expect(SiblingOrder.moving([1, 9], before: nil, in: ids) == [2, 3, 4, 1])
    }

    @Test func toastNamesWhatWasDeletedAndVoiceOverHearsIt() throws {
        let program = try Fixtures.savedProgram(in: context, name: "Program")
        let exercise = try Fixtures.savedExercise(in: context)
        let newer = try Fixtures.savedSet(for: exercise, reps: 5, weight: 100, daysAgo: 1, isPersonalRecord: true, in: context)
        let older = try Fixtures.savedSet(for: exercise, reps: 5, weight: 90, daysAgo: 2, isPersonalRecord: false, in: context)
        var announcements: [String] = []
        let batch = DeletionCoordinator(
            context: context,
            alertCenter: alerts,
            now: { clock.date },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            announce: { announcements.append($0) }
        )

        batch.request(newer)
        #expect(batch.toastMessage == "Set deleted")
        batch.request(older)
        batch.request(older) // Already pending: no second announcement.
        #expect(batch.toastMessage == "2 sets deleted")
        batch.request(program)
        #expect(batch.toastMessage == "3 items deleted")
        #expect(announcements == [
            "Set deleted. Undo available.",
            "2 sets deleted. Undo available.",
            "3 items deleted. Undo available."
        ])

        batch.undo()
        batch.setUndoInterval(DeletionCoordinator.voiceOverUndoInterval)
        #expect(batch.undoInterval == 10)
    }
}
