import Foundation
import Observation
import OSLog
import SwiftData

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
    var latestSet: LoggedSet?
}

@Observable
final class ProgressViewModel {
    /// Loads sets oldest first, with descending IDs for equal dates (the reverse of History).
    typealias MetricsLoader = @MainActor (UUID, ModelContext) throws -> [LoggedSet]
    private static let logger = Logger(subsystem: "com.matthewstone.liftly", category: "Progress")

    var timeRange: TimeRange = .threeMonths
    var exerciseMetrics = ExerciseProgressMetrics()
    private(set) var metricsLoadFailed = false
    @ObservationIgnored private var allSetsAscending: [LoggedSet] = []
    @ObservationIgnored private var isShowingExerciseDetail = false
    let commandRunner: PersistenceCommandRunner
    private let metricsLoader: MetricsLoader

    init(
        commandRunner: PersistenceCommandRunner = PersistenceCommandRunner(),
        metricsLoader: @escaping MetricsLoader = { try ProgressViewModel.fetchExerciseSets($0, in: $1) }
    ) {
        self.commandRunner = commandRunner
        self.metricsLoader = metricsLoader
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

    /// Look beyond both the current time range and the recent-sets preview.
    func quickLogPrefill(excluding pendingIDs: Set<UUID>) -> LoggedSet? {
        guard !metricsLoadFailed else { return nil }
        return allSetsAscending.last {
            $0.modelContext != nil && !$0.isDeleted && !pendingIDs.contains($0.id)
        }
    }

    func refreshExerciseMetrics(for exercise: Exercise, context: ModelContext, mayHaveDeletions: Bool = false) {
        do {
            allSetsAscending = try metricsLoader(exercise.id, context)
            metricsLoadFailed = false
            exerciseMetrics.personalRecord = preferredPersonalRecord(in: allSetsAscending)
            exerciseMetrics.latestSet = allSetsAscending.last
            refreshRangeMetrics()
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
            sortBy: [
                SortDescriptor(\LoggedSet.completedAt),
                SortDescriptor(\LoggedSet.id, order: .reverse)
            ]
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
