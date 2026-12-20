import SwiftUI

struct WorkoutTemplateRow: View {
    let workout: WorkoutTemplate
    /// The day's exercises in order. The parent passes them in because adding one reloads
    /// the relationship without notifying views that read it, so a row that read them
    /// itself would keep showing the day as it was.
    let exercises: [PlannedExercise]

    var body: some View {
        // Resolved by `ProgramsView`'s `navigationDestination(for:)`.
        NavigationLink(value: ProgramsRoute.workout(workout)) {
            rowContent(exercises: exercises)
                // Padding inside the label, so a tap anywhere on the card opens the day.
                .padding(20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassBackground()
    }

    private func rowContent(exercises: [PlannedExercise]) -> some View {
        let isEmpty = exercises.isEmpty
        let preview = exercises.prefix(3).compactMap(\.exercise?.name)
        let overflow = exercises.count - preview.count
        let baseText = preview.joined(separator: " · ")

        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if isEmpty {
                        Circle()
                            .stroke(Color.secondary.opacity(0.4), lineWidth: 1)
                            .frame(width: 6, height: 6)
                    } else {
                        Circle()
                            .fill(Color.blue)
                            .frame(width: 6, height: 6)
                    }
                    Text(workout.name)
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .tracking(-0.3)
                }

                if !isEmpty {
                    if overflow > 0 {
                        Text("\(baseText)  +\(overflow) more")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(baseText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            ZStack {
                Circle()
                    .fill(isEmpty ? Color.white.opacity(0.05) : Color.blue.opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: "chevron.right")
                    .font(.subheadline.bold())
                    .foregroundStyle(isEmpty ? Color.secondary.opacity(0.4) : Color.blue)
            }
            .accessibilityHidden(true)
        }
    }
}
