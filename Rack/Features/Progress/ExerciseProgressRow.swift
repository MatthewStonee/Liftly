import SwiftUI

struct ExerciseProgressRow: View {
    let exercise: Exercise
    /// `nil` while the stats load, which shows placeholders for the values.
    let summary: ExerciseProgressSummary?
    var unavailable = false
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .lbs

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(exercise.muscleGroup.color)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(exercise.muscleGroup.rawValue.uppercased())
                        .font(.caption2.bold())
                        .tracking(1)
                        .foregroundStyle(exercise.muscleGroup.color.opacity(0.8))
                    Text(exercise.name)
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .tracking(-0.3)
                }

                if unavailable {
                    Text("Stats unavailable")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("PR Weight")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let summary, summary.prWeight <= 0 {
                                Text("No data")
                                    .font(.subheadline)
                                    .foregroundStyle(.tertiary)
                            } else {
                                HStack(alignment: .firstTextBaseline, spacing: 2) {
                                    Text(summary.map { $0.prWeight.formattedWeight(unit: weightUnit) } ?? "000")
                                        .font(.title3.bold())
                                        .foregroundStyle(.white)
                                    Text(weightUnit.symbol)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .redacted(reason: summary == nil ? .placeholder : [])
                            }
                        }

                        Rectangle()
                            .fill(.white.opacity(0.12))
                            .frame(width: 0.5, height: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sets")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(summary.map { "\($0.setCount)" } ?? "00")
                                .font(.title3.bold())
                                .foregroundStyle(.white)
                                .redacted(reason: summary == nil ? .placeholder : [])
                        }
                    }
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 14)
            .padding(.vertical, 16)

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.trailing, 14)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        // Clip before adding glass. Inside the list's GlassEffectContainer, a clipShape
        // applied after the glass left the accent bar's corners unclipped.
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .glassBackground()
        .contentShape(Rectangle())
    }

    /// Everything the row shows, such as "Bench Press, Chest, PR weight 225 pounds, 42 sets",
    /// or "Bench Press, Chest, loading stats" before they arrive.
    static func accessibilityLabel(
        for exercise: Exercise,
        summary: ExerciseProgressSummary?,
        unit: WeightUnit
    ) -> String {
        guard let summary else {
            return "\(exercise.name), \(exercise.muscleGroup.rawValue), loading stats"
        }
        let record = summary.prWeight > 0
            ? "PR weight \(summary.prWeight.formattedWeight(unit: unit)) \(unit.spokenName)"
            : "No PR yet"
        let sets = "\(summary.setCount) \(summary.setCount == 1 ? "set" : "sets")"
        return "\(exercise.name), \(exercise.muscleGroup.rawValue), \(record), \(sets)"
    }
}
