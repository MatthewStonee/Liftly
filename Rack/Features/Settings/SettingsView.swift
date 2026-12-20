import SwiftUI

/// Screens pushed onto the Settings sheet's navigation stack.
///
/// Like `ProgramsRoute` and `ProgressRoute`, every push is value-based and resolved by the
/// stack root's `navigationDestination(for:)`.
enum SettingsRoute: Hashable {
    case customExercises
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .lbs
    @AppStorage("plannedRepTargetDefault") private var plannedRepTargetDefault: PlannedRepTargetType = .exact
    @Environment(\.isCloudSyncUnavailable) private var isCloudSyncUnavailable

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if isCloudSyncUnavailable {
                        settingsSectionTitle("iCloud")
                        GlassCard {
                            cloudSyncOffNotice
                        }
                    }

                    settingsSectionTitle("Units")

                    GlassCard(padding: 0) {
                        VStack(alignment: .leading, spacing: 12) {
                            settingsCardHeader(systemImage: "scalemass", title: "Weight Unit")

                            HStack(spacing: 8) {
                                ForEach([WeightUnit.lbs, WeightUnit.kg], id: \.self) { unit in
                                    settingsChoiceButton(
                                        title: unit.symbol,
                                        subtitle: nil,
                                        isSelected: weightUnit == unit
                                    ) {
                                        weightUnit = unit
                                    }
                                    // VoiceOver would spell out the symbol.
                                    .accessibilityLabel(unit.spokenName.capitalized)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 14)
                        }
                    }

                    settingsSectionTitle("Programming")

                    GlassCard(padding: 0) {
                        VStack(alignment: .leading, spacing: 12) {
                            settingsCardHeader(systemImage: "repeat", title: "Default Rep Target")

                            Text("Applies when you add a new exercise to a workout. You can still change each exercise individually.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)

                            VStack(spacing: 8) {
                                ForEach(PlannedRepTargetType.allCases, id: \.self) { type in
                                    settingsChoiceButton(
                                        title: type.title,
                                        subtitle: type.settingsPreview,
                                        isSelected: plannedRepTargetDefault == type
                                    ) {
                                        plannedRepTargetDefault = type
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 14)
                        }
                    }

                    settingsSectionTitle("Library")

                    GlassCard(padding: 0) {
                        customExercisesLink
                    }

                    settingsSectionTitle("Live Activities")
                        .padding(.top, 16)
                    GlassCard {
                        GymAutomationGuide()
                    }
                }
                .padding(20)
            }
            .appBackground()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .customExercises:
                    CustomExercisesView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var customExercisesLink: some View {
        NavigationLink(value: SettingsRoute.customExercises) {
            HStack(spacing: 8) {
                Image(systemName: "dumbbell")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
                Text("My Exercises")
                    .font(.body)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Edits or deletes the exercises you created")
        .accessibilityIdentifier("settings.customExercises")
    }

    /// Stays visible after the launch notice hides, since nothing else says sync is off.
    private var cloudSyncOffNotice: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "icloud.slash")
                .font(.body.weight(.semibold))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("iCloud Sync Is Off")
                    .font(.headline)
                Text("Liftly couldn't connect to iCloud when it opened. Your changes are saved on this iPhone. Reopen Liftly to try again.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func settingsSectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.footnote.bold())
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.horizontal, 4)
    }

    private func settingsCardHeader(systemImage: String, title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(.blue)
            Text(title)
                .font(.body)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private func settingsChoiceButton(
        title: String,
        subtitle: String?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.blue)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .background(
                isSelected ? Color.blue.opacity(0.22) : Color.white.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(
                        isSelected ? Color.blue.opacity(0.55) : Color.clear,
                        lineWidth: 1
                    )
            )
            .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
        // The checkmark and highlight are visual only; VoiceOver hears "Selected".
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
