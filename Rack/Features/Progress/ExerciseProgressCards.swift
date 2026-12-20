import SwiftUI

struct ExerciseStatsCard: View {
    let pr: LoggedSet?
    let totalVolume: Double
    let weightUnit: WeightUnit

    /// VoiceOver reads each badge as a label and value, such as "PR weight, 225 pounds".
    var body: some View {
        let prWeightText = pr.map { $0.weight.formattedWeight(unit: weightUnit) }
        let prRepsText = pr.map { "\($0.reps) \($0.reps == 1 ? "rep" : "reps")" }
        let totalVolumeText = totalVolume > 0
            ? weightUnit.display(totalVolume).formatted(.number.precision(.fractionLength(0)))
            : nil

        GlassCard {
            HStack(spacing: 8) {
                StatBadge(
                    value: prWeightText.map { "\($0) \(weightUnit.symbol)" } ?? "\u{2014}",
                    label: "PR Weight",
                    surface: .embedded
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("PR weight")
                .accessibilityValue(prWeightText.map { "\($0) \(weightUnit.spokenName)" } ?? "None")
                StatBadge(
                    value: prRepsText ?? "\u{2014}",
                    label: "At PR",
                    surface: .embedded
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Reps at PR")
                .accessibilityValue(prRepsText ?? "None")
                StatBadge(
                    value: totalVolumeText ?? "\u{2014}",
                    label: "Total Vol. (\(weightUnit.symbol))",
                    surface: .embedded
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Total volume")
                .accessibilityValue(totalVolumeText.map { "\($0) \(weightUnit.spokenName)" } ?? "None")
            }
        }
    }
}

struct RecentSetsCard: View {
    let exercise: Exercise
    let recentSets: [LoggedSet]
    let weightUnit: WeightUnit
    @Binding var setToEdit: LoggedSet?
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?
    /// Grows with Dynamic Type, so a date such as "Sep 12" keeps to one line.
    @ScaledMetric(relativeTo: .caption) private var recentSetDateWidth: CGFloat = 50

    var body: some View {
        GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recent Sets")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)

                if recentSets.isEmpty {
                    Text("No sets logged in this period.")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 0) {
                        ForEach(recentSets) { set in
                            Button {
                                setToEdit = set
                            } label: {
                                HStack {
                                    Text(set.completedAt.formatted(.dateTime.month(.abbreviated).day()))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: recentSetDateWidth, alignment: .leading)
                                    Text(set.weight == 0 ? "Bodyweight" : "\(set.weight.formattedWeight(unit: weightUnit)) \(weightUnit.symbol)")
                                        .font(.subheadline)
                                    if set.isPersonalRecord {
                                        PersonalRecordBadge()
                                    }
                                    Spacer()
                                    Text("\u{d7} \(set.reps)")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.blue)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(set.spokenSummary(unit: weightUnit, dateStyle: .dateTime.month(.abbreviated).day()))
                            .accessibilityHint("Edits this set")
                            .contextMenu {
                                Button {
                                    setToEdit = set
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    deletionCoordinator?.request(set)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }

                            if set.id != recentSets.last?.id {
                                Divider().background(.white.opacity(0.07))
                            }
                        }
                    }
                }

                NavigationLink(value: ProgressRoute.history(exercise)) {
                    HStack {
                        Text("View All History")
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .font(.subheadline.bold())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.blue)
                .accessibilityIdentifier("progress.viewAllHistory")
            }
        }
    }
}
