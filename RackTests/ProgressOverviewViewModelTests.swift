import Foundation
import SwiftData
import Testing
@testable import Rack

@MainActor
struct ProgressOverviewViewModelTests {
    private let container: ModelContainer
    private let viewModel = ProgressOverviewViewModel()
    private var context: ModelContext { container.mainContext }

    init() throws {
        container = try TestStore.makeInMemoryContainer()
    }

    @Test func overviewListsExercisesBeforeStatsLoad() throws {
        let program = try Fixtures.savedProgram(in: context, isActive: true, workoutNames: ["Push", "Legs", "Pull"])
        let (push, legs, pull) = (program.sortedWorkouts[0], program.sortedWorkouts[1], program.sortedWorkouts[2])
        let bench = try Fixtures.savedExercise(in: context)
        let squat = try Fixtures.savedExercise(in: context, name: "Squat")
        let row = try Fixtures.savedExercise(in: context, name: "Barbell Row")
        let curl = try Fixtures.savedExercise(in: context, name: "Barbell Curl")
        try plan(bench, in: push)
        try plan(squat, in: legs)
        try plan(bench, in: legs)
        try plan(row, in: pull)
        let pendingCurl = try plan(curl, in: push)

        let pending = DeletionCoordinator(context: context, alertCenter: PersistenceAlertCenter())
        pending.request(pull)
        pending.request(pendingCurl)
        defer { pending.undo() }
        let listedIDs = viewModel.showExercises(of: program, hiding: pending)

        // Each exercise once, by name, without a pending day's or pending entry's exercises.
        #expect(viewModel.overview.programExercises.map(\.name) == ["Bench Press", "Squat"])
        #expect(listedIDs == [bench.id, squat.id])
        #expect(viewModel.overview.summariesByExerciseID.isEmpty)
        #expect(viewModel.overview.weeklyVolume == nil)
    }

    @Test func noPlannedExercisesStillNeedsAHistoryLoad() throws {
        #expect(viewModel.showExercises(of: nil).isEmpty)
        #expect(viewModel.overview.weeklyVolume == nil)

        let program = try Fixtures.savedProgram(in: context, isActive: true, workoutNames: ["Day A"])
        #expect(viewModel.showExercises(of: program).isEmpty)
        #expect(viewModel.overview.programExercises.isEmpty)
    }

    @Test func statsFillInForTheListedExercises() async throws {
        let program = try Fixtures.savedProgram(in: context, isActive: true, workoutNames: ["Day A"])
        let day = try #require(program.sortedWorkouts.first)
        let bench = try Fixtures.savedExercise(in: context)
        let squat = try Fixtures.savedExercise(in: context, name: "Squat")
        let curl = try Fixtures.savedExercise(in: context, name: "Barbell Curl")
        try plan(bench, in: day)
        try plan(squat, in: day)
        _ = try Fixtures.savedSet(for: bench, reps: 5, weight: 100, daysAgo: 2, isPersonalRecord: false, in: context)
        _ = try Fixtures.savedSet(for: bench, reps: 3, weight: 120, daysAgo: 10, isPersonalRecord: true, in: context)
        _ = try Fixtures.savedSet(for: curl, reps: 10, weight: 50, daysAgo: 1, isPersonalRecord: true, in: context)

        await viewModel.refreshStats(for: viewModel.showExercises(of: program), modelContainer: container)

        #expect(viewModel.overview.summariesByExerciseID[bench.id] == ExerciseProgressSummary(prWeight: 120, setCount: 2))
        #expect(viewModel.overview.summariesByExerciseID[squat.id] == ExerciseProgressSummary())
        #expect(viewModel.overview.otherExercises.map(\.id) == [curl.id])
        #expect(viewModel.overview.summariesByExerciseID[curl.id]?.setCount == 1)
        // Weekly volume includes both bench and curl, regardless of the plan.
        #expect(viewModel.overview.weeklyVolume == 1_000)
    }

    @Test func relistingKeepsStatsForExercisesStillListed() async throws {
        let program = try Fixtures.savedProgram(in: context, isActive: true, workoutNames: ["Day A"])
        let day = try #require(program.sortedWorkouts.first)
        let bench = try Fixtures.savedExercise(in: context)
        let squat = try Fixtures.savedExercise(in: context, name: "Squat")
        try plan(bench, in: day)
        let squatEntry = try plan(squat, in: day)
        _ = try Fixtures.savedSet(for: bench, reps: 5, weight: 100, daysAgo: 1, isPersonalRecord: true, in: context)
        await viewModel.refreshStats(for: viewModel.showExercises(of: program), modelContainer: container)

        // Returning to the tab lists the same exercises, so nothing goes back to loading.
        viewModel.showExercises(of: program)
        #expect(viewModel.overview.summariesByExerciseID.count == 2)
        #expect(viewModel.overview.weeklyVolume == 500)

        // Dropping one leaves the other stats and all-exercise volume intact.
        let pending = DeletionCoordinator(context: context, alertCenter: PersistenceAlertCenter())
        pending.request(squatEntry)
        defer { pending.undo() }
        viewModel.showExercises(of: program, hiding: pending)
        #expect(viewModel.overview.programExercises.map(\.id) == [bench.id])
        #expect(Array(viewModel.overview.summariesByExerciseID.keys) == [bench.id])
        #expect(viewModel.overview.weeklyVolume == 500)
    }

    @Test func failedStatsLoadDoesNotFabricateZeroes() async throws {
        let program = try Fixtures.savedProgram(in: context, isActive: true, workoutNames: ["Day A"])
        let day = try #require(program.sortedWorkouts.first)
        let bench = try Fixtures.savedExercise(in: context)
        try plan(bench, in: day)
        let screen = ProgressOverviewViewModel(statsLoader: { _, _, _ in throw InjectedSaveFailure() })

        await screen.refreshStats(for: screen.showExercises(of: program), modelContainer: container)

        #expect(screen.overview.loadFailed)
        #expect(screen.overview.summariesByExerciseID[bench.id] == nil)
        #expect(screen.overview.weeklyVolume == nil)
    }

    @Test func historySurvivesRemovingTheLastPlanAndHavingNoProgram() async throws {
        let program = try Fixtures.savedProgram(in: context, isActive: true, workoutNames: ["Push"])
        let exercise = try Fixtures.savedExercise(in: context)
        let planned = try plan(exercise, in: #require(program.sortedWorkouts.first))
        let set = try Fixtures.savedSet(for: exercise, reps: 5, weight: 100, daysAgo: 1, isPersonalRecord: true, in: context)
        let batch = DeletionCoordinator(context: context, alertCenter: PersistenceAlertCenter())
        batch.request(planned)
        batch.commitPendingNow()
        for active in [program, nil] {
            let screen = ProgressOverviewViewModel()
            await screen.refreshStats(for: screen.showExercises(of: active), modelContainer: container)
            #expect(screen.overview.programExercises.isEmpty)
            #expect(screen.overview.otherExercises == [exercise])
            #expect(screen.overview.weeklyVolume == 500)
        }
        batch.request(set)
        batch.commitPendingNow()
        await viewModel.refreshStats(for: viewModel.showExercises(of: nil), modelContainer: container)
        #expect(!viewModel.overview.hasExercises)
        #expect(viewModel.overview.weeklyVolume == 0)
    }

    @Test func failedRefreshRetainsStatsUntilSuccessfulRetry() async throws {
        let exercise = try Fixtures.savedExercise(in: context)
        _ = try Fixtures.savedSet(for: exercise, reps: 5, weight: 100, daysAgo: 1, isPersonalRecord: true, in: context)
        let now = Date.now
        let screen = ProgressOverviewViewModel(statsLoader: { ids, store, time in
            if time == now { throw InjectedSaveFailure() }
            return try ProgressOverviewViewModel.loadOverviewStats(for: ids, in: store, now: time)
        })
        await screen.refreshStats(for: [], modelContainer: container, now: now.addingTimeInterval(-1))
        await screen.refreshStats(for: [], modelContainer: container, now: now)
        #expect(screen.overview.loadFailed)
        #expect(screen.overview.weeklyVolume == 500)
        #expect(screen.overview.otherExercises == [exercise])
        #expect(screen.overview.summariesByExerciseID[exercise.id]?.prWeight == 100)
        await screen.refreshStats(for: [], modelContainer: container, now: now.addingTimeInterval(1))
        #expect(!screen.overview.loadFailed)
    }

    /// Adds `exercise` to a workout day and saves.
    @discardableResult
    private func plan(_ exercise: Exercise, in workout: WorkoutTemplate) throws -> PlannedExercise {
        let planned = PlannedExercise(exercise: exercise)
        planned.workoutTemplate = workout
        context.insert(planned)
        try context.save()
        return planned
    }
}
