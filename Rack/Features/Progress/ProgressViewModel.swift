import SwiftUI
import SwiftData
import OSLog

enum LoggedSetChange {
    static let didCommit = Notification.Name("LiftlyLoggedSetsDidCommit")
    static let exerciseIDsKey = "exerciseIDs"
    static let removedSetsKey = "removedSets"

    /// - Parameter removedSets: Whether the change deleted sets. A screen that still
    ///   holds those sets must drop them right away, even while it's covered.
    static func publish(exerciseIDs: Set<UUID>, removedSets: Bool = false) {
        guard !exerciseIDs.isEmpty else { return }
        NotificationCenter.default.post(
            name: didCommit,
            object: nil,
            userInfo: [exerciseIDsKey: exerciseIDs, removedSetsKey: removedSets]
        )
    }

    static func affects(_ exerciseID: UUID, notification: Notification) -> Bool {
        (notification.userInfo?[exerciseIDsKey] as? Set<UUID>)?.contains(exerciseID) == true
    }

    static func removedSets(_ notification: Notification) -> Bool {
        notification.userInfo?[removedSetsKey] as? Bool == true
    }
}

/// Built off the main actor by `ProgressViewModel.loadOverviewStats`, so it stays `nonisolated`.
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

struct ExerciseProgressChartPoint: Identifiable, Equatable {
    let date: Date
    let weight: Double

    var id: Date { date }

    func displayWeight(unit: WeightUnit) -> Double { unit.display(weight) }
}

struct ExerciseProgressMetrics {
    var chartPoints: [ExerciseProgressChartPoint] = []
    var personalRecord: LoggedSet?
    var totalVolume: Double = 0
    var recentSets: [LoggedSet] = []
    var hasFilteredSets = false
    var latestSet: LoggedSet?
}

@Observable
final class ProgressViewModel {
    /// Loads every set for an exercise, the input for its detail screen's metrics.
    typealias MetricsLoader = @MainActor (UUID, ModelContext) throws -> [LoggedSet]
    /// Loads stats for the planned exercises and all saved history off the main actor.
    typealias StatsLoader = @Sendable (_ exerciseIDs: [UUID], ModelContainer, _ now: Date) throws -> ProgressOverviewStats

    private static let logger = Logger(subsystem: "com.matthewstone.liftly", category: "Progress")

    var timeRange: TimeRange = .threeMonths
    var overview = ProgressOverview()
    var exerciseMetrics = ExerciseProgressMetrics()
    private(set) var metricsLoadFailed = false
    @ObservationIgnored private var allSetsAscending: [LoggedSet] = []
    @ObservationIgnored private var isShowingExerciseDetail = false
    @ObservationIgnored private let commandRunner: PersistenceCommandRunner
    @ObservationIgnored private let metricsLoader: MetricsLoader
    @ObservationIgnored private let statsLoader: StatsLoader

    init(
        commandRunner: PersistenceCommandRunner = PersistenceCommandRunner(),
        metricsLoader: @escaping MetricsLoader = { try ProgressViewModel.fetchExerciseSets($0, in: $1) },
        statsLoader: @escaping StatsLoader = { try ProgressViewModel.loadOverviewStats(for: $0, in: $1, now: $2) }
    ) {
        self.commandRunner = commandRunner
        self.metricsLoader = metricsLoader
        self.statsLoader = statsLoader
    }

    enum TimeRange: String, CaseIterable {
        case oneMonth = "1M"
        case threeMonths = "3M"
        case sixMonths = "6M"
        case oneYear = "1Y"
        case allTime = "All"

        var days: Int? {
            switch self {
            case .oneMonth: return 30
            case .threeMonths: return 90
            case .sixMonths: return 180
            case .oneYear: return 365
            case .allTime: return nil
            }
        }
    }

    func personalRecord(for sets: [LoggedSet]) -> LoggedSet? {
        var bestSet: LoggedSet?
        for set in sets where set.weight > 0 {
            if isPreferredPersonalRecordCandidate(set, over: bestSet) {
                bestSet = set
            }
        }
        return bestSet
    }

    /// Lists the active program's exercises right away, so Progress never waits on a fetch
    /// to show them. Exercises still listed keep the stats they had until `refreshStats`
    /// replaces them.
    /// - Returns: The listed exercises' IDs, for `refreshStats`.
    @MainActor @discardableResult
    func showExercises(
        of activeProgram: Program?,
        excludingWorkoutIDs: Set<UUID> = [],
        excludingPlannedIDs: Set<UUID> = []
    ) -> [UUID] {
        var exercisesByID: [UUID: Exercise] = [:]
        for workout in activeProgram?.workoutsList ?? [] where !excludingWorkoutIDs.contains(workout.id) {
            for plannedExercise in workout.plannedExercisesList where !excludingPlannedIDs.contains(plannedExercise.id) {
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

    /// Look beyond both the current time range and the recent-sets preview.
    func quickLogPrefill(excluding pendingIDs: Set<UUID>) -> LoggedSet? {
        guard !metricsLoadFailed else { return nil }
        return allSetsAscending.last {
            $0.modelContext != nil && !$0.isDeleted && !pendingIDs.contains($0.id)
        }
    }

    func refreshExerciseMetrics(with sets: [LoggedSet]) {
        metricsLoadFailed = false
        let ordered = Self.historyNewestFirst(sets).reversed()
        allSetsAscending = Array(ordered)
        exerciseMetrics.personalRecord = personalRecord(for: allSetsAscending)
        exerciseMetrics.latestSet = allSetsAscending.last
        refreshRangeMetrics()
    }

    static func historyNewestFirst(_ sets: [LoggedSet]) -> [LoggedSet] {
        sets.sorted {
            $0.completedAt == $1.completedAt
                ? $0.id.uuidString < $1.id.uuidString
                : $0.completedAt > $1.completedAt
        }
    }

    func refreshExerciseMetrics(for exercise: Exercise, context: ModelContext, mayHaveDeletions: Bool = false) {
        do {
            refreshExerciseMetrics(with: try metricsLoader(exercise.id, context))
        } catch {
            // A committed deletion may have invalidated even a covered screen's
            // cached PR, latest set, chart input and recent rows.
            if mayHaveDeletions || allSetsAscending.contains(where: { $0.modelContext == nil || $0.isDeleted }) {
                allSetsAscending = []
                exerciseMetrics = ExerciseProgressMetrics()
            }
            metricsLoadFailed = true
            Self.logger.error("Failed to refresh exercise metrics: \(String(describing: error), privacy: .public)")
        }
    }

    static func fetchExerciseSets(_ exerciseID: UUID, in context: ModelContext) throws -> [LoggedSet] {
        let descriptor = FetchDescriptor<LoggedSet>(
            predicate: #Predicate<LoggedSet> { set in
                set.exercise?.id == exerciseID
            },
            sortBy: [SortDescriptor(\LoggedSet.completedAt)]
        )
        return try context.fetch(descriptor)
    }

    func updateTimeRange(_ range: TimeRange) {
        guard timeRange != range else { return }
        timeRange = range
        refreshRangeMetrics()
    }

    // MARK: - Exercise Detail

    /// Loads the detail screen's metrics each time it appears, including when History
    /// pops back to it.
    func exerciseDetailAppeared(_ exercise: Exercise, context: ModelContext) {
        isShowingExerciseDetail = true
        refreshExerciseMetrics(for: exercise, context: context)
    }

    /// While History covers the detail screen, changes wait for it to appear again.
    func exerciseDetailDisappeared() {
        isShowingExerciseDetail = false
    }

    /// Refreshes as soon as a change to this exercise saves, so reopening Quick Log
    /// prefills the latest set. A deletion refreshes even while History covers the
    /// screen, so the metrics never keep a set that no longer exists.
    func handleCommittedChange(_ notification: Notification, exercise: Exercise, context: ModelContext) {
        guard LoggedSetChange.affects(exercise.id, notification: notification) else { return }
        if LoggedSetChange.removedSets(notification) {
            refreshExerciseMetrics(for: exercise, context: context, mayHaveDeletions: true)
        } else {
            refreshVisibleExerciseMetrics(for: exercise, context: context)
        }
    }

    /// Skipped while History covers the detail screen, which refreshes when it appears again.
    func refreshVisibleExerciseMetrics(for exercise: Exercise, context: ModelContext) {
        guard isShowingExerciseDetail else { return }
        refreshExerciseMetrics(for: exercise, context: context)
    }

    // MARK: - Logged Set Commands

    /// Logs a set and updates personal record flags for its rep count in the same save.
    func logSet(
        for exercise: Exercise,
        reps: Int,
        weight: Double,
        completedAt: Date,
        context: ModelContext
    ) -> Result<LoggedSet, PersistenceCommandError> {
        guard Self.isValidSetInput(reps: reps, weight: weight) else { return .failure(.invalidInput) }
        guard !exercise.isDeleted else { return .failure(.unavailable) }

        let result = commandRunner.performInsert(in: context) { context in
            context.reloadRelationships(of: exercise, [\.loggedSets])
        } _: { insertionContext in
            guard let insertionExercise = try insertionContext.existingModel(exercise) else {
                throw PersistenceCommandError.unavailable
            }
            let existingSets = try Self.loggedSets(for: insertionExercise, in: insertionContext)
            let set = LoggedSet(exercise: insertionExercise, reps: reps, weight: weight)
            set.completedAt = completedAt
            insertionContext.insert(set)
            Self.recalculatePersonalRecords(in: existingSets + [set], repCounts: [reps])
            return set
        }
        if case .success = result { LoggedSetChange.publish(exerciseIDs: [exercise.id]) }
        return result
    }

    /// Edits a set and updates personal record flags for its old and new rep counts
    /// in the same save.
    func updateSet(
        _ set: LoggedSet,
        reps: Int,
        weight: Double,
        completedAt: Date,
        context: ModelContext
    ) -> Result<Void, PersistenceCommandError> {
        guard Self.isValidSetInput(reps: reps, weight: weight) else { return .failure(.invalidInput) }
        guard !set.isDeleted, let exercise = set.exercise else { return .failure(.unavailable) }

        let result = commandRunner.perform(in: context) { context in
            var exerciseSets = try Self.loggedSets(for: exercise, in: context)
            if !exerciseSets.contains(where: { $0.id == set.id }) {
                exerciseSets.append(set)
            }
            let originalReps = set.reps

            if set.weight != weight {
                set.weight = weight
            }
            if set.reps != reps {
                set.reps = reps
            }
            if set.completedAt != completedAt {
                set.completedAt = completedAt
            }

            // A set that moves to another rep count doesn't keep its record status.
            if originalReps != reps, set.isPersonalRecord {
                set.isPersonalRecord = false
            }
            Self.recalculatePersonalRecords(in: exerciseSets, repCounts: [originalReps, reps])
            return context.hasChanges
        }
        if case .success(true) = result { LoggedSetChange.publish(exerciseIDs: [exercise.id]) }
        return result.map { _ in }
    }

    /// Deletes sets and promotes the next personal record for each affected rep count.
    /// `DeletionCoordinator` calls this inside its batch command, so every requested set
    /// and its PR flags save together.
    @discardableResult
    static func deleteSetsInCommand(_ sets: [LoggedSet], context: ModelContext) throws -> Set<UUID> {
        let liveSets = sets.filter { !$0.isDeleted }
        let removedIDs = Set(liveSets.map(\.id))
        let grouped = Dictionary(grouping: liveSets.compactMap { set -> (UUID, Int)? in
            set.exercise.map { ($0.id, set.reps) }
        }, by: { $0.0 })

        for set in liveSets {
            context.delete(set)
        }
        for (exerciseID, entries) in grouped {
            for reps in Set(entries.map { $0.1 }) {
                let descriptor = FetchDescriptor<LoggedSet>(
                    predicate: #Predicate<LoggedSet> { set in
                        set.exercise?.id == exerciseID && set.reps == reps
                    }
                )
                let remaining = try context.fetch(descriptor).filter { !removedIDs.contains($0.id) }
                recalculatePersonalRecords(in: remaining, repCounts: [reps])
            }
        }
        return Set(grouped.keys)
    }

    private static func isValidSetInput(reps: Int, weight: Double) -> Bool {
        reps > 0 && weight.isFinite && weight >= 0
    }

    private static func loggedSets(for exercise: Exercise, in context: ModelContext) throws -> [LoggedSet] {
        let exerciseID = exercise.id
        let descriptor = FetchDescriptor<LoggedSet>(
            predicate: #Predicate<LoggedSet> { set in
                set.exercise?.id == exerciseID
            }
        )
        return try context.fetch(descriptor)
    }

    /// Marks the preferred set in each rep-count bucket as its personal record.
    static func recalculatePersonalRecords(in sets: [LoggedSet], repCounts: [Int]) {
        for reps in Set(repCounts) {
            markPersonalRecord(in: sets.filter { $0.reps == reps })
        }
    }

    private func refreshRangeMetrics(now: Date = Date()) {
        let startIndex = filteredStartIndex(for: timeRange, now: now)
        let filteredSets = allSetsAscending[startIndex...]
        let calendar = Calendar.current

        var chartPoints: [ExerciseProgressChartPoint] = []
        var currentBucketDate: Date?
        var currentBucketMaximum: Double = 0
        var totalVolume: Double = 0

        for set in filteredSets {
            totalVolume += set.volume
            let bucketDate = chartBucketDate(for: set.completedAt, range: timeRange, calendar: calendar)

            if bucketDate != currentBucketDate {
                if let currentBucketDate {
                    chartPoints.append(
                        ExerciseProgressChartPoint(date: currentBucketDate, weight: currentBucketMaximum)
                    )
                }
                currentBucketDate = bucketDate
                currentBucketMaximum = set.weight
            } else {
                currentBucketMaximum = max(currentBucketMaximum, set.weight)
            }
        }

        if let currentBucketDate {
            chartPoints.append(
                ExerciseProgressChartPoint(date: currentBucketDate, weight: currentBucketMaximum)
            )
        }

        exerciseMetrics.chartPoints = chartPoints
        exerciseMetrics.totalVolume = totalVolume
        exerciseMetrics.recentSets = Array(filteredSets.suffix(20).reversed())
        exerciseMetrics.hasFilteredSets = !filteredSets.isEmpty
    }

    private func filteredStartIndex(for range: TimeRange, now: Date) -> Int {
        guard let days = range.days else { return allSetsAscending.startIndex }
        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now

        var lowerBound = allSetsAscending.startIndex
        var upperBound = allSetsAscending.endIndex

        while lowerBound < upperBound {
            let midpoint = lowerBound + (upperBound - lowerBound) / 2
            if allSetsAscending[midpoint].completedAt < cutoff {
                lowerBound = midpoint + 1
            } else {
                upperBound = midpoint
            }
        }

        return lowerBound
    }

    private func chartBucketDate(for date: Date, range: TimeRange, calendar: Calendar) -> Date {
        switch range {
        case .oneMonth, .threeMonths, .sixMonths:
            return calendar.startOfDay(for: date)
        case .oneYear:
            return calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
        case .allTime:
            return calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        }
    }
}

/// Keyed off the main actor by `PersonalRecordBackfillActor`, so the type and its
/// `Hashable` conformance stay `nonisolated`.
private nonisolated struct PersonalRecordKey: Hashable {
    let exerciseID: UUID
    let reps: Int
}

/// Pure comparison over two sets; callable from `ProgressViewModel` and from the backfill actor.
nonisolated func isPreferredPersonalRecordCandidate(_ candidate: LoggedSet, over current: LoggedSet?) -> Bool {
    guard candidate.weight > 0 else { return false }
    guard let current else { return true }

    if candidate.weight != current.weight {
        return candidate.weight > current.weight
    }
    if candidate.isPersonalRecord != current.isPersonalRecord {
        return candidate.isPersonalRecord
    }
    if candidate.completedAt != current.completedAt {
        return candidate.completedAt < current.completedAt
    }
    return candidate.id.uuidString < current.id.uuidString
}

/// Flags the preferred set of one exercise's rep-count bucket as its only personal record.
/// Set commands, startup maintenance, and the backfill all rank records through it.
/// - Returns: Whether any flag changed.
@discardableResult
nonisolated func markPersonalRecord(in bucket: [LoggedSet]) -> Bool {
    var bestSet: LoggedSet?
    for set in bucket where isPreferredPersonalRecordCandidate(set, over: bestSet) {
        bestSet = set
    }

    var didChange = false
    for set in bucket {
        let shouldBePersonalRecord = set.id == bestSet?.id
        if set.isPersonalRecord != shouldBePersonalRecord {
            set.isPersonalRecord = shouldBePersonalRecord
            didChange = true
        }
    }
    return didChange
}

@ModelActor
actor PersonalRecordBackfillActor {
    private static let logger = Logger(
        subsystem: "com.matthewstone.liftly",
        category: "StartupMaintenance"
    )

    /// The initial backfill and later sync repairs use the same pass. Only a successful
    /// backfill marks the migration complete, even if this store is empty.
    /// A nil result means the backfill was already done, so startup should run sync repair.
    @discardableResult
    func backfillIfNeeded(defaults: UserDefaults = .standard) -> Set<UUID>? {
        guard !defaults.bool(forKey: "prBackfillComplete") else { return nil }
        let changed = repairSyncedData()
        guard let changed else { return [] }
        defaults.set(true, forKey: "prBackfillComplete")
        return changed
    }

    /// An import can leave zero, one incorrect, or multiple flags. Inspect all sets in
    /// batches, retaining only the winner and existing flags per exercise and rep count.
    /// Also resolve active-program conflicts in the same save. A fresh context sees
    /// imports that arrived since this actor's previous pass.
    /// Returns changed exercise IDs after saving, or nil on failure.
    @discardableResult
    func repairSyncedData() -> Set<UUID>? {
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        do {
            var winners: [PersonalRecordKey: LoggedSet] = [:]
            var flagged: [PersonalRecordKey: [LoggedSet]] = [:]
            try context.enumerate(FetchDescriptor<LoggedSet>(), batchSize: 500) { set in
                guard let exerciseID = set.exercise?.id else { return }
                let key = PersonalRecordKey(exerciseID: exerciseID, reps: set.reps)
                if isPreferredPersonalRecordCandidate(set, over: winners[key]) {
                    winners[key] = set
                }
                if set.isPersonalRecord { flagged[key, default: []].append(set) }
            }

            var changed: Set<UUID> = []
            for (key, winner) in winners where !winner.isPersonalRecord {
                flagged[key, default: []].append(winner)
            }
            for (key, candidates) in flagged where markPersonalRecord(in: candidates) {
                changed.insert(key.exerciseID)
            }
            try ProgramActivation.reconcile(in: context)
            if context.hasChanges { try context.save() }
            return changed
        } catch {
            context.rollback()
            Self.logger.error("Sync repair failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
