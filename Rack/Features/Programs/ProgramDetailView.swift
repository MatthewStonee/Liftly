import SwiftUI
import SwiftData

struct ProgramDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let program: Program
    let isActive: Bool
    var onDeleteProgram: (() -> Void)?
    @State private var showingAddWorkout = false
    @State private var showingEditProgram = false
    private let viewModel = ProgramsViewModel()
    @State private var persistenceAlert: PersistenceAlert?
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?
    @AppStorage("programDetailViewMode") private var detailMode: ProgramDetailMode = .days

    var body: some View {
        let visibleWorkouts = SiblingOrder.sorted(program.visibleWorkouts(hiding: deletionCoordinator))
        let canReorder = deletionCoordinator?.hasPendingWorkouts(in: program) != true
            && !showingAddWorkout
            && visibleWorkouts.count > 1

        ZStack {
            ScrollView {
                VStack(spacing: 20) {
                    programHero(counts: ProgramCounts(program, hiding: deletionCoordinator))
                    viewModePicker

                    if visibleWorkouts.isEmpty {
                        ProgramEmptyState(
                            icon: "calendar.badge.plus", title: "No workout days yet",
                            message: "Add workout days to build your program structure."
                        )
                        addWorkoutButton
                    } else if detailMode == .overview {
                        GlassEffectContainer(spacing: 12) {
                            ProgramOverviewView(days: visibleWorkouts.map {
                                ProgramOverviewDay(workout: $0, exercises: visibleExercises(in: $0))
                            })
                        }
                    } else {
                        ReorderableForEach(
                            items: visibleWorkouts,
                            isEnabled: canReorder,
                            onCommitOrder: { orderedIDs in
                                commitWorkoutOrder(orderedIDs)
                            }
                        ) { workout in
                            WorkoutTemplateRow(workout: workout, exercises: visibleExercises(in: workout))
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel(workout.name)
                                .accessibilityIdentifier("workout.row.\(workout.name)")
                        }

                        addWorkoutButton
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .allowsHitTesting(!showingAddWorkout)
            // `isModal` only hides siblings, so hide the content behind the overlay too.
            .accessibilityHidden(showingAddWorkout)

            if showingAddWorkout {
                AddWorkoutOverlay(
                    onCancel: hideAddWorkoutOverlay,
                    onSubmit: { name in
                        addWorkout(named: name)
                    }
                )
                    .transition(.opacity)
            }
        }
        .navigationTitle(program.name)
        .navigationBarTitleDisplayMode(.inline)
        // The overlay is modal, so the bar can't leave, edit, or delete the program under it.
        .navigationBarBackButtonHidden(showingAddWorkout)
        .appBackground()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ProgramOptionsMenu(
                    title: "Program Options", editTitle: "Edit Program", deleteTitle: "Delete Program",
                    edit: { showingEditProgram = true }, delete: deleteProgram
                )
                .disabled(showingAddWorkout)
            }
        }
        .sheet(isPresented: $showingEditProgram) {
            CreateProgramView(existingProgram: program).deletionUndoToast(deletionCoordinator)
        }
        .persistenceAlert($persistenceAlert)
    }

    private func visibleExercises(in workout: WorkoutTemplate) -> [PlannedExercise] {
        SiblingOrder.sorted(workout.visibleExercises(hiding: deletionCoordinator))
    }

    private func programHero(counts: ProgramCounts) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            programHeading

            Text(program.name)
                .font(.largeTitle.weight(.black))
                .foregroundStyle(.white)
                .tracking(-0.5)

            if !program.programDescription.isEmpty {
                Text(program.programDescription)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            ProgramCountBadges(counts: counts)
                .padding(.top, 4)

            if !isActive {
                setActiveButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }

    @ViewBuilder
    private var programHeading: some View {
        if isActive {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    programLabel
                    Spacer(minLength: 8)
                    activeIndicator
                }

                VStack(alignment: .leading, spacing: 4) {
                    programLabel
                    activeIndicator
                }
            }
        } else {
            programLabel
        }
    }

    private var programLabel: some View {
        Text("PROGRAM")
            .font(.caption.bold())
            .tracking(2)
            .foregroundStyle(.blue)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var activeIndicator: some View {
        Label("Active", systemImage: "checkmark.circle.fill")
            .font(.caption.bold())
            .foregroundStyle(.blue)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Active Program")
    }

    /// Progress tracks only the active program, so activating one is a visible action.
    private var setActiveButton: some View {
        Button {
            setProgramActive()
        } label: {
            Label("Set as Active", systemImage: "checkmark.circle")
                .font(.subheadline.bold())
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .disabled(showingAddWorkout)
        .accessibilityHint("Tracks this program's exercises on the Progress tab")
        .accessibilityIdentifier("program.setActive")
    }

    private var viewModePicker: some View {
        Picker("Program View", selection: $detailMode) {
            Text("Overview").tag(ProgramDetailMode.overview)
            Text("Days").tag(ProgramDetailMode.days)
        }
        .pickerStyle(.segmented)
        .disabled(showingAddWorkout)
        .accessibilityLabel("Program View")
        .accessibilityHint("Switches between the all-days overview and workout day management")
    }

    private var addWorkoutButton: some View {
        PrimaryButton("Add Workout Day", icon: "plus") {
            if detailMode == .overview {
                detailMode = .days
            }
            showAddWorkoutOverlay()
        }
    }

    private func deleteProgram() {
        onDeleteProgram?()
        dismiss()
    }

    private func showAddWorkoutOverlay() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showingAddWorkout = true
        }
    }

    private func hideAddWorkoutOverlay() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showingAddWorkout = false
        }
    }

    private func addWorkout(named name: String) {
        // The overlay stays tappable while it fades out, so only add from an open overlay.
        guard showingAddWorkout else { return }

        switch viewModel.addWorkout(named: name, to: program, context: context) {
        case .success:
            hideAddWorkoutOverlay()
        case .failure(let error):
            // Keep the overlay open so the typed name can be submitted again.
            persistenceAlert = PersistenceAlert(title: "Couldn't Add Workout Day", error: error)
        }
    }

    private func setProgramActive() {
        if case .failure(let error) = viewModel.setActive(program, context: context) {
            persistenceAlert = PersistenceAlert(title: "Couldn't Set Active Program", error: error)
        }
    }

    private func commitWorkoutOrder(_ orderedIDs: [UUID]) {
        guard deletionCoordinator?.hasPendingWorkouts(in: program) != true else { return }
        if case .failure(let error) = viewModel.reorderWorkouts(in: program, orderedIDs: orderedIDs, context: context) {
            persistenceAlert = PersistenceAlert(title: "Couldn't Save Order", error: error)
        }
    }
}
