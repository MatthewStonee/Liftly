import SwiftUI
import SwiftData
import Combine

// MARK: - Progress Tab

/// Screens pushed onto the Progress tab's navigation stack.
///
/// Keep every push value-based and resolved by the stack root's `navigationDestination(for:)`.
/// On iOS 27, a view-destination `NavigationLink` inside a screen pushed with
/// `navigationDestination(item:)` got stuck in an update loop with the stack when its
/// destination contained a `ScrollView`: opening History froze the app at 100% CPU.
enum ProgressRoute: Hashable {
    case exercise(Exercise)
    case history(Exercise)
}

struct ProgressTabView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?
    @Query(
        filter: #Predicate<Program> { program in
            program.isActive
        },
        sort: \Program.createdAt,
        order: .reverse
    )
    private var activePrograms: [Program]
    @State private var viewModel = ProgressOverviewViewModel()
    @State private var path: [ProgressRoute] = []
    @State private var overviewRefreshTask: Task<Void, Never>?
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .lbs
    private let onShowPrograms: () -> Void

    /// - Parameter onShowPrograms: Switches to the Programs tab, where a program can be
    ///   activated or given exercises.
    init(onShowPrograms: @escaping () -> Void = {}) {
        self.onShowPrograms = onShowPrograms
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if viewModel.overview.hasExercises || viewModel.overview.loadFailed {
                    exerciseList
                } else if viewModel.overview.weeklyVolume != nil {
                    emptyState(for: activeProgram)
                } else {
                    ProgressView("Loading progress…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .appBackground()
            .navigationTitle("Progress")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: ProgressRoute.self) { route in
                switch route {
                case .exercise(let exercise):
                    ExerciseProgressView(exercise: exercise)
                case .history(let exercise):
                    ExerciseHistoryView(exercise: exercise)
                }
            }
            .onAppear {
                PerformanceSignposts.event("Progress appeared")
                refreshOverview()
            }
            .onChange(of: activeProgram?.id) { _, _ in
                refreshOverview()
            }
            .onChange(of: deletionCoordinator?.generation) { _, _ in
                scheduleOverviewRefresh()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    scheduleOverviewRefresh()
                }
            }
            .onReceive(StoreChanges.savesAndImports) { _ in
                scheduleOverviewRefresh()
            }
            .onDisappear {
                overviewRefreshTask?.cancel()
            }
        }
    }

    /// Lists the exercises in this update, so the first frame shows them; only their stats
    /// wait for the background load. `onAppear` finishes before the first frame renders.
    private func refreshOverview() {
        overviewRefreshTask?.cancel()
        let exerciseIDs = viewModel.showExercises(of: activeProgram, hiding: deletionCoordinator)
        let modelContainer = context.container
        let currentViewModel = viewModel

        overviewRefreshTask = Task { @MainActor in
            await currentViewModel.refreshStats(for: exerciseIDs, modelContainer: modelContainer)
        }
    }

    private func scheduleOverviewRefresh() {
        overviewRefreshTask?.cancel()
        overviewRefreshTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            overviewRefreshTask = nil
            refreshOverview()
        }
    }

    private var activeProgram: Program? {
        ProgramActivation.selected(in: activePrograms.filter { deletionCoordinator?.isPending($0) != true })
    }

    private var weeklyVolumeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("WEEKLY VOLUME")
                .font(.caption.bold())
                .tracking(2)
                .foregroundStyle(.blue)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(isWeeklyVolumeLoading ? "0,000" : weeklyVolumeText ?? "\u{2014}")
                    .font(.largeTitle.weight(.black))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if isWeeklyVolumeLoading || weeklyVolumeText != nil {
                    Text(weightUnit.symbol)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .redacted(reason: isWeeklyVolumeLoading ? .placeholder : [])

            Text("All exercises · Last 7 days")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .glassBackground()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Weekly volume for all exercises, last 7 days")
        .accessibilityValue(
            isWeeklyVolumeLoading
                ? "Loading"
                : weeklyVolumeText.map { "\($0) \(weightUnit.spokenName)" } ?? "None"
        )
    }

    private var isWeeklyVolumeLoading: Bool {
        viewModel.overview.weeklyVolume == nil
    }

    /// Grouped for readability, such as "12,500"; `nil` while loading or when nothing was lifted.
    private var weeklyVolumeText: String? {
        guard let volume = viewModel.overview.weeklyVolume, volume > 0 else { return nil }
        return weightUnit.display(volume).formatted(.number.precision(.fractionLength(0)))
    }

    private var exerciseList: some View {
        ScrollView {
            GlassEffectContainer(spacing: 0) {
                LazyVStack(spacing: 12) {
                    let overview = viewModel.overview
                    if overview.loadFailed {
                        ProgressLoadError(hasCachedData: overview.weeklyVolume != nil, retry: refreshOverview)
                    }
                    if overview.hasExercises {
                        if !overview.loadFailed || overview.weeklyVolume != nil { weeklyVolumeCard }
                        if !overview.programExercises.isEmpty {
                            if !overview.otherExercises.isEmpty { sectionHeading("Active Program") }
                            exerciseRows(overview.programExercises)
                        }
                        if !overview.otherExercises.isEmpty {
                            sectionHeading(overview.programExercises.isEmpty ? "Exercise History" : "Other Exercises")
                            exerciseRows(overview.otherExercises)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .onAppear {
            PerformanceSignposts.event("Progress rows appeared")
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
            .accessibilityAddTraits(.isHeader)
    }

    private func exerciseRows(_ exercises: [Exercise]) -> some View {
        ForEach(exercises) { exercise in
            let summary = viewModel.overview.summariesByExerciseID[exercise.id]
            let unavailable = summary == nil && viewModel.overview.loadFailed
            NavigationLink(value: ProgressRoute.exercise(exercise)) {
                ExerciseProgressRow(exercise: exercise, summary: summary, unavailable: unavailable)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(unavailable ? "\(exercise.name), stats unavailable" :
                ExerciseProgressRow.accessibilityLabel(for: exercise, summary: summary, unit: weightUnit))
            .accessibilityIdentifier("progress.exercise.\(exercise.name)")
        }
    }

    private func emptyState(for activeProgram: Program?) -> some View {
        VStack(spacing: 20) {
            Image(systemName: activeProgram == nil ? "chart.line.uptrend.xyaxis" : "dumbbell")
                .font(.system(size: 64))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.blue)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(activeProgram == nil ? "No Active Program" : "No Exercises Yet")
                    .font(.title2.bold())
                Text(emptyStateMessage(for: activeProgram))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button {
                onShowPrograms()
            } label: {
                Text("Go to Programs")
                    .fontWeight(.semibold)
                    .frame(minWidth: 160, minHeight: 28)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .accessibilityIdentifier("progress.showPrograms")
        }
        .padding(32)
    }

    private func emptyStateMessage(for activeProgram: Program?) -> String {
        if let activeProgram {
            return "Add exercises to a workout day in \(activeProgram.name) to track them and log sets here."
        }
        return "Set a program as active to track its exercises and log sets here."
    }
}

struct ProgressLoadError: View {
    let hasCachedData: Bool
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Couldn’t load progress", systemImage: "exclamationmark.triangle")
                .font(.headline)
            if hasCachedData {
                Text("Showing the last available stats.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Button(action: retry) {
                Text("Retry").frame(minWidth: 64, minHeight: 44)
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("progress.retry")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}
