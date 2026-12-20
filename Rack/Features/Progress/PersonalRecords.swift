import Foundation
import SwiftData

/// Pure comparison over two sets; callable from `ProgressViewModel` and from the backfill actor.
nonisolated func isPreferredPersonalRecordCandidate(_ candidate: LoggedSet, over current: LoggedSet?) -> Bool {
    guard candidate.weight > 0 else { return false }
    guard let current else { return true }

    if candidate.weight != current.weight {
        return candidate.weight > current.weight
    }
    if candidate.isPersonalRecord != current.isPersonalRecord {
        return candidate.isPersonalRecord
    }
    if candidate.completedAt != current.completedAt {
        return candidate.completedAt < current.completedAt
    }
    return candidate.id.uuidString < current.id.uuidString
}

nonisolated func preferredPersonalRecord(in bucket: [LoggedSet]) -> LoggedSet? {
    var bestSet: LoggedSet?
    for set in bucket where isPreferredPersonalRecordCandidate(set, over: bestSet) {
        bestSet = set
    }
    return bestSet
}

/// Flags the preferred set of one exercise's rep-count bucket as its only personal record.
/// Set commands, startup maintenance, and the backfill all rank records through it.
/// - Returns: Whether any flag changed.
@discardableResult
nonisolated func markPersonalRecord(in bucket: [LoggedSet]) -> Bool {
    let bestSet = preferredPersonalRecord(in: bucket)
    var didChange = false
    for set in bucket {
        let shouldBePersonalRecord = set.id == bestSet?.id
        if set.isPersonalRecord != shouldBePersonalRecord {
            set.isPersonalRecord = shouldBePersonalRecord
            didChange = true
        }
    }
    return didChange
}
