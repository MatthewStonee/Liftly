# Liftly tests

The shared **Rack** scheme runs both test targets on **iPhone 18 Pro (iOS 27.x)**.
In Xcode, select that scheme and simulator, then choose **Product ▸ Test** (⌘U).
The larger-text case skips at the standard size.

## Test groups

[CI](../.github/workflows/ci.yml) selects groups using [test-selection.sh](../Scripts/test-selection.sh).
For a local run, pass each output line from the script as a separate XcodeBuildMCP
`test_sim` `extraArgs` entry together with `-parallel-testing-enabled` and `NO`.

| Group | Coverage |
| --- | --- |
| `core` | All unit tests and ten UI scenarios, including reordering, Undo, History, Quick Log, and Live Activity controls on both screens |
| `extended` | Nine- and ten-exercise layouts, Notification Center paging, Dynamic Island screenshots, Overview switching and empty days, and cold-launch workout links |
| `large-text` | Single-column Live Activity paging at extra-extra-extra-large text, using the setup below |
| `benchmarks` | Large-store history, deletion, and Progress measurements with `LIFTLY_BENCHMARKS=1` |

Every pull request and push to main runs `core`. Changes to Live Activities,
Programs, startup, app navigation, models, shared code, the project, or the related
test infrastructure also select both extended UI groups. A missing comparison base
selects the same broader coverage. New UI tests join `core` automatically unless
listed in the selection script.

All four groups run on Mondays at 08:30 UTC, on `v*` tags, and on manual release
checks. To measure performance alone, choose **Run only the two large-store
benchmarks** in the manual workflow. CI saves the `BenchmarkResults` artifact
for seven days. Locally, use `Scripts/test-selection.sh benchmarks` and set
`testRunnerEnv` to `{"LIFTLY_BENCHMARKS":"1"}` in XcodeBuildMCP. Ordinary runs
still check row counts and paging on disk. Only the benchmark run performs
the full-fetch comparisons and attaches the two timing reports.

## Source folders

- `RackTests/`: Swift Testing unit tests, compiled by the existing `LiftlyUnitTests` target.
- `RackUITests/`: XCTest UI integration tests, compiled by `RackUITests` against the `Rack` app.

The unused generated unit-test folder and example test have been removed.
Keep test sources outside `Rack/` so the app target does not compile them.
The UI-test folder is synchronized with its target; unit-test files use explicit
membership in `LiftlyUnitTests`.

## UI coverage

- Touch-and-hold reordering of workout days and exercises: accepted and canceled
  drops, no navigation on drop, and persistence after relaunch.
- Delayed deletion failures while an edit sheet contains an unsaved draft.
- Days preview hiding a removed exercise immediately and restoring it on Undo.
- Quick Log keeping the draft after a failed save and accepting a retry.
- Quick Log prefilling the preceding set while the latest one awaits deletion.
- History after deleting the only program, range selection, loading failure and Retry, pagination, and Undo.
- Workout Live Activity start, confirmed switching, stop, relaunch, empty days,
  cold/warm workout links, missing destinations, nine/ten-name overviews, and
  Notification Center overflow paging with native Dynamic Island screenshots.
- Program Overview Live Activity controls on collapsed and expanded days,
  unchanged expansion after activity taps, canceled/confirmed switching, empty
  days, 44-point targets, and shared state with the workout-detail controls.

## What the tests assume

Each test launches with `-LiftlyUITestFixture <reorder|history|liveActivity> <uuid>`, which
opens a unique, local-only SwiftData store under Application Support. No
production store is read or replaced, and a fixture survives that test's own
relaunch so reorder persistence can be checked. Failure injection uses
`-LiftlyDebugSaveFailures` and `-LiftlyDebugHistoryLoadFailures`. The fixture and
both failure switches exist only in debug builds. The delayed-failure scenario also
passes `-LiftlyUITestUndoSeconds 30` so XCTest's default interruption handler
doesn't dismiss the deletion alert while typing a draft. Only isolated fixtures
accept this override.

Before seeding a fresh `liveActivity` fixture, the debug app dismisses leftover
ActivityKit cards whose workout IDs match the fixture days. Relaunches with the
same fixture ID preserve the running card. Automatic screenshots and accessibility
hierarchies in teardown are captured only for failures. The screenshots explicitly
requested by the Live Activity tests remain available on successful runs.

The tests query these accessibility identifiers, each of which names exactly one
element: `program.row.<name>`, `workout.row.<name>`, `exercise.row.<name>`,
`deletion.undo`, `progress.exercise.<name>`, `progress.viewAllHistory`,
`history.row/edit/delete.<uuid>`, `history.range.<range>`, `history.list`
(whose value reads "<n> sets loaded"), `history.loadMore`,
`history.initialRetry`, `history.inlineRetry`, `editSet.weight`, `progress.logSet`, `quickLog.weight`, and
`workout.activity.exercise.<zero-based-position>`. Renaming or
moving one of these breaks a test, so keep them on the element they name.
Overview day controls use `programOverview.toggle.<workout-uuid>` and
`programOverview.liveActivity.show/stop.<workout-uuid>` so repeated day names
still identify separate controls. The detail-screen activity identifiers remain
`workout.liveActivity.show` and `workout.liveActivity.stop`.

## Larger-text Live Activity scenario

`testLiveActivityLargerTextSingleColumn` requires the simulator's system content
size to be `extra-extra-extra-large` or an accessibility size. It explicitly
skips on a normal-size simulator. Set the system size with `simctl ui <udid>
content_size <size>`, then run that focused test through XcodeBuildMCP with
`-parallel-testing-enabled NO` so it uses the configured simulator rather than a
clone. Restore the previous content size afterward. This scenario checks native
single-column paging, all ten reachable names, and 44-point controls; actual
VoiceOver navigation remains a separate manual check.

## Additional manual coverage

These automated scenarios do not replace a VoiceOver pass over history range
controls, history rows, Load More, Retry, and Undo. They also do not validate
live CloudKit synchronization or physical-device behavior.

See [Workout Live Activity validation](../Documentation/WorkoutLiveActivity.md)
for the gym automation and physical-device acceptance checklist.
