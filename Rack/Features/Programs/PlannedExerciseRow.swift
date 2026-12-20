import SwiftUI

struct PlannedExerciseRow: View {
    let planned: PlannedExercise
    let onDelete: () -> Void
    @State private var showingEdit = false
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .lbs
    @Environment(\.locale) private var locale
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    if let muscle = planned.exercise?.muscleGroup {
                        Text(muscle.rawValue.uppercased())
                            .font(.caption2.bold())
                            .tracking(1)
                            .foregroundStyle(muscle.color.opacity(0.8))
                    }
                    Text(planned.exercise?.name ?? "Exercise")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .tracking(-0.3)
                    if let equip = planned.exercise?.equipment {
                        Text(equip.rawValue)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                ProgramOptionsMenu(
                    title: "Exercise Options", editTitle: "Edit", deleteTitle: "Delete", isInline: true,
                    edit: { showingEdit = true }, delete: onDelete
                )
            }

            HStack(spacing: 8) {
                SetRepsBadge(value: "\(planned.sets)", label: planned.sets == 1 ? "set" : "sets")
                SetRepsBadge(value: planned.formattedRepTarget, label: "target")
                if let weight = planned.targetWeight {
                    SetRepsBadge(value: weight.formattedWeight(unit: weightUnit), label: weightUnit.symbol)
                }
            }
            // One element that reads the plan in words, instead of "135, lbs".
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(planned.spokenPrescription(unit: weightUnit))
        }
        .padding(16)
        .glassBackground()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(planned.exercise?.name ?? "Exercise")
        .accessibilityIdentifier("exercise.row.\(planned.exercise?.name ?? "Exercise")")
        .sheet(isPresented: $showingEdit) {
            EditPlannedExerciseView(
                planned: planned,
                weightInput: WeightInput(unit: weightUnit, locale: locale)
            ).deletionUndoToast(deletionCoordinator)
        }
    }
}
