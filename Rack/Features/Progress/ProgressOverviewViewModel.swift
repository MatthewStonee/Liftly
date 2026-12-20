import Foundation
import Observation
import OSLog
import SwiftData

/// Built off the main actor by `ProgressOverviewViewModel.loadOverviewStats`, so it stays `nonisolated`.
nonisolated struct ExerciseProgressSummary: Sendable, Equatable {
    var prWeight: Double = 0
    var setCount: Int = 0
}

/// Stats for all exercises with history, plus any planned exercises without sets.
nonisolated struct ProgressOverviewStats: Sendable {
    var summariesByExerciseID: [UUID: ExerciseProgressSummary] = [:]
    var weeklyVolume: Double = 0
}

struct ProgressOverview {
    var programExercises: [Exercise] = []
    var otherExercises: [Exercise] = []
    var hasExercises: Bool { !programExercises.isEmpty || !otherExercises.isEmpty }
    var loadFailed = false
    /// Missing entries are unavailable after a failed load, otherwise still loading.
    var summariesByExerciseID: [UUID: ExerciseProgressSummary] = [:]
    /// Last seven days across all exercises, independent of the selected program.
    var weeklyVolume: Double?
}

@Observable
final class ProgressOverviewViewModel {
    /// Loads stats for the planned exercises and all saved history off the main actor.
    typealias StatsLoader = @Sendable (_ exerciseIDs: [UUID], ModelContainer, _ now: Date) throws -> ProgressOverviewStats

    private static let logger = Logger(subsystem: "com.matthewstone.liftly", category: "Progress")
    private(set) var overview = ProgressOverview()
    private let statsLoader: StatsLoader

    init(statsLoader: @escaping StatsLoader = { try ProgressOverviewViewModel.loadOverviewStats(for: $0, in: $1, now: $2) }) {
        self.statsLoader = statsLoader
    }

    /// Lists the active program's exercises right away, so Progress never waits on a fetch
    /// to show them. Exercises still listed keep the stats they had until `refreshStats`
    /// replaces them.
    /// - Returns: The listed exercises' IDs, for `refreshStats`.
    @MainActor @discardableResult
    func showExercises(of activeProgram: Program?, hiding coordinator: DeletionCoordinator? = nil) -> [UUID] {
        var exercisesByID: [UUID: Exercise] = [:]
        for workout in activeProgram?.visibleWorkouts(hiding: coordinator) ?? [] {
            for plannedExercise in workout.visibleExercises(hiding: coordinator) {
                guard let exercise = plannedExercise.exercise else { continue }
                exercisesByID[exercise.id] = exercise
            }
        }

        let programExercises = exercisesByID.values.sorted(by: Self.byName)
        let exerciseIDs = programExercises.map(\.id)
        let listedIDs = Set(exerciseIDs)
        var next = overview
        // Reclassify cached rows immediately when a program changes. The next
        // successful stats load adds new history and drops exercises with no sets.
        next.otherExercises = (overview.programExercises + overview.otherExercises).filter {
            $0.modelContext != nil && !$0.isDeleted && !listedIDs.contains($0.id)
                && (overview.summariesByExerciseID[$0.id]?.setCount ?? 0) > 0
        }.sorted(by: Self.byName)
        next.programExercises = programExercises
        next.summariesByExerciseID = overview.summariesByExerciseID.filter {
            listedIDs.contains($0.key) || $0.value.setCount > 0
        }
        overview = next
        return exerciseIDs
    }

    private static func byName(_ lhs: Exercise, _ rhs: Exercise) -> Bool {
        let comparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        return comparison == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : comparison == .orderedAscending
    }

    /// Even with no active program, completed sets remain reachable. Only IDs
    /// and numbers cross contexts. Navigation uses main-context exercises.
    @MainActor
    func refreshStats(for exerciseIDs: [UUID], modelContainer: ModelContainer, now: Date = Date()) async {
        let signpostState = PerformanceSignposts.signposter.beginInterval("Progress stats")
        defer { PerformanceSignposts.signposter.endInterval("Progress stats", signpostState) }

        let loader = statsLoader
        do {
            let task = Task.detached(priority: .userInitiated) {
                try loader(exerciseIDs, modelContainer, now)
            }
            let stats = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard !Task.isCancelled, exerciseIDs == overview.programExercises.map(\.id) else { return }

            let otherIDs = Array(Set(stats.summariesByExerciseID.keys).subtracting(exerciseIDs))
            let otherExercises = otherIDs.isEmpty ? [] : try modelContainer.mainContext.fetch(
                FetchDescriptor<Exercise>(predicate: #Predicate { otherIDs.contains($0.id) })
            )
            var next = overview
            next.otherExercises = otherExercises.sorted(by: Self.byName)
            next.summariesByExerciseID = stats.summariesByExerciseID
            next.weeklyVolume = stats.weeklyVolume
            next.loadFailed = false
            overview = next
        } catch {
            guard !Task.isCancelled, exerciseIDs == overview.programExercises.map(\.id) else { return }
            Self.logger.error("Failed to refresh progress stats: \(String(describing: error), privacy: .public)")
            overview.loadFailed = true
        }
    }

    /// One batched background pass discovers history without faulting each
    /// exercise's entire relationship or issuing separate queries per exercise.
    nonisolated static func loadOverviewStats(
        for exerciseIDs: [UUID],
        in modelContainer: ModelContainer,
        now: Date
    ) throws -> ProgressOverviewStats {
        let context = ModelContext(modelContainer)
        var stats = ProgressOverviewStats()
        for id in exerciseIDs { stats.summariesByExerciseID[id] = ExerciseProgressSummary() }
        let oneWeekAgo = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
        try context.enumerate(FetchDescriptor<LoggedSet>(), batchSize: 500) { set in
            try Task.checkCancellation()
            if (oneWeekAgo...now).contains(set.completedAt) { stats.weeklyVolume += set.volume }
            guard let id = set.exercise?.id else { return }
            var summary = stats.summariesByExerciseID[id] ?? ExerciseProgressSummary()
            summary.setCount += 1
            summary.prWeight = max(summary.prWeight, set.weight)
            stats.summariesByExerciseID[id] = summary
        }
        return stats
    }
}
