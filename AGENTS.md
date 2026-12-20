# Liftly agent guide

Liftly is a SwiftUI workout app for iPhone, portrait and dark mode only. The Xcode project, scheme, and app module are named `Rack`. `CLAUDE.md` imports this file.

## Working in this repo

- Choose the simplest implementation that meets the request. Reuse existing feature and shared code before introducing abstractions. Keep unrelated refactors out of feature work.
- Put screens in `Rack/Features/<Feature>/`, reusable components in `Rack/Shared/`, and business logic and persistence commands in view models. Use `@Observable` for stateful view models.
- Ask before adding a third-party dependency or test target, or departing from Apple's HIG. Declare new required-reason API usage in `Rack/PrivacyInfo.xcprivacy`.
- **Use XcodeBuildMCP for local builds and tests without asking.** Only CI may invoke `xcodebuild` directly. Use `Rack.xcodeproj`, scheme `Rack`, iPhone 18 Pro, iOS 27.x.

## Protect user data

- **Storage.** Use SwiftData and `AppDataStore.schema`. Do not use Core Data. Reserve UserDefaults for flags and preferences. CloudKit changes must be additive. Give attributes defaults or make them optional, keep relationships optional, and never use `@Attribute(.unique)`.
- **Startup.** Never delete or replace the store. Try CloudKit, then local-only at the same location with a sync notice, then Retry. Start maintenance only after opening. See `README.md` under Releasing for CloudKit deployment.
- **Writes.** Keep main-context autosave off. Views keep drafts and presentation state in `@State` and never mutate or bind directly to persisted properties. Use `PersistenceCommandRunner.perform` for one explicit save from a clean context with rollback on failure. For forms that dismiss on success, use `FormSubmission` and `.persistenceAlert($submission.alert)`. Preserve drafts on failure.
- **To-many inserts.** Use `performInsert(in:refresh:_:)`. Rolling back these inserts in the main context can crash the next read on iOS 27. Pass refreshed relationships into child views explicitly because reloading alone may leave the UI stale.
- **Deletion.** Request user deletions through `DeletionCoordinator.request(_:)`. Never add independent timers or delete immediately. Apply `.deletionUndoToast(deletionCoordinator)` to every sheet root so failures appear above the sheet. Hide pending items but preserve their persisted order. Pause Undo while inactive. Commit on backgrounding or expiry. Keep announcements and allow 4 seconds for Undo, 10 with VoiceOver. Extend `Identity` and `DeletionBatch.commit` together. Recheck custom exercise usage at commit.
- **Weights.** Store pounds. Use `WeightUnit.display` and `WeightUnit.store` with the `weightUnit` preference. Reuse `WeightField`, `WeightDraft`, and `WeightInput` for locale-aware entry. Reject invalid text and preserve exact stored pounds for unchanged drafts.
- **Logged sets.** Quick Log allows a nil session. Use `ProgressViewModel.logSet` and `updateSet` in `LoggedSetCommands.swift`. Batched deletion uses `deleteSetsInCommand`. Save personal record flags with the set change, ranking per exercise and rep count via `markPersonalRecord(in:)`. Publish `LoggedSetChange` only after success.
- **Sync.** Seed through `ExerciseLibrary`. Reconciliation and the picker select the earliest `createdAt`, breaking ties by smallest ID. Never rank by local reference counts. Reassign plans and sets before removing duplicates. Run initial record backfill after library maintenance. Preserve repairs for personal records and conflicting active programs on subsequent launches and imports.
- **Concurrency.** The app uses Swift 5 with MainActor as the default. Keep maintenance methods isolated to their `@ModelActor`. Mark shared helper types and functions `nonisolated` where needed. Use `StoreChanges` for main-thread delivery of background saves and imports.

## When changing a feature

- **UI.** Prefer SwiftUI, Liquid Glass, SF Symbols, and one-handed controls with 44 pt minimum targets. Use UIKit only when needed. Put interactive glass in a `ButtonStyle`, clip before applying glass, and use explicit button labels. Attach change handlers and sensory feedback to a surviving view. Quick Log uses UIKit feedback because it dismisses immediately.
- **Navigation.** Use value links or path appends and one root destination per stack with `ProgramsRoute`, `ProgressRoute`, or `SettingsRoute`. Destination closures and nested item destinations can loop on iOS 27.
- **Ordering.** Use `SiblingOrder` and `ReorderableForEach`. Preserve VoiceOver moves. On iOS 27.0 edge auto-scroll is limited and simulator recordings omit the lifted row.
- **Progress.** Show rows synchronously before loading stats. `ExerciseHistoryViewModel` owns paging, refresh, and anchoring. `ExerciseProgressView` refreshes metrics on deletion even under History. Leave chart y-axis labels unstyled. Keep compact date captions readable by VoiceOver and compare dates at the edited granularity.
- **Live Activities.** Read `Documentation/WorkoutLiveActivity.md`. The widget displays saved exercise names without opening SwiftData or logging sets.
- **Performance.** Use `PerformanceSignposts.event(_:)` and `Benchmarks/`. Time plain taps because accessibility snapshots distort latency.

## Validate changes

- Build and test code changes in the simulator. Run affected tests while iterating and `core` before handoff. Include `extended` and `large-text` for changes covered by the path list in `.github/workflows/ci.yml`. Run `benchmarks` for timing reports.
- Follow `RackUITests/README.md` and `Scripts/test-selection.sh` for filters, fixture setup, text-size restoration, and benchmark flags. Keep CI aligned with Xcode and simulator changes.
- Cover distinct behaviors and regression risks. Consolidate overlapping cases while preserving their assertions.
- Swift Testing files in `RackTests/` need explicit `LiftlyUnitTests` membership and `@testable import Rack`. Prefer existing suites. `Rack/` and `RackUITests/` are synchronized folders. UI tests use XCTest.
- For isolated stores or injected failures, see `Rack/Shared/DebugUITestFixture.swift` and `Rack/Shared/DebugPersistenceFaults.swift`.
- Report what you tested, any failures, retries or skips, and what remains unverified.

For open tasks, check [Notion](https://www.notion.so/33def31f82228136a7fbe2bb7b7262e6) against the current code.
