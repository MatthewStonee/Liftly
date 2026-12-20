import SwiftUI
import SwiftData

struct EditPlannedExerciseView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let planned: PlannedExercise

    private let viewModel = WorkoutTemplateDetailViewModel()
    @State private var sets: Int
    @State private var repTargetType: PlannedRepTargetType
    @State private var exactReps: Int
    @State private var rangeLowerBound: Int
    @State private var rangeUpperBound: Int
    @State private var weightDraft: WeightDraft
    @State private var submission = FormSubmission()
    @FocusState private var isWeightFieldFocused: Bool

    /// Captures the display unit and locale when the sheet opens. An untouched target
    /// weight saves the original stored value.
    init(planned: PlannedExercise, weightInput: WeightInput) {
        self.planned = planned
        _sets = State(initialValue: planned.sets)
        _repTargetType = State(initialValue: planned.repTargetType)
        _exactReps = State(initialValue: planned.exactRepTarget)
        let repRange = planned.repRange
        _rangeLowerBound = State(initialValue: repRange.lowerBound)
        _rangeUpperBound = State(initialValue: repRange.upperBound)
        _weightDraft = State(initialValue: WeightDraft(input: weightInput, pounds: planned.targetWeight))
    }

    private var resolvedTargetWeight: Result<Double?, WeightInputError> {
        weightDraft.resolvedPounds(whenBlank: .noWeight)
    }

    private var weightMessage: String? {
        weightDraft.validationMessage(whenBlank: .noWeight)
    }

    private var hasChanges: Bool {
        let repRange = planned.repRange
        return sets != planned.sets
            || repTargetType != planned.repTargetType
            || exactReps != planned.exactRepTarget
            || rangeLowerBound != repRange.lowerBound
            || rangeUpperBound != repRange.upperBound
            || weightDraft.hasChanges
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Text(planned.exercise?.name ?? "Exercise")
                        .font(.title2.bold())
                        .frame(maxWidth: .infinity, alignment: .leading)

                    GlassCard {
                        VStack(spacing: 16) {
                            Stepper("Sets: \(sets)", value: $sets, in: 1...20)
                            Divider().background(.white.opacity(0.1))
                            Picker("Rep Target", selection: $repTargetType) {
                                ForEach(PlannedRepTargetType.allCases, id: \.self) { type in
                                    Text(type.title).tag(type)
                                }
                            }
                            .pickerStyle(.segmented)

                            repTargetEditor
                        }
                    }

                    WeightField(draft: $weightDraft, blank: .noWeight, focus: $isWeightFieldFocused,
                                identifier: "plannedExercise.weight")
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom) {
                PinnedActionBar(isFieldFocused: $isWeightFieldFocused) {
                    PrimaryButton("Save") { save() }
                        .disabled(weightMessage != nil)
                }
            }
            .appBackground()
            .navigationTitle("Edit Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(.secondary)
                }
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .persistenceAlert($submission.alert)
    }

    @ViewBuilder
    private var repTargetEditor: some View {
        switch repTargetType {
        case .exact:
            Stepper("Reps: \(exactReps)", value: $exactReps, in: 1...100)
        case .range:
            VStack(spacing: 16) {
                Stepper("Lower Reps: \(rangeLowerBound)", value: $rangeLowerBound, in: 1...rangeUpperBound)
                Divider().background(.white.opacity(0.1))
                Stepper("Upper Reps: \(rangeUpperBound)", value: $rangeUpperBound, in: rangeLowerBound...max(100, rangeLowerBound))
            }
        case .failure:
            VStack(alignment: .leading, spacing: 8) {
                Text("Target")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
                Text("This exercise will be programmed to failure.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func save() {
        guard case .success(let targetWeight) = resolvedTargetWeight else { return }

        submission.submit("Couldn't Save Exercise", dismiss: dismiss) {
            viewModel.updatePlannedExercise(
                planned, sets: sets, repTargetType: repTargetType, exactReps: exactReps,
                rangeLowerBound: rangeLowerBound, rangeUpperBound: rangeUpperBound,
                targetWeight: targetWeight, context: context
            )
        }
    }
}
