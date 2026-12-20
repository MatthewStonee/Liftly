import Foundation
import SwiftData
import Testing
@testable import Rack

@MainActor
struct LargeStoreBenchmarkTests {
    /// The performance run opts in to full-fetch baselines and diagnostic attachments.
    /// Every run checks the actual queries against the same SQLite fixtures.
    private let clock = ProcessInfo.processInfo.environment["LIFTLY_BENCHMARKS"] == "1" ? ContinuousClock() : nil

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

        let exerciseID = exercise.id
        let history = FetchDescriptor<LoggedSet>(predicate: #Predicate { $0.exercise?.id == exerciseID })
        let historyCount = try context.fetchCount(history)
        let totalRows = try context.fetchCount(FetchDescriptor<Program>())
            + context.fetchCount(FetchDescriptor<WorkoutTemplate>())
            + context.fetchCount(FetchDescriptor<PlannedExercise>())
            + context.fetchCount(FetchDescriptor<LoggedSet>())
        #expect(historyCount == 1_200)
        #expect(totalRows == 1_348)

        var report = ""
        if let clock {
            let deletionTime = try clock.measure {
                _ = try context.fetch(FetchDescriptor<Program>())
                _ = try context.fetch(FetchDescriptor<WorkoutTemplate>())
                _ = try context.fetch(FetchDescriptor<PlannedExercise>())
                _ = try context.fetch(FetchDescriptor<LoggedSet>())
            }
            let historyTime = try clock.measure { _ = try context.fetch(history) }
            report = """
            Deletion baseline full fetch: \(deletionTime), \(totalRows) rows
            History baseline full fetch: \(historyTime), \(historyCount) rows
            """
        }

        let historyStart = clock?.now
        let page = try ExerciseHistoryViewModel.fetchPage(HistoryPageRequest(
            exerciseID: exerciseID, cutoff: .distantPast, limit: 50,
            excludedPendingDeletionIDs: []
        ), in: context)
        let historyTime = historyStart?.duration(to: .now)

        var fetched: [DeletionCoordinator.FetchKind] = []
        let batch = DeletionCoordinator(
            context: context, alertCenter: PersistenceAlertCenter(),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            onFetch: { fetched.append($0) }
        )
        let deletionStart = clock?.now
        batch.request(target)
        batch.expire(generation: try #require(batch.generation))
        let deletionTime = deletionStart?.duration(to: .now)

        #expect(page.rows.count == 50 && page.hasMore)
        #expect(fetched == [.requestedPrograms])
        #expect(try context.fetchCount(FetchDescriptor<Program>()) == 49)
        guard let historyTime, let deletionTime else { return }
        report += """

        Deletion targeted commit: \(deletionTime), 1 requested row
        History first page: \(historyTime), at most 51 rows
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
        let model = ProgressOverviewViewModel()
        let listStart = clock?.now
        let listedIDs = model.showExercises(of: freshProgram)
        let listTime = listStart?.duration(to: .now)

        let statsStart = clock?.now
        await model.refreshStats(for: listedIDs, modelContainer: container)
        let statsTime = statsStart?.duration(to: .now)

        #expect(listedIDs.count == 20)
        #expect(model.overview.summariesByExerciseID.values.reduce(0) { $0 + $1.setCount } == 2_000)
        guard let listTime, let statsTime else { return }
        let report = """
        Overview list phase, before the first frame: \(listTime), \(listedIDs.count) exercises
        Overview stats phase, in the background: \(statsTime), 2,000 sets
        """
        Attachment.record(report, named: "progress-overview-benchmark.txt")
    }
}
