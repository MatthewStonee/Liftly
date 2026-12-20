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
struct P2RegressionTests {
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

    @Test func myExercisesListsCustomExercisesWithTheirUsage() throws {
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
        viewModel.refreshUsage(for: listed, context: context)

        #expect(listed.map(\.id) == [custom.id])
        let usage = try #require(viewModel.usageByExerciseID[custom.id])
        #expect(usage == ExerciseUsage(setCount: 1, plannedCount: 2, workoutCount: 1))
        #expect(usage.summary == "1 set · 1 workout")
        #expect(!usage.isUnused)
        #expect(ExerciseUsage().summary == "Not used")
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
        #expect(SiblingOrder.workouts(workouts).map(\.name) == ["Three", "Two", "One"])
        #expect(SiblingOrder.workouts(workouts).map(\.orderIndex) == [0, 1, 2])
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

    @Test func chartUsesSelectedUnitForEveryMarkAndInvalidatesEquality() {
        let point = ExerciseProgressChartPoint(date: .now, weight: 100)
        #expect(point.displayWeight(unit: .lbs) == 100)
        #expect(abs(point.displayWeight(unit: .kg) - 45.3592) < 0.0001)
        #expect(ExerciseProgressChartCard(chartPoints: [point], weightUnit: .lbs)
            != ExerciseProgressChartCard(chartPoints: [point], weightUnit: .kg))
    }

    @Test func chartFitsItsAxesToTheData() {
        // A climb from 185 to 205 fills most of the chart instead of its top tenth.
        let domain = ExerciseProgressChartCard.yDomain(for: [185, 195, 205])
        #expect(domain.lowerBound > 0 && domain.lowerBound < 185)
        #expect(domain.upperBound > 205)
        #expect((205 - 185) / (domain.upperBound - domain.lowerBound) > 0.6)
        // Flat and near-zero series keep some height and never dip below zero.
        let flat = ExerciseProgressChartCard.yDomain(for: [100, 100])
        #expect(flat.lowerBound < 100 && flat.upperBound > 100)
        #expect(ExerciseProgressChartCard.yDomain(for: [0, 2]).lowerBound == 0)

        let start = Date(timeIntervalSince1970: 1_750_000_000)
        func axis(spanningDays days: Double) -> ExerciseProgressChartCard.DateAxis {
            ExerciseProgressChartCard.dateAxis(for: [start, start.addingTimeInterval(days * 86_400)])
        }
        #expect(axis(spanningDays: 30).component == .weekOfYear)
        #expect(axis(spanningDays: 30).count == 2)
        #expect(axis(spanningDays: 90).component == .month)
        #expect(axis(spanningDays: 90).count == 1)
        #expect(axis(spanningDays: 365).count == 3)
        #expect(axis(spanningDays: 1_000).component == .year)
    }
}

private struct HistoryTestFailure: Error {}

@MainActor
private final class HistoryFailureSwitch {
    var shouldFail = false
    var cutoffs: [Date] = []
}

/// Counts writes reported by `withObservationTracking`, whose change handler runs
/// synchronously on the main actor that made the write.
@MainActor
private final class WriteCounter {
    var count = 0
}

/// Drives `ExerciseHistoryViewModel` the way `ExerciseHistoryView` does: Delete hides a
/// row until its batch commits, and every change to the pending deletions refreshes
/// the loaded window.
@MainActor
private struct HistoryScreenDriver {
    let container: ModelContainer
    let exercise: Exercise
    let coordinator: DeletionCoordinator
    let model: ExerciseHistoryViewModel
    /// The first loaded window, newest first.
    let loadedIDs: [UUID]

    var context: ModelContext { container.mainContext }
    var pendingIDs: Set<UUID> { coordinator.pendingLoggedSetIDs(for: exercise.id) }

    init(
        _ fixture: (ModelContainer, Exercise),
        commandRunner: PersistenceCommandRunner = PersistenceCommandRunner(),
        alerts: PersistenceAlertCenter? = nil,
        pageLoader: ExerciseHistoryViewModel.PageLoader? = nil
    ) {
        let (container, exercise) = fixture
        self.container = container
        self.exercise = exercise
        coordinator = DeletionCoordinator(
            context: container.mainContext, alertCenter: alerts ?? PersistenceAlertCenter(),
            commandRunner: commandRunner,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        model = pageLoader.map { ExerciseHistoryViewModel(pageLoader: $0) } ?? ExerciseHistoryViewModel()
        model.loadInitial(exerciseID: exercise.id, context: container.mainContext, excluding: [])
        loadedIDs = model.rows.map(\.id)
    }

    /// Taps Delete on the row the list is anchored to.
    func deleteAnchoredRow() throws {
        let anchored = try #require(model.rows.first { $0.id == model.scrollAnchorID })
        coordinator.request(anchored)
        refresh()
    }

    func undo() {
        coordinator.undo()
        refresh()
    }

    /// Runs out the batch's Undo window, which commits or rolls back its deletions.
    func expire() throws {
        coordinator.expire(generation: try #require(coordinator.generation))
        refresh()
    }

    func refresh() {
        model.refresh(exerciseID: exercise.id, context: context, excluding: pendingIDs)
    }
}

@MainActor
struct ExerciseHistoryViewModelTests {
    /// Sets one second apart, so a loaded window lists them newest first.
    private func historyFixture(rowCount: Int) throws -> (ModelContainer, Exercise) {
        let container = try TestStore.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = try Fixtures.savedExercise(in: context)
        for index in 0..<rowCount {
            let set = LoggedSet(exercise: exercise, reps: 5, weight: Double(index))
            set.completedAt = Date(timeIntervalSince1970: 1_900_000_000 + Double(index))
            context.insert(set)
        }
        try context.save()
        return (container, exercise)
    }

    private func pendingDeletionCoordinator(for context: ModelContext) -> DeletionCoordinator {
        DeletionCoordinator(
            context: context, alertCenter: PersistenceAlertCenter(),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
    }

    @Test func survivingAnchorPrefersTheNextRowThenThePreviousOne() {
        let ids = (0..<4).map { _ in UUID() }
        #expect(ExerciseHistoryViewModel.survivingAnchor(
            for: ids[1], previousIDs: ids, currentIDs: ids) == ids[1])
        #expect(ExerciseHistoryViewModel.survivingAnchor(
            for: ids[1], previousIDs: ids, currentIDs: [ids[0], ids[2], ids[3]]) == ids[2])
        #expect(ExerciseHistoryViewModel.survivingAnchor(
            for: ids[3], previousIDs: ids, currentIDs: [ids[0], ids[1]]) == ids[1])
        #expect(ExerciseHistoryViewModel.survivingAnchor(
            for: ids[1], previousIDs: ids, currentIDs: []) == nil)
    }

    @Test func anchorFollowsTheNextRowAndUndoBringsTheUserBack() throws {
        let (container, exercise) = try historyFixture(rowCount: 52)
        let context = container.mainContext
        let coordinator = pendingDeletionCoordinator(for: context)
        let model = ExerciseHistoryViewModel()
        model.loadInitial(exerciseID: exercise.id, context: context, excluding: [])
        let anchored = model.rows[10]
        let next = model.rows[11]
        model.scrollAnchorID = anchored.id

        coordinator.request(anchored)
        model.refresh(exerciseID: exercise.id, context: context,
                      excluding: coordinator.pendingLoggedSetIDs(for: exercise.id))
        #expect(!model.rows.contains { $0.id == anchored.id })
        #expect(model.scrollAnchorID == next.id)

        coordinator.undo()
        model.refresh(exerciseID: exercise.id, context: context,
                      excluding: coordinator.pendingLoggedSetIDs(for: exercise.id))
        #expect(model.scrollAnchorID == anchored.id)
    }

    @Test func scrollingAwayBeforeUndoKeepsTheUsersNewPlace() throws {
        let (container, exercise) = try historyFixture(rowCount: 52)
        let context = container.mainContext
        let coordinator = pendingDeletionCoordinator(for: context)
        let model = ExerciseHistoryViewModel()
        model.loadInitial(exerciseID: exercise.id, context: context, excluding: [])
        let anchored = model.rows[10]
        model.scrollAnchorID = anchored.id

        coordinator.request(anchored)
        model.refresh(exerciseID: exercise.id, context: context,
                      excluding: coordinator.pendingLoggedSetIDs(for: exercise.id))
        let elsewhere = model.rows[30]
        model.scrollAnchorID = elsewhere.id // The user scrolled on.

        coordinator.undo()
        model.refresh(exerciseID: exercise.id, context: context,
                      excluding: coordinator.pendingLoggedSetIDs(for: exercise.id))
        #expect(model.scrollAnchorID == elsewhere.id)
    }

    @Test(arguments: [2, 3])
    func undoAfterConsecutiveDeletionsRestoresTheOriginalAnchor(deletions: Int) throws {
        let history = try HistoryScreenDriver(historyFixture(rowCount: 52))
        history.model.scrollAnchorID = history.loadedIDs[10]

        for step in 1...deletions {
            try history.deleteAnchoredRow()
            #expect(history.model.scrollAnchorID == history.loadedIDs[10 + step])
        }
        history.undo()
        #expect(history.model.rows.map(\.id) == history.loadedIDs)
        #expect(history.model.scrollAnchorID == history.loadedIDs[10])
    }

    @Test func failedBatchDeletionRestoresTheOriginalAnchor() throws {
        let alerts = PersistenceAlertCenter()
        let history = try HistoryScreenDriver(
            historyFixture(rowCount: 52),
            commandRunner: SaveSwitch(isFailing: true).runner,
            alerts: alerts
        )
        history.model.scrollAnchorID = history.loadedIDs[10]
        try history.deleteAnchoredRow()
        try history.deleteAnchoredRow()

        try history.expire()
        #expect(alerts.currentAlert?.title == "Couldn't Delete Items")
        #expect(history.model.rows.map(\.id) == history.loadedIDs)
        #expect(history.model.scrollAnchorID == history.loadedIDs[10])
    }

    @Test func committedDeletionEndsRestoration() throws {
        let history = try HistoryScreenDriver(historyFixture(rowCount: 52))
        history.model.scrollAnchorID = history.loadedIDs[10]
        try history.deleteAnchoredRow()
        try history.deleteAnchoredRow()

        try history.expire()
        #expect(try TestStore.savedModels(LoggedSet.self, in: history.container).count == 50)
        #expect(history.model.scrollAnchorID == history.loadedIDs[12])

        // The committed rows can't come back, so Undo returns to the row deleted after the commit.
        try history.deleteAnchoredRow()
        history.undo()
        #expect(history.model.scrollAnchorID == history.loadedIDs[12])
    }

    @Test func undoAfterFallingBackToAnEarlierRowRestoresTheOriginalAnchor() throws {
        let history = try HistoryScreenDriver(historyFixture(rowCount: 5))
        history.model.scrollAnchorID = history.loadedIDs[3]

        try history.deleteAnchoredRow()
        #expect(history.model.scrollAnchorID == history.loadedIDs[4])
        try history.deleteAnchoredRow()
        // No later row survives, so the nearest earlier one holds the place.
        #expect(history.model.scrollAnchorID == history.loadedIDs[2])

        history.undo()
        #expect(history.model.scrollAnchorID == history.loadedIDs[3])
    }

    @Test(arguments: [1, 2])
    func undoAfterEveryRowWasDeletedRestoresTheOriginalAnchor(rowCount: Int) throws {
        let history = try HistoryScreenDriver(historyFixture(rowCount: rowCount))
        history.model.scrollAnchorID = history.loadedIDs[0]

        for _ in 0..<rowCount {
            try history.deleteAnchoredRow()
        }
        #expect(history.model.rows.isEmpty)
        #expect(history.model.scrollAnchorID == nil)

        history.undo()
        #expect(history.model.scrollAnchorID == history.loadedIDs[0])
    }

    @Test func scrollingAwayAfterConsecutiveDeletionsKeepsTheUsersNewPlace() throws {
        let history = try HistoryScreenDriver(historyFixture(rowCount: 52))
        history.model.scrollAnchorID = history.loadedIDs[10]
        try history.deleteAnchoredRow()
        try history.deleteAnchoredRow()

        history.model.scrollAnchorID = history.loadedIDs[30] // The user scrolled on.
        history.undo()
        #expect(history.model.scrollAnchorID == history.loadedIDs[30])
    }

    @Test func scrollingAwayBetweenDeletionsRestoresTheLaterRow() throws {
        let history = try HistoryScreenDriver(historyFixture(rowCount: 52))
        history.model.scrollAnchorID = history.loadedIDs[10]
        try history.deleteAnchoredRow()

        history.model.scrollAnchorID = history.loadedIDs[30] // The user scrolled on, then deleted there.
        try history.deleteAnchoredRow()
        #expect(history.model.scrollAnchorID == history.loadedIDs[31])

        history.undo()
        #expect(history.model.scrollAnchorID == history.loadedIDs[30])
    }

    @Test func changingTheRangeEndsRestoration() throws {
        let history = try HistoryScreenDriver(historyFixture(rowCount: 52))
        history.model.scrollAnchorID = history.loadedIDs[10]
        try history.deleteAnchoredRow()
        try history.deleteAnchoredRow()

        history.model.selectRange(
            .oneYear, exerciseID: history.exercise.id, context: history.context,
            excluding: history.pendingIDs
        )
        #expect(history.model.scrollAnchorID == nil)
        history.model.scrollAnchorID = history.loadedIDs[12] // The user scrolled back to the same row.
        history.undo()
        #expect(history.model.scrollAnchorID == history.loadedIDs[12])
    }

    @Test func failedRefreshKeepsRestorationForRetry() throws {
        let failure = HistoryFailureSwitch()
        let history = try HistoryScreenDriver(historyFixture(rowCount: 52), pageLoader: { request, context in
            if failure.shouldFail { throw HistoryTestFailure() }
            return try ExerciseHistoryViewModel.fetchPage(request, in: context)
        })
        history.model.scrollAnchorID = history.loadedIDs[10]
        try history.deleteAnchoredRow()
        try history.deleteAnchoredRow()

        failure.shouldFail = true
        history.undo()
        #expect(history.model.inlineError != nil)
        #expect(history.model.scrollAnchorID == history.loadedIDs[12])

        failure.shouldFail = false
        history.model.retry(exerciseID: history.exercise.id, context: history.context, excluding: history.pendingIDs)
        #expect(history.model.inlineError == nil)
        #expect(history.model.rows.map(\.id) == history.loadedIDs)
        #expect(history.model.scrollAnchorID == history.loadedIDs[10])
    }

    @Test func refreshesThatKeepTheAnchorDoNotScrollAgain() throws {
        let history = try HistoryScreenDriver(historyFixture(rowCount: 52))
        history.model.scrollAnchorID = history.loadedIDs[10]
        try history.deleteAnchoredRow()
        try history.deleteAnchoredRow()

        let anchorWrites = WriteCounter()
        withObservationTracking {
            _ = history.model.scrollAnchorID
        } onChange: {
            MainActor.assumeIsolated { anchorWrites.count += 1 }
        }
        history.refresh() // A change notification or a return to the foreground.
        history.coordinator.request(try #require(history.model.rows.last)) // A deletion away from the anchor.
        history.refresh()
        #expect(anchorWrites.count == 0)

        history.undo()
        #expect(history.model.scrollAnchorID == history.loadedIDs[10])
    }

    @Test func returningToHistoryRefreshesTheLoadedWindowInsteadOfResetting() throws {
        let (container, exercise) = try historyFixture(rowCount: 120)
        let context = container.mainContext
        var requests: [HistoryPageRequest] = []
        let model = ExerciseHistoryViewModel(pageLoader: { request, context in
            requests.append(request)
            return try ExerciseHistoryViewModel.fetchPage(request, in: context)
        })
        model.appear(exerciseID: exercise.id, context: context, excluding: [])
        model.loadMore(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.count == 100)

        model.appear(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.count == 100)
        #expect(requests.last?.limit == 100)
    }

    @Test func editKeepsTheLoadedPagesAndAnchorWithoutComputingMetrics() throws {
        let (container, exercise) = try historyFixture(rowCount: 120)
        let context = container.mainContext
        let model = ExerciseHistoryViewModel()
        model.loadInitial(exerciseID: exercise.id, context: context, excluding: [])
        model.loadMore(exerciseID: exercise.id, context: context, excluding: [])
        let anchored = model.rows[60]
        model.scrollAnchorID = anchored.id
        let metricsLoads = MetricsLoadCounter()
        let editViewModel = ProgressViewModel(metricsLoader: metricsLoads.loader)
        var committed: [Notification] = []
        let subscription = NotificationCenter.default.publisher(for: LoggedSetChange.didCommit)
            .sink { committed.append($0) }
        defer { subscription.cancel() }

        let edited = model.rows[70]
        #expect(editViewModel.updateSet(
            edited, reps: 8, weight: edited.weight, completedAt: edited.completedAt, context: context
        ).failure == nil)
        for notification in committed {
            model.handleCommittedChange(notification, exerciseID: exercise.id, context: context, excluding: [])
        }

        #expect(committed.count == 1)
        #expect(model.rows.count == 100)
        #expect(model.rows.first { $0.id == edited.id }?.reps == 8)
        #expect(model.scrollAnchorID == anchored.id)
        #expect(metricsLoads.count == 0)
        #expect(editViewModel.exerciseMetrics.chartPoints.isEmpty)
        #expect(editViewModel.exerciseMetrics.totalVolume == 0)
        #expect(editViewModel.exerciseMetrics.latestSet == nil)
    }

    @Test(arguments: [true, false])
    func pagingAcrossAnImportKeepsOneOrderedWindow(inserting: Bool) throws {
        let (container, exercise) = try historyFixture(rowCount: 55)
        let model = ExerciseHistoryViewModel()
        model.appear(exerciseID: exercise.id, context: container.mainContext, excluding: [])
        let anchor = model.rows[20].id
        model.scrollAnchorID = anchor
        let other = ModelContext(container)
        if inserting {
            let otherExercise = try #require(try other.existingModel(exercise))
            let set = LoggedSet(exercise: otherExercise, reps: 5, weight: 200)
            set.completedAt = model.rows[0].completedAt.addingTimeInterval(1)
            other.insert(set)
        } else {
            other.delete(try #require(try other.existingModel(model.rows[0])))
        }
        try other.save()
        // Load More can race ahead of the remote-change notification.
        model.loadMore(exerciseID: exercise.id, context: container.mainContext, excluding: [])
        let expected = try TestStore.savedModels(LoggedSet.self, in: container).sorted {
            $0.completedAt == $1.completedAt ? $0.id.uuidString < $1.id.uuidString : $0.completedAt > $1.completedAt
        }
        #expect(model.rows.map(\.id) == expected.map(\.id))
        #expect(model.rows.count == (inserting ? 56 : 54))
        #expect(!model.hasMore)
        #expect(model.scrollAnchorID == anchor)
    }

    @Test func syncRepairUpdatesAnOpenHistoryPageOnDisk() async throws {
        let directory = try TestStore.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try TestStore.makeOnDiskContainer(at: directory.appending(path: "Records.store"))
        let context = container.mainContext
        let exercise = try Fixtures.savedExercise(in: context)
        let previous = try Fixtures.savedSet(for: exercise, reps: 5, weight: 90, daysAgo: 2,
                                            isPersonalRecord: true, in: context)
        let best = try Fixtures.savedSet(for: exercise, reps: 5, weight: 95, daysAgo: 1,
                                        isPersonalRecord: false, in: context)
        let history = ExerciseHistoryViewModel()
        history.appear(exerciseID: exercise.id, context: context, excluding: [])
        #expect(history.rows.filter(\.isPersonalRecord).map(\.id) == [previous.id])
        let subscription = NotificationCenter.default.publisher(for: LoggedSetChange.didCommit)
            .sink { notification in
                history.handleCommittedChange(notification, exerciseID: exercise.id, context: context, excluding: [])
            }
        defer { subscription.cancel() }

        let actor = await Task.detached { PersonalRecordBackfillActor(modelContainer: container) }.value
        await AppDataStore.repairAfterImport(actor)
        #expect(history.rows.filter(\.isPersonalRecord).map(\.id) == [best.id])
        #expect(!context.hasChanges)
    }

    @Test func sqlitePagesEveryTiedRowExactlyOnce() throws {
        let directory = try TestStore.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try TestStore.makeOnDiskContainer(at: directory.appending(path: "History.store"))
        let context = container.mainContext
        let exercise = try Fixtures.savedExercise(in: context)
        let timestamp = Date(timeIntervalSince1970: 1_900_000_000)
        var inserted: [LoggedSet] = []
        for index in 0..<125 {
            let set = LoggedSet(exercise: exercise, reps: 5, weight: Double(index))
            set.completedAt = timestamp
            context.insert(set)
            inserted.append(set)
        }
        try context.save()

        let requests = HistoryFailureSwitch()
        let model = ExerciseHistoryViewModel(pageLoader: { request, context in
            requests.cutoffs.append(request.cutoff)
            return try ExerciseHistoryViewModel.fetchPage(request, in: context)
        })
        model.selectRange(
            .oneMonth, exerciseID: exercise.id, context: context,
            excluding: [], now: timestamp.addingTimeInterval(1)
        )
        #expect(model.initialError == nil)
        #expect(model.rows.count == 50)
        #expect(model.hasMore)
        model.loadMore(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.count == 100)
        model.loadMore(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.count == 125)
        #expect(!model.hasMore)
        let expected = inserted.map(\.id).sorted { $0.uuidString < $1.uuidString }
        #expect(model.rows.map(\.id) == expected)
        #expect(Set(model.rows.map(\.id)).count == 125)
        #expect(Set(requests.cutoffs).count == 1)

        let detail = ProgressViewModel()
        detail.exerciseDetailAppeared(exercise, context: context)
        detail.updateTimeRange(.allTime)
        #expect(detail.exerciseMetrics.recentSets.map(\.id) == Array(expected.prefix(20)))
        #expect(detail.quickLogPrefill(excluding: [])?.id == expected.first)
        #expect(detail.quickLogPrefill(excluding: Set(expected.prefix(20)))?.id == expected[20])
    }

    @Test func rangeBoundaryAndRefreshKeepLoadedWindow() throws {
        let container = try TestStore.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = try Fixtures.savedExercise(in: context)
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let cutoff = try #require(Calendar.current.date(byAdding: .day, value: -30, to: now))
        let boundary = LoggedSet(exercise: exercise, reps: 5, weight: 90)
        boundary.completedAt = cutoff
        let older = LoggedSet(exercise: exercise, reps: 5, weight: 80)
        older.completedAt = cutoff.addingTimeInterval(-1)
        let newest = LoggedSet(exercise: exercise, reps: 5, weight: 100)
        newest.completedAt = now
        for set in [boundary, older, newest] { context.insert(set) }
        try context.save()

        let model = ExerciseHistoryViewModel()
        model.selectRange(.oneMonth, exerciseID: exercise.id, context: context, excluding: [], now: now)
        #expect(model.rows.map(\.id) == [newest.id, boundary.id])
        #expect(model.hasAnyHistory)

        #expect(ProgressViewModel().updateSet(
            boundary, reps: 5, weight: 90, completedAt: now.addingTimeInterval(1), context: context
        ).failure == nil)
        model.refresh(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.map(\.id) == [boundary.id, newest.id])

        model.selectRange(.threeMonths, exerciseID: exercise.id, context: context, excluding: [], now: now)
        #expect(model.rows.count == 3)
        model.selectRange(.oneMonth, exerciseID: exercise.id, context: context, excluding: [], now: now)
        #expect(model.rows.count == 2)
    }

    @Test func olderSetShowsOnlyInAllTimeAndCanBeEditedThenDeleted() throws {
        let container = try TestStore.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = try Fixtures.savedExercise(in: context)
        let old = try Fixtures.savedSet(
            for: exercise, reps: 5, weight: 100, daysAgo: 400,
            isPersonalRecord: true, in: context
        )
        let model = ExerciseHistoryViewModel()
        model.selectRange(.oneYear, exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.isEmpty)
        #expect(model.hasAnyHistory)
        model.selectRange(.allTime, exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.map(\.id) == [old.id])

        let progress = ProgressViewModel()
        #expect(progress.updateSet(
            old, reps: 6, weight: 110, completedAt: old.completedAt, context: context
        ).failure == nil)
        model.refresh(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.map(\.id) == [old.id])
        #expect(model.rows.first?.reps == 6)

        let batch = pendingDeletionCoordinator(for: context)
        batch.request(old)
        batch.expire(generation: try #require(batch.generation))
        model.refresh(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.isEmpty)
        #expect(!model.hasAnyHistory)
    }

    @Test func pendingDeletionUndoAndCommitRestoreCorrectRows() throws {
        let container = try TestStore.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = try Fixtures.savedExercise(in: context)
        var sets: [LoggedSet] = []
        for index in 0..<52 {
            let set = LoggedSet(exercise: exercise, reps: 5, weight: Double(index))
            set.completedAt = Date(timeIntervalSince1970: 1_900_000_000 + Double(index))
            context.insert(set)
            sets.append(set)
        }
        try context.save()
        let alerts = PersistenceAlertCenter()
        let coordinator = DeletionCoordinator(
            context: context, alertCenter: alerts,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        let model = ExerciseHistoryViewModel()
        model.loadInitial(exerciseID: exercise.id, context: context, excluding: [])
        let first = try #require(model.rows.first)
        coordinator.request(first)
        model.refresh(exerciseID: exercise.id, context: context,
                      excluding: coordinator.pendingLoggedSetIDs(for: exercise.id))
        #expect(model.rows.count == 50)
        #expect(!model.rows.contains(where: { $0.id == first.id }))
        coordinator.undo()
        model.refresh(exerciseID: exercise.id, context: context,
                      excluding: coordinator.pendingLoggedSetIDs(for: exercise.id))
        #expect(model.rows.first?.id == first.id)

        coordinator.request(first)
        coordinator.expire(generation: try #require(coordinator.generation))
        model.refresh(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.count == 50)
        #expect(!model.rows.contains(where: { $0.id == first.id }))
        #expect(try TestStore.savedModels(LoggedSet.self, in: container).count == 51)
    }

    @Test func failedLaterPageAndRefreshRetainRowsAndRetry() throws {
        let container = try TestStore.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = try Fixtures.savedExercise(in: context)
        for index in 0..<55 {
            let set = LoggedSet(exercise: exercise, reps: 5, weight: Double(index))
            context.insert(set)
        }
        try context.save()
        let failure = HistoryFailureSwitch()
        var requestCount = 0
        let model = ExerciseHistoryViewModel(pageLoader: { request, context in
            requestCount += 1
            if failure.shouldFail { throw HistoryTestFailure() }
            return try ExerciseHistoryViewModel.fetchPage(request, in: context)
        })
        model.loadInitial(exerciseID: exercise.id, context: context, excluding: [])
        let firstPageIDs = model.rows.map(\.id)
        failure.shouldFail = true
        model.loadMore(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.map(\.id) == firstPageIDs)
        #expect(model.inlineError?.message == "Your history couldn’t be loaded. Try again.")
        failure.shouldFail = false
        model.retry(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.count == 55)
        #expect(model.inlineError == nil)

        failure.shouldFail = true
        model.refresh(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.count == 55)
        #expect(model.inlineError != nil)
        failure.shouldFail = false
        model.retry(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.rows.count == 55)
        #expect(model.inlineError == nil)
        #expect(requestCount == 5)
    }

    @Test func unrelatedChangeSkipsQueryAndInitialFailureRetries() throws {
        let container = try TestStore.makeInMemoryContainer()
        let context = container.mainContext
        let exercise = try Fixtures.savedExercise(in: context)
        let other = try Fixtures.savedExercise(in: context, name: "Other")
        let failure = HistoryFailureSwitch()
        failure.shouldFail = true
        var requests = 0
        let model = ExerciseHistoryViewModel(pageLoader: { request, context in
            requests += 1
            if failure.shouldFail { throw HistoryTestFailure() }
            return try ExerciseHistoryViewModel.fetchPage(request, in: context)
        })
        model.loadInitial(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.initialError != nil)
        failure.shouldFail = false
        model.retry(exerciseID: exercise.id, context: context, excluding: [])
        #expect(model.initialError == nil)
        #expect(!model.hasAnyHistory)

        let unrelated = Notification(name: LoggedSetChange.didCommit,
                                     userInfo: [LoggedSetChange.exerciseIDsKey: Set([other.id])])
        model.handleCommittedChange(unrelated, exerciseID: exercise.id, context: context, excluding: [])
        #expect(requests == 2)
        let relevant = Notification(name: LoggedSetChange.didCommit,
                                    userInfo: [LoggedSetChange.exerciseIDsKey: Set([exercise.id])])
        model.handleCommittedChange(relevant, exerciseID: exercise.id, context: context, excluding: [])
        #expect(requests == 3)
    }
}

@MainActor
struct LargeStoreBenchmarkTests {
    /// Prints measurements for a repeatable SQLite fixture. Timing is diagnostic,
    /// while fetched-row counts capture the intended query reduction.
    @Test func deletionAndInitialHistoryFetch() throws {
        let directory = try TestStore.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try TestStore.makeOnDiskContainer(at: directory.appending(path: "Benchmark.store"))
        let context = container.mainContext
        let exercise = try Fixtures.savedExercise(in: context)
        let target = Program(name: "Benchmark deletion target")
        context.insert(target)
        for index in 0..<49 {
            let program = Program(name: "Benchmark \(index)")
            let workout = WorkoutTemplate(name: "Day", orderIndex: 0)
            workout.program = program
            let planned = PlannedExercise(exercise: exercise)
            planned.workoutTemplate = workout
            context.insert(program)
            context.insert(workout)
            context.insert(planned)
        }
        for index in 0..<1_200 {
            let set = LoggedSet(exercise: exercise, reps: 5, weight: Double(index + 1))
            set.completedAt = Date(timeIntervalSince1970: 1_900_000_000 + Double(index))
            context.insert(set)
        }
        try context.save()

        let clock = ContinuousClock()
        let baselineDeletionStart = clock.now
        let allPrograms = try context.fetch(FetchDescriptor<Program>())
        let allWorkouts = try context.fetch(FetchDescriptor<WorkoutTemplate>())
        let allPlanned = try context.fetch(FetchDescriptor<PlannedExercise>())
        let allSets = try context.fetch(FetchDescriptor<LoggedSet>())
        let baselineDeletionTime = baselineDeletionStart.duration(to: clock.now)
        let baselineDeletionRows = allPrograms.count + allWorkouts.count
            + allPlanned.count + allSets.count

        let baselineHistoryStart = clock.now
        let exerciseID = exercise.id
        let fullHistory = try context.fetch(FetchDescriptor<LoggedSet>(
            predicate: #Predicate<LoggedSet> { $0.exercise?.id == exerciseID }
        ))
        let baselineHistoryTime = baselineHistoryStart.duration(to: clock.now)

        let boundedHistoryStart = clock.now
        let page = try ExerciseHistoryViewModel.fetchPage(HistoryPageRequest(
            exerciseID: exerciseID, cutoff: .distantPast, limit: 50,
            excludedPendingDeletionIDs: []
        ), in: context)
        let boundedHistoryTime = boundedHistoryStart.duration(to: clock.now)

        var fetched: [DeletionCoordinator.FetchKind] = []
        let batch = DeletionCoordinator(
            context: context, alertCenter: PersistenceAlertCenter(),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            onFetch: { fetched.append($0) }
        )
        let boundedDeletionStart = clock.now
        batch.request(target)
        batch.expire(generation: try #require(batch.generation))
        let boundedDeletionTime = boundedDeletionStart.duration(to: clock.now)

        #expect(fullHistory.count == 1_200)
        #expect(page.rows.count == 50 && page.hasMore)
        #expect(fetched == [.requestedPrograms])
        #expect(baselineDeletionRows == 1_348)
        let report = """
        Deletion baseline full fetch: \(baselineDeletionTime), \(baselineDeletionRows) rows
        Deletion targeted commit: \(boundedDeletionTime), 1 requested row
        History baseline full fetch: \(baselineHistoryTime), \(fullHistory.count) rows
        History first page: \(boundedHistoryTime), at most 51 rows
        """
        Attachment.record(report, named: "large-store-query-benchmark.txt")
    }

    /// Times the Progress overview's two phases: listing the active program's exercises,
    /// which the tab does before its first frame, and loading their stats in the background.
    @Test func progressOverviewPhases() async throws {
        let directory = try TestStore.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = try TestStore.makeOnDiskContainer(at: directory.appending(path: "Benchmark.store"))
        let context = container.mainContext
        let program = Program(name: "Benchmark")
        program.isActive = true
        context.insert(program)
        var exercises: [Exercise] = []
        for dayIndex in 0..<4 {
            let workout = WorkoutTemplate(name: "Day \(dayIndex)", orderIndex: dayIndex)
            workout.program = program
            context.insert(workout)
            for slot in 0..<5 {
                let exercise = Exercise(name: "Exercise \(dayIndex * 5 + slot)", muscleGroup: .chest, equipment: .barbell)
                let planned = PlannedExercise(exercise: exercise, orderIndex: slot)
                planned.workoutTemplate = workout
                context.insert(exercise)
                context.insert(planned)
                exercises.append(exercise)
            }
        }
        for index in 0..<2_000 {
            let set = LoggedSet(exercise: exercises[index % exercises.count], reps: 5, weight: Double(index % 200 + 1))
            set.completedAt = Date.now.addingTimeInterval(-Double(index) * 3_600)
            context.insert(set)
        }
        try context.save()

        // A fresh context faults the program's days and exercises from the store, as the
        // tab's first open does.
        let programID = program.id
        let freshProgram = try #require(try ModelContext(container).fetch(FetchDescriptor<Program>(
            predicate: #Predicate { $0.id == programID }
        )).first)
        let model = ProgressViewModel()
        let clock = ContinuousClock()
        let listStart = clock.now
        let listedIDs = model.showExercises(of: freshProgram)
        let listTime = listStart.duration(to: clock.now)

        let statsStart = clock.now
        await model.refreshStats(for: listedIDs, modelContainer: container)
        let statsTime = statsStart.duration(to: clock.now)

        #expect(listedIDs.count == 20)
        #expect(model.overview.summariesByExerciseID.values.reduce(0) { $0 + $1.setCount } == 2_000)
        let report = """
        Overview list phase, before the first frame: \(listTime), \(listedIDs.count) exercises
        Overview stats phase, in the background: \(statsTime), 2,000 sets
        """
        Attachment.record(report, named: "progress-overview-benchmark.txt")
    }
}
