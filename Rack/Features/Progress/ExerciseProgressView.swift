import Combine
import SwiftData
import SwiftUI

struct ExerciseProgressView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?
    let exercise: Exercise
    @State private var viewModel = ProgressViewModel()
    @State private var showingQuickLog = false
    @State private var setToEdit: LoggedSet?
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .lbs
    @Environment(\.locale) private var locale
    // The root Undo banner overlaps the tab bar and the bottom of this inset.
    @ScaledMetric(relativeTo: .subheadline) private var undoClearance: CGFloat = 64

    var body: some View {
        let metrics = viewModel.exerciseMetrics
        ScrollView {
            GlassEffectContainer(spacing: 16) {
                VStack(spacing: 16) {
                    Text(exercise.name)
                        .font(.largeTitle.weight(.black))
                        .foregroundStyle(.white)
                        .tracking(-0.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if viewModel.metricsLoadFailed {
                        ProgressLoadError(hasCachedData: metrics.latestSet != nil) {
                            viewModel.refreshExerciseMetrics(for: exercise, context: context)
                        }
                    }
                    if !viewModel.metricsLoadFailed || metrics.latestSet != nil {
                        ExerciseStatsCard(pr: metrics.personalRecord, totalVolume: metrics.totalVolume, weightUnit: weightUnit)
                        TimeRangePicker(selection: viewModel.timeRange, identifierPrefix: "progress.range") { range in
                            viewModel.updateTimeRange(range)
                        }
                        ExerciseProgressChartCard(chartPoints: metrics.chartPoints, weightUnit: weightUnit)
                            .equatable()
                        RecentSetsCard(
                            exercise: exercise,
                            recentSets: metrics.recentSets.filter { deletionCoordinator?.isPending($0) != true },
                            weightUnit: weightUnit,
                            setToEdit: $setToEdit
                        )
                    } else {
                        NavigationLink("View All History", value: ProgressRoute.history(exercise))
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("progress.viewAllHistory")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .navigationTitle(exercise.name)
        .navigationBarTitleDisplayMode(.inline)
        .appBackground()
        .safeAreaInset(edge: .bottom, alignment: .trailing) {
            Button {
                showingQuickLog = true
            } label: {
                Image(systemName: "plus")
                    .font(.title2.bold())
                    .foregroundStyle(.blue)
                    .frame(width: 58, height: 58)
                    .contentShape(Circle())
            }
            .buttonStyle(FABButtonStyle())
            .accessibilityLabel("Log Set")
            .accessibilityIdentifier("progress.logSet")
            .padding(.trailing, 20)
            .padding(.bottom, 12 + (deletionCoordinator?.showsToast == true ? undoClearance : 0))
        }
        .sheet(isPresented: $showingQuickLog) {
            QuickLogSheet(
                exercise: exercise,
                viewModel: viewModel,
                latestSet: viewModel.quickLogPrefill(
                    excluding: deletionCoordinator?.pendingLoggedSetIDs(for: exercise.id) ?? []
                ),
                weightInput: WeightInput(unit: weightUnit, locale: locale)
            ).deletionUndoToast(deletionCoordinator)
        }
        .sheet(item: $setToEdit) { set in
            EditLoggedSetSheet(
                set: set,
                viewModel: viewModel,
                weightInput: WeightInput(unit: weightUnit, locale: locale)
            ).deletionUndoToast(deletionCoordinator)
        }
        .onAppear {
            viewModel.exerciseDetailAppeared(exercise, context: context)
        }
        .onDisappear {
            viewModel.exerciseDetailDisappeared()
        }
        .onReceive(StoreChanges.imports) { _ in
            viewModel.refreshExerciseMetrics(for: exercise, context: context, mayHaveDeletions: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: LoggedSetChange.didCommit)) { notification in
            viewModel.handleCommittedChange(notification, exercise: exercise, context: context)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                viewModel.refreshVisibleExerciseMetrics(for: exercise, context: context)
            }
        }
    }
}
