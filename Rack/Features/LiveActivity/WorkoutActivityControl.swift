import SwiftUI

struct WorkoutActivityControl: View {
    enum Presentation {
        case fullWidth
        case compact
    }

    let workout: WorkoutTemplate
    /// Pass refreshed relationships from the parent, as the Overview exercise rows do.
    var plannedExercises: [PlannedExercise]? = nil
    var presentation: Presentation = .fullWidth
    @Environment(WorkoutActivityCoordinator.self) private var coordinator: WorkoutActivityCoordinator?
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?
    @State private var showingSwitch = false
    @State private var showingError = false
    @State private var errorMessage = ""

    private var isShowing: Bool { coordinator?.current?.state.workoutID == workout.id }

    private var startUnavailable: Bool {
        coordinator?.areActivitiesEnabled != true
            || deletionCoordinator?.isPending(workout) == true
            || !(plannedExercises ?? workout.plannedExercisesList).contains { $0.exercise != nil && deletionCoordinator?.isPending($0) != true }
    }

    var body: some View {
        if let coordinator {
            Group {
                switch presentation {
                case .fullWidth:
                    fullWidthControl(coordinator)
                case .compact:
                    compactControl(coordinator)
                }
            }
            .confirmationDialog("Switch the workout on your Lock Screen?", isPresented: $showingSwitch, titleVisibility: .visible) {
                Button("Show \(workout.name)") { start(allowSwitch: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(coordinator.current?.state.workoutName ?? "Another day") is already showing.")
            }
            .alert("Couldn't Show Workout", isPresented: $showingError) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage) }
        }
    }

    private func fullWidthControl(_ coordinator: WorkoutActivityCoordinator) -> some View {
        VStack(spacing: 6) {
            if isShowing {
                GlassButton("Stop Live Activity", icon: "stop.circle", action: stop)
                    .accessibilityIdentifier("workout.liveActivity.stop")
                    .disabled(coordinator.isWorking)
            } else {
                PrimaryButton("Show on Lock Screen", icon: "lock", action: show)
                    .accessibilityIdentifier("workout.liveActivity.show")
                    .disabled(startUnavailable || coordinator.isWorking)
            }

            if isShowing {
                Text(coordinator.current?.state.needsRefresh == true
                     ? "Open this day again to refresh your Lock Screen."
                     : "This day is showing on your Lock Screen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !coordinator.areActivitiesEnabled {
                Text("Enable Live Activities for Liftly in the Settings app.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 4)
    }

    private func compactControl(_ coordinator: WorkoutActivityCoordinator) -> some View {
        let isDisabled = coordinator.isWorking || (!isShowing && startUnavailable)
        return Button {
            if isShowing { stop() } else { show() }
        } label: {
            Image(systemName: isShowing ? "stop.circle" : "play.circle")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(GlassButtonStyle(cornerRadius: 12))
        .foregroundStyle(.blue)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .accessibilityLabel(isShowing
                            ? "Stop Live Activity for \(workout.name)"
                            : "Show \(workout.name) on Lock Screen")
        .accessibilityValue(isShowing
                            ? (coordinator.current?.state.needsRefresh == true ? "Refresh needed" : "Showing on Lock Screen")
                            : "Not showing on Lock Screen")
        .accessibilityHint(compactHint)
        .accessibilityIdentifier("programOverview.liveActivity.\(isShowing ? "stop" : "show").\(workout.id.uuidString)")
    }

    private var compactHint: String {
        if coordinator?.isWorking == true { return "Updating the Live Activity." }
        if isShowing { return "Removes this workout day from your Lock Screen." }
        if coordinator?.areActivitiesEnabled != true { return "Enable Live Activities for Liftly in the Settings app." }
        if deletionCoordinator?.isPending(workout) == true { return "Undo the pending deletion or choose another workout day." }
        if startUnavailable { return "Add exercises to this workout day before showing it on the Lock Screen." }
        return "Shows this workout day's exercises on your Lock Screen."
    }

    private func show() {
        if let current = coordinator?.current, current.state.workoutID != workout.id {
            showingSwitch = true
        } else { start() }
    }

    private func stop() {
        guard let coordinator else { return }
        Task { await coordinator.stop() }
    }

    private func start(allowSwitch: Bool = false) {
        guard let coordinator else { return }
        Task {
            do { try await coordinator.start(workoutID: workout.id, allowSwitch: allowSwitch) }
            catch WorkoutActivityError.needsSwitch { showingSwitch = true }
            catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }
}
