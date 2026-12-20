import Combine
import Foundation
import Observation
import SwiftData
import Testing
@testable import Rack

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
