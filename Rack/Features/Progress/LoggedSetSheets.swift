import SwiftUI
import SwiftData

// MARK: - Quick Log Sheet

struct QuickLogSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    let exercise: Exercise
    let viewModel: ProgressViewModel

    @State private var weightDraft: WeightDraft
    @State private var reps: Int
    @State private var date: Date
    /// The prefilled reps and date, kept in state so they survive the view being re-created.
    /// The date picker edits only the day, and an untouched picker can still rewrite the
    /// exact time, so changes compare days.
    @State private var initialReps: Int
    @State private var initialDate: Date
    @State private var submission = FormSubmission()

    /// Captures the display unit and locale when the sheet opens, and prefills from the
    /// latest set so an untouched weight logs the same stored value.
    init(exercise: Exercise, viewModel: ProgressViewModel, latestSet: LoggedSet?, weightInput: WeightInput) {
        self.exercise = exercise
        self.viewModel = viewModel
        let prefilledWeight = latestSet.flatMap { $0.weight > 0 ? $0.weight : nil }
        _weightDraft = State(initialValue: WeightDraft(input: weightInput, pounds: prefilledWeight))
        let prefilledReps = latestSet?.reps ?? 5
        _reps = State(initialValue: prefilledReps)
        _initialReps = State(initialValue: prefilledReps)
        let now = Date.now
        _date = State(initialValue: now)
        _initialDate = State(initialValue: now)
    }

    private var hasChanges: Bool {
        weightDraft.hasChanges || reps != initialReps || !Calendar.current.isDate(date, inSameDayAs: initialDate)
    }

    private var blankWeight: WeightDraft.BlankValue {
        exercise.equipment == .bodyweight ? .zero : .required
    }

    private var resolvedWeight: Double? {
        guard case .success(let pounds?) = weightDraft.resolvedPounds(whenBlank: blankWeight) else { return nil }
        return pounds
    }

    var body: some View {
        LoggedSetForm(
            title: "Log Set",
            exercise: exercise,
            weightDraft: $weightDraft,
            reps: $reps,
            date: $date,
            blankWeight: blankWeight,
            weightFieldIdentifier: "quickLog.weight",
            onCancel: { dismiss() }
        ) {
            PrimaryButton("Log Set", icon: "checkmark") {
                logSet()
            }
            .disabled(resolvedWeight == nil)
        }
        .interactiveDismissDisabled(hasChanges)
        .persistenceAlert($submission.alert)
    }

    private func logSet() {
        guard let weight = resolvedWeight else { return }
        submission.submit("Couldn't Log Set", dismiss: dismiss, onSuccess: {
            // The sheet dismisses immediately, before sensoryFeedback can fire.
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }) {
            viewModel.logSet(for: exercise, reps: reps, weight: weight, completedAt: date, context: context)
        }
    }
}

// MARK: - Edit Logged Set Sheet

struct EditLoggedSetSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let set: LoggedSet
    let viewModel: ProgressViewModel

    @State private var weightDraft: WeightDraft
    @State private var reps: Int
    @State private var date: Date
    @State private var submission = FormSubmission()

    /// Captures the display unit and locale when the sheet opens. An untouched weight
    /// saves the set's original stored value.
    init(set: LoggedSet, viewModel: ProgressViewModel, weightInput: WeightInput) {
        self.set = set
        self.viewModel = viewModel
        _weightDraft = State(initialValue: WeightDraft(
            input: weightInput,
            pounds: set.weight,
            blankWhenZero: set.exercise?.equipment == .bodyweight
        ))
        _reps = State(initialValue: set.reps)
        _date = State(initialValue: set.completedAt)
    }

    private var blankWeight: WeightDraft.BlankValue {
        self.set.exercise?.equipment == .bodyweight ? .zero : .required
    }

    private var hasChanges: Bool {
        weightDraft.hasChanges
            || reps != self.set.reps
            || !Calendar.current.isDate(date, inSameDayAs: self.set.completedAt)
    }

    private var resolvedWeight: Double? {
        guard case .success(let pounds?) = weightDraft.resolvedPounds(whenBlank: blankWeight) else { return nil }
        return pounds
    }

    var body: some View {
        LoggedSetForm(
            title: "Edit Set",
            exercise: set.exercise,
            weightDraft: $weightDraft,
            reps: $reps,
            date: $date,
            blankWeight: blankWeight,
            weightFieldIdentifier: "editSet.weight",
            onCancel: { dismiss() }
        ) {
            PrimaryButton("Save Changes", icon: "checkmark") {
                saveChanges()
            }
            .disabled(resolvedWeight == nil)
        }
        .interactiveDismissDisabled(hasChanges)
        .persistenceAlert($submission.alert)
    }

    private func saveChanges() {
        guard let weight = resolvedWeight else { return }

        submission.submit("Couldn't Save Set", dismiss: dismiss) {
            viewModel.updateSet(set, reps: reps, weight: weight, completedAt: date, context: context)
        }
    }
}

// MARK: - Shared Form

/// The fields and chrome shared by the Log Set and Edit Set sheets. Each sheet keeps its
/// own drafts and supplies its primary action.
private struct LoggedSetForm<PrimaryAction: View>: View {
    let title: String
    let exercise: Exercise?
    @Binding var weightDraft: WeightDraft
    @Binding var reps: Int
    @Binding var date: Date
    let blankWeight: WeightDraft.BlankValue
    let weightFieldIdentifier: String
    let onCancel: () -> Void
    @ViewBuilder let primaryAction: () -> PrimaryAction

    @FocusState private var isWeightFieldFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    if let exercise {
                        exerciseHeader(exercise)
                    }
                    WeightField(draft: $weightDraft, blank: blankWeight, focus: $isWeightFieldFocused,
                                identifier: weightFieldIdentifier)
                    repsStepper
                    datePicker
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom) {
                PinnedActionBar(isFieldFocused: $isWeightFieldFocused, action: primaryAction)
            }
            .appBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func exerciseHeader(_ exercise: Exercise) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(exercise.muscleGroup.color)
                .frame(width: 4, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(exercise.name)
                    .font(.headline)
                Text(exercise.muscleGroup.rawValue + " \u{b7} " + exercise.equipment.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .glassBackground()
    }

    private var repsStepper: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reps")
                .font(.subheadline.bold())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            HStack {
                repsButton(systemImage: "minus", label: "Decrease reps") {
                    if reps > 1 { reps -= 1 }
                }

                Text("\(reps)")
                    .font(.title.bold())
                    .frame(maxWidth: .infinity)

                repsButton(systemImage: "plus", label: "Increase reps") {
                    reps += 1
                }
            }
            // One adjustable "Reps" control for VoiceOver, like a system stepper, instead
            // of two buttons and a number that aren't tied to the label.
            .accessibilityRepresentation {
                Stepper("Reps", value: $reps, in: 1...999)
            }
        }
    }

    /// Holding the button repeats its step, so reaching 12 or 20 reps doesn't take a tap each.
    private func repsButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(label)
    }

    private var datePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Stays visible to VoiceOver: the compact picker's button reads as "Date Picker"
            // whatever label the picker is given.
            Text("Date")
                .font(.subheadline.bold())
                .foregroundStyle(.secondary)
            DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
                .datePickerStyle(.compact)
                .labelsHidden()
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(.white.opacity(0.1), lineWidth: 0.5)
                )
        }
    }
}
